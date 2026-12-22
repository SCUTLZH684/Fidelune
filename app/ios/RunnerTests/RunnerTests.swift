import CryptoKit
import Foundation
import XCTest

@testable import Runner

final class RunnerTests: XCTestCase {
    private var tempRoot: URL!
    private var layout: SandboxLayoutManager!
    private var identityTable: OpaqueFileIdentityTable!
    private var enumerator: MusicSnapshotEnumerator!
    private var cueEngine: CueTransformEngine!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("fidelune-runner-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        layout = try SandboxLayoutManager(customRootURL: tempRoot)
        identityTable = OpaqueFileIdentityTable()
        enumerator = MusicSnapshotEnumerator(layout: layout, identityTable: identityTable)
        cueEngine = CueTransformEngine(layout: layout, minFreeSpaceMarginBytes: 0)
    }

    override func tearDownWithError() throws {
        cueEngine = nil
        enumerator = nil
        identityTable = nil
        layout = nil
        if let root = tempRoot {
            try? FileManager.default.removeItem(at: root)
        }
        try super.tearDownWithError()
    }

    // MARK: - 1. Sandbox Layout & iCloud Backup Exclusion

    func testSandboxLayoutAndBackupExclusion() throws {
        let fm = FileManager.default
        XCTAssertTrue(fm.fileExists(atPath: layout.musicRootURL.path))
        XCTAssertTrue(fm.fileExists(atPath: layout.appSupportURL.path))
        XCTAssertTrue(fm.fileExists(atPath: layout.diagnosticsURL.path))
        XCTAssertTrue(fm.fileExists(atPath: layout.importedLyricsURL.path))
        XCTAssertTrue(fm.fileExists(atPath: layout.deleteStagingURL.path))
        XCTAssertTrue(fm.fileExists(atPath: layout.cueStagingURL.path))
        XCTAssertTrue(fm.fileExists(atPath: layout.migrationStagingURL.path))
        XCTAssertTrue(fm.fileExists(atPath: layout.artworkCacheURL.path))
        XCTAssertTrue(fm.fileExists(atPath: layout.tmpJobsURL.path))

        let readmeURL = layout.musicRootURL.appendingPathComponent(SandboxLayoutManager.musicReadmeName)
        XCTAssertTrue(fm.fileExists(atPath: readmeURL.path))
        XCTAssertTrue(layout.isMusicExcludedFromBackup(), "Documents/Music/ must be excluded from backup")
        XCTAssertTrue(layout.isDirectoryExcludedFromBackup(layout.deleteStagingURL))
        XCTAssertTrue(layout.isDirectoryExcludedFromBackup(layout.cueStagingURL))
        XCTAssertTrue(layout.isDirectoryExcludedFromBackup(layout.migrationStagingURL))
        XCTAssertTrue(layout.findLeakedInternalFilesInDocuments().isEmpty)
    }

    // MARK: - 2. SafeRelativePath Strict Validation & Symlink Escape Guard

    func testSafeRelativePathValidationAndSymlinkRejection() throws {
        // Valid paths (including NFC normalization of NFD input)
        let valid = try SafeRelativePath("Album/CD1/01 - Track.flac")
        XCTAssertEqual(valid.normalizedPath, "Album/CD1/01 - Track.flac")

        let nfd = "Cafe\u{0301}/track.wav"
        let normalized = try SafeRelativePath(nfd)
        XCTAssertEqual(normalized.normalizedPath, "Caf\u{00E9}/track.wav")

        // Rejected paths
        let invalidPaths = [
            "",
            "/etc/passwd",
            "Album/",
            "Album//Track.flac",
            ".",
            "..",
            "Album/./Track.flac",
            "Album/../Escape.flac",
            "Album\\Track.flac",
            "C:/Music/Track.flac",
            "file://Music/Track.flac",
            "Album/bad\0name.flac",
        ]
        for bad in invalidPaths {
            XCTAssertThrowsError(try SafeRelativePath(bad), "Expected SafeRelativePath to reject '\(bad)'")
        }

        // Symlink escape rejection
        let outsideFile = tempRoot.appendingPathComponent("secret_outside.txt")
        try Data("outside".utf8).write(to: outsideFile)
        let symlinkInsideMusic = layout.musicRootURL.appendingPathComponent("escape_link.txt")
        try FileManager.default.createSymbolicLink(at: symlinkInsideMusic, withDestinationURL: outsideFile)

        let symRel = try SafeRelativePath("escape_link.txt")
        XCTAssertThrowsError(try symRel.resolveURL(under: layout.musicRootURL, requireExisting: true)) { err in
            XCTAssertEqual(err as? SafePathError, .symlinkNotAllowed("escape_link.txt"))
        }
    }

