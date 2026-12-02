import Foundation
import Mpv

final class MpvFixtureVerifier {
    private let logger: DiagnosticsSink

    init(logger: DiagnosticsSink) { self.logger = logger }

    private let cases: [(id: String, title: String, files: [String], reference: String)] = [
        ("pcm24", "24-bit PCM 有效样值一致", ["wav24.wav"], "wav24.wav"),
        ("gap", "44.1 kHz 无缝拼接样值一致", ["gap-a.wav", "gap-b.wav"], "continuous.wav"),
        ("gap96", "96 kHz 无缝拼接样值一致", ["gap96-a.flac", "gap96-b.flac"], "continuous96-pcm.wav"),
    ]

    func runAll(fixturesDirectory: URL) -> [[String: Any]] {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("fidelune-\(UUID().uuidString)")
        do { try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true) }
        catch { return [result("storage", "样值回读目录", false, error.localizedDescription)] }
        defer { try? FileManager.default.removeItem(at: scratch) }

        var checks = cases.map { check in
            let url = scratch.appendingPathComponent("\(check.id).wav")
            let ref = fixturesDirectory.appendingPathComponent(check.reference)
            let rendered = render(check.files, from: fixturesDirectory, to: url)
            let reference = wave(ref)
            let equal = rendered && reference != nil && reference == wave(url)
            return result(check.id, check.title, equal, "libmpv PCM 文件输出，逐帧比较采样率、声道、帧数和样值。")
        }
        let formats = ["alac96.m4a", "wv96.wv", "lossy.mp3", "lossy.aac", "opus48.opus", "dsd64.dsf", "dsd128.dsf"]
        for file in formats {
            let url = scratch.appendingPathComponent("decoded-\(file).wav")
            let dsd = file.hasSuffix(".dsf")
            let rendered = render([file], from: fixturesDirectory, to: url, targetRate: dsd ? 176400 : nil)
            let decoded = rendered ? wave(url) : nil
            let passed = dsd ? decoded.map(matchesDsdFixtureTones) == true : decoded != nil
            checks.append(result(file, "离线解码 \(file)", passed, dsd ?
                "仅校验 176.4 kHz PCM 文件中的左右声道测试音，物理输出另验。" : "离线 libmpv PCM 解码。"))
        }
        let carrier = TrackSpec(id: "dop64.wav", title: "DoP", filePath: fixturesDirectory.appendingPathComponent("dop64.wav").path,
                                fileName: "dop64.wav", isPrePackagedDopWav: true)
        checks.append(result("dop_denied", "预封装 DoP 禁用", MpvPlaybackBackend.isBlockedCarrier(carrier),
                             "检查本地播放入口的拦截条件。"))
        return checks
    }

    func exportPcmCaptureWavs(fixturesDirectory: URL) -> [String: String] {
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return [:] }
        let destination = docs.appendingPathComponent("PcmEvidence", isDirectory: true)
        do { try fm.createDirectory(at: destination, withIntermediateDirectories: true) }
        catch { return [:] }
        var captures: [String: String] = [:]
        for check in cases {
            let url = destination.appendingPathComponent("fidelune-\(check.id).wav")
            if render(check.files, from: fixturesDirectory, to: url) { captures[check.id] = url.path }
        }
        return captures
    }

    private func result(_ id: String, _ title: String, _ passed: Bool, _ details: String) -> [String: Any] {
        logger.log(event: "pcm-self-test", category: "verification", message: title, fields: ["id": id, "passed": passed])
        return ["id": id, "title": title, "passed": passed, "summary": details, "details": [:]]
    }

    func render(_ files: [String], from directory: URL, to target: URL, targetRate: Int? = nil) -> Bool {
        guard let first = files.first else { return false }
        var success = false
        var options = [
            "ao": "pcm", "ao-pcm-file": target.path, "audio-format": "s32",
            "gapless-audio": "yes", "pause": "yes", "audio-channels": "auto",
        ]
        if let targetRate { options["audio-samplerate"] = String(targetRate) }
        let initialized = MpvPlaybackBackend.makePlayer(options: options) { player in
            defer { mpv_terminate_destroy(player) }
            guard MpvPlaybackBackend.command(player, ["loadfile", directory.appendingPathComponent(first).path, "replace"])
            else { return }
            for name in files.dropFirst() {
                guard MpvPlaybackBackend.command(player, ["loadfile", directory.appendingPathComponent(name).path, "append"])
                else { return }
            }
            guard MpvPlaybackBackend.set(player, "pause", "no") else { return }
            var completed = 0
            let deadline = DispatchTime.now() + .seconds(10)
            while DispatchTime.now() < deadline, let event = mpv_wait_event(player, 0.05)?.pointee {
                if event.event_id == MPV_EVENT_END_FILE {
                    guard let end = event.data?.assumingMemoryBound(to: mpv_event_end_file.self).pointee,
                          end.reason == MPV_END_FILE_REASON_EOF else { return }
                    completed += 1
                    if completed == files.count { success = true; return }
                }
            }
        }
        return initialized && success
    }

    private struct Wave: Equatable {
        let rate: UInt32
        let channels: UInt16
        let samples: [UInt32]
    }

    private func matchesDsdFixtureTones(_ wave: Wave) -> Bool {
        let rate = Int(wave.rate)
        guard rate == 176400, wave.channels == 2, wave.samples.count >= 4 * rate else { return false }
        // Project the second full second onto each fixture's known tone, independent of phase.
        for (channel, hz) in [431.0, 553.0].enumerated() {
            var cosine = 0.0, sine = 0.0, power = 0.0
            let step = 2 * Double.pi * hz / Double(rate)
            for frame in 0..<rate {
                let value = Double(Int32(bitPattern: wave.samples[2 * (rate + frame) + channel])) / 2147483648
                cosine += value * cos(step * Double(frame))
                sine += value * sin(step * Double(frame))
                power += value * value
            }
            let tonePower = 2 * (cosine * cosine + sine * sine) / Double(rate)
            guard power > 0, tonePower >= 0.90 * power else { return false }
        }
        return true
    }

    private func wave(_ url: URL) -> Wave? {
        guard let data = try? Data(contentsOf: url), data.count >= 44,
              String(decoding: data[0..<4], as: UTF8.self) == "RIFF",
              String(decoding: data[8..<12], as: UTF8.self) == "WAVE" else { return nil }
        return data.withUnsafeBytes { bytes -> Wave? in
            func u16(_ offset: Int) -> UInt16 {
                UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
            }
            func u32(_ offset: Int) -> UInt32 {
                UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
            }
            var rate: UInt32 = 0
            var channels: UInt16 = 0
            var width = 0
            var offset = 12
            while offset + 8 <= data.count {
                let name = String(decoding: bytes[offset..<(offset + 4)], as: UTF8.self)
                let size = Int(u32(offset + 4))
                offset += 8
                guard size <= data.count - offset else { return nil }
                if name == "fmt ", size >= 16 {
                    let type = u16(offset)
                    guard type == 1 || (type == 0xfffe && size >= 40 && u16(offset + 24) == 1) else { return nil }
                    channels = u16(offset + 2)
                    rate = u32(offset + 4)
                    width = Int(u16(offset + 14)) / 8
                } else if name == "data" {
                    guard rate > 0, channels > 0, [2, 3, 4].contains(width),
                          size > 0, size % (width * Int(channels)) == 0 else { return nil }
                    let samples = stride(from: offset, to: offset + size, by: width).map { i -> UInt32 in
                        var value: UInt32 = 0
                        for j in 0..<width { value |= UInt32(bytes[i + j]) << ((4 - width + j) * 8) }
                        return value
                    }
                    return Wave(rate: rate, channels: channels, samples: samples)
                }
                offset += size + size % 2
            }
            return nil
        }
    }
}
