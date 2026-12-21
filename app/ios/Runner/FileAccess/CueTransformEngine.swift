import AudioToolbox
import CryptoKit
import Foundation

enum CueTransformError: Error, LocalizedError {
    case invalidTask(String)
    case unsupportedCodec(String)
    case insufficientDiskSpace(required: Int64, available: Int64)
    case destinationAlreadyExists(String)
    case formatMismatch(String)
    case pcmVerificationFailed(String)
    case codecError(String)
    case gateCheckFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidTask(let m): return "Invalid CUE transform task: \(m)"
        case .unsupportedCodec(let c): return "Unsupported lossless codec for CUE transform: \(c)"
        case .insufficientDiskSpace(let req, let avail):
            return "Insufficient disk space: required \(req) B, available \(avail) B"
        case .destinationAlreadyExists(let p):
            return "Destination already exists (non-overwrite enforced): \(p)"
        case .formatMismatch(let m): return "Format mismatch (zero-resampling rule): \(m)"
        case .pcmVerificationFailed(let m): return "PCM bit-exact verification failed: \(m)"
        case .codecError(let m): return "Lossless codec error: \(m)"
        case .gateCheckFailed(let m): return "Post-commit gate verification failed: \(m)"
        }
    }
}

struct PcmHashDigest: Codable, Equatable {
    let codec: String
    let sampleRate: Int
    let bitDepth: Int
    let channels: Int
    let totalFrames: Int64
    let pcmSha256: String
}

/// Persisted manifest inside `Library/Application Support/Fidelune/cue_staging/<opId>/manifest.json`
/// so both 4-gate post-commit cleanup and crash-recovery rollback are strictly verifiable.
struct CueStagingManifest: Codable {
    struct FileRecord: Codable {
        let entryId: String
        let relativePath: String
        let stagedFileName: String
        let fileSizeBytes: Int64
        let fullSha256: String
        let totalPcmFrames: Int64
    }

    let opId: String
    let kind: String // "split1ToN" | "mergeNTo1"
    let codec: String
    let pcmVerified: Bool
    let pcmDigestSha256: String
    let totalPcmFrames: Int64
    let inputs: [FileRecord]
    let outputs: [FileRecord]
    let outputCueRelativePath: String?
    let outputCueSizeBytes: Int64?
    let outputCueFullSha256: String?
}

/// Verified lossless CUE 1->N split and N->1 merge engine supporting WAV, libFLAC, and CoreAudio ALAC.
/// Stages all artifacts under persistent `Library/Application Support/Fidelune/cue_staging/<opId>/`,
/// enforces independent PCM SHA-256 verification, exclusive non-overwrite publishing, reversible input
/// staging, and 4-gate post-commit cleanup.
final class CueTransformEngine {
    private let layout: SandboxLayoutManager
    private let minFreeSpaceMarginBytes: Int64

    init(
        layout: SandboxLayoutManager,
        minFreeSpaceMarginBytes: Int64 = 100 * 1024 * 1024
    ) {
        self.layout = layout
        self.minFreeSpaceMarginBytes = minFreeSpaceMarginBytes
    }

    // MARK: - Independent Bit-Exact PCM Stream Hasher (WAV / FLAC / ALAC)

    func computePcmDigest(for urls: [URL], codec: String) throws -> PcmHashDigest {
        var hasher = SHA256()
        var totalFrames: Int64 = 0
        var sr = 0
        var bd = 0
        var ch = 0

        for url in urls {
            let piece: (sampleRate: Int, bitDepth: Int, channels: Int, frames: Int64)
            switch codec.lowercased() {
            case "wav":
                piece = try streamWavPcm(at: url, into: &hasher)
            case "flac":
                piece = try streamFlacPcm(at: url, into: &hasher)
            case "alac", "m4a":
                piece = try streamAlacPcm(at: url, into: &hasher)
            default:
                throw CueTransformError.unsupportedCodec(codec)
            }
            if sr == 0 {
                sr = piece.sampleRate
                bd = piece.bitDepth
                ch = piece.channels
            } else if sr != piece.sampleRate || bd != piece.bitDepth || ch != piece.channels {
                throw CueTransformError.formatMismatch(
                    "Track \(url.lastPathComponent) has \(piece.sampleRate)Hz/\(piece.bitDepth)bit/\(piece.channels)ch != \(sr)Hz/\(bd)bit/\(ch)ch"
                )
            }
            totalFrames += piece.frames
        }

        let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return PcmHashDigest(
            codec: codec.lowercased(),
            sampleRate: sr,
            bitDepth: bd,
            channels: ch,
            totalFrames: totalFrames,
            pcmSha256: hex
        )
    }

    // MARK: - Pigeon Entry Point: startCueTransform

    func startTransform(task: CueTransformTask) -> CueTransformResult {
        do {
            switch task.kind {
            case .split1ToN:
                return try executeSplit(task: task)
            case .mergeNTo1:
                return try executeMerge(task: task)
            }
        } catch {
            return CueTransformResult(
                success: false,
                opId: task.opId,
                errorCode: classifyError(error),
                detail: error.localizedDescription,
                outputFiles: [],
                outputCueRelPath: nil,
                pcmVerified: false,
                pcmDigestSha256: nil
            )
        }
    }

    // MARK: - Split (1 -> N)