    // MARK: - 3. OpaqueFileIdentityTable Comparison Keys

    func testOpaqueFileIdentityTableConsistencyAndRenameStability() throws {
        let fileA = layout.musicRootURL.appendingPathComponent("id_a.bin")
        let fileB = layout.musicRootURL.appendingPathComponent("id_b.bin")
        try Data("alpha".utf8).write(to: fileA)
        try Data("beta".utf8).write(to: fileB)

        let idsA1 = identityTable.inspectIdentifiers(at: fileA)
        let idsA2 = identityTable.inspectIdentifiers(at: fileA)
        let idsB = identityTable.inspectIdentifiers(at: fileB)

        XCTAssertNotNil(idsA1.volumeKey)
        XCTAssertNotNil(idsA1.fsResourceKey)
        XCTAssertEqual(idsA1.volumeKey, idsA2.volumeKey)
        XCTAssertEqual(idsA1.fsResourceKey, idsA2.fsResourceKey)
        XCTAssertEqual(idsA1.volumeKey, idsB.volumeKey)
        XCTAssertNotEqual(idsA1.fsResourceKey, idsB.fsResourceKey)

        // Move/rename fileA -> opaque identity key must remain identical within same session
        let movedA = layout.musicRootURL.appendingPathComponent("id_a_renamed.bin")
        try FileManager.default.moveItem(at: fileA, to: movedA)
        let idsAMoved = identityTable.inspectIdentifiers(at: movedA)
        XCTAssertEqual(idsAMoved.fsResourceKey, idsA1.fsResourceKey)

        // Fresh session instance must produce distinct session-scoped keys
        let nextSession = OpaqueFileIdentityTable()
        XCTAssertNotEqual(nextSession.identitySession, identityTable.identitySession)
        let idsNextSession = nextSession.inspectIdentifiers(at: movedA)
        XCTAssertNotEqual(idsNextSession.fsResourceKey, idsA1.fsResourceKey)
    }

    // MARK: - 4. Exact 4pt_192k_v1 Quick Hash & Single-Open Stability

    func testQuickHash4pt192kSmallAndLargeFiles() throws {
        // Case A: Small file (<= 196_608 B) -> exact full-file SHA-256
        let smallData = Data((0..<12_345).map { UInt8(($0 * 31 + 7) & 0xFF) })
        let smallURL = layout.musicRootURL.appendingPathComponent("small.bin")
        try smallData.write(to: smallURL)

        let expectedSmall = SHA256.hash(data: smallData).map { String(format: "%02x", $0) }.joined()
        let smallRes = enumerator.computeHashes(
            relativePath: "small.bin",
            expected: ExpectedFileVersion(fileSizeBytes: Int64(smallData.count)),
            computeQuickHash: true,
            computeFullHash: true
        )
        XCTAssertEqual(smallRes.errorCode, .none)
        XCTAssertEqual(smallRes.quickContentHash, expectedSmall)
        XCTAssertEqual(smallRes.fullContentHash, expectedSmall)

        // Case B: Large file (> 196_608 B, e.g., 512 KiB) -> 4-point exact integer offsets
        let largeLen = 524_288
        var largeBytes = [UInt8](repeating: 0, count: largeLen)
        for i in 0..<largeLen {
            largeBytes[i] = UInt8((i &* 131 &+ 17) & 0xFF)
        }
        let largeData = Data(largeBytes)
        let largeURL = layout.musicRootURL.appendingPathComponent("large.bin")
        try largeData.write(to: largeURL)

        let s = Int64(largeLen)
        let off33 = Int((s / 100) * 33 + ((s % 100) * 33) / 100)
        let off66 = Int((s / 100) * 66 + ((s % 100) * 66) / 100)
        let offTail = largeLen - 32_768

        var refHasher = SHA256()
        refHasher.update(data: largeData[0..<32_768])
        refHasher.update(data: largeData[off33..<(off33 + 65_536)])
        refHasher.update(data: largeData[off66..<(off66 + 65_536)])
        refHasher.update(data: largeData[offTail..<largeLen])
        let expectedLargeQuick = refHasher.finalize().map { String(format: "%02x", $0) }.joined()
        let expectedLargeFull = SHA256.hash(data: largeData).map { String(format: "%02x", $0) }.joined()

        let largeRes = enumerator.computeHashes(
            relativePath: "large.bin",
            expected: ExpectedFileVersion(fileSizeBytes: s),
            computeQuickHash: true,
            computeFullHash: true
        )
        XCTAssertEqual(largeRes.errorCode, .none)
        XCTAssertEqual(largeRes.quickContentHash, expectedLargeQuick)
        XCTAssertEqual(largeRes.fullContentHash, expectedLargeFull)
        XCTAssertNotEqual(largeRes.quickContentHash, largeRes.fullContentHash)

        // Expected version mismatch must fail cleanly without returning forged hashes
        let mismatchRes = enumerator.computeHashes(
            relativePath: "large.bin",
            expected: ExpectedFileVersion(fileSizeBytes: s + 1),
            computeQuickHash: true,
            computeFullHash: false
        )
        XCTAssertEqual(mismatchRes.errorCode, .versionMismatch)
        XCTAssertNil(mismatchRes.quickContentHash)
    }

