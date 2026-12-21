import Foundation

/// Pigeon bridge service implementing `PlaybackHostApi` and emitting `PlaybackEventFlutterApi` events.
/// All playback control mutations execute serially on `audioWork`, while Pigeon replies and FlutterApi
/// callbacks dispatch cleanly onto the main thread.
final class PlaybackBridgeService: NSObject, PlaybackHostApi, AudioPlaybackBackendDelegate, DacSessionManagerDelegate, RemoteCommandDelegate {
    private let layout: SandboxLayoutManager
    private let sessionManager: DacSessionManager
    private let backend: MpvPlaybackBackend
    private let nowPlaying: NowPlayingAndRemoteController
    private let eventApi: PlaybackEventFlutterApi
    private let logger: DiagnosticsSink
    private var localEventSeqOffset: Int64 = 0

    init(
        layout: SandboxLayoutManager,
        eventApi: PlaybackEventFlutterApi,
        sessionManager: DacSessionManager = DacSessionManager(),
        logger: DiagnosticsSink = DiagnosticsLogger.shared
    ) {
        self.layout = layout
        self.eventApi = eventApi
        self.sessionManager = sessionManager
        self.logger = logger
        self.backend = MpvPlaybackBackend(sessionManager: sessionManager, logger: logger)
        self.nowPlaying = NowPlayingAndRemoteController(logger: logger)
        super.init()

        self.sessionManager.delegate = self
        self.backend.delegate = self
        self.nowPlaying.delegate = self

        audioWork.async { [weak self] in
            _ = self?.backend.initialize()
        }
        self.nowPlaying.registerRemoteCommands()
    }

    func setForegroundActive(_ active: Bool) {
        audioWork.async { [weak self] in
            self?.backend.setForegroundActive(active)
        }
    }

    func flushCheckpointForBackground() {
        audioWork.async { [weak self] in
            self?.backend.flushCheckpointNow()
        }
    }

    // MARK: - PlaybackHostApi

    func loadTrack(request: PlayRequest, completion: @escaping (Result<PlaybackSnapshot, Error>) -> Void) {
        audioWork.async { [weak self] in
            guard let self else { return }
            do {
                let trackReq = try self.validateAndConvert(request)
                let boundary = self.backend.loadTrack(trackReq, autoPlay: true)
                let snap = self.toPigeonSnapshot(boundary)
                DispatchQueue.main.async { completion(.success(snap)) }
            } catch {
                let errCode = self.mapErrorCode(error)
                let snap = self.toPigeonSnapshot(self.backend.snapshot())
                self.emitControlEvent(
                    PlaybackControlEvent(
                        eventSeq: snap.eventSeq + self.nextLocalEventOffset(),
                        eventType: "playbackError",
                        loadSeq: request.loadSeq,
                        token: request.playbackToken,
                        trackId: request.trackId,
                        errorCode: errCode,
                        errorDetail: error.localizedDescription
                    )
                )
                DispatchQueue.main.async { completion(.success(snap)) }
            }
        }
    }

    func enqueueGaplessNext(request: PlayRequest, completion: @escaping (Result<PlaybackSnapshot, Error>) -> Void) {
        audioWork.async { [weak self] in
            guard let self else { return }
            do {
                let trackReq = try self.validateAndConvert(request)
                let boundary = self.backend.enqueueGaplessNext(trackReq)
                let snap = self.toPigeonSnapshot(boundary)
                DispatchQueue.main.async { completion(.success(snap)) }
            } catch {
                let snap = self.toPigeonSnapshot(self.backend.snapshot())
                DispatchQueue.main.async { completion(.success(snap)) }
            }
        }
    }

    func clearGaplessNext(
        requestId: String,
        expectedToken: String,
        completion: @escaping (Result<PlaybackSnapshot, Error>) -> Void
    ) {
        audioWork.async { [weak self] in
            guard let self else { return }
            let tokenFilter: String? = expectedToken.isEmpty ? nil : expectedToken
            let boundary = self.backend.clearGaplessNext(expectedToken: tokenFilter)
            let snap = self.toPigeonSnapshot(boundary)
            DispatchQueue.main.async { completion(.success(snap)) }
        }
    }

    func play(requestId: String, completion: @escaping (Result<PlaybackSnapshot, Error>) -> Void) {
        audioWork.async { [weak self] in
            guard let self else { return }
            let boundary = self.backend.play(expectedRouteUID: nil)
            let snap = self.toPigeonSnapshot(boundary)
            DispatchQueue.main.async { completion(.success(snap)) }
        }
    }

