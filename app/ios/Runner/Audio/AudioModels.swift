import Foundation

enum PlaybackMode: String, Codable, CaseIterable {
    case sequential
    case repeatAll = "repeat_all"
    case repeatOne = "repeat_one"
    case shuffle
}

enum DsdOutputMode: String, Codable, CaseIterable {
    case auto
    case dop
    case pcm
}

enum PlaybackEngineState: String, Codable {
    case idle
    case loading
    case playing
    case paused
    case protectedPause = "protected_pause"
    case stopped
    case error
}

enum EngineFactKind: String, Codable, Hashable {
    case renderConfirmed = "render_confirmed"
    case completion80Pct = "completion_80pct"
}

enum OutputRouteKind: String, Codable {
    case speaker = "Speaker"
    case receiver = "Receiver"
    case wiredHeadphones = "WiredHeadphones"
    case usbAudio = "USBAudio"
    case bluetoothA2dp = "BluetoothA2DP"
    case bluetoothLe = "BluetoothLE"
    case bluetoothHfp = "BluetoothHFP"
    case airPlay = "AirPlay"
    case hdmi = "HDMI"
    case lineOut = "LineOut"
    case unknown = "Unknown"

    var isWiredDacCapable: Bool {
        switch self {
        case .usbAudio, .hdmi, .lineOut:
            return true
        case .speaker, .receiver, .wiredHeadphones, .bluetoothA2dp, .bluetoothLe, .bluetoothHfp, .airPlay, .unknown:
            return false
        }
    }

    var supportsDop: Bool {
        self == .usbAudio
    }

    var displayLabel: String {
        switch self {
        case .speaker: return "本机扬声器"
        case .receiver: return "听筒"
        case .wiredHeadphones: return "有线耳机 / 转接线"
        case .usbAudio: return "USB DAC"
        case .bluetoothA2dp: return "蓝牙 A2DP"
        case .bluetoothLe: return "蓝牙 LE Audio"
        case .bluetoothHfp: return "蓝牙免提 (HFP)"
        case .airPlay: return "AirPlay"
        case .hdmi: return "HDMI"
        case .lineOut: return "Line Out"
        case .unknown: return "未知路由"
        }
    }
}

struct OutputPolicyConfig: Codable, Equatable {
    var dsdMode: DsdOutputMode = .pcm
    var usbRateLockEnabled: Bool = true
    var muteOnRateMismatch: Bool = true
    var allowGaplessMatchingSpecs: Bool = true

    static let defaultV1 = OutputPolicyConfig()
}

struct PlaybackTrackRequest: Codable, Equatable {
    let requestId: String
    let loadSeq: Int64
    let playbackToken: String
    let trackId: String
    let contextPosition: Int
    let relativePath: String
    let absolutePath: String
    let fileName: String
    let expectedFileSizeBytes: Int64?
    let expectedMtimeNs: Int64?
    let expectedSampleRateHz: Int?
    let isCueTrack: Bool
    let startFrame: Int64
    let endFrame: Int64?
    let startPositionMs: Int64
    let title: String
    let artist: String
    let album: String
    let isPrePackagedDopWav: Bool

    init(
        requestId: String = UUID().uuidString.lowercased(),
        loadSeq: Int64,
        playbackToken: String,
        trackId: String,
        contextPosition: Int = 0,
        relativePath: String,
        absolutePath: String,
        fileName: String? = nil,
        expectedFileSizeBytes: Int64? = nil,
        expectedMtimeNs: Int64? = nil,
        expectedSampleRateHz: Int? = nil,
        isCueTrack: Bool = false,
        startFrame: Int64 = 0,
        endFrame: Int64? = nil,
        startPositionMs: Int64 = 0,
        title: String = "",
        artist: String = "",
        album: String = "",
        isPrePackagedDopWav: Bool = false
    ) {
        self.requestId = requestId
        self.loadSeq = loadSeq
        self.playbackToken = playbackToken
        self.trackId = trackId
        self.contextPosition = contextPosition
        self.relativePath = relativePath
        self.absolutePath = absolutePath
        self.fileName = fileName ?? URL(fileURLWithPath: absolutePath).lastPathComponent
        self.expectedFileSizeBytes = expectedFileSizeBytes
        self.expectedMtimeNs = expectedMtimeNs
        self.expectedSampleRateHz = expectedSampleRateHz
        self.isCueTrack = isCueTrack
        self.startFrame = max(0, startFrame)
        self.endFrame = endFrame
        self.startPositionMs = max(0, startPositionMs)
        self.title = title.isEmpty ? (fileName ?? URL(fileURLWithPath: absolutePath).lastPathComponent) : title
        self.artist = artist
        self.album = album
        self.isPrePackagedDopWav = isPrePackagedDopWav
    }
}

struct NowPlayingMetadata: Codable, Equatable {
    let trackId: String
    let title: String
    let artist: String
    let album: String
    let artworkFilePath: String?
    let durationMs: Int64
    let positionMs: Int64
    let isPlaying: Bool
    let canSkipNext: Bool
    let canSkipPrev: Bool
    let routeSummary: String?
}

struct PlaybackFactRecord: Codable, Equatable {
    let token: String
    let loadSeq: Int64
    let trackId: String
    let kind: EngineFactKind
    let timestampMs: Int64
}