    // MARK: - 5. CUE WAV & FLAC Split-Merge Roundtrip Verification

    func testCueWavAndFlacSplitMergeRoundtrip() throws {
        let sampleRate = 44_100
        let bitDepth = 16
        let channels = 2
        let trackFrames: Int64 = 588 * 15 // 15 CUE frames = 0.2s per track (exact CDDA boundary)
        let totalFrames = trackFrames * 3

        let pcmData = makeSyntheticStereo16Pcm(frames: Int(totalFrames), sampleRate: sampleRate)

        // --- WAV Roundtrip ---
        let wavDir = layout.musicRootURL.appendingPathComponent("CueWavTest", isDirectory: true)
        try FileManager.default.createDirectory(at: wavDir, withIntermediateDirectories: true)
        let wavImageURL = wavDir.appendingPathComponent("album.wav")
        try writeWavFile(to: wavImageURL, pcmData: pcmData, sampleRate: sampleRate, bitDepth: bitDepth, channels: channels)
        let wavCueURL = wavDir.appendingPathComponent("album.cue")
        let wavCueText = CueTransformEngine.generateCueText(
            audioFileName: "album.wav",
            fileType: "WAVE",
            albumTitle: "WAV Test",
            albumPerformer: "Fidelune",
            sampleRate: sampleRate,
            tracks: [
                (1, "Mov 1", "Fidelune", 0, nil),
                (2, "Mov 2", "Fidelune", trackFrames, nil),
                (3, "Mov 3", "Fidelune", trackFrames * 2, nil),
            ]
        )
        try wavCueText.write(to: wavCueURL, atomically: true, encoding: .utf8)

        let origWavDigest = try cueEngine.computePcmDigest(for: [wavImageURL], codec: "wav")

        var wavTracks: [CueTransformTrackSpec?] = []
        for i in 0..<3 {
            let idx = Int64(i)
            let nextIdx = Int64(i + 1)
            let startF: Int64 = idx * trackFrames
            let endF: Int64 = nextIdx * trackFrames
            wavTracks.append(
                CueTransformTrackSpec(
                    trackId: "wav_t\(i + 1)",
                    cueTrackNo: nextIdx,
                    title: "Mov \(i + 1)",
                    artist: "Fidelune",
                    album: "WAV Test",
                    startFrame: startF,
                    endFrame: endF,
                    pregapStartFrame: nil,
                    outputFileName: nil
                )
            )
        }
        let wavSplitTask = CueTransformTask(
            opId: "op_wav_split_1",
            kind: .split1ToN,
            codec: "wav",
            sourceRelPaths: ["CueWavTest/album.wav"],
            sourceCueRelPath: "CueWavTest/album.cue",
            targetDirRelPath: "CueWavTest",
            targetBaseName: "album",
            tracks: wavTracks,
            expectedInputs: []
        )
        let wavSplitRes = cueEngine.startTransform(task: wavSplitTask)
        XCTAssertTrue(wavSplitRes.success, wavSplitRes.detail ?? "")
        XCTAssertTrue(wavSplitRes.pcmVerified)
        XCTAssertEqual(wavSplitRes.pcmDigestSha256, origWavDigest.pcmSha256)
        XCTAssertEqual(wavSplitRes.outputFiles.count, 3)

        let wavSplitCleanup = cueEngine.verifyStagingAndCleanup(
            opId: "op_wav_split_1",
            expectedOutputs: wavSplitRes.outputFiles.compactMap { $0 },
            stagedInputEntryIds: []
        )
        XCTAssertTrue(wavSplitCleanup.success, wavSplitCleanup.detail ?? "")
        XCTAssertFalse(FileManager.default.fileExists(atPath: wavImageURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: wavCueURL.path))

        // Merge WAV back 3 -> 1
        let wavMergeTask = CueTransformTask(
            opId: "op_wav_merge_1",
            kind: .mergeNTo1,
            codec: "wav",
            sourceRelPaths: wavSplitRes.outputFiles.compactMap { $0?.relativePath },
            sourceCueRelPath: nil,
            targetDirRelPath: "CueWavTest",
            targetBaseName: "remerged",
            tracks: wavTracks,
            expectedInputs: []
        )
        let wavMergeRes = cueEngine.startTransform(task: wavMergeTask)
        XCTAssertTrue(wavMergeRes.success, wavMergeRes.detail ?? "")
        XCTAssertTrue(wavMergeRes.pcmVerified)
        XCTAssertEqual(wavMergeRes.pcmDigestSha256, origWavDigest.pcmSha256)
        XCTAssertEqual(wavMergeRes.outputCueRelPath, "CueWavTest/remerged.cue")

        let wavMergeCleanup = cueEngine.verifyStagingAndCleanup(
            opId: "op_wav_merge_1",
            expectedOutputs: wavMergeRes.outputFiles.compactMap { $0 },
            stagedInputEntryIds: []
        )
        XCTAssertTrue(wavMergeCleanup.success, wavMergeCleanup.detail ?? "")

        // --- FLAC Roundtrip via pinned libFLAC 1.5.0 ---
        let flacDir = layout.musicRootURL.appendingPathComponent("CueFlacTest", isDirectory: true)
        try FileManager.default.createDirectory(at: flacDir, withIntermediateDirectories: true)
        let flacImageURL = flacDir.appendingPathComponent("album.flac")
        try encodeFlacFile(to: flacImageURL, pcmData: pcmData, sampleRate: sampleRate, bitDepth: bitDepth, channels: channels)
        let flacCueURL = flacDir.appendingPathComponent("album.cue")
        let flacCueText = CueTransformEngine.generateCueText(
            audioFileName: "album.flac",
            fileType: "FLAC",
            albumTitle: "FLAC Test",
            albumPerformer: "Fidelune",
            sampleRate: sampleRate,
            tracks: [
                (1, "Part 1", "Fidelune", 0, nil),
                (2, "Part 2", "Fidelune", trackFrames, nil),
                (3, "Part 3", "Fidelune", trackFrames * 2, nil),
            ]
        )
        try flacCueText.write(to: flacCueURL, atomically: true, encoding: .utf8)

        let origFlacDigest = try cueEngine.computePcmDigest(for: [flacImageURL], codec: "flac")
        XCTAssertEqual(origFlacDigest.pcmSha256, origWavDigest.pcmSha256)

        var flacTracks: [CueTransformTrackSpec?] = []
        for i in 0..<3 {
            let idx = Int64(i)
            let nextIdx = Int64(i + 1)
            let startF: Int64 = idx * trackFrames
            let endF: Int64 = nextIdx * trackFrames
            flacTracks.append(
                CueTransformTrackSpec(
                    trackId: "flac_t\(i + 1)",
                    cueTrackNo: nextIdx,
                    title: "Part \(i + 1)",
                    artist: "Fidelune",
                    album: "FLAC Test",
                    startFrame: startF,
                    endFrame: endF,
                    pregapStartFrame: nil,
                    outputFileName: nil
                )
            )
        }
        let flacSplitTask = CueTransformTask(
            opId: "op_flac_split_1",
            kind: .split1ToN,
            codec: "flac",
            sourceRelPaths: ["CueFlacTest/album.flac"],
            sourceCueRelPath: "CueFlacTest/album.cue",
            targetDirRelPath: "CueFlacTest",
            targetBaseName: "album",
            tracks: flacTracks,
            expectedInputs: []
        )
        let flacSplitRes = cueEngine.startTransform(task: flacSplitTask)
        XCTAssertTrue(flacSplitRes.success, flacSplitRes.detail ?? "")
        XCTAssertTrue(flacSplitRes.pcmVerified)
        XCTAssertEqual(flacSplitRes.pcmDigestSha256, origFlacDigest.pcmSha256)

        let flacSplitCleanup = cueEngine.verifyStagingAndCleanup(
            opId: "op_flac_split_1",
            expectedOutputs: flacSplitRes.outputFiles.compactMap { $0 },
            stagedInputEntryIds: []
        )
        XCTAssertTrue(flacSplitCleanup.success, flacSplitCleanup.detail ?? "")

        let flacMergeTask = CueTransformTask(
            opId: "op_flac_merge_1",
            kind: .mergeNTo1,
            codec: "flac",
            sourceRelPaths: flacSplitRes.outputFiles.compactMap { $0?.relativePath },
            sourceCueRelPath: nil,
            targetDirRelPath: "CueFlacTest",
            targetBaseName: "remerged",
            tracks: flacTracks,
            expectedInputs: []
        )
        let flacMergeRes = cueEngine.startTransform(task: flacMergeTask)
        XCTAssertTrue(flacMergeRes.success, flacMergeRes.detail ?? "")
        XCTAssertTrue(flacMergeRes.pcmVerified)
        XCTAssertEqual(flacMergeRes.pcmDigestSha256, origFlacDigest.pcmSha256)

        let flacMergeCleanup = cueEngine.verifyStagingAndCleanup(
            opId: "op_flac_merge_1",
            expectedOutputs: flacMergeRes.outputFiles.compactMap { $0 },
            stagedInputEntryIds: []
        )
        XCTAssertTrue(flacMergeCleanup.success, flacMergeCleanup.detail ?? "")
    }