    func pause(requestId: String, completion: @escaping (Result<PlaybackSnapshot, Error>) -> Void) {
        audioWork.async { [weak self] in
            guard let self else { return }
            self.sessionManager.markUserCommandDuringInterruption()
            let boundary = self.backend.pause(immediate: false)
            let snap = self.toPigeonSnapshot(boundary)
            DispatchQueue.main.async { completion(.success(snap)) }
        }
    }

    func seek(
        requestId: String,
        positionMs: Int64,
        completion: @escaping (Result<PlaybackSnapshot, Error>) -> Void
    ) {
        audioWork.async { [weak self] in
            guard let self else { return }
            let boundary = self.backend.seek(toPositionMs: positionMs)
            let snap = self.toPigeonSnapshot(boundary)
            DispatchQueue.main.async { completion(.success(snap)) }
        }
    }

    func stop(
        requestId: String,
        expectedSeq: Int64?,
        expectedToken: String?,
        completion: @escaping (Result<PlaybackSnapshot, Error>) -> Void
    ) {
        audioWork.async { [weak self] in
            guard let self else { return }
            self.sessionManager.markUserCommandDuringInterruption()
            let boundary = self.backend.stop(
                expectedSeq: expectedSeq,
                expectedToken: expectedToken,
                reason: "user_or_ban_stop"
            )
            if boundary.cancelledTargetMatch {
                self.nowPlaying.clearNowPlaying()
            }
            let snap = self.toPigeonSnapshot(boundary)
            DispatchQueue.main.async { completion(.success(snap)) }
        }
    }

    func setOutputPolicy(
        internalPolicyJson: String,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        audioWork.async { [weak self] in
            guard let self else { return }
            if let data = internalPolicyJson.data(using: .utf8),
               let parsed = try? JSONDecoder().decode(OutputPolicyConfig.self, from: data) {
                self.backend.setOutputPolicy(parsed)
            }
            DispatchQueue.main.async { completion(.success(())) }
        }
    }

    func setResumeCheckpointConfig(
        enabled: Bool,
        foregroundIntervalMs: Int64,
        backgroundIntervalMs: Int64,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        audioWork.async { [weak self] in
            self?.backend.setResumeCheckpointConfig(
                enabled: enabled,
                foregroundIntervalMs: foregroundIntervalMs,
                backgroundIntervalMs: backgroundIntervalMs
            )
            DispatchQueue.main.async { completion(.success(())) }
        }
    }

    func updateNowPlayingMeta(
        meta: NowPlayingMeta,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        let resolvedArtworkPath: String?
        if let cacheRel = meta.artworkCachePath, !cacheRel.isEmpty {
            if cacheRel.hasPrefix("/") {
                resolvedArtworkPath = cacheRel
            } else {
                resolvedArtworkPath = layout.artworkCacheURL.appendingPathComponent(cacheRel).path
            }
        } else {
            resolvedArtworkPath = nil
        }
        let nativeMeta = NowPlayingMetadata(
            trackId: meta.trackId,
            title: meta.title,
            artist: meta.artist,
            album: meta.album,
            artworkFilePath: resolvedArtworkPath,
            durationMs: meta.durationMs,
            positionMs: meta.positionMs,
            isPlaying: meta.isPlaying,
            canSkipNext: meta.canSkipNext,
            canSkipPrev: meta.canSkipPrev,
            routeSummary: nil
        )
        nowPlaying.updateNowPlayingMeta(nativeMeta, force: false)
        DispatchQueue.main.async { completion(.success(())) }
    }

    func presentSystemOutputPicker(completion: @escaping (Result<Void, Error>) -> Void) {
        SystemOutputRoutePicker.present()
        DispatchQueue.main.async { completion(.success(())) }
    }

    func getPlaybackSnapshot(completion: @escaping (Result<PlaybackSnapshot, Error>) -> Void) {
        audioWork.async { [weak self] in
            guard let self else { return }
            let snap = self.toPigeonSnapshot(self.backend.snapshot())
            DispatchQueue.main.async { completion(.success(snap)) }
        }
    }

