import AVFoundation
import Foundation
import Mpv

final class MpvPlaybackBackend: AudioPlaybackBackend {
    weak var delegate: AudioPlaybackBackendDelegate?
    private(set) var isPlaying = false
    var isStarting: Bool { starting }
    private(set) var currentPositionSeconds = 0.0
    private(set) var currentDurationSeconds = 0.0
    private(set) var currentSignalPath = SignalPathSnapshot.idle

    private let session: DacSessionManager
    private let logger: DiagnosticsSink
    private var mpv: OpaquePointer?
    private var generation = 0
    private var timer: DispatchSourceTimer?
    private var track: TrackSpec?
    private var source: FideluneTrackInfo?
    private var nextTrack: TrackSpec?
    private var nextSource: FideluneTrackInfo?
    private var queuedID: Int64?
    private var activeID: Int64?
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

    init(sessionManager: DacSessionManager, logger: DiagnosticsSink) {
        session = sessionManager
        self.logger = logger
    }

    func initialize() -> Bool {
        session.observe()
        return Self.makePlayer(options: ["ao": "audiounit", "audio-stream-silence": "yes"]) {
            mpv_terminate_destroy($0)
        }
    }

    func startPlayback(track: TrackSpec, nextCompatibleTrack: TrackSpec?, startPositionSeconds: Double, dsdMode: DsdOutputMode) {
        quiesce()
        closePlayer()
        self.track = track
        source = nil
        currentSignalPath = .idle
        currentDurationSeconds = 0
        currentPositionSeconds = startPositionSeconds.isFinite ? max(0, startPositionSeconds) : 0
        nextTrack = nextCompatibleTrack
        rateRecoveryUsed = false
        pauseRequiresRebuild = true

        // Never load a requested carrier into an mpv playlist, even on a USB route.
        if Self.isBlockedCarrier(track) || (dsdMode == .dop && Self.isDsd(track)) {
            fail(track, "dop_disabled", "本版本禁止 DoP 输出。DSF/DFF 可通过 PCM 模式播放。")
            return
        }
        guard let info = Self.probe(track) else {
            fail(track, "decode_probe", "无法读取受支持的音频流：\(track.fileName)")
            return
        }
        if dsdMode == .dop && info.dsd != 0 {
            fail(track, "dop_disabled", "本版本禁止 DoP 输出。")
            return
        }
        if Self.requiresDsdSafetyHold(info) {
            fail(track, "dsd64_unverified", "DSD64 PCM 输出存在未验证噪声，已阻止播放。")
            return
        }
        source = info
        currentDurationSeconds = info.duration
        openCurrent(at: currentPositionSeconds, forceActivation: true)
    }

