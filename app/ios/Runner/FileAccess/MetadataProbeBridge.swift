import Foundation
import Mpv

/// Swift fallback implementing Pigeon `MetadataProbeHostApi`.
/// Calls FFmpeg `fidelune_probe_track_ex` + `fidelune_compute_audio_digest_v1` (from `Mpv`)
/// and TagLib 2.3.2 / uchardet 0.0.8 C ABI (from `FideluneMetadataBridge.h`).
final class MetadataProbeBridge: NSObject, MetadataProbeHostApi {
    private let layout: SandboxLayoutManager
    private let identityTable: OpaqueFileIdentityTable

    init(layout: SandboxLayoutManager, identityTable: OpaqueFileIdentityTable) {
        self.layout = layout
        self.identityTable = identityTable
        super.init()
    }

    // MARK: - MetadataProbeHostApi

    func probeAudioFile(
        relativePath: String,
        computeAudioDigest: Bool,
        completion: @escaping (Result<ProbedTrackMetadata, Error>) -> Void
    ) {
        Task(priority: .utility) { [weak self] in
            guard let self else { return }
            let result = self.executeProbeAudioFile(
                relativePath: relativePath,
                computeAudioDigest: computeAudioDigest
            )
            DispatchQueue.main.async { completion(.success(result)) }
        }
    }

    func detectCharset(
        relativePath: String,
        completion: @escaping (Result<CharsetDetectionResult, Error>) -> Void
    ) {
        Task(priority: .utility) { [weak self] in
            guard let self else { return }
            let result = self.executeDetectCharset(relativePath: relativePath)
            DispatchQueue.main.async { completion(.success(result)) }
        }
    }

    func computeAudioDigest(
        relativePath: String,
        expected: ExpectedFileVersion?,
        completion: @escaping (Result<String?, Error>) -> Void
    ) {
        Task(priority: .utility) { [weak self] in
            guard let self else { return }
            let digest = self.executeComputeAudioDigest(relativePath: relativePath, expected: expected)
            DispatchQueue.main.async { completion(.success(digest)) }
        }
    }

    // MARK: - Native Implementations

    func executeProbeAudioFile(relativePath: String, computeAudioDigest: Bool) -> ProbedTrackMetadata {
        let url: URL
        do {
            let safe = try SafeRelativePath(relativePath)
            url = try safe.resolveURL(under: layout.musicRootURL, requireExisting: true)
        } catch {
            return failedProbe(code: MusicSnapshotEnumerator.classifyError(error))
        }

        // 1. Authoritative FFmpeg technical probe via fidelune_probe_track_ex
        var trackEx = FideluneTrackInfoEx()
        let ffRc = url.path.withCString { cPath in
            fidelune_probe_track_ex(cPath, &trackEx)
        }
        guard ffRc == 0 else {
            return failedProbe(code: .corruptFormat)
        }

        let codecName = withUnsafeBytes(of: trackEx.base.codec) { raw -> String in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        let isDsd = trackEx.base.dsd != 0
        let isLossless = trackEx.is_lossless != 0
        let sampleRate = Int64(trackEx.base.rate)
        let channels = Int64(trackEx.base.channels)
        let bitDepth: Int64? = (isLossless && trackEx.base.bits > 0) ? Int64(trackEx.base.bits) : nil
        let bitrateKbps: Int64? = trackEx.bitrate_kbps > 0 ? Int64(trackEx.bitrate_kbps) : nil
        let totalPcmFrames = max(0, trackEx.total_pcm_frames)
        let durationMs: Int64 = {
            if totalPcmFrames > 0 && sampleRate > 0 {
                return (totalPcmFrames * 1000) / sampleRate
            }
            if trackEx.base.duration.isFinite && trackEx.base.duration > 0 {
                return Int64((trackEx.base.duration * 1000.0).rounded())
            }
            return 0
        }()

        // 2. TagLib 2.3.2 read-only tag probe via FideluneMetadataBridge.h
        var meta = FideluneMetaResult()
        let metaRc = url.path.withCString { cPath in
            fidelune_meta_probe_file(cPath, &meta)
        }
        defer { fidelune_meta_free_result(&meta) }

        var title: String?
        var artist: String?
        var album: String?
        var albumArtist: String?
        var composer: String?
        var genre: String?
        var year: Int64?
        var discNumber: Int64?
        var discTotal: Int64?
        var trackNumber: Int64?
        var trackTotal: Int64?
        var releaseDate: String?
        var recordLabel: String?
        var copyright: String?
        var descriptionText: String?
        var embeddedLyrics: String?
        var artworkSha256: String?
        var rawTagsJson: String?

        if metaRc == 0 && meta.ok != 0 {
            title = cStringOptional(meta.title)
            artist = cStringOptional(meta.artist)
            album = cStringOptional(meta.album)
            albumArtist = cStringOptional(meta.album_artist)
            composer = cStringOptional(meta.composer)
            genre = cStringOptional(meta.genre)
            releaseDate = cStringOptional(meta.release_date)
            recordLabel = cStringOptional(meta.record_label)
            copyright = cStringOptional(meta.copyright_text)
            descriptionText = cStringOptional(meta.description)
            embeddedLyrics = cStringOptional(meta.embedded_lyrics)
            rawTagsJson = cStringOptional(meta.raw_tags_json)

            if meta.year > 0 { year = Int64(meta.year) }
            if meta.disc_number > 0 { discNumber = Int64(meta.disc_number) }
            if meta.disc_total > 0 { discTotal = Int64(meta.disc_total) }
            if meta.track_number > 0 { trackNumber = Int64(meta.track_number) }
            if meta.track_total > 0 { trackTotal = Int64(meta.track_total) }

            let sha = withUnsafeBytes(of: meta.artwork_sha256) { raw -> String in
                String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
            if !sha.isEmpty {
                artworkSha256 = sha
            }
        }

        // 3. Optional canonical lossless audio_digest_v1
        var audioDigest: String?
        if computeAudioDigest && isLossless && !isDsd {
            var hexBuf = [CChar](repeating: 0, count: 65)
            var decodedFrames: Int64 = 0
            let drc = url.path.withCString { cPath in
                fidelune_compute_audio_digest_v1(cPath, &hexBuf, &decodedFrames)
            }
            if drc == 0 {
                let hex = String(cString: hexBuf)
                if !hex.isEmpty {
                    audioDigest = hex
                }
            }
        }

        return ProbedTrackMetadata(
            success: true,
            errorCode: .none,
            codec: codecName.isEmpty ? "unreadable" : codecName,
            isLossless: isLossless,
            isDsd: isDsd,
            sampleRate: sampleRate,
            bitDepth: bitDepth,
            channels: channels,
            bitrateKbps: bitrateKbps,
            totalPcmFrames: totalPcmFrames,
            durationMs: durationMs,
            title: title,
            artist: artist,
            album: album,
            albumArtist: albumArtist,
            composer: composer,
            genre: genre,
            year: year,
            discNumber: discNumber,
            discTotal: discTotal,
            trackNumber: trackNumber,
            trackTotal: trackTotal,
            releaseDate: releaseDate,
            recordLabel: recordLabel,
            copyright: copyright,
            description: descriptionText,
            embeddedLyrics: embeddedLyrics,
            artworkSha256: artworkSha256,
            rawTagsJson: rawTagsJson,
            audioDigestV1: audioDigest
        )
    }

    func executeDetectCharset(relativePath: String) -> CharsetDetectionResult {
        guard let safe = try? SafeRelativePath(relativePath),
              let url = try? safe.resolveURL(under: layout.musicRootURL, requireExisting: true),
              let handle = try? FileHandle(forReadingFrom: url) else {
            return CharsetDetectionResult(encoding: "", confidence: 0.0)
        }
        defer { try? handle.close() }
        guard let sample = try? handle.read(upToCount: 65_536), !sample.isEmpty else {
            return CharsetDetectionResult(encoding: "UTF-8", confidence: 1.0)
        }

        // Fast BOM / valid UTF-8 check
        if sample.starts(with: [0xEF, 0xBB, 0xBF]) {
            return CharsetDetectionResult(encoding: "UTF-8", confidence: 1.0)
        }
        if sample.starts(with: [0xFF, 0xFE]) {
            return CharsetDetectionResult(encoding: "UTF-16LE", confidence: 1.0)
        }
        if sample.starts(with: [0xFE, 0xFF]) {
            return CharsetDetectionResult(encoding: "UTF-16BE", confidence: 1.0)
        }

        var charsetBuf = [CChar](repeating: 0, count: 128)
        let rc: Int32 = sample.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return -1
            }
            return fidelune_detect_charset(base, raw.count, &charsetBuf, charsetBuf.count)
        }
        if rc == 0 {
            let detected = String(cString: charsetBuf)
            if !detected.isEmpty {
                return CharsetDetectionResult(encoding: detected, confidence: 0.9)
            }
        }
        if String(data: sample, encoding: .utf8) != nil {
            return CharsetDetectionResult(encoding: "UTF-8", confidence: 0.8)
        }
        return CharsetDetectionResult(encoding: "", confidence: 0.0)
    }