    func ackFact(
        token: String,
        kind: PlaybackFactKind,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        audioWork.async { [weak self] in
            guard let self else { return }
            switch kind {
            case .renderConfirmed:
                self.backend.ackFact(token: token, kind: .renderConfirmed)
            case .completion80Reached:
                self.backend.ackFact(token: token, kind: .completion80Pct)
            case .tokenClosed:
                break
            }
            DispatchQueue.main.async { completion(.success(())) }
        }
    }

    // MARK: - AudioPlaybackBackendDelegate

    func backendDidConfirmRender(
        eventSeq: Int64,
        loadSeq: Int64,
        token: String,
        trackId: String,
        startedAtMs: Int64,
        signalPath: SignalPathSnapshot
    ) {
        emitFactEvent(
            PlaybackFactEvent(
                eventSeq: eventSeq,
                kind: .renderConfirmed,
                loadSeq: loadSeq,
                token: token,
                trackId: trackId,
                occurredAtMs: startedAtMs,
                finalRendered: true,
                finalCompleted80: nil
            )
        )
    }

    func backendDidReachCompletionThreshold(
        eventSeq: Int64,
        loadSeq: Int64,
        token: String,
        trackId: String,
        reachedAtMs: Int64
    ) {
        emitFactEvent(
            PlaybackFactEvent(
                eventSeq: eventSeq,
                kind: .completion80Reached,
                loadSeq: loadSeq,
                token: token,
                trackId: trackId,
                occurredAtMs: reachedAtMs,
                finalRendered: nil,
                finalCompleted80: true
            )
        )
    }

    func backendDidCloseToken(
        eventSeq: Int64,
        loadSeq: Int64,
        token: String,
        trackId: String,
        rendered: Bool,
        completed80Pct: Bool
    ) {
        emitFactEvent(
            PlaybackFactEvent(
                eventSeq: eventSeq,
                kind: .tokenClosed,
                loadSeq: loadSeq,
                token: token,
                trackId: trackId,
                occurredAtMs: Int64(Date().timeIntervalSince1970 * 1000.0),
                finalRendered: rendered,
                finalCompleted80: completed80Pct
            )
        )
    }

    func backendDidAdvanceGaplessly(
        eventSeq: Int64,
        fromSeq: Int64,
        toSeq: Int64,
        toToken: String,
        toTrackId: String,
        signalPath: SignalPathSnapshot
    ) {
        emitControlEvent(
            PlaybackControlEvent(
                eventSeq: eventSeq,
                eventType: "gaplessTransitioned",
                loadSeq: toSeq,
                token: toToken,
                trackId: toTrackId,
                fromSeq: fromSeq,
                toSeq: toSeq,
                toToken: toToken
            )
        )
    }

    func backendDidEndTrack(
        eventSeq: Int64,
        loadSeq: Int64,
        token: String,
        trackId: String,
        reason: String
    ) {
        emitControlEvent(
            PlaybackControlEvent(
                eventSeq: eventSeq,
                eventType: "trackEnded",
                loadSeq: loadSeq,
                token: token,
                trackId: trackId,
                reason: reason
            )
        )
    }

    func backendDidChangePlaybackState(
        eventSeq: Int64,
        loadSeq: Int64,
        state: PlaybackEngineState,
        positionMs: Int64,
        durationMs: Int64
    ) {
        emitControlEvent(
            PlaybackControlEvent(
                eventSeq: eventSeq,
                eventType: "playbackStateChanged",
                loadSeq: loadSeq,
                positionMs: positionMs,
                durationMs: durationMs,
                state: toPigeonState(state)
            )
        )
    }

    func backendDidUpdateUiPosition(
        eventSeq: Int64,
        loadSeq: Int64,
        positionMs: Int64,
        durationMs: Int64
    ) {
        emitControlEvent(
            PlaybackControlEvent(
                eventSeq: eventSeq,
                eventType: "uiPositionTick",
                loadSeq: loadSeq,
                positionMs: positionMs,
                durationMs: durationMs
            )
        )
    }

    func backendDidEmitProgressCheckpoint(
        eventSeq: Int64,
        loadSeq: Int64,
        token: String,
        trackId: String,
        positionMs: Int64
    ) {
        emitControlEvent(
            PlaybackControlEvent(
                eventSeq: eventSeq,
                eventType: "progressCheckpoint",
                loadSeq: loadSeq,
                token: token,
                trackId: trackId,
                positionMs: positionMs
            )
        )
    }

