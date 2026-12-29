import Foundation

public enum ShortcutAction: String, Codable, CaseIterable, Sendable {
    case use, cycle, noiseCancelling, transparency, off

    public var name: String {
        switch self {
        case .use: "Use on this Mac"
        case .cycle: "Next noise mode"
        case .noiseCancelling: "Noise cancellation"
        case .transparency: "Transparency"
        case .off: "Off"
        }
    }

    public var command: Command {
        switch self {
        case .use: .use
        case .cycle: .cycle
        case .noiseCancelling: .mode(.noiseCancelling)
        case .transparency: .mode(.transparency)
        case .off: .mode(.off)
        }
    }
}

public struct KeyCombo: Codable, Equatable, Sendable {
    /// A virtual key code and Carbon modifier flags, as the hotkey API takes them.
    public var keyCode, modifiers: UInt32
    public var label: String

    public init(keyCode: UInt32, modifiers: UInt32, label: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.label = label
    }
}

public struct Preferences: Codable, Equatable, Sendable {
    public var autoSwitch = true
    public var callMode = true
    public var keepMacMicrophone = true
    public var batteryAlerts = true
    public var levels = NoiseLevels()
    public var profiles: [SoundProfile] = []
    public var rules: [Rule] = []
    public var shortcuts: [String: KeyCombo] = Self.defaultShortcuts

    /// Control, Option and Command together, which few apps use.
    public static let defaultShortcuts: [String: KeyCombo] = {
        let modifiers: UInt32 = 0x1000 | 0x0800 | 0x0100
        return [
            ShortcutAction.use.rawValue: KeyCombo(keyCode: 46, modifiers: modifiers, label: "⌃⌥⌘M"),
            ShortcutAction.cycle.rawValue: KeyCombo(keyCode: 45, modifiers: modifiers, label: "⌃⌥⌘N"),
        ]
    }()

    public init() {}

    /// Settings added in a later version keep their default instead of discarding everything that was saved.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { (try? values.decodeIfPresent(T.self, forKey: key)) ?? fallback }
        autoSwitch = read(.autoSwitch, autoSwitch)
        callMode = read(.callMode, callMode)
        keepMacMicrophone = read(.keepMacMicrophone, keepMacMicrophone)
        batteryAlerts = read(.batteryAlerts, batteryAlerts)
        levels = read(.levels, levels)
        profiles = read(.profiles, profiles)
        rules = read(.rules, rules)
        shortcuts = read(.shortcuts, shortcuts)
    }

    private static let key = "preferences"

    public static func load(from defaults: UserDefaults = .standard) -> Preferences {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Preferences.self, from: $0) } ?? Preferences()
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }
}
