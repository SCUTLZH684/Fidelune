import AVFoundation
import AVKit
import Foundation
import Mpv
import UIKit

enum SystemOutputRoutePicker {
    static func present() {
        let work = {
            let picker = AVRoutePickerView(frame: CGRect(x: -100, y: -100, width: 44, height: 44))
            picker.prioritizesVideoDevices = false
            picker.isHidden = true

            let hostView: UIView? = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap { $0.windows }
                .first { $0.isKeyWindow }?
                .rootViewController?
                .view

            hostView?.addSubview(picker)
            for subview in picker.subviews {
                if let button = subview as? UIButton {
                    button.sendActions(for: .touchUpInside)
                    break
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                picker.removeFromSuperview()
            }
        }
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }
}

final class MpvPlaybackBackend: AudioPlaybackBackend {
    private struct FactKey: Hashable {
        let token: String
        let kind: EngineFactKind
    }

    private struct TokenFactState {
        var loadSeq: Int64
        var trackId: String
        var rendered: Bool = false
        var completed80Pct: Bool = false
        var closed: Bool = false
    }

    weak var delegate: AudioPlaybackBackendDelegate?
    private(set) var isPlaying = false
    var isStarting: Bool { starting }
    private(set) var currentPositionSeconds = 0.0
    private(set) var currentDurationSeconds = 0.0
    private(set) var currentSignalPath = SignalPathSnapshot.idle
    private(set) var engineState: PlaybackEngineState = .idle

    let session: DacSessionManager
    private let logger: DiagnosticsSink

    private var mpv: OpaquePointer?
    private var generation = 0
    private var eventSeq: Int64 = 0
    private var timer: DispatchSourceTimer?

    private var activeRequest: PlaybackTrackRequest?
    private var activeSource: FideluneTrackInfo?
    private var activeSegmentStartSec: Double = 0.0
    private var activeSegmentEndSec: Double?
    private var activeID: Int64?

    private var queuedRequest: PlaybackTrackRequest?
    private var queuedSource: FideluneTrackInfo?
    private var queuedSegmentStartSec: Double = 0.0
    private var queuedSegmentEndSec: Double?
    private var queuedID: Int64?

    private var starting = false
    private var advancing = false
    private var routeUID: String?
    private var requestedRate = 0
    private var requireMatchedRate = false
    private var rateRecoveryUsed = false
    private var pauseRequiresRebuild = false
    private var positionBeforeLoad = 0.0
    private var allowedEpoch: UInt32 = 0
    private var muteTicket: UInt32?
    private var reusingPausedPlayer = false
    private var renderedBlocks: UInt32 = 0
    private var renderDeadline = DispatchTime.now()
    private var lastSilenceCount: UInt32 = 0
    private var fadeInTicket: UInt32 = 0

    private var outputPolicy: OutputPolicyConfig = .defaultV1
    private var resumeCheckpointEnabled: Bool = true
    private var foregroundCheckpointIntervalMs: Int64 = 5_000
    private var backgroundCheckpointIntervalMs: Int64 = 15_000
    private var foregroundActive: Bool = true
    private var lastUiTickTime: DispatchTime = .now()
    private var lastCheckpointTime: DispatchTime = .now()
    private var lastCompletionCheckTime: DispatchTime = .now()

    // Unbounded per-(token, kind) unacked fact store (never fixed-length LRU).
    private var unackedFacts: [FactKey: PlaybackFactRecord] = [:]
    private var tokenStates: [String: TokenFactState] = [:]

    init(sessionManager: DacSessionManager, logger: DiagnosticsSink = DiagnosticsLogger.shared) {
        self.session = sessionManager
        self.logger = logger
        self.session.isPlayingProvider = { [weak self] in
            guard let self else { return false }
            return self.isPlaying || self.starting
        }
    }

    func initialize() -> Bool {
        session.observe()
        return Self.makePlayer(options: ["ao": "audiounit", "audio-stream-silence": "yes"]) {
            mpv_terminate_destroy($0)
        }
    }

    // MARK: - AudioPlaybackBackend (all mutating operations run on audioWork)

    func loadTrack(_ request: PlaybackTrackRequest, autoPlay: Bool = true) -> PlaybackBoundarySnapshot {
        quiesce()
        let prevActiveToken = activeRequest?.playbackToken
        let prevQueuedToken = queuedRequest?.playbackToken
        closePlayer()
        closeTokenIfNeeded(prevActiveToken)
        closeTokenIfNeeded(prevQueuedToken)

        activeRequest = request
        activeSource = nil
        activeSegmentStartSec = 0.0
        activeSegmentEndSec = nil
        queuedRequest = nil
        queuedSource = nil
        queuedSegmentStartSec = 0.0
        queuedSegmentEndSec = nil
        currentSignalPath = .idle
        currentDurationSeconds = 0
        currentPositionSeconds = max(0.0, Double(request.startPositionMs) / 1000.0)
        rateRecoveryUsed = false
        pauseRequiresRebuild = true
        engineState = .loading
        tokenStates[request.playbackToken] = TokenFactState(loadSeq: request.loadSeq, trackId: request.trackId)

        emitStateChanged(.loading)

        if Self.isBlockedCarrier(request) || (outputPolicy.dsdMode == .dop && Self.isDsd(request)) {
            failActive("dop_disabled", "本版本禁止 DoP 输出。DSF/DFF 可通过 PCM 模式播放。")
            return makeBoundarySnapshot(cancelledTargetMatch: false)
        }
        guard let info = Self.probe(request) else {
            failActive("decode_probe", "无法读取受支持的音频流：\(request.fileName)")
            return makeBoundarySnapshot(cancelledTargetMatch: false)
        }
        if outputPolicy.dsdMode == .dop && info.dsd != 0 {
            failActive("dop_disabled", "本版本禁止 DoP 输出。")
            return makeBoundarySnapshot(cancelledTargetMatch: false)
        }
        if Self.requiresDsdSafetyHold(info) {
            failActive("dsd64_unverified", "DSD64 PCM 输出存在未验证噪声，已阻止播放。")
            return makeBoundarySnapshot(cancelledTargetMatch: false)
        }

        activeSource = info
        let range = Self.segmentRange(for: request, info: info)
        activeSegmentStartSec = range.startSec
        activeSegmentEndSec = range.endSec
        currentDurationSeconds = range.durationSec
        currentPositionSeconds = clampRelativePosition(currentPositionSeconds, duration: currentDurationSeconds)

        if autoPlay {
            session.markUserStartedPlayback()
            openCurrent(at: currentPositionSeconds, forceActivation: true)
        } else {
            engineState = .paused
            currentSignalPath = makeSignalPath(info)
            emitStateChanged(.paused)
        }

        return makeBoundarySnapshot(cancelledTargetMatch: false)
    }