    private func openCurrent(at position: Double, forceActivation: Bool, keepRoute: Bool = false,
                             expectedRouteUID: String? = nil) {
        guard let track, let info = source else { return }
        guard !session.isInterrupted, !session.pausedForRouteRemoval else {
            delegate?.backendDidPause(positionSeconds: position)
            return
        }
        let initial = session.currentProfile()
        let epoch = fidelune_output_route_epoch()
        let expectedRoute = keepRoute ? routeUID : expectedRouteUID
        if (expectedRoute != nil && expectedRoute != initial.portUID) || (keepRoute && allowedEpoch != epoch) {
            delegate?.backendDidPause(positionSeconds: position)
            return
        }
        requestedRate = info.dsd != 0 ? min(Int(info.rate), 176400) : Int(info.rate)
        requireMatchedRate = initial.isUsbDac
        let result = session.negotiateSampleRate(targetHz: requestedRate, forceActivation: forceActivation)
        let verified = session.currentProfile()
        guard fidelune_output_route_epoch() == epoch, initial.portUID == verified.portUID,
              !verified.portUID.isEmpty,
              result.sessionError == nil else {
            closePlayer()
            currentPositionSeconds = position
            pauseRequiresRebuild = true
            currentSignalPath = makeSignalPath(info)
            delegate?.backendDidUpdateSignalPath(currentSignalPath)
            delegate?.backendDidPause(positionSeconds: position)
            logger.log(event: "output-locked-muted", category: "safety",
                       message: "输出未放行。核对路由后点继续。", fields: result.toDictionary())
            return
        }

        let sampleFormat = info.floating != 0 ? (info.bits > 32 ? "double" : "float") :
            (info.bits > 0 && info.bits <= 16 ? "s16" : info.bits > 16 ? "s32" : "float")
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
            fail(track, "mpv_init", "libmpv 初始化失败。")
            return
        }
        routeUID = verified.portUID
        allowedEpoch = epoch
        positionBeforeLoad = position
        starting = true
        pauseRequiresRebuild = false
        lastSilenceCount = fidelune_output_unexpected_silence_count()
        fidelune_output_reset_carrier()
        muteTicket = fidelune_output_request(Int32(FIDELUNE_MUTE))
        renderDeadline = .now() + .seconds(3)
        var command = ["loadfile", track.filePath, "replace"]
        if position > 0 {
            command.append("start=" + String(format: "%.9f", locale: Locale(identifier: "en_US_POSIX"), position))
        }
        let opened = Self.command(mpv, command)
        guard opened else { fail(track, "mpv_load", "无法加载 \(track.fileName)"); return }
        activeID = Self.integer(mpv, "playlist/0/id")
        queueNext()
        mpv_set_wakeup_callback(mpv, { raw in
            guard let raw else { return }
            let backend = Unmanaged<MpvPlaybackBackend>.fromOpaque(raw).takeUnretainedValue()
            audioWork.async { backend.readEvents() }
        }, Unmanaged.passUnretained(self).toOpaque())
        startTimer()
        logger.log(event: "pcm-output-armed", category: "playback", message: track.fileName,
                   fields: ["rampMs": 8, "sourceRate": info.rate, "routeUID": verified.portUID])
    }

    func updateQueuedNextTrack(_ next: TrackSpec?) {
        if nextTrack == next && (queuedID != nil || nextSource == nil) { return }
        if let mpv, let id = queuedID, let index = playlistIndex(of: id, mpv: mpv) {
            guard Self.integer(mpv, "playlist-pos") != Int64(index) else { return }
            _ = Self.command(mpv, ["playlist-remove", String(index)])
        }
        queuedID = nil
        nextSource = nil
        nextTrack = next
        if mpv != nil { queueNext() }
    }

    private func queueNext() {
        guard let mpv, let source, let nextTrack, !Self.isBlockedCarrier(nextTrack),
              let candidate = Self.probe(nextTrack), Self.gaplessCompatible(source, candidate) else {
            fidelune_output_allow_gapless(0)
            if let mpv { Self.set(mpv, "gapless-audio", "no") }
            return
        }
        let count = Self.integer(mpv, "playlist-count") ?? 0
        guard Self.command(mpv, ["loadfile", nextTrack.filePath, "append"]),
              let id = Self.integer(mpv, "playlist/\(count)/id") else {
            fidelune_output_allow_gapless(0)
            return
        }
        nextSource = candidate
        queuedID = id
        Self.set(mpv, "gapless-audio", "yes")
        fidelune_output_allow_gapless(1)
    }

    func pause(immediate: Bool = false) {
        guard let mpv else { return }
        if immediate {
            _ = fidelune_output_request(Int32(FIDELUNE_MUTE))
            if !starting { currentPositionSeconds = position(mpv) }
            closePlayer()
            pauseRequiresRebuild = true
            if let source {
                currentSignalPath = makeSignalPath(source)
                delegate?.backendDidUpdateSignalPath(currentSignalPath)
            }
        } else {
            quiesce()
            if !starting { currentPositionSeconds = position(mpv) }
            if !Self.set(mpv, "pause", "yes") {
                closePlayer()
                pauseRequiresRebuild = true
            }
            isPlaying = false
            starting = false
            muteTicket = nil
            reusingPausedPlayer = false
        }
        delegate?.backendDidPause(positionSeconds: currentPositionSeconds)
    }

    func resume(expectedRouteUID: String?) {
        guard track != nil, source != nil, !starting, !session.isInterrupted, !session.pausedForRouteRemoval else { return }
        if let expectedRouteUID, expectedRouteUID != session.adapter.primaryOutputPortUID { return }
        if mpv != nil, !pauseRequiresRebuild, routeUID == session.adapter.primaryOutputPortUID,
           allowedEpoch == fidelune_output_route_epoch(),
           session.hasExpectedPlaybackCategory,
           !requireMatchedRate || Int(session.adapter.sampleRate.rounded()) == requestedRate {
            muteTicket = fidelune_output_request(Int32(FIDELUNE_MUTE))
            renderDeadline = .now() + .milliseconds(800)
            starting = true
            reusingPausedPlayer = true
            return
        }
        closePlayer()
        rateRecoveryUsed = false
        openCurrent(at: currentPositionSeconds, forceActivation: true, expectedRouteUID: expectedRouteUID)
    }

    func stop(reason: String?) {
        quiesce()
        closePlayer()
        track = nil
        source = nil
        currentSignalPath = .idle
        currentPositionSeconds = 0
        currentDurationSeconds = 0
        session.deactivate()
        delegate?.backendDidStop(reason: reason)
    }

    func seek(to seconds: Double, playing: Bool) {
        guard seconds.isFinite, let source, track != nil else { return }
        let target = max(0, min(seconds, currentDurationSeconds > 0 ? max(0, currentDurationSeconds - 0.04) : seconds))
        quiesce()
        closePlayer()
        self.source = source
        currentPositionSeconds = target
        pauseRequiresRebuild = true
        if playing {
            openCurrent(at: target, forceActivation: false)
        } else {
            delegate?.backendDidPause(positionSeconds: target)
        }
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
            allowedEpoch == fidelune_output_route_epoch() && DispatchTime.now() < deadline {
            Thread.sleep(forTimeInterval: 0.002)
        }
        let rendered = fidelune_output_acknowledged(ticket) != 0
        if rendered {
            let drain = session.adapter.outputLatency + session.adapter.ioBufferDuration
            Thread.sleep(forTimeInterval: max(0, min(0.25, drain)))
        }
        _ = fidelune_output_request(Int32(FIDELUNE_MUTE))
        logger.log(event: "pcm-transition-drain", category: "playback", message: "已静音",
                   fields: ["rampMs": 8, "renderAck": rendered, "ioBufferMs": session.adapter.ioBufferDuration * 1000,
                            "outputLatencyMs": session.adapter.outputLatency * 1000])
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
        nextSource = nil
    }

    func readEvents() {
        guard let mpv else { return }
        let activeGeneration = generation
        while generation == activeGeneration, let item = mpv_wait_event(mpv, 0)?.pointee {
            switch item.event_id {
            case MPV_EVENT_NONE:
                return
            case MPV_EVENT_START_FILE:
                guard let data = item.data?.assumingMemoryBound(to: mpv_event_start_file.self).pointee else { continue }
                if data.playlist_entry_id == queuedID, let queued = nextTrack, let info = nextSource {
                    track = queued
                    source = info
                    activeID = queuedID
                    queuedID = nil
                    nextTrack = nil
                    nextSource = nil
                    advancing = true
                    positionBeforeLoad = 0
                    currentPositionSeconds = 0
                    currentDurationSeconds = info.duration
                } else if activeID == nil {
                    activeID = data.playlist_entry_id
                }
            case MPV_EVENT_PLAYBACK_RESTART:
                guard let track, let info = source, advancing else { continue }
                guard hasValidRoute else {
                    pauseForInvalidatedRoute()
                    return
                }
                guard !isPlaying || Self.string(mpv, "current-ao") == "audiounit" else {
                    pause(immediate: true)
                    return
                }
                // mpv can advance a short buffered entry while paused. Only the render gate confirms playback.
                currentSignalPath = makeSignalPath(info)
                advancing = false
                logger.log(event: "gapless-playlist-handoff", category: "playback", message: track.fileName,
                           fields: ["unexpectedSilenceSinceStart": fidelune_output_unexpected_silence_count() - lastSilenceCount,
                                    "renderConfirmed": isPlaying])
                delegate?.backendDidAdvanceGaplessly(to: track, signalPath: currentSignalPath)

            case MPV_EVENT_END_FILE:
                guard let data = item.data?.assumingMemoryBound(to: mpv_event_end_file.self).pointee,
                      let track, activeID == data.playlist_entry_id else { continue }
                if data.reason == MPV_END_FILE_REASON_EOF {
                    guard hasValidRoute else { pauseForInvalidatedRoute(); return }
                    if queuedID != nil { continue }
                    closePlayer()
                    guard hasValidRoute else {
                        delegate?.backendDidPause(positionSeconds: currentPositionSeconds)
                        return
                    }
                    delegate?.backendDidCompleteTrack(track: track)
                } else if data.reason == MPV_END_FILE_REASON_ERROR {
                    let reason = String(cString: mpv_error_string(data.error))
                    fail(track, "mpv_decode", reason)
                } else if data.reason == MPV_END_FILE_REASON_REDIRECT {
                    fail(track, "mpv_redirect", "拒绝将曲目重定向为列表或其他文件。")
                }
            case MPV_EVENT_QUEUE_OVERFLOW:
                if let track { fail(track, "mpv_event_overflow", "播放事件溢出，已停止该曲目。") }
            default:
                break
            }
        }
    }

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
        if isPlaying || starting { session.recordRouteSafetyPause(on: routeUID) }
        pause(immediate: true)
    }

    func updateProgress() {
        guard let mpv, (isPlaying || starting), let track, let source else { return }
        if fidelune_output_carrier_rejected() != 0 {
            fail(track, "dop_detected", "检测到预封装 DoP 的交替标记，已静音停止。")
            return
        }
        let profile = session.currentProfile()
        if !hasValidRoute {
            pauseForInvalidatedRoute()
            return
        }
        if muteTicket == nil && requireMatchedRate && profile.currentSessionSampleRateHz != requestedRate {
            let seconds = starting ? currentPositionSeconds : position(mpv)
            fidelune_output_allow_route(0)
            closePlayer()
            pauseRequiresRebuild = true
            currentPositionSeconds = seconds
            logger.log(event: "dac-unexpected-rate-drop", category: "dac", message: track.fileName,
                       fields: ["expectedHz": requestedRate, "actualHz": profile.currentSessionSampleRateHz])
            delegate?.backendDidPause(positionSeconds: seconds)
            if rateRecoveryUsed {
                currentSignalPath = makeSignalPath(source)
                delegate?.backendDidUpdateSignalPath(currentSignalPath)
            } else {
                rateRecoveryUsed = true
                openCurrent(at: seconds, forceActivation: true, keepRoute: true)
            }
            return
        }
        if starting {
            if DispatchTime.now() >= renderDeadline {
                logger.log(event: "render-start-timeout", category: "safety", message: track.fileName,
                           fields: ["waitingForMute": muteTicket != nil, "routeUID": profile.portUID,
                                    "requestedHz": requestedRate, "aoHz": Self.integer(mpv, "audio-out-params/samplerate") ?? 0,
                                    "sessionHz": profile.currentSessionSampleRateHz])
                if reusingPausedPlayer {
                    closePlayer()
                    pauseRequiresRebuild = true
                    openCurrent(at: currentPositionSeconds, forceActivation: true, keepRoute: true)
                } else {
                    pause(immediate: true)
                }
                return
            }
            if let ticket = muteTicket {
                // stream-silence starts RemoteIO even while the playlist is paused.
                guard fidelune_output_acknowledged(ticket) != 0,
                      Self.string(mpv, "current-ao") == "audiounit" else { return }
                let aoHz = Self.integer(mpv, "audio-out-params/samplerate")
                if requireMatchedRate {
                    guard aoHz == Int64(requestedRate) else { return }
                    let lock = session.negotiateSampleRate(targetHz: requestedRate, runningMuted: true)
                    guard hasValidRoute else { pauseForInvalidatedRoute(); return }
                    guard lock.matchedTarget else {
                        logger.log(event: "output-locked-muted", category: "safety", message: track.fileName,
                                   fields: lock.toDictionary())
                        pause(immediate: true)
                        return
                    }
                }
                guard hasValidRoute else { pauseForInvalidatedRoute(); return }
                guard !requireMatchedRate || Int(session.adapter.sampleRate.rounded()) == requestedRate else {
                    pause(immediate: true)
                    return
                }
                fidelune_output_allow_route(allowedEpoch)
                fadeInTicket = fidelune_output_request(Int32(FIDELUNE_FADE_IN))
                muteTicket = nil
                guard Self.set(mpv, "pause", "no") else { pause(immediate: true); return }
                renderDeadline = .now() + .seconds(3)
                logger.log(event: "render-start-released", category: "playback", message: track.fileName,
                           fields: ["aoHz": aoHz ?? 0, "sessionHz": session.adapter.sampleRate,
                                    "routeUID": profile.portUID])
                return
            }
            guard fidelune_output_acknowledged(fadeInTicket) != 0 else { return }
            reusingPausedPlayer = false
            starting = false
            isPlaying = true
            currentSignalPath = makeSignalPath(source)
            renderDeadline = .now() + .seconds(3)
            logger.log(event: "render-start-confirmed", category: "playback", message: track.fileName,
                       fields: ["aoHz": Self.integer(mpv, "audio-out-params/samplerate") ?? 0,
                                "sessionHz": profile.currentSessionSampleRateHz,
                                "routeUID": profile.portUID])
            delegate?.backendDidStartPlaying(track: track, signalPath: currentSignalPath)
        }
        guard isPlaying else { return }
        let blocks = fidelune_output_rendered_blocks()
        if blocks != renderedBlocks {
            renderedBlocks = blocks
            renderDeadline = .now() + .seconds(3)
        } else if DispatchTime.now() >= renderDeadline {
            logger.log(event: "render-stalled", category: "safety", message: track.fileName,
                       fields: ["routeUID": profile.portUID, "sessionHz": profile.currentSessionSampleRateHz])
            pause(immediate: true)
            return
        }
        currentPositionSeconds = position(mpv)
        currentDurationSeconds = Self.double(mpv, "duration") ?? source.duration
        let fresh = makeSignalPath(source)
        if fresh != currentSignalPath {
            currentSignalPath = fresh
            delegate?.backendDidUpdateSignalPath(fresh)
        }
        delegate?.backendDidUpdatePosition(seconds: currentPositionSeconds, durationSeconds: currentDurationSeconds)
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
            sourceCodec: sourceCodec, sourceSampleRateHz: Int(info.rate), sourceValidBits: info.dsd != 0 ? 1 : Int(info.bits),
            sourceChannels: Int(info.channels), sourceIsDsd: info.dsd != 0,
            sourceDsdRateHz: info.dsd != 0 ? Int(info.rate) * 8 : 0,
            enginePipelineMode: "libmpv · AudioUnit", engineOutputSampleRateHz: rate, engineOutputChannels: channels,
            engineFloatPrecision: format, engineVolumeGain: transitioning ? nil : rate > 0 ? 1 : nil,
            mixerFlags: "同规格预排队欠载检查：\(silenceCount)",
            gaplessNextTrackQueued: queuedID != nil, gaplessNextTrackName: queuedID != nil ? nextTrack?.fileName : nil,
            sessionCategory: session.adapter.category.rawValue, sessionMode: session.adapter.mode.rawValue,
            sessionRequestedRateHz: requestedRate, sessionActualRateHz: profile.currentSessionSampleRateHz,
            routeKind: profile.routeKind, routeName: profile.deviceName, outputVolume: profile.outputVolume,
            resampledBySystem: rateDiffers,
            bitPerfectCandidate: false, dopActive: false,
            hardwareDisplayUnverifiedNote: "DAC 面板可核对采样率或模式。实际数字样值需要独立采集。",
            statusSummary: summary
        )
    }

    private func position(_ mpv: OpaquePointer) -> Double {
        max(0, Self.double(mpv, "time-pos") ?? positionBeforeLoad)
    }

    private func playlistIndex(of id: Int64, mpv: OpaquePointer) -> Int? {
        let count = Int(Self.integer(mpv, "playlist-count") ?? 0)
        return (0..<count).first { Self.integer(mpv, "playlist/\($0)/id") == id }
    }

    private func fail(_ track: TrackSpec, _ code: String, _ message: String) {
        closePlayer()
        currentSignalPath = .idle
        delegate?.backendDidFailTrack(track: track, code: code, message: message)
    }

    static func isBlockedCarrier(_ track: TrackSpec) -> Bool {
        track.isPrePackagedDopWav || track.fileName.lowercased().contains("dop") &&
            ["wav", "wave", "aif", "aiff"].contains(URL(fileURLWithPath: track.fileName).pathExtension.lowercased())
    }

    static func isDsd(_ track: TrackSpec) -> Bool {
        ["dsf", "dff"].contains(URL(fileURLWithPath: track.fileName).pathExtension.lowercased())
    }

    static func probe(_ track: TrackSpec) -> FideluneTrackInfo? {
        guard track.filePath.hasPrefix("/"), !isBlockedCarrier(track) else { return nil }
        var info = FideluneTrackInfo()
        return fidelune_probe_track(track.filePath, &info) == 0 ? info : nil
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