    private func executeSplit(task: CueTransformTask) throws -> CueTransformResult {
        let safeOpId = try SafeRelativePath.validateSingleSegment(task.opId)
        let codec = task.codec.lowercased()
        guard codec == "wav" || codec == "flac" || codec == "alac" || codec == "m4a" else {
            throw CueTransformError.unsupportedCodec(codec)
        }
        let sources = task.sourceRelPaths.compactMap { $0 }
        guard sources.count == 1 else {
            throw CueTransformError.invalidTask("Split requires exactly 1 source audio file")
        }
        let tracks = task.tracks.compactMap { $0 }.sorted { $0.cueTrackNo < $1.cueTrackNo }
        guard !tracks.isEmpty else {
            throw CueTransformError.invalidTask("Split requires at least 1 track specification")
        }

        let srcSafe = try SafeRelativePath(sources[0])
        let srcURL = try srcSafe.resolveURL(under: layout.musicRootURL, requireExisting: true)
        let targetDirSafe = try SafeRelativePath(task.targetDirRelPath, allowRoot: true)
        let targetDirURL = try targetDirSafe.resolveURL(under: layout.musicRootURL, requireExisting: true)

        var cueURL: URL?
        var cueSafe: SafeRelativePath?
        if let cueRel = task.sourceCueRelPath, !cueRel.isEmpty {
            let cs = try SafeRelativePath(cueRel)
            cueURL = try cs.resolveURL(under: layout.musicRootURL, requireExisting: true)
            cueSafe = cs
        }

        // Pre-flight version & disk space verification
        let srcSize = try verifyInputFile(at: srcURL, expected: task.expectedInputs.first ?? nil)
        let requiredBytes = Int64(Double(srcSize) * 1.2) + minFreeSpaceMarginBytes
        let availBytes = layout.availableDiskCapacityBytes()
        guard availBytes >= requiredBytes else {
            throw CueTransformError.insufficientDiskSpace(required: requiredBytes, available: availBytes)
        }

        // Compute original full SHA-256 and independent PCM digest BEFORE staging
        let origFileSha = try MusicSnapshotEnumerator.computeFullSha256(at: srcURL)
        let origDigest = try computePcmDigest(for: [srcURL], codec: codec)

        // Prepare persistent cue_staging/<opId>/{outputs,inputs}
        let opStageDir = layout.cueStagingURL.appendingPathComponent(safeOpId, isDirectory: true)
        let stagedOutputsDir = opStageDir.appendingPathComponent("outputs", isDirectory: true)
        let stagedInputsDir = opStageDir.appendingPathComponent("inputs", isDirectory: true)
        try prepareStagingDirectories([opStageDir, stagedOutputsDir, stagedInputsDir])

        let ext = (codec == "alac") ? "m4a" : codec
        var stagedOutURLs: [URL] = []
        var finalDestURLs: [URL] = []
        var finalDestRels: [String] = []

        for tr in tracks {
            let rawName = (tr.outputFileName?.isEmpty == false)
                ? tr.outputFileName!
                : String(format: "%02lld - %@.%@", tr.cueTrackNo, sanitizeFilename(tr.title), ext)
            let safeName = try SafeRelativePath.validateSingleSegment(rawName)
            let destRel = targetDirSafe.isRoot ? safeName : "\(targetDirSafe.normalizedPath)/\(safeName)"
            let destSafe = try SafeRelativePath(destRel)
            let destURL = try destSafe.resolveURL(under: layout.musicRootURL, requireExisting: false)
            if layout.fileManager.fileExists(atPath: destURL.path) {
                throw CueTransformError.destinationAlreadyExists(destSafe.normalizedPath)
            }
            stagedOutURLs.append(stagedOutputsDir.appendingPathComponent(safeName))
            finalDestURLs.append(destURL)
            finalDestRels.append(destSafe.normalizedPath)
        }

        switch codec {
        case "wav":
            try splitWav(inputURL: srcURL, tracks: tracks, outputURLs: stagedOutURLs)
        case "flac":
            try splitFlac(inputURL: srcURL, tracks: tracks, outputURLs: stagedOutURLs)
        case "alac", "m4a":
            try splitAlac(inputURL: srcURL, tracks: tracks, outputURLs: stagedOutURLs)
        default:
            throw CueTransformError.unsupportedCodec(codec)
        }

        // Independent PCM verification gate
        let splitDigest = try computePcmDigest(for: stagedOutURLs, codec: codec)
        guard splitDigest.totalFrames == origDigest.totalFrames,
              splitDigest.pcmSha256 == origDigest.pcmSha256,
              splitDigest.sampleRate == origDigest.sampleRate,
              splitDigest.bitDepth == origDigest.bitDepth,
              splitDigest.channels == origDigest.channels else {
            try? layout.fileManager.removeItem(at: opStageDir)
            throw CueTransformError.pcmVerificationFailed(
                "orig=(\(origDigest.totalFrames), \(origDigest.pcmSha256.prefix(12))) != split=(\(splitDigest.totalFrames), \(splitDigest.pcmSha256.prefix(12)))"
            )
        }

        // Measure & hash outputs BEFORE publishing
        var outputManifestRecords: [CueStagingManifest.FileRecord] = []
        var pigeonOutputs: [CueTransformOutputFile?] = []
        for (idx, stagedURL) in stagedOutURLs.enumerated() {
            let sz = fileSizeBytes(at: stagedURL)
            let sha = try MusicSnapshotEnumerator.computeFullSha256(at: stagedURL)
            let frames = max(0, tracks[idx].endFrame - tracks[idx].startFrame)
            outputManifestRecords.append(
                CueStagingManifest.FileRecord(
                    entryId: "out_\(idx)",
                    relativePath: finalDestRels[idx],
                    stagedFileName: stagedURL.lastPathComponent,
                    fileSizeBytes: sz,
                    fullSha256: sha,
                    totalPcmFrames: frames
                )
            )
            pigeonOutputs.append(
                CueTransformOutputFile(
                    relativePath: finalDestRels[idx],
                    fileSizeBytes: sz,
                    fullContentHash: sha,
                    totalPcmFrames: frames
                )
            )
        }

        // Record inputs manifest before moving
        var inputManifestRecords: [CueStagingManifest.FileRecord] = [
            CueStagingManifest.FileRecord(
                entryId: "in_0",
                relativePath: srcSafe.normalizedPath,
                stagedFileName: "in_0_\(srcURL.lastPathComponent)",
                fileSizeBytes: srcSize,
                fullSha256: origFileSha,
                totalPcmFrames: origDigest.totalFrames
            ),
        ]
        if let cURL = cueURL, let cSafe = cueSafe {
            let cSize = fileSizeBytes(at: cURL)
            let cSha = try MusicSnapshotEnumerator.computeFullSha256(at: cURL)
            inputManifestRecords.append(
                CueStagingManifest.FileRecord(
                    entryId: "in_cue",
                    relativePath: cSafe.normalizedPath,
                    stagedFileName: "in_cue_\(cURL.lastPathComponent)",
                    fileSizeBytes: cSize,
                    fullSha256: cSha,
                    totalPcmFrames: 0
                )
            )
        }

        // Persist manifest BEFORE mutating Documents/Music/
        let manifest = CueStagingManifest(
            opId: safeOpId,
            kind: "split1ToN",
            codec: codec,
            pcmVerified: true,
            pcmDigestSha256: splitDigest.pcmSha256,
            totalPcmFrames: splitDigest.totalFrames,
            inputs: inputManifestRecords,
            outputs: outputManifestRecords,
            outputCueRelativePath: nil,
            outputCueSizeBytes: nil,
            outputCueFullSha256: nil
        )
        try writeManifest(manifest, to: opStageDir)

        // Exclusive publish outputs -> Documents/Music/
        var publishedURLs: [URL] = []
        do {
            for (idx, stagedURL) in stagedOutURLs.enumerated() {
                let destURL = finalDestURLs[idx]
                if layout.fileManager.fileExists(atPath: destURL.path) {
                    throw CueTransformError.destinationAlreadyExists(finalDestRels[idx])
                }
                try layout.fileManager.moveItem(at: stagedURL, to: destURL)
                publishedURLs.append(destURL)
            }
        } catch {
            for moved in publishedURLs {
                try? layout.fileManager.removeItem(at: moved)
            }
            throw error
        }

        // Move old inputs reversibly into cue_staging/<opId>/inputs/ (never unlinked until 4-gate post-commit!)
        do {
            try layout.fileManager.moveItem(
                at: srcURL,
                to: stagedInputsDir.appendingPathComponent(inputManifestRecords[0].stagedFileName)
            )
            if let cURL = cueURL, inputManifestRecords.count > 1 {
                try layout.fileManager.moveItem(
                    at: cURL,
                    to: stagedInputsDir.appendingPathComponent(inputManifestRecords[1].stagedFileName)
                )
            }
        } catch {
            _ = rollbackStaging(opId: safeOpId)
            throw error
        }

        return CueTransformResult(
            success: true,
            opId: safeOpId,
            errorCode: .none,
            detail: nil,
            outputFiles: pigeonOutputs,
            outputCueRelPath: nil,
            pcmVerified: true,
            pcmDigestSha256: splitDigest.pcmSha256
        )
    }

    // MARK: - Merge (N -> 1)