    func enqueueGaplessNext(_ request: PlaybackTrackRequest) -> PlaybackBoundarySnapshot {
        readEvents()
        if queuedRequest?.playbackToken == request.playbackToken && queuedID != nil {
            return makeBoundarySnapshot(cancelledTargetMatch: false)
        }
        removeQueuedFromPlaylistLocked(closeUnusedToken: true)
        queuedRequest = request
        tokenStates[request.playbackToken] = TokenFactState(loadSeq: request.loadSeq, trackId: request.trackId)
        if mpv != nil && outputPolicy.allowGaplessMatchingSpecs {
            queueNextLocked()
        }
        return makeBoundarySnapshot(cancelledTargetMatch: false)
    }

    func clearGaplessNext(expectedToken: String?) -> PlaybackBoundarySnapshot {
        readEvents()
        guard let currentQueued = queuedRequest else {
            return makeBoundarySnapshot(cancelledTargetMatch: false)
        }
        if let expected = expectedToken, currentQueued.playbackToken != expected {
            // Never cancel a newer/unrelated prefetch.
            return makeBoundarySnapshot(cancelledTargetMatch: false)
        }
        removeQueuedFromPlaylistLocked(closeUnusedToken: true)
        return makeBoundarySnapshot(cancelledTargetMatch: true)
    }

    func play(expectedRouteUID: String? = nil) -> PlaybackBoundarySnapshot {
        readEvents()
        guard activeRequest != nil, activeSource != nil, !starting else {
            return makeBoundarySnapshot(cancelledTargetMatch: false)
        }
        if expectedRouteUID == nil {
            session.markUserStartedPlayback()
        }
        guard !session.isInterrupted, !session.pausedForRouteRemoval else {
            return makeBoundarySnapshot(cancelledTargetMatch: false)
        }
        if let expectedRouteUID, expectedRouteUID != session.adapter.primaryOutputPortUID {
            return makeBoundarySnapshot(cancelledTargetMatch: false)
        }
        if mpv != nil, !pauseRequiresRebuild, routeUID == session.adapter.primaryOutputPortUID,
           allowedEpoch == fidelune_output_route_epoch(),
           session.hasExpectedPlaybackCategory,
           !requireMatchedRate || Int(session.adapter.sampleRate.rounded()) == requestedRate {
            muteTicket = fidelune_output_request(Int32(FIDELUNE_MUTE))
            renderDeadline = .now() + .milliseconds(800)
            starting = true
            reusingPausedPlayer = true
            engineState = .loading
            emitStateChanged(.loading)
            return makeBoundarySnapshot(cancelledTargetMatch: false)
        }
        closePlayer()
        rateRecoveryUsed = false
        openCurrent(at: currentPositionSeconds, forceActivation: true, expectedRouteUID: expectedRouteUID)
        return makeBoundarySnapshot(cancelledTargetMatch: false)
    }

    func pause(immediate: Bool = false) -> PlaybackBoundarySnapshot {
        readEvents()
        guard let mpv else {
            if engineState != .paused && activeRequest != nil {
                engineState = .paused
                emitStateChanged(.paused)
            }
            return makeBoundarySnapshot(cancelledTargetMatch: false)
        }
        if immediate {
            _ = fidelune_output_request(Int32(FIDELUNE_MUTE))
            if !starting { currentPositionSeconds = relativePosition(mpv) }
            closePlayer()
            pauseRequiresRebuild = true
            if let source = activeSource {
                currentSignalPath = makeSignalPath(source)
                emitSignalPath(currentSignalPath)
            }
        } else {
            quiesce()
            if !starting { currentPositionSeconds = relativePosition(mpv) }
            if !Self.set(mpv, "pause", "yes") {
                closePlayer()
                pauseRequiresRebuild = true
            }
            isPlaying = false
            starting = false
            muteTicket = nil
            reusingPausedPlayer = false
        }
        engineState = .paused
        emitProgressCheckpointIfEnabled(force: true)
        emitStateChanged(.paused)
        return makeBoundarySnapshot(cancelledTargetMatch: false)
    }

    func seek(toPositionMs positionMs: Int64) -> PlaybackBoundarySnapshot {
        readEvents()
        guard let source = activeSource, let req = activeRequest else {
            return makeBoundarySnapshot(cancelledTargetMatch: false)
        }
        let requestedSec = max(0.0, Double(positionMs) / 1000.0)
        let target = clampRelativePosition(requestedSec, duration: currentDurationSeconds)
        let wasActive = isPlaying || starting
        quiesce()
        closePlayer()
        activeSource = source
        currentPositionSeconds = target
        pauseRequiresRebuild = true

        // Check 80% completion threshold immediately on seek (per §6 P4 A).
        checkCompletionThresholdLocked(forceImmediate: true)
        emitProgressCheckpointIfEnabled(force: true)

        if wasActive {
            openCurrent(at: target, forceActivation: false)
        } else {
            engineState = .paused
            emitStateChanged(.paused)
            let seq = nextEventSeq()
            delegate?.backendDidUpdateUiPosition(
                eventSeq: seq,
                loadSeq: req.loadSeq,
                positionMs: ms(target),
                durationMs: ms(currentDurationSeconds)
            )
        }
        return makeBoundarySnapshot(cancelledTargetMatch: false)
    }

    func stop(expectedSeq: Int64?, expectedToken: String?, reason: String?) -> PlaybackBoundarySnapshot {
        readEvents()
        if let expSeq = expectedSeq, activeRequest?.loadSeq != expSeq {
            return makeBoundarySnapshot(cancelledTargetMatch: false)
        }
        if let expTok = expectedToken, activeRequest?.playbackToken != expTok {
            return makeBoundarySnapshot(cancelledTargetMatch: false)
        }

        quiesce()
        let prevActive = activeRequest
        let prevQueued = queuedRequest
        closePlayer()
        activeRequest = nil
        activeSource = nil
        activeSegmentStartSec = 0.0
        activeSegmentEndSec = nil
        queuedRequest = nil
        queuedSource = nil
        queuedSegmentStartSec = 0.0
        queuedSegmentEndSec = nil
        currentSignalPath = .idle
        currentPositionSeconds = 0.0
        currentDurationSeconds = 0.0
        engineState = .stopped
        session.deactivate()

        closeTokenIfNeeded(prevActive?.playbackToken)
        closeTokenIfNeeded(prevQueued?.playbackToken)

        let seq = nextEventSeq()
        delegate?.backendDidChangePlaybackState(
            eventSeq: seq,
            loadSeq: prevActive?.loadSeq ?? 0,
            state: .stopped,
            positionMs: 0,
            durationMs: 0
        )
        if let prev = prevActive {
            let endSeq = nextEventSeq()
            delegate?.backendDidEndTrack(
                eventSeq: endSeq,
                loadSeq: prev.loadSeq,
                token: prev.playbackToken,
                trackId: prev.trackId,
                reason: reason ?? "stopped"
            )
        }
        return makeBoundarySnapshot(cancelledTargetMatch: true)
    }