    func executeComputeAudioDigest(relativePath: String, expected: ExpectedFileVersion?) -> String? {
        guard let safe = try? SafeRelativePath(relativePath),
              let url = try? safe.resolveURL(under: layout.musicRootURL, requireExisting: true) else {
            return nil
        }

        // Pre-read version check
        var preStat = stat()
        guard lstat(url.path, &preStat) == 0 else { return nil }
        if let exp = expected {
            if let expSize = exp.fileSizeBytes, expSize != Int64(preStat.st_size) { return nil }
            if let expMtime = exp.mtimeNs, expMtime != MusicSnapshotEnumerator.statMtimeNs(preStat) { return nil }
        }

        var hexBuf = [CChar](repeating: 0, count: 65)
        var frames: Int64 = 0
        let rc = url.path.withCString { cPath in
            fidelune_compute_audio_digest_v1(cPath, &hexBuf, &frames)
        }
        guard rc == 0 else { return nil }

        // Post-read stability check
        var postStat = stat()
        guard lstat(url.path, &postStat) == 0,
              MusicSnapshotEnumerator.statsMatch(preStat, postStat) else {
            return nil
        }

        let hex = String(cString: hexBuf)
        return hex.isEmpty ? nil : hex
    }

    private func cStringOptional(_ ptr: UnsafeMutablePointer<CChar>?) -> String? {
        guard let ptr else { return nil }
        let s = String(cString: ptr)
        return s.isEmpty ? nil : s
    }

    private func failedProbe(code: PlatformErrorCode) -> ProbedTrackMetadata {
        ProbedTrackMetadata(
            success: false,
            errorCode: code,
            codec: "unreadable",
            isLossless: false,
            isDsd: false,
            sampleRate: 0,
            bitDepth: nil,
            channels: 0,
            bitrateKbps: nil,
            totalPcmFrames: 0,
            durationMs: 0,
            title: nil,
            artist: nil,
            album: nil,
            albumArtist: nil,
            composer: nil,
            genre: nil,
            year: nil,
            discNumber: nil,
            discTotal: nil,
            trackNumber: nil,
            trackTotal: nil,
            releaseDate: nil,
            recordLabel: nil,
            copyright: nil,
            description: nil,
            embeddedLyrics: nil,
            artworkSha256: nil,
            rawTagsJson: nil,
            audioDigestV1: nil
        )
    }
}
