import Foundation

enum PlaybackMode: String, Codable, CaseIterable {
    case sequential
    case repeatAll
    case repeatOne
    case shuffle
}

enum DsdOutputMode: String, Codable, CaseIterable {
    case auto
    case dop
    case pcm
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

struct TrackSpec: Codable, Equatable {
    let id: String
    let title: String
    let artist: String
    let album: String
    let filePath: String
    let fileName: String
    let isBundledFixture: Bool
    let isPrePackagedDopWav: Bool

    init(
        id: String,
        title: String,
        artist: String = "Fidelune Test Signal",
        album: String = "Fidelune Acceptance",
        filePath: String,
        fileName: String,
        isBundledFixture: Bool = true,
        isPrePackagedDopWav: Bool = false
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.filePath = filePath
        self.fileName = fileName
        self.isBundledFixture = isBundledFixture
        self.isPrePackagedDopWav = isPrePackagedDopWav
    }

    init?(dictionary: [String: Any]) {
        guard let filePath = dictionary["filePath"] as? String,
              let fileName = dictionary["fileName"] as? String else {
            return nil
        }
        self.id = (dictionary["id"] as? String) ?? fileName
        self.title = (dictionary["title"] as? String) ?? fileName
        self.artist = (dictionary["artist"] as? String) ?? "Fidelune Test Signal"
        self.album = (dictionary["album"] as? String) ?? "Fidelune Acceptance"
        self.filePath = filePath
        self.fileName = fileName
        self.isBundledFixture = (dictionary["isBundledFixture"] as? Bool) ?? true
        self.isPrePackagedDopWav = (dictionary["isPrePackagedDopWav"] as? Bool) ?? (fileName == "dop64.wav")
    }
}

struct EngineSettings: Codable {
    var rememberExactPosition = true
    func toDictionary() -> [String: Any] { ["rememberExactPosition": rememberExactPosition, "pcmFadeMs": 8] }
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