    func setOutputPolicy(_ policy: OutputPolicyConfig) {
        outputPolicy = policy
    }

    func setResumeCheckpointConfig(enabled: Bool, foregroundIntervalMs: Int64 = 5_000, backgroundIntervalMs: Int64 = 15_000) {
        resumeCheckpointEnabled = enabled
        foregroundCheckpointIntervalMs = max(1_000, foregroundIntervalMs)
        backgroundCheckpointIntervalMs = max(1_000, backgroundIntervalMs)
    }

    func setForegroundActive(_ active: Bool) {
        foregroundActive = active
        if !active {
            emitProgressCheckpointIfEnabled(force: true)
        }
    }

    func ackFact(token: String, kind: EngineFactKind) {
        let key = FactKey(token: token, kind: kind)
        unackedFacts.removeValue(forKey: key)
        cleanupClosedTokenIfFullyAcked(token)
    }

    func flushCheckpointNow() {
        if let mpv, isPlaying && !starting {
            currentPositionSeconds = relativePosition(mpv)
        }
        emitProgressCheckpointIfEnabled(force: true)
    }

    func snapshot() -> PlaybackBoundarySnapshot {
        readEvents()
        if let mpv, isPlaying && !starting {
            currentPositionSeconds = relativePosition(mpv)
        }
        return makeBoundarySnapshot(cancelledTargetMatch: false)
    }

    // MARK: - Internal Playback Setup

    private func openCurrent(
        at relativePositionSec: Double,
        forceActivation: Bool,
        keepRoute: Bool = false,
        expectedRouteUID: String? = nil
    ) {
        guard let req = activeRequest, let info = activeSource else { return }
        guard !session.isInterrupted, !session.pausedForRouteRemoval else {
            engineState = .paused
            emitStateChanged(.paused)
            return
        }
        let initial = session.currentProfile()
        let epoch = fidelune_output_route_epoch()
        let expectedRoute = keepRoute ? routeUID : expectedRouteUID
        if (expectedRoute != nil && expectedRoute != initial.portUID) || (keepRoute && allowedEpoch != epoch) {
            engineState = .paused
            emitStateChanged(.paused)
            return
        }
        requestedRate = info.dsd != 0 ? min(Int(info.rate), 176400) : Int(info.rate)
        requireMatchedRate = outputPolicy.usbRateLockEnabled && initial.isUsbDac
        let result = session.negotiateSampleRate(targetHz: requestedRate, forceActivation: forceActivation)
        let verified = session.currentProfile()
        guard fidelune_output_route_epoch() == epoch,
              initial.portUID == verified.portUID,
              !verified.portUID.isEmpty,
              result.sessionError == nil else {
            closePlayer()
            currentPositionSeconds = relativePositionSec
            pauseRequiresRebuild = true
            engineState = .protectedPause
            currentSignalPath = makeSignalPath(info)
            emitSignalPath(currentSignalPath)
            emitOutputMismatchProtected(reason: result.sessionError ?? "route_or_rate_mismatch")
            emitStateChanged(.protectedPause)
            logger.log(
                event: "output-locked-muted",
                category: "safety",
                message: "输出未放行。核对路由后点继续。",
                fields: result.toDictionary()
            )
            return
        }

        let sampleFormat = info.floating != 0
            ? (info.bits > 32 ? "double" : "float")
            : (info.bits > 0 && info.bits <= 16 ? "s16" : info.bits > 16 ? "s32" : "float")
        var options = [
            "ao": "audiounit",
            "audio-stream-silence": "yes",
            "audio-format": sampleFormat,
            "audio-channels": "auto",
            "prefetch-playlist": "yes",
            "gapless-audio": "no",
            "pause": "yes",
        ]
        if info.dsd != 0 {
            options["audio-samplerate"] = String(requestedRate)
        }
        let ready = Self.makePlayer(options: options) { mpv in self.mpv = mpv }
        guard ready, let mpv else {
            failActive("mpv_init", "libmpv 初始化失败。")
            return
        }
        routeUID = verified.portUID
        allowedEpoch = epoch
        positionBeforeLoad = relativePositionSec
        starting = true
        pauseRequiresRebuild = false
        engineState = .loading
        lastSilenceCount = fidelune_output_unexpected_silence_count()
        fidelune_output_reset_carrier()
        muteTicket = fidelune_output_request(Int32(FIDELUNE_MUTE))
        renderDeadline = .now() + .seconds(3)

        let absStart = activeSegmentStartSec + relativePositionSec
        var command = ["loadfile", req.absolutePath, "replace"]
        if let opts = Self.buildLoadfileOptions(startSec: absStart, endSec: activeSegmentEndSec) {
            command.append(opts)
        }
        let opened = Self.command(mpv, command)
        guard opened else {
            failActive("mpv_load", "无法加载 \(req.fileName)")
            return
        }
        activeID = Self.integer(mpv, "playlist/0/id")
        if outputPolicy.allowGaplessMatchingSpecs && queuedRequest != nil {
            queueNextLocked()
        }
        mpv_set_wakeup_callback(mpv, { raw in
            guard let raw else { return }
            let backend = Unmanaged<MpvPlaybackBackend>.fromOpaque(raw).takeUnretainedValue()
            audioWork.async { backend.readEvents() }
        }, Unmanaged.passUnretained(self).toOpaque())
        startTimer()
        logger.log(
            event: "pcm-output-armed",
            category: "playback",
            message: req.fileName,
            fields: [
                "rampMs": 8,
                "sourceRate": info.rate,
                "routeUID": verified.portUID,
                "loadSeq": req.loadSeq,
                "isCueTrack": req.isCueTrack,
            ]
        )
    }

