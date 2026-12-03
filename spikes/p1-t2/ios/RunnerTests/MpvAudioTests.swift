import AVFoundation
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
        XCTAssertTrue(MpvPlaybackBackend.requiresDsdSafetyHold(try XCTUnwrap(probe("dsd64.dsf"))))
        XCTAssertFalse(MpvPlaybackBackend.requiresDsdSafetyHold(try XCTUnwrap(probe("dsd128.dsf"))))
        XCTAssertFalse(MpvPlaybackBackend.requiresDsdSafetyHold(high))
        XCTAssertNil(probe("invalid.flac"))
        XCTAssertNil(probe("dop64.wav"))
    }

    func testShortGaplessPrefetchKeepsRenderStartArmed() throws {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["FIDELUNE_FIXTURES_DIR"])
        let short = TrackSpec(id: "short", title: "short", filePath: path + "/short.wav", fileName: "short.wav")
        let flac = TrackSpec(id: "flac", title: "flac", filePath: path + "/flac48000.flac", fileName: "flac48000.flac")
        let log = TestLog()
        let session = DacSessionManager(adapter: TestSession(), logger: log)
        let backend = MpvPlaybackBackend(sessionManager: session, logger: log)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let queue = PlaybackQueueCoordinator(backend: backend, sessionManager: session,
            nowPlaying: NowPlayingAndRemoteController(logger: log), logger: log, defaults: defaults)
        let system = AVAudioSession.sharedInstance()
        try system.setCategory(.playback, mode: .default)
        try system.setActive(true)
        defer {
            audioWork.sync { queue.stop() }
            try? system.setActive(false)
        }

        let confirmed = expectation(description: "AudioUnit confirms rendered audio")
        log.onEvent = { if $0 == "render-start-confirmed" { confirmed.fulfill() } }
        audioWork.sync {
            queue.playQueue(tracks: [short, flac])
            // Service real mpv events on audioWork before the progress timer can open the gate.
            let deadline = DispatchTime.now() + .seconds(3)
            while queue.currentTrack != flac && DispatchTime.now() < deadline {
                backend.readEvents()
                if queue.currentTrack != flac { Thread.sleep(forTimeInterval: 0.005) }
            }
            XCTAssertEqual(queue.currentTrack, flac)
            XCTAssertTrue(backend.isStarting)
            XCTAssertFalse(backend.isPlaying)
            XCTAssertFalse(queue.isPlaying)
            XCTAssertFalse(log.events.contains("render-start-released"))
        }
        wait(for: [confirmed], timeout: 5)
        audioWork.sync {
            XCTAssertEqual(queue.currentTrack, flac)
            XCTAssertTrue(queue.isPlaying)
            XCTAssertTrue(log.events.contains("render-start-released"))
            XCTAssertFalse(log.events.contains("render-stalled"))
        }
    }

    func testProgressRoutePausePreservesInterruptionIntent() throws {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["FIDELUNE_FIXTURES_DIR"])
        let track = TrackSpec(id: "flac", title: "flac", filePath: path + "/flac48000.flac", fileName: "flac48000.flac")
        let adapter = TestSession()
        let log = TestLog()
        let session = DacSessionManager(adapter: adapter, logger: log)
        let backend = MpvPlaybackBackend(sessionManager: session, logger: log)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let queue = PlaybackQueueCoordinator(backend: backend, sessionManager: session,
            nowPlaying: NowPlayingAndRemoteController(logger: log), logger: log, defaults: defaults)
        defer { audioWork.sync { queue.stop() } }

        let reopened = expectation(description: "Automatic resume reopens the original route")
        audioWork.sync {
            queue.playQueue(tracks: [track])
            XCTAssertTrue(backend.isStarting)
            adapter.primaryOutputPortUID = "interruption-route"
            fidelune_output_invalidate_route()
            backend.updateProgress()
            XCTAssertTrue(queue.isPaused)
            XCTAssertFalse(backend.isStarting)

            session.handle(interruption(.began), routeMoved: false)
            XCTAssertEqual(log.interruptionWasPlaying, true)
            session.handle(categoryRouteChange, routeMoved: true)
            adapter.primaryOutputPortUID = "speaker"
            session.handle(categoryRouteChange, routeMoved: true)
            log.onEvent = { if $0 == "pcm-output-armed" { reopened.fulfill() } }
            session.handle(interruption(.ended, shouldResume: true), routeMoved: false)
        }
        wait(for: [reopened], timeout: 3)
        audioWork.sync {
            XCTAssertTrue(backend.isStarting)
            XCTAssertEqual(adapter.activations, [true, true])
        }
    }

    func testRoutePauseCannotOverrideManualPauseUsbRemovalOrSystemDenial() {
        for reason in ["manual", "usb-removal", "system"] {
            let log = TestLog()
            let session = DacSessionManager(adapter: TestSession(), logger: log)
            audioWork.sync {
                session.recordRouteSafetyPause(on: "dac")
                if reason == "manual" { session.markUserCommandDuringInterruption() }
                session.handle(interruption(.began), routeMoved: false)
                if reason == "usb-removal" {
                    session.handle(Notification(name: AVAudioSession.routeChangeNotification, object: nil, userInfo: [
                        AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue,
                    ]), routeMoved: true)
                    XCTAssertTrue(session.pausedForRouteRemoval)
                }
                session.handle(interruption(.ended, shouldResume: reason != "system"), routeMoved: false)
                XCTAssertEqual(log.interruptionShouldResume, false, reason)
            }
        }
    }

    private func interruption(_ type: AVAudioSession.InterruptionType, shouldResume: Bool = false) -> Notification {
        Notification(name: AVAudioSession.interruptionNotification, object: nil, userInfo: [
            AVAudioSessionInterruptionTypeKey: type.rawValue,
            AVAudioSessionInterruptionOptionKey: shouldResume ? AVAudioSession.InterruptionOptions.shouldResume.rawValue : 0,
        ])
    }

    private var categoryRouteChange: Notification {
        Notification(name: AVAudioSession.routeChangeNotification, object: nil, userInfo: [
            AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.categoryChange.rawValue,
        ])
    }

    func testIdleSpeakerInterruptionWithoutEndThenExplicitPlayback() throws {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["FIDELUNE_FIXTURES_DIR"])
        let track = TrackSpec(id: "gap", title: "gap", filePath: path + "/gap-a.wav", fileName: "gap-a.wav")
        let adapter = TestSession()
        let log = TestLog()
        let session = DacSessionManager(adapter: adapter, logger: log)
        let backend = MpvPlaybackBackend(sessionManager: session, logger: log)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let queue = PlaybackQueueCoordinator(backend: backend, sessionManager: session,
            nowPlaying: NowPlayingAndRemoteController(logger: log), logger: log, defaults: defaults)
        audioWork.sync {
            session.handle(Notification(name: AVAudioSession.interruptionNotification, object: nil, userInfo: [
                AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue
            ]), routeMoved: false)
            XCTAssertTrue(session.isInterrupted)
            XCTAssertFalse(queue.isPlaying)
            XCTAssertTrue(adapter.activations.isEmpty)

            adapter.refuseActivation = true
            queue.playQueue(tracks: [track])
            XCTAssertTrue(session.isInterrupted)
            XCTAssertTrue(queue.isPaused)
            XCTAssertFalse(log.events.contains("pcm-output-armed"))

            adapter.refuseActivation = false
            queue.play()
            XCTAssertFalse(session.isInterrupted)
            XCTAssertEqual(adapter.category, .playback)
            XCTAssertTrue(log.events.contains("manual-session-reactivated"))
            XCTAssertTrue(log.events.contains("pcm-output-armed"))
            XCTAssertTrue(backend.isStarting)
            XCTAssertFalse(queue.isPlaying) // No render confirmation yet.

            // Toggle during arming pauses cleanly instead of restarting.
            queue.togglePlayPause()
            XCTAssertFalse(backend.isStarting)
            XCTAssertTrue(queue.isPaused)

            // Category drift (e.g. voice input switching to playAndRecord) forces rebuild instead of stale reuse.
            adapter.category = .playAndRecord
            XCTAssertFalse(session.hasExpectedPlaybackCategory)
            let armedCount = log.events.filter { $0 == "pcm-output-armed" }.count
            queue.play()
            XCTAssertEqual(adapter.category, .playback)
            XCTAssertEqual(log.events.filter { $0 == "pcm-output-armed" }.count, armedCount + 1)
            queue.stop()
        }
    }

    func testUsbActivationDropAndMutedRelockAfterReconnect() {
        let adapter = TestSession()
        adapter.primaryOutputPortType = .usbAudio
        adapter.primaryOutputPortUID = "dac"
        adapter.sampleRate = 96000
        adapter.preferredSampleRate = 96000
        let session = DacSessionManager(adapter: adapter, logger: TestLog())
        adapter.dropOnActivation = true
        let lost = session.negotiateSampleRate(targetHz: 96000, forceActivation: true)
        XCTAssertFalse(lost.matchedTarget)
        XCTAssertEqual(lost.sessionActualHz, 48000)
        XCTAssertEqual(adapter.activations, [true, false, true])

        adapter.primaryOutputPortType = .builtInSpeaker
        adapter.primaryOutputPortUID = "speaker"
        session.handle(Notification(name: AVAudioSession.routeChangeNotification, object: nil, userInfo: [
            AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
        ]), routeMoved: true)
        XCTAssertTrue(session.pausedForRouteRemoval)
        adapter.primaryOutputPortType = .usbAudio
        adapter.primaryOutputPortUID = "dac"
        session.handle(Notification(name: AVAudioSession.routeChangeNotification), routeMoved: true)
        XCTAssertTrue(session.pausedForRouteRemoval)
        session.markUserStartedPlayback()
        XCTAssertFalse(session.pausedForRouteRemoval)
        let stillLost = session.negotiateSampleRate(targetHz: 96000, runningMuted: true)
        XCTAssertFalse(stillLost.matchedTarget)
        adapter.dropOnActivation = false
        let recovered = session.negotiateSampleRate(targetHz: 96000, runningMuted: true)
        XCTAssertTrue(recovered.matchedTarget)
        XCTAssertEqual(recovered.sessionActualHz, 96000)
    }
}

