import AVFoundation
import Foundation

protocol AudioSessionAdapter: AnyObject {
    var category: AVAudioSession.Category { get }
    var mode: AVAudioSession.Mode { get }
    var categoryOptions: AVAudioSession.CategoryOptions { get }
    var sampleRate: Double { get }
    var preferredSampleRate: Double { get }
    var outputNumberOfChannels: Int { get }
    var maximumOutputNumberOfChannels: Int { get }
    var outputVolume: Float { get }
    var ioBufferDuration: TimeInterval { get }
    var outputLatency: TimeInterval { get }
    var primaryOutputPortType: AVAudioSession.Port? { get }
    var primaryOutputPortName: String? { get }
    var primaryOutputPortUID: String? { get }

    func setCategory(
        _ category: AVAudioSession.Category,
        mode: AVAudioSession.Mode,
        options: AVAudioSession.CategoryOptions
    ) throws
    func setActive(_ active: Bool, options: AVAudioSession.SetActiveOptions) throws
    func setPreferredSampleRate(_ sampleRate: Double) throws
    func setPreferredIOBufferDuration(_ duration: TimeInterval) throws
}

final class SystemAudioSessionAdapter: AudioSessionAdapter {
    private let session: AVAudioSession

    init(session: AVAudioSession = .sharedInstance()) {
        self.session = session
    }

    var category: AVAudioSession.Category { session.category }
    var mode: AVAudioSession.Mode { session.mode }
    var categoryOptions: AVAudioSession.CategoryOptions { session.categoryOptions }
    var sampleRate: Double { session.sampleRate }
    var preferredSampleRate: Double { session.preferredSampleRate }
    var outputNumberOfChannels: Int { session.outputNumberOfChannels }
    var maximumOutputNumberOfChannels: Int { session.maximumOutputNumberOfChannels }
    var outputVolume: Float { session.outputVolume }
    var ioBufferDuration: TimeInterval { session.ioBufferDuration }
    var outputLatency: TimeInterval { session.outputLatency }
    var primaryOutputPortType: AVAudioSession.Port? { session.currentRoute.outputs.first?.portType }
    var primaryOutputPortName: String? { session.currentRoute.outputs.first?.portName }
    var primaryOutputPortUID: String? { session.currentRoute.outputs.first?.uid }

    func setCategory(
        _ category: AVAudioSession.Category,
        mode: AVAudioSession.Mode,
        options: AVAudioSession.CategoryOptions
    ) throws {
        try session.setCategory(category, mode: mode, options: options)
    }

    func setActive(_ active: Bool, options: AVAudioSession.SetActiveOptions) throws {
        try session.setActive(active, options: options)
    }

    func setPreferredSampleRate(_ sampleRate: Double) throws {
        try session.setPreferredSampleRate(sampleRate)
    }

    func setPreferredIOBufferDuration(_ duration: TimeInterval) throws {
        try session.setPreferredIOBufferDuration(duration)
    }
}

protocol DiagnosticsSink: AnyObject {
    func log(event: String, category: String, message: String, fields: [String: Any])
}

extension DiagnosticsSink {
    func log(event: String, category: String = "audio", message: String) {
        log(event: event, category: category, message: message, fields: [:])
    }
}

protocol AudioPlaybackBackendDelegate: AnyObject {
    func backendDidConfirmRender(
        eventSeq: Int64,
        loadSeq: Int64,
        token: String,
        trackId: String,
        startedAtMs: Int64,
        signalPath: SignalPathSnapshot
    )
    func backendDidReachCompletionThreshold(
        eventSeq: Int64,
        loadSeq: Int64,
        token: String,
        trackId: String,
        reachedAtMs: Int64
    )
    func backendDidCloseToken(
        eventSeq: Int64,
        loadSeq: Int64,
        token: String,
        trackId: String,
        rendered: Bool,
        completed80Pct: Bool
    )
    func backendDidAdvanceGaplessly(
        eventSeq: Int64,
        fromSeq: Int64,
        toSeq: Int64,
        toToken: String,
        toTrackId: String,
        signalPath: SignalPathSnapshot
    )
    func backendDidEndTrack(
        eventSeq: Int64,
        loadSeq: Int64,
        token: String,
        trackId: String,
        reason: String
    )
    func backendDidChangePlaybackState(
        eventSeq: Int64,
        loadSeq: Int64,
        state: PlaybackEngineState,
        positionMs: Int64,
        durationMs: Int64
    )
    func backendDidUpdateUiPosition(
        eventSeq: Int64,
        loadSeq: Int64,
        positionMs: Int64,
        durationMs: Int64
    )
    func backendDidEmitProgressCheckpoint(
        eventSeq: Int64,
        loadSeq: Int64,
        token: String,
        trackId: String,
        positionMs: Int64
    )
    func backendDidProtectOutputMismatch(
        eventSeq: Int64,
        loadSeq: Int64,
        signalPath: SignalPathSnapshot,
        reason: String
    )
    func backendDidFailTrack(
        eventSeq: Int64,
        loadSeq: Int64,
        token: String,
        trackId: String,
        code: String,
        detail: String
    )
    func backendDidUpdateRoute(
        eventSeq: Int64,
        profile: DacCapabilityProfile
    )
    func backendDidUpdateSignalPath(
        eventSeq: Int64,
        signalPath: SignalPathSnapshot
    )
}

protocol AudioPlaybackBackend: AnyObject {
    var delegate: AudioPlaybackBackendDelegate? { get set }
    var isPlaying: Bool { get }
    var isStarting: Bool { get }
    var currentPositionSeconds: Double { get }
    var currentDurationSeconds: Double { get }

    func initialize() -> Bool
    func loadTrack(_ request: PlaybackTrackRequest, autoPlay: Bool) -> PlaybackBoundarySnapshot
    func enqueueGaplessNext(_ request: PlaybackTrackRequest) -> PlaybackBoundarySnapshot
    func clearGaplessNext(expectedToken: String?) -> PlaybackBoundarySnapshot
    func play(expectedRouteUID: String?) -> PlaybackBoundarySnapshot
    func pause(immediate: Bool) -> PlaybackBoundarySnapshot
    func seek(toPositionMs positionMs: Int64) -> PlaybackBoundarySnapshot
    func stop(expectedSeq: Int64?, expectedToken: String?, reason: String?) -> PlaybackBoundarySnapshot
    func setOutputPolicy(_ policy: OutputPolicyConfig)
    func setResumeCheckpointConfig(enabled: Bool, foregroundIntervalMs: Int64, backgroundIntervalMs: Int64)
    func setForegroundActive(_ active: Bool)
    func ackFact(token: String, kind: EngineFactKind)
    func flushCheckpointNow()
    func snapshot() -> PlaybackBoundarySnapshot
}