    private func removeQueuedFromPlaylistLocked(closeUnusedToken: Bool) {
        if let mpv, let id = queuedID, let index = playlistIndex(of: id, mpv: mpv) {
            if Self.integer(mpv, "playlist-pos") != Int64(index) {
                _ = Self.command(mpv, ["playlist-remove", String(index)])
            }
        }
        fidelune_output_allow_gapless(0)
        if let mpv {
            Self.set(mpv, "gapless-audio", "no")
        }
        if closeUnusedToken {
            closeTokenIfNeeded(queuedRequest?.playbackToken)
        }
        queuedID = nil
        queuedSource = nil
        queuedSegmentStartSec = 0.0
        queuedSegmentEndSec = nil
        queuedRequest = nil
    }

    private func queueNextLocked() {
        guard let mpv, let source = activeSource, let nextReq = queuedRequest,
              !Self.isBlockedCarrier(nextReq),
              let candidate = Self.probe(nextReq),
              !Self.requiresDsdSafetyHold(candidate),
              Self.gaplessCompatible(source, candidate) else {
            fidelune_output_allow_gapless(0)
            if let mpv { Self.set(mpv, "gapless-audio", "no") }
            return
        }
        let range = Self.segmentRange(for: nextReq, info: candidate)
        let absStart = range.startSec + max(0.0, Double(nextReq.startPositionMs) / 1000.0)
        let count = Self.integer(mpv, "playlist-count") ?? 0
        var cmd = ["loadfile", nextReq.absolutePath, "append"]
        if let opts = Self.buildLoadfileOptions(startSec: absStart, endSec: range.endSec) {
            cmd.append(opts)
        }
        guard Self.command(mpv, cmd),
              let id = Self.integer(mpv, "playlist/\(count)/id") else {
            fidelune_output_allow_gapless(0)
            return
        }
        queuedSource = candidate
        queuedSegmentStartSec = range.startSec
        queuedSegmentEndSec = range.endSec
        queuedID = id
        Self.set(mpv, "gapless-audio", "yes")
        fidelune_output_allow_gapless(1)
    }

    private func quiesce() {
        guard isPlaying || starting else { return }
        if muteTicket != nil {
            _ = fidelune_output_request(Int32(FIDELUNE_MUTE))
            return
        }
        let ticket = fidelune_output_request(Int32(FIDELUNE_FADE_OUT))
        let deadline = DispatchTime.now() + .milliseconds(75)
        while fidelune_output_acknowledged(ticket) == 0 &&
            allowedEpoch == fidelune_output_route_epoch() &&
            DispatchTime.now() < deadline {
            Thread.sleep(forTimeInterval: 0.002)
        }
        let rendered = fidelune_output_acknowledged(ticket) != 0
        if rendered {
            let drain = session.adapter.outputLatency + session.adapter.ioBufferDuration
            Thread.sleep(forTimeInterval: max(0, min(0.25, drain)))
        }
        _ = fidelune_output_request(Int32(FIDELUNE_MUTE))
        logger.log(
            event: "pcm-transition-drain",
            category: "playback",
            message: "已静音",
            fields: [
                "rampMs": 8,
                "renderAck": rendered,
                "ioBufferMs": session.adapter.ioBufferDuration * 1000,
                "outputLatencyMs": session.adapter.outputLatency * 1000,
            ]
        )
    }

    private func closePlayer() {
        generation += 1
        timer?.cancel()
        timer = nil
        _ = fidelune_output_request(Int32(FIDELUNE_MUTE))
        fidelune_output_allow_gapless(0)
        if let mpv {
            mpv_set_wakeup_callback(mpv, nil, nil)
            mpv_terminate_destroy(mpv)
            self.mpv = nil
        }
        fidelune_output_allow_route(0)
        reusingPausedPlayer = false
        isPlaying = false
        starting = false
        advancing = false
        muteTicket = nil
        activeID = nil
        queuedID = nil
        queuedSource = nil
    }

    // MARK: - libmpv Event Loop

    func readEvents() {
        guard let mpv else { return }
        let activeGeneration = generation
        while generation == activeGeneration, let item = mpv_wait_event(mpv, 0)?.pointee {
            switch item.event_id {
            case MPV_EVENT_NONE:
                return

            case MPV_EVENT_START_FILE:
                guard let data = item.data?.assumingMemoryBound(to: mpv_event_start_file.self).pointee else {
                    continue
                }
                if data.playlist_entry_id == queuedID,
                   let queued = queuedRequest,
                   let info = queuedSource {
                    // Previous active track finished naturally into gapless next!
                    let prior = activeRequest
                    if prior != nil {
                        recordCompletionIfEligibleOnEofLocked()
                        closeTokenIfNeeded(prior?.playbackToken)
                    }
                    let fromSeq = prior?.loadSeq ?? 0
                    activeRequest = queued
                    activeSource = info
                    activeSegmentStartSec = queuedSegmentStartSec
                    activeSegmentEndSec = queuedSegmentEndSec
                    activeID = queuedID
                    queuedID = nil
                    queuedRequest = nil
                    queuedSource = nil
                    queuedSegmentStartSec = 0.0
                    queuedSegmentEndSec = nil
                    advancing = true
                    positionBeforeLoad = 0.0
                    currentPositionSeconds = 0.0
                    currentDurationSeconds = Self.segmentRange(for: queued, info: info).durationSec
                    if tokenStates[queued.playbackToken] == nil {
                        tokenStates[queued.playbackToken] = TokenFactState(loadSeq: queued.loadSeq, trackId: queued.trackId)
                    }
                    // Notify gapless transition once PLAYBACK_RESTART confirms below,
                    // recording fromSeq on the handoff path.
                    pendingGaplessFromSeq = fromSeq
                } else if activeID == nil {
                    activeID = data.playlist_entry_id
                }

            case MPV_EVENT_PLAYBACK_RESTART:
                guard let req = activeRequest, let info = activeSource, advancing else { continue }
                guard hasValidRoute else {
                    pauseForInvalidatedRoute()
                    return
                }
                guard !isPlaying || Self.string(mpv, "current-ao") == "audiounit" else {
                    _ = pause(immediate: true)
                    return
                }
                currentSignalPath = makeSignalPath(info)
                advancing = false
                let fromSeq = pendingGaplessFromSeq
                pendingGaplessFromSeq = 0
                logger.log(
                    event: "gapless-playlist-handoff",
                    category: "playback",
                    message: req.fileName,
                    fields: [
                        "fromSeq": fromSeq,
                        "toSeq": req.loadSeq,
                        "unexpectedSilenceSinceStart": fidelune_output_unexpected_silence_count() - lastSilenceCount,
                        "renderConfirmed": isPlaying,
                    ]
                )
                let seq = nextEventSeq()
                delegate?.backendDidAdvanceGaplessly(
                    eventSeq: seq,
                    fromSeq: fromSeq,
                    toSeq: req.loadSeq,
                    toToken: req.playbackToken,
                    toTrackId: req.trackId,
                    signalPath: currentSignalPath
                )
                if isPlaying {
                    recordRenderConfirmedLocked(for: req, signalPath: currentSignalPath)
                }

            case MPV_EVENT_END_FILE:
                guard let data = item.data?.assumingMemoryBound(to: mpv_event_end_file.self).pointee,
                      let req = activeRequest,
                      activeID == data.playlist_entry_id else {
                    continue
                }
                if data.reason == MPV_END_FILE_REASON_EOF {
                    guard hasValidRoute else {
                        pauseForInvalidatedRoute()
                        return
                    }
                    if queuedID != nil {
                        // Gapless handoff will emit START_FILE next.
                        continue
                    }
                    // Short-track and EOF completion check before tearing down.
                    recordCompletionIfEligibleOnEofLocked()
                    closePlayer()
                    guard hasValidRoute else {
                        engineState = .paused
                        emitStateChanged(.paused)
                        return
                    }
                    closeTokenIfNeeded(req.playbackToken)
                    engineState = .stopped
                    let endSeq = nextEventSeq()
                    delegate?.backendDidEndTrack(
                        eventSeq: endSeq,
                        loadSeq: req.loadSeq,
                        token: req.playbackToken,
                        trackId: req.trackId,
                        reason: "eof"
                    )
                } else if data.reason == MPV_END_FILE_REASON_ERROR {
                    let reason = String(cString: mpv_error_string(data.error))
                    failActive("mpv_decode", reason)
                } else if data.reason == MPV_END_FILE_REASON_REDIRECT {
                    failActive("mpv_redirect", "拒绝将曲目重定向为列表或其他文件。")
                }

            case MPV_EVENT_QUEUE_OVERFLOW:
                if activeRequest != nil {
                    failActive("mpv_event_overflow", "播放事件溢出，已停止该曲目。")
                }

            default:
                break
            }
        }
    }