    func backendDidProtectOutputMismatch(
        eventSeq: Int64,
        loadSeq: Int64,
        signalPath: SignalPathSnapshot,
        reason: String
    ) {
        let routeInfo = toPigeonRoute(sessionManager.currentProfile())
        emitControlEvent(
            PlaybackControlEvent(
                eventSeq: eventSeq,
                eventType: "outputMismatchProtected",
                loadSeq: loadSeq,
                state: .mismatchProtected,
                reason: reason,
                errorCode: .outputMismatch,
                errorDetail: signalPath.statusSummary,
                route: routeInfo
            )
        )
    }

    func backendDidFailTrack(
        eventSeq: Int64,
        loadSeq: Int64,
        token: String,
        trackId: String,
        code: String,
        detail: String
    ) {
        let mappedCode: PlatformErrorCode
        switch code {
        case "dop_disabled", "dop_detected", "dsd64_unverified":
            mappedCode = .unsupportedFormat
        case "decode_probe", "mpv_decode":
            mappedCode = .corruptFormat
        default:
            mappedCode = .ioError
        }
        emitControlEvent(
            PlaybackControlEvent(
                eventSeq: eventSeq,
                eventType: "playbackError",
                loadSeq: loadSeq,
                token: token,
                trackId: trackId,
                state: .error,
                reason: code,
                errorCode: mappedCode,
                errorDetail: detail
            )
        )
    }

    func backendDidUpdateRoute(eventSeq: Int64, profile: DacCapabilityProfile) {
        emitControlEvent(
            PlaybackControlEvent(
                eventSeq: eventSeq,
                eventType: "routeChanged",
                route: toPigeonRoute(profile)
            )
        )
    }

    func backendDidUpdateSignalPath(eventSeq: Int64, signalPath: SignalPathSnapshot) {
        // Reflected in route/state snapshots; no extra chatty event needed unless route changed.
    }

    // MARK: - DacSessionManagerDelegate (always invoked on audioWork)

    func sessionDidUpdateProfile(_ profile: DacCapabilityProfile) {
        let snap = backend.snapshot()
        emitControlEvent(
            PlaybackControlEvent(
                eventSeq: snap.eventSeq + nextLocalEventOffset(),
                eventType: "routeChanged",
                route: toPigeonRoute(profile)
            )
        )
    }

    func sessionDidRequestPauseForRouteRemoval(route: OutputRouteKind) {
        _ = backend.pause(immediate: true)
    }

    func sessionDidBeginInterruption(wasPlaying: Bool) {
        if wasPlaying {
            _ = backend.pause(immediate: true)
        }
    }

    func sessionShouldResumeAfterInterruption(on routeUID: String) {
        _ = backend.play(expectedRouteUID: routeUID)
    }

    func sessionDidObserveMediaServicesLost() {
        _ = backend.pause(immediate: true)
    }

    func sessionDidObserveMediaServicesReset() {
        _ = backend.pause(immediate: true)
    }

    // MARK: - RemoteCommandDelegate (invoked on main thread)

    func remoteDidReceiveCommand(_ command: RemoteControlCommandKind, seekPositionMs: Int64?) {
        let mapped: RemoteCommandKind
        switch command {
        case .play: mapped = .play
        case .pause: mapped = .pause
        case .togglePlayPause: mapped = .togglePlayPause
        case .nextTrack: mapped = .nextTrack
        case .previousTrack: mapped = .previousTrack
        case .seek: mapped = .changePlaybackPosition
        }
        audioWork.async { [weak self] in
            guard let self else { return }
            let snap = self.backend.snapshot()
            self.emitControlEvent(
                PlaybackControlEvent(
                    eventSeq: snap.eventSeq + self.nextLocalEventOffset(),
                    eventType: "remoteCommand",
                    loadSeq: snap.activeSeq > 0 ? snap.activeSeq : nil,
                    positionMs: seekPositionMs,
                    remoteCommand: mapped
                )
            )
        }
    }

    // MARK: - Request Validation & Mapping

