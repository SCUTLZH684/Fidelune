import AVFoundation
import Foundation
import Mpv

let audioWork = DispatchQueue(label: "io.github.scutlzh684.fidelune.audio", qos: .userInitiated)

struct RateNegotiationResult {
    let requestedHz: Int
    let sessionActualHz: Int
    let matchedTarget: Bool
    let phaseReached: String
    let settleElapsedMs: Int
    let sessionError: String?

    func toDictionary() -> [String: Any] {
        [
            "requestedHz": requestedHz,
            "sessionActualHz": sessionActualHz,
            "matchedTarget": matchedTarget,
            "phaseReached": phaseReached,
            "settleElapsedMs": settleElapsedMs,
            "sessionError": sessionError as Any,
        ]
    }
}

protocol DacSessionManagerDelegate: AnyObject {
    func sessionDidUpdateProfile(_ profile: DacCapabilityProfile)
    func sessionDidRequestPauseForRouteRemoval(route: OutputRouteKind)
    func sessionDidBeginInterruption(wasPlaying: Bool)
    func sessionShouldResumeAfterInterruption(on routeUID: String)
    func sessionDidObserveMediaServicesLost()
    func sessionDidObserveMediaServicesReset()
}

final class DacSessionManager {
    static let probeRates = [44100, 48000, 88200, 96000, 176400, 192000, 352800, 384000]
    weak var delegate: DacSessionManagerDelegate?
    var isPlayingProvider: (() -> Bool)?
    private(set) var isInterrupted = false
    private(set) var pausedForRouteRemoval = false
    private var recentRoutePause: (uid: String, deadline: DispatchTime)?
    private var interruptionResumeRouteUID: String?
    private var observers: [NSObjectProtocol] = []
    private var probedRates: [String: Set<Int>] = [:]
    private var previousUID: String?
    private let logger: DiagnosticsSink
    let adapter: AudioSessionAdapter

    init(
        adapter: AudioSessionAdapter = SystemAudioSessionAdapter(),
        logger: DiagnosticsSink = DiagnosticsLogger.shared
    ) {
        self.adapter = adapter
        self.logger = logger
    }

    deinit {
        for token in observers {
            NotificationCenter.default.removeObserver(token)
        }
    }