    private var pendingGaplessFromSeq: Int64 = 0

    // MARK: - Periodic Timer (200 ms poll: render gate + ~250ms UI tick + ~1Hz 80% check + 5s/15s checkpoint)

    private func startTimer() {
        let timer = DispatchSource.makeTimerSource(queue: audioWork)
        timer.schedule(deadline: .now() + .milliseconds(200), repeating: .milliseconds(200), leeway: .milliseconds(20))
        timer.setEventHandler { [weak self] in self?.updateProgress() }
        self.timer = timer
        timer.resume()
    }

    private var hasValidRoute: Bool {
        allowedEpoch == fidelune_output_route_epoch() && routeUID == session.adapter.primaryOutputPortUID
    }

    private func pauseForInvalidatedRoute() {
        if isPlaying || starting {
            session.recordRouteSafetyPause(on: routeUID)
        }
        _ = pause(immediate: true)
    }

    func updateProgress() {
        guard let mpv, (isPlaying || starting), let req = activeRequest, let source = activeSource else { return }
        if fidelune_output_carrier_rejected() != 0 {
            failActive("dop_detected", "检测到预封装 DoP 的交替标记，已静音停止。")
            return
        }
        let profile = session.currentProfile()
        if !hasValidRoute {
            pauseForInvalidatedRoute()
            return
        }
        if muteTicket == nil && requireMatchedRate && profile.currentSessionSampleRateHz != requestedRate {
            let seconds = starting ? currentPositionSeconds : relativePosition(mpv)
            fidelune_output_allow_route(0)
            closePlayer()
            pauseRequiresRebuild = true
            currentPositionSeconds = seconds
            logger.log(
                event: "dac-unexpected-rate-drop",
                category: "dac",
                message: req.fileName,
                fields: ["expectedHz": requestedRate, "actualHz": profile.currentSessionSampleRateHz]
            )
            if rateRecoveryUsed {
                engineState = .protectedPause
                currentSignalPath = makeSignalPath(source)
                emitSignalPath(currentSignalPath)
                emitOutputMismatchProtected(reason: "dac_rate_mismatch")
                emitStateChanged(.protectedPause)
            } else {
                rateRecoveryUsed = true
                engineState = .paused
                emitStateChanged(.paused)
                openCurrent(at: seconds, forceActivation: true, keepRoute: true)
            }
            return
        }

        if starting {
            if DispatchTime.now() >= renderDeadline {
                logger.log(
                    event: "render-start-timeout",
                    category: "safety",
                    message: req.fileName,
                    fields: [
                        "waitingForMute": muteTicket != nil,
                        "routeUID": profile.portUID,
                        "requestedHz": requestedRate,
                        "aoHz": Self.integer(mpv, "audio-out-params/samplerate") ?? 0,
                        "sessionHz": profile.currentSessionSampleRateHz,
                    ]
                )
                if reusingPausedPlayer {
                    closePlayer()
                    pauseRequiresRebuild = true
                    openCurrent(at: currentPositionSeconds, forceActivation: true, keepRoute: true)
                } else {
                    _ = pause(immediate: true)
                }
                return
            }
            if let ticket = muteTicket {
                guard fidelune_output_acknowledged(ticket) != 0,
                      Self.string(mpv, "current-ao") == "audiounit" else {
                    return
                }
                let aoHz = Self.integer(mpv, "audio-out-params/samplerate")
                if requireMatchedRate {
                    guard aoHz == Int64(requestedRate) else { return }
                    let lock = session.negotiateSampleRate(targetHz: requestedRate, runningMuted: true)
                    guard hasValidRoute else { pauseForInvalidatedRoute(); return }
                    guard lock.matchedTarget else {
                        logger.log(
                            event: "output-locked-muted",
                            category: "safety",
                            message: req.fileName,
                            fields: lock.toDictionary()
                        )
                        _ = pause(immediate: true)
                        engineState = .protectedPause
                        emitOutputMismatchProtected(reason: "usb_rate_lock_failed")
                        emitStateChanged(.protectedPause)
                        return
                    }
                }
                guard hasValidRoute else { pauseForInvalidatedRoute(); return }
                guard !requireMatchedRate || Int(session.adapter.sampleRate.rounded()) == requestedRate else {
                    _ = pause(immediate: true)
                    engineState = .protectedPause
                    emitOutputMismatchProtected(reason: "usb_rate_mismatch")
                    emitStateChanged(.protectedPause)
                    return
                }
                fidelune_output_allow_route(allowedEpoch)
                fadeInTicket = fidelune_output_request(Int32(FIDELUNE_FADE_IN))
                muteTicket = nil
                guard Self.set(mpv, "pause", "no") else {
                    _ = pause(immediate: true)
                    return
                }
                renderDeadline = .now() + .seconds(3)
                logger.log(
                    event: "render-start-released",
                    category: "playback",
                    message: req.fileName,
                    fields: [
                        "aoHz": aoHz ?? 0,
                        "sessionHz": session.adapter.sampleRate,
                        "routeUID": profile.portUID,
                    ]
                )
                return
            }
            guard fidelune_output_acknowledged(fadeInTicket) != 0 else { return }
            reusingPausedPlayer = false
            starting = false
            isPlaying = true
            engineState = .playing
            currentSignalPath = makeSignalPath(source)
            renderDeadline = .now() + .seconds(3)
            lastUiTickTime = .now()
            lastCheckpointTime = .now()
            lastCompletionCheckTime = .now()
            logger.log(
                event: "render-start-confirmed",
                category: "playback",
                message: req.fileName,
                fields: [
                    "aoHz": Self.integer(mpv, "audio-out-params/samplerate") ?? 0,
                    "sessionHz": profile.currentSessionSampleRateHz,
                    "routeUID": profile.portUID,
                    "loadSeq": req.loadSeq,
                ]
            )
            recordRenderConfirmedLocked(for: req, signalPath: currentSignalPath)
            emitStateChanged(.playing)
        }

        guard isPlaying else { return }
        let blocks = fidelune_output_rendered_blocks()
        if blocks != renderedBlocks {
            renderedBlocks = blocks
            renderDeadline = .now() + .seconds(3)
        } else if DispatchTime.now() >= renderDeadline {
            logger.log(
                event: "render-stalled",
                category: "safety",
                message: req.fileName,
                fields: ["routeUID": profile.portUID, "sessionHz": profile.currentSessionSampleRateHz]
            )
            _ = pause(immediate: true)
            return
        }

        currentPositionSeconds = relativePosition(mpv)
        if activeSegmentEndSec == nil, let mpvDur = Self.double(mpv, "duration"), mpvDur > 0 {
            currentDurationSeconds = max(0.0, mpvDur - activeSegmentStartSec)
        }

        // ~1 Hz host-side 80% completion threshold check (works in background & lock-screen).
        checkCompletionThresholdLocked(forceImmediate: false)

        // 5 s foreground / 15 s background progress checkpoint when enabled.
        emitProgressCheckpointIfEnabled(force: false)

        let fresh = makeSignalPath(source)
        if fresh != currentSignalPath {
            currentSignalPath = fresh
            emitSignalPath(fresh)
        }

        // ~250 ms UI position tick ONLY when foreground screen is active.
        let now = DispatchTime.now()
        if foregroundActive && now >= lastUiTickTime + .milliseconds(240) {
            lastUiTickTime = now
            let seq = nextEventSeq()
            delegate?.backendDidUpdateUiPosition(
                eventSeq: seq,
                loadSeq: req.loadSeq,
                positionMs: ms(currentPositionSeconds),
                durationMs: ms(currentDurationSeconds)
            )
        }
    }