    private func validateAndConvert(_ req: PlayRequest) throws -> PlaybackTrackRequest {
        let safe = try SafeRelativePath(req.relativePath)
        let url = try safe.resolveURL(under: layout.musicRootURL, requireExisting: true)

        let vals = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey])
        guard vals.isRegularFile == true else {
            throw SafePathError.notRegularFile(req.relativePath)
        }
        let actualSize = Int64(vals.fileSize ?? 0)
        if req.expectedFileSize > 0 && actualSize != req.expectedFileSize {
            throw NSError(
                domain: "FidelunePlayback",
                code: 409,
                userInfo: [NSLocalizedDescriptionKey: "File size changed before playback (\(actualSize) != \(req.expectedFileSize))"]
            )
        }
        return PlaybackTrackRequest(
            requestId: req.requestId,
            loadSeq: req.loadSeq,
            playbackToken: req.playbackToken,
            trackId: req.trackId,
            contextPosition: Int(req.contextPosition),
            relativePath: safe.normalizedPath,
            absolutePath: url.path,
            expectedFileSizeBytes: req.expectedFileSize,
            expectedMtimeNs: req.expectedMtimeNs,
            expectedSampleRateHz: Int(req.sampleRate),
            isCueTrack: req.isCueTrack,
            startFrame: req.startFrame,
            endFrame: req.endFrame,
            startPositionMs: req.initialPositionMs
        )
    }

    private func nextLocalEventOffset() -> Int64 {
        localEventSeqOffset += 1
        return localEventSeqOffset
    }

    private func emitControlEvent(_ event: PlaybackControlEvent) {
        DispatchQueue.main.async { [weak self] in
            self?.eventApi.onControlEvent(event: event) { _ in }
        }
    }

    private func emitFactEvent(_ event: PlaybackFactEvent) {
        DispatchQueue.main.async { [weak self] in
            self?.eventApi.onFactEvent(event: event) { _ in }
        }
    }

    private func toPigeonState(_ state: PlaybackEngineState) -> PlaybackStateCode {
        switch state {
        case .idle: return .idle
        case .loading: return .loading
        case .playing: return .playing
        case .paused: return .paused
        case .protectedPause: return .mismatchProtected
        case .stopped: return .stopped
        case .error: return .error
        }
    }

    private func toPigeonRoute(_ profile: DacCapabilityProfile) -> OutputRouteInfo {
        let kind: OutputRouteKindCode
        switch profile.routeKind {
        case .speaker: kind = .builtInSpeaker
        case .receiver: kind = .builtInReceiver
        case .wiredHeadphones: kind = .wiredHeadphones
        case .usbAudio: kind = .usbDac
        case .bluetoothA2dp, .bluetoothLe: kind = .bluetoothA2dp
        case .bluetoothHfp: kind = .bluetoothHfp
        case .airPlay: kind = .airPlay
        case .hdmi: kind = .hdmi
        case .lineOut: kind = .other
        case .unknown: kind = .unknown
        }
        let isBt = profile.routeKind == .bluetoothA2dp ||
            profile.routeKind == .bluetoothLe ||
            profile.routeKind == .bluetoothHfp
        return OutputRouteInfo(
            routeKind: kind,
            deviceName: profile.deviceName,
            sessionRouteKey: profile.portUID.isEmpty ? "route:unknown" : "route:\(profile.portUID)",
            hardwareSampleRate: Int64(profile.currentSessionSampleRateHz),
            sessionSampleRate: Int64(profile.currentSessionSampleRateHz),
            isUsbDac: profile.isUsbDac,
            isBluetooth: isBt,
            isAvailable: !profile.portUID.isEmpty
        )
    }

    private func toPigeonSnapshot(_ b: PlaybackBoundarySnapshot) -> PlaybackSnapshot {
        PlaybackSnapshot(
            eventSeq: b.eventSeq,
            activeLoadSeq: b.activeSeq > 0 ? b.activeSeq : nil,
            activeToken: b.activeToken,
            activeTrackId: b.activeTrackId,
            queuedLoadSeq: b.queuedSeq,
            queuedToken: b.queuedToken,
            queuedTrackId: b.queuedTrackId,
            state: toPigeonState(b.state),
            positionMs: b.positionMs,
            durationMs: b.durationMs,
            isMuted: b.isMuted,
            renderConfirmedForActive: b.activeRenderConfirmed,
            completed80ForActive: b.activeCompleted80Pct,
            route: toPigeonRoute(b.route)
        )
    }

    private func mapErrorCode(_ error: Error) -> PlatformErrorCode {
        if error is SafePathError { return .invalidPath }
        let ns = error as NSError
        if ns.domain == "FidelunePlayback" && ns.code == 409 { return .versionMismatch }
        if ns.domain == NSCocoaErrorDomain && ns.code == NSFileReadNoSuchFileError { return .notFound }
        return .ioError
    }
}