struct DacCapabilityProfile: Codable, Equatable {
    let deviceName: String
    let portType: String
    let routeKind: OutputRouteKind
    let portUID: String
    let isUsbDac: Bool
    let currentSessionSampleRateHz: Int
    let preferredSampleRateHz: Int
    let outputChannels: Int
    let maxOutputChannels: Int
    let outputVolume: Double
    let ioBufferDurationMs: Double
    let outputLatencyMs: Double
    let probedSupportedRatesHz: [Int]
    let supportsDopCandidate: Bool
    let physicalBitDepthReadable: Bool

    func toDictionary() -> [String: Any] {
        [
            "deviceName": deviceName,
            "portType": portType,
            "routeKind": routeKind.rawValue,
            "portUID": portUID,
            "isUsbDac": isUsbDac,
            "currentSessionSampleRateHz": currentSessionSampleRateHz,
            "preferredSampleRateHz": preferredSampleRateHz,
            "outputChannels": outputChannels,
            "maxOutputChannels": maxOutputChannels,
            "outputVolume": outputVolume,
            "ioBufferDurationMs": ioBufferDurationMs,
            "outputLatencyMs": outputLatencyMs,
            "probedSupportedRatesHz": probedSupportedRatesHz,
            "supportsDopCandidate": supportsDopCandidate,
            "physicalBitDepthReadable": physicalBitDepthReadable,
        ]
    }
}

struct SignalPathSnapshot: Codable, Equatable {
    let sourceCodec: String
    let sourceSampleRateHz: Int
    let sourceValidBits: Int
    let sourceChannels: Int
    let sourceIsDsd: Bool
    let sourceDsdRateHz: Int
    let enginePipelineMode: String
    let engineOutputSampleRateHz: Int
    let engineOutputChannels: Int
    let engineFloatPrecision: String
    let engineVolumeGain: Double?
    let mixerFlags: String
    let gaplessNextTrackQueued: Bool
    let gaplessNextTrackName: String?
    let sessionCategory: String
    let sessionMode: String
    let sessionRequestedRateHz: Int
    let sessionActualRateHz: Int
    let routeKind: OutputRouteKind
    let routeName: String
    let outputVolume: Double
    let resampledBySystem: Bool
    let bitPerfectCandidate: Bool
    let dopActive: Bool
    let hardwareDisplayUnverifiedNote: String
    let statusSummary: String

    func toDictionary() -> [String: Any] {
        [
            "sourceCodec": sourceCodec,
            "sourceSampleRateHz": sourceSampleRateHz,
            "sourceValidBits": sourceValidBits,
            "sourceChannels": sourceChannels,
            "sourceIsDsd": sourceIsDsd,
            "sourceDsdRateHz": sourceDsdRateHz,
            "enginePipelineMode": enginePipelineMode,
            "engineOutputSampleRateHz": engineOutputSampleRateHz,
            "engineOutputChannels": engineOutputChannels,
            "engineFloatPrecision": engineFloatPrecision,
            "engineVolumeGain": engineVolumeGain as Any,
            "mixerFlags": mixerFlags,
            "gaplessNextTrackQueued": gaplessNextTrackQueued,
            "gaplessNextTrackName": gaplessNextTrackName as Any,
            "sessionCategory": sessionCategory,
            "sessionMode": sessionMode,
            "sessionRequestedRateHz": sessionRequestedRateHz,
            "sessionActualRateHz": sessionActualRateHz,
            "routeKind": routeKind.rawValue,
            "routeName": routeName,
            "outputVolume": outputVolume,
            "resampledBySystem": resampledBySystem,
            "bitPerfectCandidate": bitPerfectCandidate,
            "dopActive": dopActive,
            "hardwareDisplayUnverifiedNote": hardwareDisplayUnverifiedNote,
            "statusSummary": statusSummary,
        ]
    }

    static var idle: SignalPathSnapshot {
        SignalPathSnapshot(
            sourceCodec: "-",
            sourceSampleRateHz: 0,
            sourceValidBits: 0,
            sourceChannels: 0,
            sourceIsDsd: false,
            sourceDsdRateHz: 0,
            enginePipelineMode: "空闲",
            engineOutputSampleRateHz: 0,
            engineOutputChannels: 0,
            engineFloatPrecision: "-",
            engineVolumeGain: 1.0,
            mixerFlags: "-",
            gaplessNextTrackQueued: false,
            gaplessNextTrackName: nil,
            sessionCategory: "-",
            sessionMode: "-",
            sessionRequestedRateHz: 0,
            sessionActualRateHz: 0,
            routeKind: .unknown,
            routeName: "未启动",
            outputVolume: 1.0,
            resampledBySystem: false,
            bitPerfectCandidate: false,
            dopActive: false,
            hardwareDisplayUnverifiedNote: "iOS 无法回读外接 DAC 真实物理位深与 DSD 锁定灯状态，须以 DAC 面板与硬件测试为准。",
            statusSummary: "就绪"
        )
    }
}

struct PlaybackBoundarySnapshot: Codable, Equatable {
    let eventSeq: Int64
    let state: PlaybackEngineState
    let activeSeq: Int64
    let activeToken: String?
    let activeTrackId: String?
    let activeContextPosition: Int?
    let queuedSeq: Int64?
    let queuedToken: String?
    let queuedTrackId: String?
    let positionMs: Int64
    let durationMs: Int64
    let isMuted: Bool
    let activeRenderConfirmed: Bool
    let activeCompleted80Pct: Bool
    let cancelledTargetMatch: Bool
    let route: DacCapabilityProfile
    let signalPath: SignalPathSnapshot
    let unackedFacts: [PlaybackFactRecord]
}