    func observe() {
        guard observers.isEmpty else { return }
        previousUID = adapter.primaryOutputPortUID
        let center = NotificationCenter.default
        for name in [
            AVAudioSession.routeChangeNotification,
            AVAudioSession.interruptionNotification,
            AVAudioSession.mediaServicesWereLostNotification,
            AVAudioSession.mediaServicesWereResetNotification,
        ] {
            observers.append(center.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
                // Close the C render gate synchronously BEFORE serial audioWork can run.
                let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                let priorRoute = note.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription
                let routeMoved = priorRoute?.outputs.first?.uid != nil &&
                    priorRoute?.outputs.first?.uid != AVAudioSession.sharedInstance().currentRoute.outputs.first?.uid
                let interruption = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                if (name == AVAudioSession.routeChangeNotification &&
                    (routeMoved || reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue ||
                     reason == AVAudioSession.RouteChangeReason.noSuitableRouteForCategory.rawValue)) ||
                    (name == AVAudioSession.interruptionNotification && interruption == AVAudioSession.InterruptionType.began.rawValue) ||
                    name == AVAudioSession.mediaServicesWereLostNotification ||
                    name == AVAudioSession.mediaServicesWereResetNotification {
                    fidelune_output_invalidate_route()
                }
                audioWork.async { self?.handle(note, routeMoved: routeMoved) }
            })
        }
    }

    func currentProfile() -> DacCapabilityProfile {
        let kind = Self.mapPortType(adapter.primaryOutputPortType)
        let uid = adapter.primaryOutputPortUID ?? ""
        return DacCapabilityProfile(
            deviceName: adapter.primaryOutputPortName ?? kind.displayLabel,
            portType: adapter.primaryOutputPortType?.rawValue ?? "",
            routeKind: kind,
            portUID: uid,
            isUsbDac: kind == .usbAudio,
            currentSessionSampleRateHz: Int(adapter.sampleRate.rounded()),
            preferredSampleRateHz: Int(adapter.preferredSampleRate.rounded()),
            outputChannels: adapter.outputNumberOfChannels,
            maxOutputChannels: adapter.maximumOutputNumberOfChannels,
            outputVolume: Double(adapter.outputVolume),
            ioBufferDurationMs: adapter.ioBufferDuration * 1000,
            outputLatencyMs: adapter.outputLatency * 1000,
            probedSupportedRatesHz: (probedRates[uid] ?? []).sorted(),
            supportsDopCandidate: false,
            physicalBitDepthReadable: false
        )
    }

    var hasExpectedPlaybackCategory: Bool {
        adapter.category == .playback && adapter.mode == .default && adapter.categoryOptions.isEmpty
    }

    func markUserStartedPlayback() {
        pausedForRouteRemoval = false
        guard isInterrupted else { return }
        interruptionResumeRouteUID = nil
        do {
            try configurePlaybackCategory()
            try adapter.setActive(true, options: [])
            isInterrupted = false
            logger.log(
                event: "manual-session-reactivated",
                category: "session",
                message: adapter.primaryOutputPortUID ?? "",
                fields: sessionDiagnosticFields()
            )
        } catch {
            logger.log(
                event: "manual-session-reactivation-failed",
                category: "session",
                message: error.localizedDescription,
                fields: sessionDiagnosticFields()
            )
        }
    }

    private func configurePlaybackCategory() throws {
        if !hasExpectedPlaybackCategory {
            try adapter.setCategory(.playback, mode: .default, options: [])
        }
    }

    private func sessionDiagnosticFields() -> [String: Any] {
        [
            "routeUID": adapter.primaryOutputPortUID ?? "",
            "portType": adapter.primaryOutputPortType?.rawValue ?? "",
            "category": adapter.category.rawValue,
            "mode": adapter.mode.rawValue,
            "sessionHz": Int(adapter.sampleRate.rounded()),
            "preferredHz": Int(adapter.preferredSampleRate.rounded()),
        ]
    }

    func recordRouteSafetyPause(on routeUID: String?) {
        guard !isInterrupted, !pausedForRouteRemoval, let routeUID, !routeUID.isEmpty else { return }
        recentRoutePause = (routeUID, .now() + .seconds(1))
    }

    private var recentRoutePauseUID: String? {
        recentRoutePause.flatMap { DispatchTime.now() <= $0.deadline ? $0.uid : nil }
    }

    func markUserCommandDuringInterruption() {
        recentRoutePause = nil
        interruptionResumeRouteUID = nil
    }

    func deactivate() {
        do {
            try adapter.setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            logger.log(
                event: "session-deactivation-failed",
                category: "session",
                message: error.localizedDescription
            )
        }
    }

    func negotiateSampleRate(
        targetHz: Int,
        forceActivation: Bool = false,
        runningMuted: Bool = false
    ) -> RateNegotiationResult {
        let begin = DispatchTime.now().uptimeNanoseconds
        let initialRoute = adapter.primaryOutputPortUID
        let usb = adapter.primaryOutputPortType == .usbAudio
        var stable = !usb
        var phase = "already_matched"
        var sessionError: String?
        do {
            try configurePlaybackCategory()
            if usb {
                if Int(adapter.preferredSampleRate.rounded()) != targetHz ||
                    Int(adapter.sampleRate.rounded()) != targetHz {
                    phase = "preferred"
                    try adapter.setPreferredSampleRate(Double(targetHz))
                    try adapter.setActive(true, options: [])
                } else if forceActivation {
                    try adapter.setActive(true, options: [])
                }
                stable = waitForRate(targetHz, routeUID: initialRoute, timeoutMs: 400)
                if !stable && !runningMuted && adapter.primaryOutputPortUID == initialRoute {
                    phase = "session_cycle"
                    try adapter.setActive(false, options: [])
                    try adapter.setPreferredSampleRate(Double(targetHz))
                    try adapter.setActive(true, options: [])
                    stable = waitForRate(targetHz, routeUID: initialRoute, timeoutMs: 1150)
                }
            } else {
                phase = "system_route"
                if forceActivation {
                    try adapter.setActive(true, options: [])
                }
            }
        } catch {
            phase = "session_error"
            sessionError = error.localizedDescription
        }
        let actual = Int(adapter.sampleRate.rounded())
        let matched = stable && sessionError == nil && adapter.primaryOutputPortUID == initialRoute && actual == targetHz
        if usb, matched, let uid = initialRoute {
            probedRates[uid, default: []].insert(targetHz)
        }
        let result = RateNegotiationResult(
            requestedHz: targetHz,
            sessionActualHz: actual,
            matchedTarget: matched,
            phaseReached: phase,
            settleElapsedMs: Int((DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000),
            sessionError: sessionError
        )
        logger.log(
            event: "dac-rate-negotiation",
            category: "dac",
            message: "iOS \(targetHz) → \(actual) Hz",
            fields: result.toDictionary().merging([
                "routeUID": initialRoute ?? "",
                "preferredHz": adapter.preferredSampleRate,
                "category": adapter.category.rawValue,
                "mode": adapter.mode.rawValue,
                "runningMuted": runningMuted,
            ]) { current, _ in current }
        )
        return result
    }

    private func waitForRate(_ rate: Int, routeUID: String?, timeoutMs: Int) -> Bool {
        let deadline = DispatchTime.now() + .milliseconds(timeoutMs)
        var matchingSince: DispatchTime?
        while adapter.primaryOutputPortUID == routeUID {
            let now = DispatchTime.now()
            if Int(adapter.sampleRate.rounded()) == rate {
                if let since = matchingSince {
                    if now >= since + .milliseconds(80) { return true }
                } else {
                    matchingSince = now
                }
            } else {
                matchingSince = nil
            }
            let effectiveDeadline = matchingSince.map { max(deadline, $0 + .milliseconds(80)) } ?? deadline
            if now >= effectiveDeadline { return false }
            Thread.sleep(forTimeInterval: 0.025)
        }
        return false
    }

    func handle(_ note: Notification, routeMoved: Bool) {
        switch note.name {
        case AVAudioSession.routeChangeNotification:
            let profile = currentProfile()
            let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 0
            let priorUID = previousUID
            let changed = priorUID != nil && priorUID != profile.portUID
            previousUID = profile.portUID
            logger.log(
                event: "route-changed",
                category: "route",
                message: profile.deviceName,
                fields: [
                    "reason": reason,
                    "sessionHz": profile.currentSessionSampleRateHz,
                    "routeUID": profile.portUID,
                    "portType": profile.portType,
                    "routeMoved": routeMoved,
                    "category": adapter.category.rawValue,
                    "mode": adapter.mode.rawValue,
                ]
            )
            let routeLost = reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue ||
                reason == AVAudioSession.RouteChangeReason.noSuitableRouteForCategory.rawValue
            let playing = isPlayingProvider?() ?? false
            if (routeMoved || changed) && reason == AVAudioSession.RouteChangeReason.categoryChange.rawValue {
                if playing {
                    recordRouteSafetyPause(on: priorUID)
                    fidelune_output_invalidate_route()
                    delegate?.sessionDidRequestPauseForRouteRemoval(route: profile.routeKind)
                }
            } else if routeLost || ((routeMoved || changed) &&
                       (playing || recentRoutePauseUID != nil || interruptionResumeRouteUID != nil)) {
                fidelune_output_invalidate_route()
                pausedForRouteRemoval = true
                markUserCommandDuringInterruption()
                delegate?.sessionDidRequestPauseForRouteRemoval(route: profile.routeKind)
            }
            delegate?.sessionDidUpdateProfile(profile)

        case AVAudioSession.interruptionNotification:
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if raw == AVAudioSession.InterruptionType.began.rawValue {
                if isInterrupted { return }
                isInterrupted = true
                let pending = recentRoutePauseUID
                recentRoutePause = nil
                let activeRoute = (isPlayingProvider?() ?? false) ? (previousUID ?? adapter.primaryOutputPortUID) : nil
                interruptionResumeRouteUID = pausedForRouteRemoval ? nil : (pending ?? activeRoute)
                let playing = interruptionResumeRouteUID != nil
                logger.log(
                    event: "interruption-began",
                    category: "session",
                    message: "wasPlaying=\(playing)",
                    fields: sessionDiagnosticFields().merging([
                        "wasPlaying": playing,
                        "pausedForRouteRemoval": pausedForRouteRemoval,
                    ] as [String: Any]) { _, new in new }
                )
                delegate?.sessionDidBeginInterruption(wasPlaying: playing)
            } else if raw == AVAudioSession.InterruptionType.ended.rawValue {
                let options = AVAudioSession.InterruptionOptions(
                    rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                )
                let route = isInterrupted && !pausedForRouteRemoval && options.contains(.shouldResume)
                    ? interruptionResumeRouteUID
                    : nil
                isInterrupted = false
                interruptionResumeRouteUID = nil
                let resume = route != nil
                logger.log(
                    event: "interruption-ended",
                    category: "session",
                    message: "resume=\(resume), options=\(options.rawValue)",
                    fields: sessionDiagnosticFields().merging([
                        "resume": resume,
                        "options": options.rawValue,
                    ] as [String: Any]) { _, new in new }
                )
                if let route {
                    delegate?.sessionShouldResumeAfterInterruption(on: route)
                }
            }

        case AVAudioSession.mediaServicesWereLostNotification:
            markUserCommandDuringInterruption()
            delegate?.sessionDidObserveMediaServicesLost()

        case AVAudioSession.mediaServicesWereResetNotification:
            isInterrupted = false
            markUserCommandDuringInterruption()
            delegate?.sessionDidObserveMediaServicesReset()

        default:
            break
        }
    }

    static func mapPortType(_ port: AVAudioSession.Port?) -> OutputRouteKind {
        guard let port else { return .unknown }
        switch port {
        case .builtInSpeaker: return .speaker
        case .builtInReceiver: return .receiver
        case .headphones, .headsetMic: return .wiredHeadphones
        case .usbAudio: return .usbAudio
        case .bluetoothA2DP: return .bluetoothA2dp
        case .bluetoothLE: return .bluetoothLe
        case .bluetoothHFP: return .bluetoothHfp
        case .airPlay: return .airPlay
        case .HDMI: return .hdmi
        case .lineOut: return .lineOut
        default: return .unknown
        }
    }
}