private final class TestLog: DiagnosticsSink {
    var events: [String] = []
    var onEvent: ((String) -> Void)?
    var interruptionWasPlaying: Bool?
    var interruptionShouldResume: Bool?
    func log(event: String, category: String, message: String, fields: [String: Any]) {
        // The player and Now Playing log from different queues.
        if event == "interruption-began" { interruptionWasPlaying = fields["wasPlaying"] as? Bool }
        if event == "interruption-ended" { interruptionShouldResume = fields["resume"] as? Bool }
        if category == "session" || category == "playback" || category == "safety" {
            events.append(event)
            onEvent?(event)
        }
    }
}

private final class TestSession: AudioSessionAdapter {
    var category = AVAudioSession.Category.playAndRecord
    var mode = AVAudioSession.Mode.default
    var categoryOptions: AVAudioSession.CategoryOptions = []
    var sampleRate = 48000.0
    var preferredSampleRate = 48000.0
    let outputNumberOfChannels = 2
    let maximumOutputNumberOfChannels = 2
    let outputVolume: Float = 0.5
    let ioBufferDuration = 0.01
    let outputLatency = 0.02
    var primaryOutputPortType: AVAudioSession.Port? = .builtInSpeaker
    let primaryOutputPortName: String? = "test"
    var primaryOutputPortUID: String? = "speaker"
    var activations: [Bool] = []
    var refuseActivation = false
    var dropOnActivation = false
    func setCategory(_ category: AVAudioSession.Category, mode: AVAudioSession.Mode,
                     options: AVAudioSession.CategoryOptions) throws {
        self.category = category
        self.mode = mode
        categoryOptions = options
    }
    func setActive(_ active: Bool, options: AVAudioSession.SetActiveOptions) throws {
        activations.append(active)
        if refuseActivation { throw NSError(domain: "TestSession", code: 1) }
        if active { sampleRate = dropOnActivation ? 48000 : preferredSampleRate }
    }
    func setPreferredSampleRate(_ sampleRate: Double) throws { preferredSampleRate = sampleRate }
    func setPreferredIOBufferDuration(_ duration: TimeInterval) throws {}
}
