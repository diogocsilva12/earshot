public enum NoiseMode: UInt8, Codable, CaseIterable, Sendable {
    case off = 0, noiseCancelling = 1, transparency = 2

    public var name: String {
        switch self {
        case .off: "Off"
        case .noiseCancelling: "Noise cancellation"
        case .transparency: "Transparency"
        }
    }

    public var next: NoiseMode {
        switch self {
        case .noiseCancelling: .transparency
        case .transparency: .off
        case .off: .noiseCancelling
        }
    }
}

public enum TransparencyLevel: UInt8, Codable, CaseIterable, Sendable {
    case regular = 0, voice = 1, ambient = 2

    public var name: String {
        switch self {
        case .regular: "Regular"
        case .voice: "Enhance voice"
        case .ambient: "Enhance ambient sound"
        }
    }
}

public struct NoiseState: Codable, Equatable, Sendable {
    /// Wire values. The interface shows them as 1 to 20.
    public static let ancLevels: ClosedRange<UInt8> = 0...19

    public var mode: NoiseMode
    /// ANC strength, or a `TransparencyLevel` raw value. Always zero when off.
    public var level: UInt8

    public init(mode: NoiseMode, level: UInt8) {
        self.mode = mode
        self.level = switch mode {
        case .off: 0
        case .noiseCancelling: min(level, Self.ancLevels.upperBound)
        case .transparency: min(level, TransparencyLevel.ambient.rawValue)
        }
    }

    init?(_ value: [UInt8]?) {
        guard let value, value.count == 2, let mode = NoiseMode(rawValue: value[0]) else { return nil }
        self.init(mode: mode, level: value[1])
    }
}

public struct Battery: Codable, Equatable, Sendable {
    public var percent: Int
    public var isCharging: Bool

    public init(percent: Int, isCharging: Bool) {
        self.percent = percent
        self.isCharging = isCharging
    }

    /// Bit 7 is the charging flag and `FF` means the part is not reporting.
    init?(_ byte: UInt8) {
        guard byte != 0xFF, byte & 0x7F <= 100 else { return nil }
        self.init(percent: Int(byte & 0x7F), isCharging: byte & 0x80 != 0)
    }
}

public struct Batteries: Codable, Equatable, Sendable {
    public var left, right, chargingCase: Battery?

    public init(left: Battery? = nil, right: Battery? = nil, chargingCase: Battery? = nil) {
        self.left = left
        self.right = right
        self.chargingCase = chargingCase
    }
}

public struct Status: Codable, Equatable, Sendable {
    public var noise: NoiseState
    public var equalizer: EqualizerPreset?
    public var batteries: Batteries
    public var firmware: String?
    /// Differs between regional versions of the same buds.
    public var productID: UInt16?
}

/// On/off settings that share one encoding.
public enum BudToggle: String, CaseIterable, Sendable {
    case adaptiveANC, adaptiveSound, lowLatency, dualConnection, autoAnswer, inEarDetection

    public var name: String {
        switch self {
        case .adaptiveANC: "Smart noise cancellation"
        case .adaptiveSound: "Adaptive sound"
        case .lowLatency: "Low latency"
        case .dualConnection: "Dual connection"
        case .autoAnswer: "Take calls automatically"
        case .inEarDetection: "In-ear detection"
        }
    }

    public var detail: String {
        switch self {
        case .adaptiveANC: "Adjusts the strength to your surroundings"
        case .adaptiveSound: "Adjusts sound to your ear shape and environment"
        case .lowLatency: "Reduces audio delay for games and video"
        case .dualConnection: "Stay connected to your iPhone and this Mac at once"
        case .autoAnswer: "Answers incoming calls while you wear the buds"
        case .inEarDetection: "Pauses audio when you take a bud out"
        }
    }

    /// In-ear detection is not a stored config and uses its own opcodes.
    var config: ConfigID? {
        switch self {
        case .adaptiveANC: .adaptiveANC
        case .adaptiveSound: .adaptiveSound
        case .lowLatency: .lowLatency
        case .dualConnection: .dualConnection
        case .autoAnswer: .autoAnswer
        case .inEarDetection: nil
        }
    }
}

public enum EqualizerPreset: UInt8, Codable, CaseIterable, Sendable {
    case balanced = 0, voice = 1, bass = 5, treble = 6, custom = 10

    public var name: String {
        switch self {
        case .balanced: "Balanced"
        case .voice: "Enhance voice"
        case .bass: "Enhance bass"
        case .treble: "Enhance treble"
        case .custom: "Custom"
        }
    }
}

