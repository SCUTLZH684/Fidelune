import XCTest
import Mpv
@testable import Runner

final class MpvAudioTests: XCTestCase {
    func testRealLibmpvCanInitializeAndUsesLGPLFFmpeg() {
        XCTAssertTrue(MpvPlaybackBackend.makePlayer(options: ["ao": "audiounit", "audio-stream-silence": "yes"]) {
            XCTAssertTrue(MpvPlaybackBackend.string($0, "mpv-version")?.contains("0.36.0") == true)
            mpv_terminate_destroy($0)
        })
        XCTAssertTrue(String(cString: fidelune_ffmpeg_license()).contains("LGPL"))
    }

    func testFixtureReadback() throws {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["FIDELUNE_FIXTURES_DIR"])
        let checks = MpvFixtureVerifier(logger: DiagnosticsLogger.shared)
            .runAll(fixturesDirectory: URL(fileURLWithPath: path, isDirectory: true))
        XCTAssertGreaterThanOrEqual(checks.count, 6)
        for check in checks { XCTAssertEqual(check["passed"] as? Bool, true, "\(check)") }
    }

    func testNativeProbeAndGaplessCompatibility() throws {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["FIDELUNE_FIXTURES_DIR"])
        let fixtures = URL(fileURLWithPath: path, isDirectory: true)
        func probe(_ file: String) -> FideluneTrackInfo? {
            let track = TrackSpec(id: file, title: file, filePath: fixtures.appendingPathComponent(file).path, fileName: file)
            return MpvPlaybackBackend.probe(track)
        }
        let a = try XCTUnwrap(probe("gap-a.wav"))
        let b = try XCTUnwrap(probe("gap-b.wav"))
        let high = try XCTUnwrap(probe("gap96-a.flac"))
        XCTAssertEqual(a.rate, 44100)
        XCTAssertEqual(a.bits, 16)
        XCTAssertEqual(high.rate, 96000)
        XCTAssertEqual(high.bits, 24)
        XCTAssertTrue(MpvPlaybackBackend.gaplessCompatible(a, b))
        XCTAssertFalse(MpvPlaybackBackend.gaplessCompatible(a, high))
        XCTAssertNil(probe("invalid.flac"))
        XCTAssertNil(probe("dop64.wav"))
    }
}