    // MARK: - 6. Metadata Bridge Linker Anchor & Charset Detection

    func testMetadataBridgeAnchorAndCharsetDetection() throws {
        let abi = fidelune_meta_bridge_anchor()
        XCTAssertEqual(abi, UInt32(FIDELUNE_META_ABI_VERSION))

        let sample = Data("Fidelune Hi-Fi 杉菜水姬".utf8)
        var charsetBuf = [CChar](repeating: 0, count: 128)
        let rc: Int32 = sample.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return -1 }
            return fidelune_detect_charset(ptr, raw.count, &charsetBuf, charsetBuf.count)
        }
        XCTAssertGreaterThanOrEqual(rc, 0)
    }

    // MARK: - Synthetic PCM & Fixture Helpers

    private func makeSyntheticStereo16Pcm(frames: Int, sampleRate: Int) -> Data {
        var data = Data(capacity: frames * 4)
        for i in 0..<frames {
            let t = Double(i) / Double(sampleRate)
            let left = Int16(max(-32767.0, min(32767.0, sin(2.0 * .pi * 440.0 * t) * 16000.0)))
            let right = Int16(max(-32767.0, min(32767.0, sin(2.0 * .pi * 660.0 * t) * 16000.0)))
            var lLE = left.littleEndian
            var rLE = right.littleEndian
            withUnsafeBytes(of: &lLE) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: &rLE) { data.append(contentsOf: $0) }
        }
        return data
    }

    private func writeWavFile(to url: URL, pcmData: Data, sampleRate: Int, bitDepth: Int, channels: Int) throws {
        let blockAlign = UInt16(channels * (bitDepth / 8))
        let byteRate = UInt32(sampleRate) * UInt32(blockAlign)
        let dataBytes = UInt32(pcmData.count)
        var out = Data(capacity: 44 + pcmData.count)
        func append16(_ v: UInt16) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
        }
        func append32(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
        }
        out.append(contentsOf: "RIFF".utf8)
        append32(36 + dataBytes)
        out.append(contentsOf: "WAVE".utf8)
        out.append(contentsOf: "fmt ".utf8)
        append32(16)
        append16(1)
        append16(UInt16(channels))
        append32(UInt32(sampleRate))
        append32(byteRate)
        append16(blockAlign)
        append16(UInt16(bitDepth))
        out.append(contentsOf: "data".utf8)
        append32(dataBytes)
        out.append(pcmData)
        try out.write(to: url, options: .atomic)
    }

    private func encodeFlacFile(to url: URL, pcmData: Data, sampleRate: Int, bitDepth: Int, channels: Int) throws {
        var err = [CChar](repeating: 0, count: 256)
        let rc: Int32 = url.path.withCString { cPath in
            pcmData.withUnsafeBytes { raw in
                guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return -1 }
                return fidelune_flac_encode_pcm_bytes(
                    cPath,
                    ptr,
                    raw.count,
                    UInt32(sampleRate),
                    UInt32(bitDepth),
                    UInt32(channels),
                    "FLAC Test",
                    "FLAC Album",
                    "Fidelune",
                    nil,
                    0,
                    nil,
                    &err,
                    err.count
                )
            }
        }
        XCTAssertEqual(rc, 0, "libFLAC encode failed: \(String(cString: err))")
    }
}