    private func executeMerge(task: CueTransformTask) throws -> CueTransformResult {
        let safeOpId = try SafeRelativePath.validateSingleSegment(task.opId)
        let codec = task.codec.lowercased()
        guard codec == "wav" || codec == "flac" || codec == "alac" || codec == "m4a" else {
            throw CueTransformError.unsupportedCodec(codec)
        }
        let sources = task.sourceRelPaths.compactMap { $0 }
        let tracks = task.tracks.compactMap { $0 }
        guard sources.count >= 2, sources.count == tracks.count else {
            throw CueTransformError.invalidTask("Merge requires at least 2 tracks matching sourceRelPaths")
        }

        let targetDirSafe = try SafeRelativePath(task.targetDirRelPath, allowRoot: true)
        _ = try targetDirSafe.resolveURL(under: layout.musicRootURL, requireExisting: true)
        let safeBaseName = try SafeRelativePath.validateSingleSegment(sanitizeFilename(task.targetBaseName))

        var srcSafes: [SafeRelativePath] = []
        var srcURLs: [URL] = []
        var srcSizes: [Int64] = []
        var srcShas: [String] = []
        var totalInputBytes: Int64 = 0

        for (idx, rel) in sources.enumerated() {
            let s = try SafeRelativePath(rel)
            let u = try s.resolveURL(under: layout.musicRootURL, requireExisting: true)
            let exp: ExpectedFileVersion? = idx < task.expectedInputs.count ? task.expectedInputs[idx] : nil
            let sz = try verifyInputFile(at: u, expected: exp)
            let sha = try MusicSnapshotEnumerator.computeFullSha256(at: u)
            srcSafes.append(s)
            srcURLs.append(u)
            srcSizes.append(sz)
            srcShas.append(sha)
            totalInputBytes += sz
        }

        // Disk space check
        let requiredBytes = Int64(Double(totalInputBytes) * 1.2) + minFreeSpaceMarginBytes
        let availBytes = layout.availableDiskCapacityBytes()
        guard availBytes >= requiredBytes else {
            throw CueTransformError.insufficientDiskSpace(required: requiredBytes, available: availBytes)
        }

        // Compute concatenated split PCM digest BEFORE merge
        let splitDigest = try computePcmDigest(for: srcURLs, codec: codec)

        let ext = (codec == "alac") ? "m4a" : codec
        let imageName = "\(safeBaseName).\(ext)"
        let cueName = "\(safeBaseName).cue"
        let imageDestRel = targetDirSafe.isRoot ? imageName : "\(targetDirSafe.normalizedPath)/\(imageName)"
        let cueDestRel = targetDirSafe.isRoot ? cueName : "\(targetDirSafe.normalizedPath)/\(cueName)"
        let imageDestSafe = try SafeRelativePath(imageDestRel)
        let cueDestSafe = try SafeRelativePath(cueDestRel)
        let finalImageURL = try imageDestSafe.resolveURL(under: layout.musicRootURL, requireExisting: false)
        let finalCueURL = try cueDestSafe.resolveURL(under: layout.musicRootURL, requireExisting: false)

        if layout.fileManager.fileExists(atPath: finalImageURL.path) {
            throw CueTransformError.destinationAlreadyExists(imageDestSafe.normalizedPath)
        }
        if layout.fileManager.fileExists(atPath: finalCueURL.path) {
            throw CueTransformError.destinationAlreadyExists(cueDestSafe.normalizedPath)
        }

        let opStageDir = layout.cueStagingURL.appendingPathComponent(safeOpId, isDirectory: true)
        let stagedOutputsDir = opStageDir.appendingPathComponent("outputs", isDirectory: true)
        let stagedInputsDir = opStageDir.appendingPathComponent("inputs", isDirectory: true)
        try prepareStagingDirectories([opStageDir, stagedOutputsDir, stagedInputsDir])

        let stagedImageURL = stagedOutputsDir.appendingPathComponent(imageName)
        let stagedCueURL = stagedOutputsDir.appendingPathComponent(cueName)

        let albumTitle = tracks[0].album.isEmpty ? safeBaseName : tracks[0].album
        let albumArtist = tracks[0].artist

        let trackFrameCounts: [Int64]
        switch codec {
        case "wav":
            trackFrameCounts = try mergeWav(
                inputURLs: srcURLs,
                outputURL: stagedImageURL,
                sampleRate: splitDigest.sampleRate,
                bitDepth: splitDigest.bitDepth,
                channels: splitDigest.channels
            )
        case "flac":
            trackFrameCounts = try mergeFlac(
                inputURLs: srcURLs,
                outputURL: stagedImageURL,
                sampleRate: splitDigest.sampleRate,
                bitDepth: splitDigest.bitDepth,
                channels: splitDigest.channels,
                albumTitle: albumTitle,
                albumArtist: albumArtist
            )
        case "alac", "m4a":
            trackFrameCounts = try mergeAlac(
                inputURLs: srcURLs,
                outputURL: stagedImageURL,
                sampleRate: splitDigest.sampleRate,
                bitDepth: splitDigest.bitDepth,
                channels: splitDigest.channels
            )
        default:
            throw CueTransformError.unsupportedCodec(codec)
        }

        // Generate & verify CUE text
        var cursor: Int64 = 0
        var cueRows: [(trackNumber: Int, title: String, performer: String, startFrame: Int64, pregapStartFrame: Int64?)] = []
        for (idx, tr) in tracks.enumerated() {
            let len = trackFrameCounts[idx]
            cueRows.append((
                trackNumber: idx + 1,
                title: tr.title,
                performer: tr.artist,
                startFrame: cursor,
                pregapStartFrame: nil
            ))
            cursor += len
        }
        let fileType = (codec == "wav") ? "WAVE" : (codec == "flac" ? "FLAC" : "WAVE")
        let cueText = Self.generateCueText(
            audioFileName: imageName,
            fileType: fileType,
            albumTitle: albumTitle,
            albumPerformer: albumArtist,
            sampleRate: splitDigest.sampleRate,
            tracks: cueRows
        )
        guard cueText.contains("FILE \"\(imageName.replacingOccurrences(of: "\"", with: "'"))\"") else {
            throw CueTransformError.invalidTask("Generated CUE failed self-verification")
        }
        try cueText.data(using: .utf8)?.write(to: stagedCueURL, options: .atomic)

        // Independent PCM verification gate
        let mergedDigest = try computePcmDigest(for: [stagedImageURL], codec: codec)
        guard mergedDigest.totalFrames == splitDigest.totalFrames,
              mergedDigest.pcmSha256 == splitDigest.pcmSha256,
              mergedDigest.sampleRate == splitDigest.sampleRate,
              mergedDigest.bitDepth == splitDigest.bitDepth,
              mergedDigest.channels == splitDigest.channels else {
            try? layout.fileManager.removeItem(at: opStageDir)
            throw CueTransformError.pcmVerificationFailed(
                "split=(\(splitDigest.totalFrames), \(splitDigest.pcmSha256.prefix(12))) != merged=(\(mergedDigest.totalFrames), \(mergedDigest.pcmSha256.prefix(12)))"
            )
        }

        let mergedSize = fileSizeBytes(at: stagedImageURL)
        let mergedSha = try MusicSnapshotEnumerator.computeFullSha256(at: stagedImageURL)
        let cueSize = fileSizeBytes(at: stagedCueURL)
        let cueSha = try MusicSnapshotEnumerator.computeFullSha256(at: stagedCueURL)

        var inputManifestRecords: [CueStagingManifest.FileRecord] = []
        for idx in 0..<srcURLs.count {
            inputManifestRecords.append(
                CueStagingManifest.FileRecord(
                    entryId: "in_\(idx)",
                    relativePath: srcSafes[idx].normalizedPath,
                    stagedFileName: "in_\(idx)_\(srcURLs[idx].lastPathComponent)",
                    fileSizeBytes: srcSizes[idx],
                    fullSha256: srcShas[idx],
                    totalPcmFrames: trackFrameCounts[idx]
                )
            )
        }

        let outputRecord = CueStagingManifest.FileRecord(
            entryId: "out_0",
            relativePath: imageDestSafe.normalizedPath,
            stagedFileName: imageName,
            fileSizeBytes: mergedSize,
            fullSha256: mergedSha,
            totalPcmFrames: mergedDigest.totalFrames
        )

        let manifest = CueStagingManifest(
            opId: safeOpId,
            kind: "mergeNTo1",
            codec: codec,
            pcmVerified: true,
            pcmDigestSha256: mergedDigest.pcmSha256,
            totalPcmFrames: mergedDigest.totalFrames,
            inputs: inputManifestRecords,
            outputs: [outputRecord],
            outputCueRelativePath: cueDestSafe.normalizedPath,
            outputCueSizeBytes: cueSize,
            outputCueFullSha256: cueSha
        )
        try writeManifest(manifest, to: opStageDir)

        // Exclusive publish image + CUE
        try layout.fileManager.moveItem(at: stagedImageURL, to: finalImageURL)
        do {
            try layout.fileManager.moveItem(at: stagedCueURL, to: finalCueURL)
        } catch {
            try? layout.fileManager.removeItem(at: finalImageURL)
            throw error
        }

        // Move old split inputs reversibly into cue_staging/<opId>/inputs/
        do {
            for (idx, u) in srcURLs.enumerated() {
                try layout.fileManager.moveItem(
                    at: u,
                    to: stagedInputsDir.appendingPathComponent(inputManifestRecords[idx].stagedFileName)
                )
            }
        } catch {
            _ = rollbackStaging(opId: safeOpId)
            throw error
        }

        return CueTransformResult(
            success: true,
            opId: safeOpId,
            errorCode: .none,
            detail: nil,
            outputFiles: [
                CueTransformOutputFile(
                    relativePath: imageDestSafe.normalizedPath,
                    fileSizeBytes: mergedSize,
                    fullContentHash: mergedSha,
                    totalPcmFrames: mergedDigest.totalFrames
                ),
            ],
            outputCueRelPath: cueDestSafe.normalizedPath,
            pcmVerified: true,
            pcmDigestSha256: mergedDigest.pcmSha256
        )
    }

    // MARK: - 4-Gate Post-Commit Cleanup

    /// Executes Architecture §4 four-gate post-commit cleanup:
    /// 1. Manifest exists & `pcmVerified == true`
    /// 2. Every output (including CUE) still exists at destination with matching exact size & full SHA-256
    /// 3. Expected outputs from Dart DB commit match staging manifest 1-to-1
    /// 4. Every remaining staged old input matches original size & full SHA-256 before unlinking
    ///    (persisting an intent marker per item so retries are idempotent and never touch external paths).
    func verifyStagingAndCleanup(
        opId: String,
        expectedOutputs: [CueTransformOutputFile],
        stagedInputEntryIds: [String]
    ) -> FileOpResult {
        do {
            let safeOpId = try SafeRelativePath.validateSingleSegment(opId)
            let opStageDir = layout.cueStagingURL.appendingPathComponent(safeOpId, isDirectory: true)
            let stagedInputsDir = opStageDir.appendingPathComponent("inputs", isDirectory: true)
            let manifestURL = opStageDir.appendingPathComponent("manifest.json")

            // Idempotent completion if staging dir was already fully cleaned
            if !layout.fileManager.fileExists(atPath: opStageDir.path) {
                return FileOpResult(success: true, errorCode: .none, retryable: false, relativePath: nil, detail: "Already cleaned")
            }

            // Gate 1: Manifest & PCM verification
            guard layout.fileManager.fileExists(atPath: manifestURL.path),
                  let manifestData = try? Data(contentsOf: manifestURL),
                  let manifest = try? JSONDecoder().decode(CueStagingManifest.self, from: manifestData),
                  manifest.opId == safeOpId,
                  manifest.pcmVerified else {
                throw CueTransformError.gateCheckFailed("Gate 1 failed: missing or unverified staging manifest for \(safeOpId)")
            }

            // Gate 2 & Gate 3: Output count, paths, exact sizes, and full SHA-256 must match
            guard expectedOutputs.count == manifest.outputs.count else {
                throw CueTransformError.gateCheckFailed("Gate 3 failed: expected output count \(expectedOutputs.count) != manifest \(manifest.outputs.count)")
            }
            for exp in expectedOutputs {
                guard let mRec = manifest.outputs.first(where: { $0.relativePath == exp.relativePath }) else {
                    throw CueTransformError.gateCheckFailed("Gate 3 failed: output \(exp.relativePath) not in manifest")
                }
                guard mRec.fileSizeBytes == exp.fileSizeBytes && mRec.fullSha256 == exp.fullContentHash else {
                    throw CueTransformError.gateCheckFailed("Gate 3 failed: expected output digest differs from manifest for \(exp.relativePath)")
                }
                let safeOut = try SafeRelativePath(exp.relativePath)
                let outURL = try safeOut.resolveURL(under: layout.musicRootURL, requireExisting: true)
                let actualSize = fileSizeBytes(at: outURL)
                let actualSha = try MusicSnapshotEnumerator.computeFullSha256(at: outURL)
                guard actualSize == exp.fileSizeBytes && actualSha == exp.fullContentHash else {
                    throw CueTransformError.gateCheckFailed("Gate 2 failed: published output changed on disk: \(exp.relativePath)")
                }
            }
            if let cueRel = manifest.outputCueRelativePath,
               let cueExpSize = manifest.outputCueSizeBytes,
               let cueExpSha = manifest.outputCueFullSha256 {
                let safeCue = try SafeRelativePath(cueRel)
                let cueURL = try safeCue.resolveURL(under: layout.musicRootURL, requireExisting: true)
                let actualCueSize = fileSizeBytes(at: cueURL)
                let actualCueSha = try MusicSnapshotEnumerator.computeFullSha256(at: cueURL)
                guard actualCueSize == cueExpSize && actualCueSha == cueExpSha else {
                    throw CueTransformError.gateCheckFailed("Gate 2 failed: published CUE changed on disk: \(cueRel)")
                }
            }

            // Gate 4: Verify every staged old input in private cue_staging/<opId>/inputs/ before unlinking
            let filterIds = Set(stagedInputEntryIds)
            let targets = filterIds.isEmpty
                ? manifest.inputs
                : manifest.inputs.filter { filterIds.contains($0.entryId) }

            for item in targets {
                let stagedFile = stagedInputsDir.appendingPathComponent(item.stagedFileName)
                let intentMarker = opStageDir.appendingPathComponent("unlink_intent_\(item.entryId).flag")

                if !layout.fileManager.fileExists(atPath: stagedFile.path) {
                    // Only idempotently skip if intent marker was already persisted
                    if layout.fileManager.fileExists(atPath: intentMarker.path) {
                        continue
                    }
                    throw CueTransformError.gateCheckFailed("Gate 4 failed: staged input missing without prior unlink intent: \(item.entryId)")
                }

                let actualSize = fileSizeBytes(at: stagedFile)
                let actualSha = try MusicSnapshotEnumerator.computeFullSha256(at: stagedFile)
                guard actualSize == item.fileSizeBytes && actualSha == item.fullSha256 else {
                    throw CueTransformError.gateCheckFailed("Gate 4 failed: staged input hash mismatch for \(item.entryId)")
                }

                // Persist unlink intent before unlinking
                try Data("unlink:\(item.entryId)".utf8).write(to: intentMarker, options: .atomic)
                try layout.fileManager.removeItem(at: stagedFile)
            }

            // Remove staging directory once all owned inputs are verified unlinked
            try layout.fileManager.removeItem(at: opStageDir)
            return FileOpResult(success: true, errorCode: .none, retryable: false, relativePath: nil, detail: nil)
        } catch {
            return FileOpResult(
                success: false,
                errorCode: classifyError(error),
                retryable: false,
                relativePath: nil,
                detail: error.localizedDescription
            )
        }
    }

    // MARK: - Uncommitted Rollback

    /// Restores staged inputs back to their original paths without overwrite,
    /// and ONLY AFTER every input is verified intact removes outputs proven owned by `opId`.
    func rollbackStaging(opId: String) -> FileOpResult {
        do {
            let safeOpId = try SafeRelativePath.validateSingleSegment(opId)
            let opStageDir = layout.cueStagingURL.appendingPathComponent(safeOpId, isDirectory: true)
            let stagedInputsDir = opStageDir.appendingPathComponent("inputs", isDirectory: true)
            let manifestURL = opStageDir.appendingPathComponent("manifest.json")

            guard layout.fileManager.fileExists(atPath: opStageDir.path) else {
                return FileOpResult(success: true, errorCode: .none, retryable: false, relativePath: nil, detail: nil)
            }

            guard let manifestData = try? Data(contentsOf: manifestURL),
                  let manifest = try? JSONDecoder().decode(CueStagingManifest.self, from: manifestData) else {
                // No manifest means we never mutated Music/; safe to remove partial staging.
                try? layout.fileManager.removeItem(at: opStageDir)
                return FileOpResult(success: true, errorCode: .none, retryable: false, relativePath: nil, detail: nil)
            }

            // 1. Restore every staged input back to its original path without overwriting anything.
            for item in manifest.inputs {
                let origSafe = try SafeRelativePath(item.relativePath)
                let origURL = try origSafe.resolveURL(under: layout.musicRootURL, requireExisting: false)
                let stagedURL = stagedInputsDir.appendingPathComponent(item.stagedFileName)

                if layout.fileManager.fileExists(atPath: stagedURL.path) {
                    guard !layout.fileManager.fileExists(atPath: origURL.path) else {
                        throw CueTransformError.gateCheckFailed("Rollback conflict: original path occupied while staged input exists: \(item.relativePath)")
                    }
                    let stagedSha = try MusicSnapshotEnumerator.computeFullSha256(at: stagedURL)
                    guard stagedSha == item.fullSha256 else {
                        throw CueTransformError.gateCheckFailed("Rollback integrity failure: staged input hash mismatch: \(item.relativePath)")
                    }
                    try layout.fileManager.moveItem(at: stagedURL, to: origURL)
                }

                // Re-verify original is intact at its path
                guard layout.fileManager.fileExists(atPath: origURL.path) else {
                    throw CueTransformError.gateCheckFailed("Rollback verification failed: original missing: \(item.relativePath)")
                }
                let restoredSha = try MusicSnapshotEnumerator.computeFullSha256(at: origURL)
                guard restoredSha == item.fullSha256 else {
                    throw CueTransformError.gateCheckFailed("Rollback verification failed: original hash mismatch: \(item.relativePath)")
                }
            }

            // 2. ONLY AFTER all original inputs are verified intact: remove outputs proven owned by this opId.
            for outItem in manifest.outputs {
                let outSafe = try SafeRelativePath(outItem.relativePath)
                if let outURL = try? outSafe.resolveURL(under: layout.musicRootURL, requireExisting: true) {
                    let curSize = fileSizeBytes(at: outURL)
                    let curSha = try? MusicSnapshotEnumerator.computeFullSha256(at: outURL)
                    if curSize == outItem.fileSizeBytes && curSha == outItem.fullSha256 {
                        try? layout.fileManager.removeItem(at: outURL)
                    }
                }
            }
            if let cueRel = manifest.outputCueRelativePath,
               let cueSize = manifest.outputCueSizeBytes,
               let cueSha = manifest.outputCueFullSha256 {
                let cueSafe = try SafeRelativePath(cueRel)
                if let cueURL = try? cueSafe.resolveURL(under: layout.musicRootURL, requireExisting: true) {
                    let curSize = fileSizeBytes(at: cueURL)
                    let curSha = try? MusicSnapshotEnumerator.computeFullSha256(at: cueURL)
                    if curSize == cueSize && curSha == cueSha {
                        try? layout.fileManager.removeItem(at: cueURL)
                    }
                }
            }

            try? layout.fileManager.removeItem(at: opStageDir)
            return FileOpResult(success: true, errorCode: .none, retryable: false, relativePath: nil, detail: nil)
        } catch {
            return FileOpResult(
                success: false,
                errorCode: classifyError(error),
                retryable: false,
                relativePath: nil,
                detail: error.localizedDescription
            )
        }
    }

    // MARK: - Streaming WAV (Direct Integer PCM RIFF/WAVE)

    private struct WavLayout {
        let sampleRate: Int
        let bitDepth: Int
        let channels: Int
        let blockAlign: Int
        let dataOffset: UInt64
        let dataSize: Int64
        var totalFrames: Int64 { dataSize / Int64(blockAlign) }
    }

    private func inspectWavLayout(at url: URL) throws -> WavLayout {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let fileSize = try handle.seekToEnd()
        try handle.seek(toOffset: 0)
        guard let hdr = try handle.read(upToCount: 12), hdr.count == 12,
              String(data: hdr[0..<4], encoding: .ascii) == "RIFF",
              String(data: hdr[8..<12], encoding: .ascii) == "WAVE" else {
            throw CueTransformError.codecError("Invalid WAV header: \(url.lastPathComponent)")
        }
        var sr = 0, bd = 0, ch = 0, ba = 0
        var dataOff: UInt64 = 0
        var dataSz: Int64 = 0
        var foundFmt = false, foundData = false
        var off: UInt64 = 12
        while off + 8 <= fileSize {
            try handle.seek(toOffset: off)
            guard let chdr = try handle.read(upToCount: 8), chdr.count == 8 else { break }
            let id = String(data: chdr[0..<4], encoding: .ascii) ?? ""
            let sz = UInt64(readUInt32LE(chdr, 4))
            let pStart = off + 8
            if id == "fmt " && sz >= 16 {
                guard let fmt = try handle.read(upToCount: 16), fmt.count == 16 else { break }
                let formatTag = readUInt16LE(fmt, 0)
                guard formatTag == 1 else {
                    throw CueTransformError.codecError("Only PCM WAV (format=1) supported, got \(formatTag)")
                }
                ch = Int(readUInt16LE(fmt, 2))
                sr = Int(readUInt32LE(fmt, 4))
                ba = Int(readUInt16LE(fmt, 12))
                bd = Int(readUInt16LE(fmt, 14))
                foundFmt = true
            } else if id == "data" {
                dataOff = pStart
                dataSz = Int64(sz)
                foundData = true
            }
            off = pStart + sz + (sz % 2)
        }
        guard foundFmt, foundData, sr > 0, ch > 0, ba > 0 else {
            throw CueTransformError.codecError("Incomplete WAV structure")
        }
        return WavLayout(sampleRate: sr, bitDepth: bd, channels: ch, blockAlign: ba, dataOffset: dataOff, dataSize: dataSz)
    }

    private func writeWavHeader(sampleRate: Int, bitDepth: Int, channels: Int, dataBytes: UInt32) -> Data {
        let blockAlign = UInt16(channels * (bitDepth / 8))
        let byteRate = UInt32(sampleRate) * UInt32(blockAlign)
        var d = Data(capacity: 44)
        d.append(contentsOf: "RIFF".utf8)
        appendUInt32LE(&d, 36 &+ dataBytes)
        d.append(contentsOf: "WAVE".utf8)
        d.append(contentsOf: "fmt ".utf8)
        appendUInt32LE(&d, 16)
        appendUInt16LE(&d, 1) // PCM
        appendUInt16LE(&d, UInt16(channels))
        appendUInt32LE(&d, UInt32(sampleRate))
        appendUInt32LE(&d, byteRate)
        appendUInt16LE(&d, blockAlign)
        appendUInt16LE(&d, UInt16(bitDepth))
        d.append(contentsOf: "data".utf8)
        appendUInt32LE(&d, dataBytes)
        return d
    }

    private func streamWavPcm(at url: URL, into hasher: inout SHA256) throws -> (Int, Int, Int, Int64) {
        let wav = try inspectWavLayout(at: url)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: wav.dataOffset)
        var remaining = wav.dataSize
        while remaining > 0 {
            let toRead = Int(min(remaining, 65_536))
            guard let chunk = try handle.read(upToCount: toRead), !chunk.isEmpty else {
                throw CueTransformError.codecError("Unexpected EOF reading WAV PCM")
            }
            hasher.update(data: chunk)
            remaining -= Int64(chunk.count)
        }
        return (wav.sampleRate, wav.bitDepth, wav.channels, wav.totalFrames)
    }

    private func splitWav(inputURL: URL, tracks: [CueTransformTrackSpec], outputURLs: [URL]) throws {
        let wav = try inspectWavLayout(at: inputURL)
        let inHandle = try FileHandle(forReadingFrom: inputURL)
        defer { try? inHandle.close() }

        for (idx, tr) in tracks.enumerated() {
            let frameCount = max(0, tr.endFrame - tr.startFrame)
            let byteCount = frameCount * Int64(wav.blockAlign)
            guard byteCount <= Int64(UInt32.max - 36) else {
                throw CueTransformError.codecError("WAV output exceeds 4GB RIFF limit")
            }
            let outURL = outputURLs[idx]
            layout.fileManager.createFile(atPath: outURL.path, contents: nil)
            let outHandle = try FileHandle(forWritingTo: outURL)
            defer { try? outHandle.close() }

            let header = writeWavHeader(
                sampleRate: wav.sampleRate,
                bitDepth: wav.bitDepth,
                channels: wav.channels,
                dataBytes: UInt32(byteCount)
            )
            try outHandle.write(contentsOf: header)

            try inHandle.seek(toOffset: wav.dataOffset + UInt64(tr.startFrame * Int64(wav.blockAlign)))
            var remaining = byteCount
            while remaining > 0 {
                let n = Int(min(remaining, 65_536))
                guard let buf = try inHandle.read(upToCount: n), !buf.isEmpty else {
                    throw CueTransformError.codecError("Unexpected EOF during WAV split")
                }
                try outHandle.write(contentsOf: buf)
                remaining -= Int64(buf.count)
            }
        }
    }

    private func mergeWav(
        inputURLs: [URL],
        outputURL: URL,
        sampleRate: Int,
        bitDepth: Int,
        channels: Int
    ) throws -> [Int64] {
        var layouts: [WavLayout] = []
        var totalDataBytes: Int64 = 0
        for u in inputURLs {
            let w = try inspectWavLayout(at: u)
            if w.sampleRate != sampleRate || w.bitDepth != bitDepth || w.channels != channels {
                throw CueTransformError.formatMismatch("WAV merge spec mismatch in \(u.lastPathComponent)")
            }
            layouts.append(w)
            totalDataBytes += w.dataSize
        }
        guard totalDataBytes <= Int64(UInt32.max - 36) else {
            throw CueTransformError.codecError("Merged WAV exceeds 4GB RIFF limit")
        }

        layout.fileManager.createFile(atPath: outputURL.path, contents: nil)
        let outHandle = try FileHandle(forWritingTo: outputURL)
        defer { try? outHandle.close() }
        try outHandle.write(contentsOf: writeWavHeader(
            sampleRate: sampleRate,
            bitDepth: bitDepth,
            channels: channels,
            dataBytes: UInt32(totalDataBytes)
        ))

        for (idx, u) in inputURLs.enumerated() {
            let w = layouts[idx]
            let inHandle = try FileHandle(forReadingFrom: u)
            defer { try? inHandle.close() }
            try inHandle.seek(toOffset: w.dataOffset)
            var remaining = w.dataSize
            while remaining > 0 {
                let n = Int(min(remaining, 65_536))
                guard let buf = try inHandle.read(upToCount: n), !buf.isEmpty else {
                    throw CueTransformError.codecError("Unexpected EOF during WAV merge")
                }
                try outHandle.write(contentsOf: buf)
                remaining -= Int64(buf.count)
            }
        }
        return layouts.map { $0.totalFrames }
    }

    // MARK: - Streaming FLAC (Pinned Xiph libFLAC 1.5.0 via C Bridge)

    private final class HasherBox {
        var hasher: SHA256
        init(_ h: SHA256) { self.hasher = h }
    }

    private func streamFlacPcm(at url: URL, into hasher: inout SHA256) throws -> (Int, Int, Int, Int64) {
        let box = HasherBox(hasher)
        let rawCtx = Unmanaged.passUnretained(box).toOpaque()
        var info = FideluneFlacInfo()
        var decodedFrames: UInt64 = 0
        var err = [CChar](repeating: 0, count: 256)

        let cb: FidelunePcmBytesCallback = { ptr, byteCount, _, ctx in
            guard let p = ptr, let c = ctx else { return false }
            let b = Unmanaged<HasherBox>.fromOpaque(c).takeUnretainedValue()
            b.hasher.update(bufferPointer: UnsafeRawBufferPointer(start: p, count: byteCount))
            return true
        }

        let rc = url.path.withCString { cPath in
            fidelune_flac_decode_pcm_stream(cPath, 0, 0, cb, rawCtx, &info, &decodedFrames, &err, err.count)
        }
        guard rc == 0 else {
            throw CueTransformError.codecError("libFLAC decode failed: \(String(cString: err))")
        }
        hasher = box.hasher
        return (Int(info.sample_rate), Int(info.bit_depth), Int(info.channels), Int64(decodedFrames))
    }

    private func splitFlac(inputURL: URL, tracks: [CueTransformTrackSpec], outputURLs: [URL]) throws {
        var allocPtrs: [UnsafeMutablePointer<CChar>] = []
        defer { for p in allocPtrs { free(p) } }
        func dupC(_ s: String) -> UnsafePointer<CChar> {
            let p = strdup(s)!
            allocPtrs.append(p)
            return UnsafePointer(p)
        }

        var specs: [FideluneFlacSplitSpec] = []
        for (idx, tr) in tracks.enumerated() {
            specs.append(FideluneFlacSplitSpec(
                output_path: dupC(outputURLs[idx].path),
                start_frame: UInt64(max(0, tr.startFrame)),
                end_frame: UInt64(max(0, tr.endFrame)),
                title: dupC(tr.title),
                album: dupC(tr.album),
                artist: dupC(tr.artist),
                track_number: UInt32(max(0, tr.cueTrackNo))
            ))
        }

        var totalInFrames: UInt64 = 0
        var err = [CChar](repeating: 0, count: 256)
        let rc = inputURL.path.withCString { cIn in
            specs.withUnsafeBufferPointer { buf in
                fidelune_flac_split_tracks(cIn, buf.baseAddress, buf.count, &totalInFrames, &err, err.count)
            }
        }
        guard rc == 0 else {
            throw CueTransformError.codecError("libFLAC split failed: \(String(cString: err))")
        }
    }

    private func mergeFlac(
        inputURLs: [URL],
        outputURL: URL,
        sampleRate: Int,
        bitDepth: Int,
        channels: Int,
        albumTitle: String,
        albumArtist: String
    ) throws -> [Int64] {
        var allocPtrs: [UnsafeMutablePointer<CChar>] = []
        defer { for p in allocPtrs { free(p) } }
        let cPaths: [UnsafePointer<CChar>?] = inputURLs.map { url in
            let p = strdup(url.path)!
            allocPtrs.append(p)
            return UnsafePointer(p)
        }

        var trackFrames = [UInt64](repeating: 0, count: inputURLs.count)
        var totalFrames: UInt64 = 0
        var err = [CChar](repeating: 0, count: 256)

        let rc = outputURL.path.withCString { cOut in
            albumTitle.withCString { cAlb in
                albumArtist.withCString { cArt in
                    cPaths.withUnsafeBufferPointer { pathsBuf in
                        trackFrames.withUnsafeMutableBufferPointer { tfBuf in
                            fidelune_flac_merge_tracks(
                                pathsBuf.baseAddress,
                                pathsBuf.count,
                                cOut,
                                UInt32(sampleRate),
                                UInt32(bitDepth),
                                UInt32(channels),
                                cAlb,
                                cArt,
                                tfBuf.baseAddress,
                                &totalFrames,
                                &err,
                                err.count
                            )
                        }
                    }
                }
            }
        }
        guard rc == 0 else {
            throw CueTransformError.codecError("libFLAC merge failed: \(String(cString: err))")
        }
        return trackFrames.map { Int64($0) }
    }

    // MARK: - Streaming ALAC (Apple CoreAudio ExtAudioFile with 16/20/24/32-bit Support)

    private func alacBitDepth(from fileAsbd: AudioStreamBasicDescription) -> Int {
        switch fileAsbd.mFormatFlags {
        case 1: return 16
        case 2: return 20
        case 3: return 24
        case 4: return 32
        default:
            return fileAsbd.mBitsPerChannel > 0 ? Int(fileAsbd.mBitsPerChannel) : 16
        }
    }

    /// Creates a CoreAudio ExtAudioFile-compatible Linear PCM client ASBD that losslessly preserves
    /// 16-bit, 20-bit, 24-bit, and 32-bit ALAC samples without truncation or resampling.
    private func makeLinearPcmAsbd(sampleRate: Int, bitDepth: Int, channels: Int) -> AudioStreamBasicDescription {
        // CoreAudio ExtAudioFile accepts 16-bit, 24-bit packed, and 32-bit integer client formats.
        // For 20-bit ALAC, use 32-bit signed integer container (lossless superset of 20-bit).
        let containerBits: UInt32
        let bytesPerSample: UInt32
        switch bitDepth {
        case ...16:
            containerBits = 16
            bytesPerSample = 2
        case 24:
            containerBits = 24
            bytesPerSample = 3
        default:
            // 20-bit and 32-bit use 32-bit signed integer PCM
            containerBits = 32
            bytesPerSample = 4
        }
        let bytesPerFrame = bytesPerSample * UInt32(channels)
        return AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate),
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: containerBits,
            mReserved: 0
        )
    }

    private func makeAlacFileAsbd(sampleRate: Int, bitDepth: Int, channels: Int) -> AudioStreamBasicDescription {
        let flags: UInt32
        switch bitDepth {
        case ...16: flags = 1
        case 17...20: flags = 2
        case 21...24: flags = 3
        default: flags = 4
        }
        return AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate),
            mFormatID: kAudioFormatAppleLossless,
            mFormatFlags: flags,
            mBytesPerPacket: 0,
            mFramesPerPacket: 4096,
            mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 0,
            mReserved: 0
        )
    }

    private func streamAlacPcm(at url: URL, into hasher: inout SHA256) throws -> (Int, Int, Int, Int64) {
        var ref: ExtAudioFileRef?
        guard ExtAudioFileOpenURL(url as CFURL, &ref) == noErr, let extFile = ref else {
            throw CueTransformError.codecError("ExtAudioFileOpenURL failed on \(url.lastPathComponent)")
        }
        defer { ExtAudioFileDispose(extFile) }

        var fileAsbd = AudioStreamBasicDescription()
        var sz = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard ExtAudioFileGetProperty(extFile, kExtAudioFileProperty_FileDataFormat, &sz, &fileAsbd) == noErr else {
            throw CueTransformError.codecError("ExtAudioFileGetProperty failed")
        }
        let sr = Int(fileAsbd.mSampleRate)
        let ch = Int(fileAsbd.mChannelsPerFrame)
        let bd = alacBitDepth(from: fileAsbd)

        var clientAsbd = makeLinearPcmAsbd(sampleRate: sr, bitDepth: bd, channels: ch)
        guard ExtAudioFileSetProperty(
            extFile,
            kExtAudioFileProperty_ClientDataFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
            &clientAsbd
        ) == noErr else {
            throw CueTransformError.codecError("ExtAudioFileSetProperty client PCM failed (bitDepth=\(bd))")
        }

        let chunkFrames: UInt32 = 4096
        let bufBytes = Int(chunkFrames * clientAsbd.mBytesPerFrame)
        var buffer = Data(count: bufBytes)
        var totalFrames: Int64 = 0

        while true {
            var ioFrames = chunkFrames
            let status: OSStatus = buffer.withUnsafeMutableBytes { raw in
                var abl = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: clientAsbd.mChannelsPerFrame,
                        mDataByteSize: UInt32(bufBytes),
                        mData: raw.baseAddress
                    )
                )
                return ExtAudioFileRead(extFile, &ioFrames, &abl)
            }
            guard status == noErr else {
                throw CueTransformError.codecError("ExtAudioFileRead failed (\(status))")
            }
            if ioFrames == 0 { break }
            let validBytes = Int(ioFrames * clientAsbd.mBytesPerFrame)
            hasher.update(data: buffer.prefix(validBytes))
            totalFrames += Int64(ioFrames)
        }

        return (sr, bd, ch, totalFrames)
    }

    private func splitAlac(inputURL: URL, tracks: [CueTransformTrackSpec], outputURLs: [URL]) throws {
        var inRef: ExtAudioFileRef?
        guard ExtAudioFileOpenURL(inputURL as CFURL, &inRef) == noErr, let extIn = inRef else {
            throw CueTransformError.codecError("ExtAudioFileOpenURL failed")
        }
        defer { ExtAudioFileDispose(extIn) }

        var fileAsbd = AudioStreamBasicDescription()
        var sz = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard ExtAudioFileGetProperty(extIn, kExtAudioFileProperty_FileDataFormat, &sz, &fileAsbd) == noErr else {
            throw CueTransformError.codecError("ALAC FileDataFormat unreadable")
        }
        let sr = Int(fileAsbd.mSampleRate)
        let ch = Int(fileAsbd.mChannelsPerFrame)
        let bd = alacBitDepth(from: fileAsbd)
        var clientAsbd = makeLinearPcmAsbd(sampleRate: sr, bitDepth: bd, channels: ch)
        var outFileAsbd = makeAlacFileAsbd(sampleRate: sr, bitDepth: bd, channels: ch)

        guard ExtAudioFileSetProperty(
            extIn,
            kExtAudioFileProperty_ClientDataFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
            &clientAsbd
        ) == noErr else {
            throw CueTransformError.codecError("Failed setting ALAC reader client format (bitDepth=\(bd))")
        }

        let chunkFrames: UInt32 = 4096
        let bufBytes = Int(chunkFrames * clientAsbd.mBytesPerFrame)
        var buffer = Data(count: bufBytes)

        for (idx, tr) in tracks.enumerated() {
            guard ExtAudioFileSeek(extIn, tr.startFrame) == noErr else {
                throw CueTransformError.codecError("ALAC seek failed to frame \(tr.startFrame)")
            }
            var outRef: ExtAudioFileRef?
            let createStatus = ExtAudioFileCreateWithURL(
                outputURLs[idx] as CFURL,
                kAudioFileM4AType,
                &outFileAsbd,
                nil,
                AudioFileFlags.eraseFile.rawValue,
                &outRef
            )
            guard createStatus == noErr, let extOut = outRef else {
                throw CueTransformError.codecError("ALAC create failed (\(createStatus))")
            }
            defer { ExtAudioFileDispose(extOut) }
            guard ExtAudioFileSetProperty(
                extOut,
                kExtAudioFileProperty_ClientDataFormat,
                UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
                &clientAsbd
            ) == noErr else {
                throw CueTransformError.codecError("ALAC writer client format failed (bitDepth=\(bd))")
            }

            var remaining = max(0, tr.endFrame - tr.startFrame)
            while remaining > 0 {
                var ioFrames = UInt32(min(remaining, Int64(chunkFrames)))
                let rStatus: OSStatus = buffer.withUnsafeMutableBytes { raw in
                    var abl = AudioBufferList(
                        mNumberBuffers: 1,
                        mBuffers: AudioBuffer(
                            mNumberChannels: clientAsbd.mChannelsPerFrame,
                            mDataByteSize: ioFrames * clientAsbd.mBytesPerFrame,
                            mData: raw.baseAddress
                        )
                    )
                    return ExtAudioFileRead(extIn, &ioFrames, &abl)
                }
                guard rStatus == noErr, ioFrames > 0 else {
                    throw CueTransformError.codecError("ALAC split read failed (\(rStatus))")
                }
                let wStatus: OSStatus = buffer.withUnsafeMutableBytes { raw in
                    var abl = AudioBufferList(
                        mNumberBuffers: 1,
                        mBuffers: AudioBuffer(
                            mNumberChannels: clientAsbd.mChannelsPerFrame,
                            mDataByteSize: ioFrames * clientAsbd.mBytesPerFrame,
                            mData: raw.baseAddress
                        )
                    )
                    return ExtAudioFileWrite(extOut, ioFrames, &abl)
                }
                guard wStatus == noErr else {
                    throw CueTransformError.codecError("ALAC split write failed (\(wStatus))")
                }
                remaining -= Int64(ioFrames)
            }
        }
    }

    private func mergeAlac(
        inputURLs: [URL],
        outputURL: URL,
        sampleRate: Int,
        bitDepth: Int,
        channels: Int
    ) throws -> [Int64] {
        var clientAsbd = makeLinearPcmAsbd(sampleRate: sampleRate, bitDepth: bitDepth, channels: channels)
        var outFileAsbd = makeAlacFileAsbd(sampleRate: sampleRate, bitDepth: bitDepth, channels: channels)

        var outRef: ExtAudioFileRef?
        let createStatus = ExtAudioFileCreateWithURL(
            outputURL as CFURL,
            kAudioFileM4AType,
            &outFileAsbd,
            nil,
            AudioFileFlags.eraseFile.rawValue,
            &outRef
        )
        guard createStatus == noErr, let extOut = outRef else {
            throw CueTransformError.codecError("ALAC merge create failed (\(createStatus))")
        }
        defer { ExtAudioFileDispose(extOut) }
        guard ExtAudioFileSetProperty(
            extOut,
            kExtAudioFileProperty_ClientDataFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
            &clientAsbd
        ) == noErr else {
            throw CueTransformError.codecError("ALAC merge client format failed (bitDepth=\(bitDepth))")
        }

        let chunkFrames: UInt32 = 4096
        let bufBytes = Int(chunkFrames * clientAsbd.mBytesPerFrame)
        var buffer = Data(count: bufBytes)
        var perTrackFrames: [Int64] = []

        for u in inputURLs {
            var inRef: ExtAudioFileRef?
            guard ExtAudioFileOpenURL(u as CFURL, &inRef) == noErr, let extIn = inRef else {
                throw CueTransformError.codecError("ALAC merge open failed on \(u.lastPathComponent)")
            }
            defer { ExtAudioFileDispose(extIn) }
            guard ExtAudioFileSetProperty(
                extIn,
                kExtAudioFileProperty_ClientDataFormat,
                UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
                &clientAsbd
            ) == noErr else {
                throw CueTransformError.codecError("ALAC merge input client format failed (bitDepth=\(bitDepth))")
            }
            var trackFrames: Int64 = 0
            while true {
                var ioFrames = chunkFrames
                let rStatus: OSStatus = buffer.withUnsafeMutableBytes { raw in
                    var abl = AudioBufferList(
                        mNumberBuffers: 1,
                        mBuffers: AudioBuffer(
                            mNumberChannels: clientAsbd.mChannelsPerFrame,
                            mDataByteSize: UInt32(bufBytes),
                            mData: raw.baseAddress
                        )
                    )
                    return ExtAudioFileRead(extIn, &ioFrames, &abl)
                }
                guard rStatus == noErr else {
                    throw CueTransformError.codecError("ALAC merge read failed (\(rStatus))")
                }
                if ioFrames == 0 { break }
                let wStatus: OSStatus = buffer.withUnsafeMutableBytes { raw in
                    var abl = AudioBufferList(
                        mNumberBuffers: 1,
                        mBuffers: AudioBuffer(
                            mNumberChannels: clientAsbd.mChannelsPerFrame,
                            mDataByteSize: ioFrames * clientAsbd.mBytesPerFrame,
                            mData: raw.baseAddress
                        )
                    )
                    return ExtAudioFileWrite(extOut, ioFrames, &abl)
                }
                guard wStatus == noErr else {
                    throw CueTransformError.codecError("ALAC merge write failed (\(wStatus))")
                }
                trackFrames += Int64(ioFrames)
            }
            perTrackFrames.append(trackFrames)
        }
        return perTrackFrames
    }

    // MARK: - Helpers

    private func verifyInputFile(at url: URL, expected: ExpectedFileVersion?) throws -> Int64 {
        let actualSize = fileSizeBytes(at: url)
        if let exp = expected {
            if let expSz = exp.fileSizeBytes, expSz != actualSize {
                throw CueTransformError.gateCheckFailed("Input file size changed before transform: \(actualSize) != \(expSz)")
            }
            if let expFull = exp.fullContentHash {
                let sha = try MusicSnapshotEnumerator.computeFullSha256(at: url)
                if sha != expFull {
                    throw CueTransformError.gateCheckFailed("Input full SHA-256 changed before transform")
                }
            }
        }
        return actualSize
    }

    private func prepareStagingDirectories(_ dirs: [URL]) throws {
        for var dir in dirs {
            try layout.fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
            var vals = URLResourceValues()
            vals.isExcludedFromBackup = true
            try? dir.setResourceValues(vals)
            try? layout.fileManager.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: dir.path
            )
        }
    }

    private func writeManifest(_ manifest: CueStagingManifest, to opStageDir: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try enc.encode(manifest)
        let manifestURL = opStageDir.appendingPathComponent("manifest.json")
        try data.write(to: manifestURL, options: .atomic)
        try? layout.fileManager.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: manifestURL.path
        )
    }

    private func fileSizeBytes(at url: URL) -> Int64 {
        let attrs = try? layout.fileManager.attributesOfItem(atPath: url.path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }

    private func classifyError(_ error: Error) -> PlatformErrorCode {
        if let e = error as? CueTransformError {
            switch e {
            case .invalidTask: return .invalidArgument
            case .unsupportedCodec: return .unsupportedFormat
            case .insufficientDiskSpace: return .insufficientSpace
            case .destinationAlreadyExists: return .alreadyExists
            case .formatMismatch: return .unsupportedFormat
            case .pcmVerificationFailed: return .conflict
            case .codecError: return .corruptFormat
            case .gateCheckFailed: return .versionMismatch
            }
        }
        return MusicSnapshotEnumerator.classifyError(error)
    }

    static func formatCueTimestamp(sampleFrame: Int64, sampleRate: Int) -> String {
        let cueFrames: Int64
        if sampleRate == 44_100 {
            cueFrames = sampleFrame / 588
        } else if sampleRate > 0 {
            cueFrames = (sampleFrame * 75 + Int64(sampleRate / 2)) / Int64(sampleRate)
        } else {
            cueFrames = 0
        }
        let ff = cueFrames % 75
        let totalSec = cueFrames / 75
        let ss = totalSec % 60
        let mm = totalSec / 60
        return String(format: "%02lld:%02lld:%02lld", mm, ss, ff)
    }

    static func generateCueText(
        audioFileName: String,
        fileType: String,
        albumTitle: String,
        albumPerformer: String,
        sampleRate: Int,
        tracks: [(trackNumber: Int, title: String, performer: String, startFrame: Int64, pregapStartFrame: Int64?)]
    ) -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "\"", with: "'")
        }
        var lines: [String] = []
        if !albumPerformer.isEmpty {
            lines.append("PERFORMER \"\(esc(albumPerformer))\"")
        }
        lines.append("TITLE \"\(esc(albumTitle))\"")
        lines.append("FILE \"\(esc(audioFileName))\" \(fileType)")
        for t in tracks {
            lines.append(String(format: "  TRACK %02d AUDIO", t.trackNumber))
            lines.append("    TITLE \"\(esc(t.title))\"")
            if !t.performer.isEmpty {
                lines.append("    PERFORMER \"\(esc(t.performer))\"")
            }
            if let pregap = t.pregapStartFrame, pregap < t.startFrame {
                let ts00 = formatCueTimestamp(sampleFrame: pregap, sampleRate: sampleRate)
                lines.append("    INDEX 00 \(ts00)")
            }
            let ts01 = formatCueTimestamp(sampleFrame: t.startFrame, sampleRate: sampleRate)
            lines.append("    INDEX 01 \(ts01)")
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    private func sanitizeFilename(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\*?\"<>|\r\n")
        let cleaned = raw.components(separatedBy: invalid).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Track" : cleaned
    }

    private func readUInt16LE(_ data: Data, _ offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private func readUInt32LE(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private func appendUInt16LE(_ data: inout Data, _ value: UInt16) {
        var v = value.littleEndian
        withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
    }

    private func appendUInt32LE(_ data: inout Data, _ value: UInt32) {
        var v = value.littleEndian
        withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
    }
}