    // MARK: - Facts & Checkpoints

    private func recordRenderConfirmedLocked(for req: PlaybackTrackRequest, signalPath: SignalPathSnapshot) {
        var st = tokenStates[req.playbackToken] ?? TokenFactState(loadSeq: req.loadSeq, trackId: req.trackId)
        guard !st.rendered else { return }
        st.rendered = true
        tokenStates[req.playbackToken] = st

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)
        let record = PlaybackFactRecord(
            token: req.playbackToken,
            loadSeq: req.loadSeq,
            trackId: req.trackId,
            kind: .renderConfirmed,
            timestampMs: nowMs
        )
        unackedFacts[FactKey(token: req.playbackToken, kind: .renderConfirmed)] = record

        let seq = nextEventSeq()
        delegate?.backendDidConfirmRender(
            eventSeq: seq,
            loadSeq: req.loadSeq,
            token: req.playbackToken,
            trackId: req.trackId,
            startedAtMs: nowMs,
            signalPath: signalPath
        )
    }

    private func checkCompletionThresholdLocked(forceImmediate: Bool) {
        guard let req = activeRequest else { return }
        let now = DispatchTime.now()
        if !forceImmediate && now < lastCompletionCheckTime + .seconds(1) {
            return
        }
        lastCompletionCheckTime = now

        guard currentDurationSeconds > 0 else { return }
        let ratio = currentPositionSeconds / currentDurationSeconds
        guard ratio >= 0.80 else { return }
        recordCompletionFactLocked(for: req)
    }

    private func recordCompletionIfEligibleOnEofLocked() {
        guard let req = activeRequest else { return }
        // Reached natural EOF of segment/track -> definitely >= 80% (covers short tracks too).
        recordCompletionFactLocked(for: req)
    }

    private func recordCompletionFactLocked(for req: PlaybackTrackRequest) {
        var st = tokenStates[req.playbackToken] ?? TokenFactState(loadSeq: req.loadSeq, trackId: req.trackId)
        guard !st.completed80Pct else { return }
        st.completed80Pct = true
        tokenStates[req.playbackToken] = st

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)
        let record = PlaybackFactRecord(
            token: req.playbackToken,
            loadSeq: req.loadSeq,
            trackId: req.trackId,
            kind: .completion80Pct,
            timestampMs: nowMs
        )
        unackedFacts[FactKey(token: req.playbackToken, kind: .completion80Pct)] = record