public struct EqualizerCurve: Codable, Equatable, Sendable {
    public struct Band: Codable, Equatable, Sendable {
        public var frequency: Int
        public var gain: Int
    }

    public var bands: [Band]
    /// Largest boost or cut the buds accept, in dB.
    public var limit: Int

    init(bands: [Band], limit: Int) {
        self.bands = bands
        self.limit = limit
    }

    /// Reply: `[1, mode, upper, lower, id, name length, name..., count, (frequency, gain)...]`.
    init?(_ value: [UInt8]?) {
        guard let value, value.count > 6 else { return nil }
        let countIndex = 6 + Int(value[5])
        guard value.count > countIndex else { return nil }
        let count = Int(value[countIndex]), first = countIndex + 1
        guard count > 0, value.count >= first + count * 3 else { return nil }
        limit = Int(value[2])
        bands = (0..<count).map { band in
            let at = first + band * 3, gain = value[at + 2]
            return Band(frequency: Int(value[at]) << 8 | Int(value[at + 1]),
                        gain: gain & 0x80 == 0 ? Int(gain) : -Int(gain & 0x7F))
        }
    }

    var encoded: [UInt8] {
        [1, EqualizerPreset.custom.rawValue, 1, 1, 1, 0, UInt8(bands.count)] + bands.flatMap { band in
            let gain = max(-limit, min(limit, band.gain))
            return [UInt8(band.frequency >> 8), UInt8(band.frequency & 0xFF), gain < 0 ? 0x80 | UInt8(-gain) : UInt8(gain)]
        }
    }
}

public struct DimensionalAudio: Equatable, Sendable {
    public var isOn: Bool
    /// Nil when the buds do not report it. Those buds ignore it too.
    public var headTracking: Bool?
    /// Bits this app does not edit, kept so a write never clears them.
    private var otherBits: UInt8

    /// Every version is controlled through `config`, but the global one (product `50E5`) always reads that back
    /// as zero and reports on or off in the first byte of `state`.
    init?(config: [UInt8]?, state: [UInt8]?) {
        guard let config, config.count == 1 else { return nil }
        let isReported = config[0] & 0b0001 != 0
        isOn = isReported || state?.first == 1
        headTracking = isReported ? config[0] & 0b1000 != 0 : nil
        otherBits = config[0] & ~0b1001
    }

    var encoded: UInt8 { otherBits | (isOn ? 0b0001 : 0) | (headTracking == true ? 0b1000 : 0) }
}

public enum Ear: UInt8, Codable, CaseIterable, Sendable {
    case left = 1, right = 2, both = 3
}

public enum BudGesture: UInt8, CaseIterable, Sendable {
    case singleTap = 4, doubleTap = 1, tripleTap = 2, hold = 3, swipe = 5

    public var name: String {
        switch self {
        case .singleTap: "Tap"
        case .doubleTap: "Double tap"
        case .tripleTap: "Triple tap"
        case .hold: "Press and hold"
        case .swipe: "Swipe"
        }
    }

    public var actions: [GestureAction] {
        switch self {
        case .singleTap, .doubleTap, .tripleTap: [.none, .playPause, .previous, .next, .volumeUp, .volumeDown]
        case .hold: [.none, .assistant, .noiseControl]
        case .swipe: [.none, .volume]
        }
    }
}

public enum GestureAction: UInt8, Sendable {
    case assistant = 0, playPause = 1, previous = 2, next = 3, volumeUp = 4, volumeDown = 5, noiseControl = 6, none = 8, volume = 11

    public var name: String {
        switch self {
        case .assistant: "Voice assistant"
        case .playPause: "Play or pause"
        case .previous: "Previous track"
        case .next: "Next track"
        case .volumeUp: "Volume up"
        case .volumeDown: "Volume down"
        case .noiseControl: "Switch noise mode"
        case .none: "Nothing"
        case .volume: "Change volume"
        }
    }
}

public struct GestureActions: Equatable, Sendable {
    /// Nil when the buds report an action this app does not know.
    public var left, right: GestureAction?
}

public enum FitResult: UInt8, Sendable {
    case good = 1, poor = 2, notWorn = 9

    public var name: String {
        switch self {
        case .good: "Good seal"
        case .poor: "Try another tip size"
        case .notWorn: "Not in your ear"
        }
    }
}

/// Everything beyond the noise mode. A nil value or missing key means these buds did not report that setting.
public struct EarbudSettings: Equatable, Sendable {
    public var toggles: [BudToggle: Bool] = [:]
    public var gestures: [BudGesture: GestureActions] = [:]
    public var equalizer: EqualizerPreset?
    public var curve: EqualizerCurve?
    public var dimensionalAudio: DimensionalAudio?

    public init() {}
}
