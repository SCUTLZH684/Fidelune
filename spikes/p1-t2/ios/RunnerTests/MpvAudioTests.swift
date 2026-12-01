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
}