        let seq = nextEventSeq()
        delegate?.backendDidReachCompletionThreshold(
            eventSeq: seq,
            loadSeq: req.loadSeq,
            token: req.playbackToken,
            trackId: req.trackId,
            reachedAtMs: nowMs
        )
    }

    private func closeTokenIfNeeded(_ token: String?) {
        guard let token, var st = tokenStates[token], !st.closed else { return }
        st.closed = true
        tokenStates[token] = st
        let seq = nextEventSeq()
        delegate?.backendDidCloseToken(
            eventSeq: seq,
            loadSeq: st.loadSeq,
            token: token,
            trackId: st.trackId,
            rendered: st.rendered,
            completed80Pct: st.completed80Pct
        )
        cleanupClosedTokenIfFullyAcked(token)
    }

    private func cleanupClosedTokenIfFullyAcked(_ token: String) {
        guard let st = tokenStates[token], st.closed else { return }
        let hasPending = unackedFacts.keys.contains { $0.token == token }
        if !hasPending {
            tokenStates.removeValue(forKey: token)
        }
    }

    private func emitProgressCheckpointIfEnabled(force: Bool) {
        guard resumeCheckpointEnabled, let req = activeRequest else { return }
        let now = DispatchTime.now()
        let intervalMs = Int(foregroundActive ? foregroundCheckpointIntervalMs : backgroundCheckpointIntervalMs)
        if !force && now < lastCheckpointTime + .milliseconds(intervalMs) {
            return
        }
        lastCheckpointTime = now
        let seq = nextEventSeq()
        delegate?.backendDidEmitProgressCheckpoint(
            eventSeq: seq,
            loadSeq: req.loadSeq,
            token: req.playbackToken,
            trackId: req.trackId,
            positionMs: ms(currentPositionSeconds)
        )
    }

    // MARK: - Helpers

    private func nextEventSeq() -> Int64 {
        eventSeq += 1
        return eventSeq
    }

    private func emitStateChanged(_ state: PlaybackEngineState) {
        let seq = nextEventSeq()
        delegate?.backendDidChangePlaybackState(
            eventSeq: seq,
            loadSeq: activeRequest?.loadSeq ?? 0,
            state: state,
            positionMs: ms(currentPositionSeconds),
            durationMs: ms(currentDurationSeconds)
        )
    }

    private func emitSignalPath(_ path: SignalPathSnapshot) {
        let seq = nextEventSeq()
        delegate?.backendDidUpdateSignalPath(eventSeq: seq, signalPath: path)
    }

    private func emitOutputMismatchProtected(reason: String) {
        let seq = nextEventSeq()
        delegate?.backendDidProtectOutputMismatch(
            eventSeq: seq,
            loadSeq: activeRequest?.loadSeq ?? 0,
            signalPath: currentSignalPath,
            reason: reason
        )
    }

    private func makeBoundarySnapshot(cancelledTargetMatch: Bool) -> PlaybackBoundarySnapshot {
        let activeTok = activeRequest?.playbackToken
        let activeState = activeTok.flatMap { tokenStates[$0] }
        let muted = !isPlaying || muteTicket != nil || allowedEpoch != fidelune_output_route_epoch()
        return PlaybackBoundarySnapshot(
            eventSeq: eventSeq,
            state: engineState,
            activeSeq: activeRequest?.loadSeq ?? 0,
            activeToken: activeTok,
            activeTrackId: activeRequest?.trackId,
            activeContextPosition: activeRequest?.contextPosition,
            queuedSeq: queuedRequest?.loadSeq,
            queuedToken: queuedRequest?.playbackToken,
            queuedTrackId: queuedRequest?.trackId,
            positionMs: ms(currentPositionSeconds),
            durationMs: ms(currentDurationSeconds),
            isMuted: muted,
            activeRenderConfirmed: activeState?.rendered ?? false,
            activeCompleted80Pct: activeState?.completed80Pct ?? false,
            cancelledTargetMatch: cancelledTargetMatch,
            route: session.currentProfile(),
            signalPath: currentSignalPath,
            unackedFacts: Array(unackedFacts.values).sorted { $0.timestampMs < $1.timestampMs }
        )
    }

    private func makeSignalPath(_ info: FideluneTrackInfo) -> SignalPathSnapshot {
        let profile = session.currentProfile()
        let rate = mpv.flatMap { Self.integer($0, "audio-out-params/samplerate") }.map(Int.init) ?? 0
        let channels = mpv.flatMap { Self.integer($0, "audio-out-params/channel-count") }.map(Int.init) ?? 0
        let format = mpv.flatMap { Self.string($0, "audio-out-params/format") } ?? "-"
        let rateDiffers = rate > 0 && profile.currentSessionSampleRateHz != rate
        let transitioning = isPlaying && fidelune_output_acknowledged(fadeInTicket) == 0
        let sourceCodec = withUnsafeBytes(of: info.codec) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let summary: String
        if rate == 0 { summary = "已暂停。请核对音频路由及采样率，再继续。" }
        else if info.dsd != 0 { summary = "DSD 解码为 PCM · DoP 禁用" }
        else if rateDiffers { summary = "引擎与 iOS 设备采样率不同" }
        else if transitioning { summary = "播放过渡中" }
        else { summary = "引擎与会话采样率一致" }
        let silenceCount = fidelune_output_unexpected_silence_count() - lastSilenceCount
        return SignalPathSnapshot(
            sourceCodec: sourceCodec,
            sourceSampleRateHz: Int(info.rate),
            sourceValidBits: info.dsd != 0 ? 1 : Int(info.bits),
            sourceChannels: Int(info.channels),
            sourceIsDsd: info.dsd != 0,
            sourceDsdRateHz: info.dsd != 0 ? Int(info.rate) * 8 : 0,
            enginePipelineMode: "libmpv · AudioUnit",
            engineOutputSampleRateHz: rate,
            engineOutputChannels: channels,
            engineFloatPrecision: format,
            engineVolumeGain: transitioning ? nil : (rate > 0 ? 1.0 : nil),
            mixerFlags: "同规格预排队欠载检查：\(silenceCount)",
            gaplessNextTrackQueued: queuedID != nil,
            gaplessNextTrackName: queuedID != nil ? queuedRequest?.fileName : nil,
            sessionCategory: session.adapter.category.rawValue,
            sessionMode: session.adapter.mode.rawValue,
            sessionRequestedRateHz: requestedRate,
            sessionActualRateHz: profile.currentSessionSampleRateHz,
            routeKind: profile.routeKind,
            routeName: profile.deviceName,
            outputVolume: profile.outputVolume,
            resampledBySystem: rateDiffers,
            bitPerfectCandidate: false,
            dopActive: false,
            hardwareDisplayUnverifiedNote: "DAC 面板可核对采样率或模式。实际数字样值需要独立采集。",
            statusSummary: summary
        )
    }

    private func relativePosition(_ mpv: OpaquePointer) -> Double {
        guard let raw = Self.double(mpv, "time-pos") else {
            return positionBeforeLoad
        }
        let rel = raw - activeSegmentStartSec
        return clampRelativePosition(rel, duration: currentDurationSeconds)
    }

    private func clampRelativePosition(_ sec: Double, duration: Double) -> Double {
        guard sec.isFinite else { return 0.0 }
        let clampedLow = max(0.0, sec)
        if duration > 0 {
            return min(clampedLow, duration)
        }
        return clampedLow
    }

    private func ms(_ seconds: Double) -> Int64 {
        guard seconds.isFinite else { return 0 }
        return max(0, Int64((seconds * 1000.0).rounded()))
    }

    private func playlistIndex(of id: Int64, mpv: OpaquePointer) -> Int? {
        let count = Int(Self.integer(mpv, "playlist-count") ?? 0)
        return (0..<count).first { Self.integer(mpv, "playlist/\($0)/id") == id }
    }

    private func failActive(_ code: String, _ message: String) {
        let failed = activeRequest
        let queuedTok = queuedRequest?.playbackToken
        closePlayer()
        currentSignalPath = .idle
        engineState = .error
        closeTokenIfNeeded(failed?.playbackToken)
        closeTokenIfNeeded(queuedTok)
        queuedRequest = nil
        if let failed {
            let seq = nextEventSeq()
            delegate?.backendDidFailTrack(
                eventSeq: seq,
                loadSeq: failed.loadSeq,
                token: failed.playbackToken,
                trackId: failed.trackId,
                code: code,
                detail: message
            )
            emitStateChanged(.error)
        }
    }

    // MARK: - Static Utilities (CUE Range, Probe, Safety Holds, libmpv C wrappers)

    static func segmentRange(for request: PlaybackTrackRequest, info: FideluneTrackInfo) -> (startSec: Double, endSec: Double?, durationSec: Double) {
        let rate = Double(info.rate)
        let startSec = (request.startFrame > 0 && rate > 0) ? (Double(request.startFrame) / rate) : 0.0
        let endSec: Double?
        if let ef = request.endFrame, ef > request.startFrame, rate > 0 {
            endSec = Double(ef) / rate
        } else {
            endSec = nil
        }
        let total = max(0.0, info.duration)
        let effectiveEnd = endSec ?? total
        let durationSec = max(0.0, effectiveEnd - startSec)
        return (startSec, endSec, durationSec)
    }

    static func buildLoadfileOptions(startSec: Double, endSec: Double?) -> String? {
        var parts: [String] = []
        let posix = Locale(identifier: "en_US_POSIX")
        if startSec > 0.0 {
            parts.append("start=" + String(format: "%.9f", locale: posix, startSec))
        }
        if let endSec, endSec > 0.0 {
            parts.append("end=" + String(format: "%.9f", locale: posix, endSec))
        }
        return parts.isEmpty ? nil : parts.joined(separator: ",")
    }

    static func isBlockedCarrier(_ req: PlaybackTrackRequest) -> Bool {
        req.isPrePackagedDopWav || (req.fileName.lowercased().contains("dop") &&
            ["wav", "wave", "aif", "aiff"].contains(URL(fileURLWithPath: req.fileName).pathExtension.lowercased()))
    }

    static func isDsd(_ req: PlaybackTrackRequest) -> Bool {
        ["dsf", "dff"].contains(URL(fileURLWithPath: req.fileName).pathExtension.lowercased())
    }

    static func probe(_ req: PlaybackTrackRequest) -> FideluneTrackInfo? {
        guard req.absolutePath.hasPrefix("/"), !isBlockedCarrier(req) else { return nil }
        var info = FideluneTrackInfo()
        return fidelune_probe_track(req.absolutePath, &info) == 0 ? info : nil
    }

    static func requiresDsdSafetyHold(_ info: FideluneTrackInfo) -> Bool {
        // FFmpeg reports DSD byte rate per channel.
        info.dsd != 0 && (info.rate == 2_822_400 / 8 || info.rate == 3_072_000 / 8)
    }

    static func gaplessCompatible(_ a: FideluneTrackInfo, _ b: FideluneTrackInfo) -> Bool {
        a.dsd == 0 && b.dsd == 0 && a.rate == b.rate &&
            a.channels == b.channels && a.layout != 0 && a.layout == b.layout &&
            a.bits == b.bits && a.floating == b.floating
    }

    @discardableResult
    static func makePlayer(options: [String: String], body: (OpaquePointer) -> Void) -> Bool {
        guard let player = mpv_create() else { return false }
        let base = [
            "config": "no", "idle": "yes", "video": "no", "audio-file-auto": "no",
            "load-unsafe-playlists": "no", "demuxer": "lavf", "audio-display": "no", "audio-buffer": "0.25",
            "replaygain": "no", "volume": "100", "audio-spdif": "", "hr-seek": "yes",
        ]
        for (name, value) in base.merging(options, uniquingKeysWith: { _, value in value }) {
            if mpv_set_option_string(player, name, value) < 0 {
                NSLog("FIDELUNE_LIBMPV cannot set libmpv option %@", name)
                mpv_terminate_destroy(player)
                return false
            }
        }
        guard mpv_initialize(player) >= 0 else {
            mpv_terminate_destroy(player)
            return false
        }
        body(player)
        return true
    }

    @discardableResult
    static func command(_ player: OpaquePointer, _ arguments: [String]) -> Bool {
        let words = arguments.map { strdup($0) }
        defer { words.forEach { free($0) } }
        var pointers = words.map { $0.map { UnsafePointer($0) } }
        pointers.append(nil)
        return pointers.withUnsafeMutableBufferPointer { mpv_command(player, $0.baseAddress) >= 0 }
    }

    @discardableResult
    static func set(_ player: OpaquePointer, _ name: String, _ value: String) -> Bool {
        mpv_set_property_string(player, name, value) >= 0
    }

    static func string(_ player: OpaquePointer, _ name: String) -> String? {
        guard let value = mpv_get_property_string(player, name) else { return nil }
        defer { mpv_free(value) }
        return String(cString: value)
    }

    static func integer(_ player: OpaquePointer, _ name: String) -> Int64? {
        var value: Int64 = 0
        return mpv_get_property(player, name, MPV_FORMAT_INT64, &value) >= 0 ? value : nil
    }

    static func double(_ player: OpaquePointer, _ name: String) -> Double? {
        var value: Double = 0
        return mpv_get_property(player, name, MPV_FORMAT_DOUBLE, &value) >= 0 && value.isFinite ? value : nil
    }
}
