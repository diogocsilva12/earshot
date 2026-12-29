import Foundation

/// What the command-line tool and `earshot://` links can ask for.
public enum Command: Equatable, Sendable {
    case status, cycle, use, disconnect
    case mode(NoiseMode), strength(UInt8), transparency(TransparencyLevel)
    case equalizer(EqualizerPreset), profile(String)
    case settings, set(BudToggle, Bool), dimensionalAudio(Bool), gesture(BudGesture, Ear, GestureAction)

    public static let help = """
    earshot status                                 show battery and noise mode
    earshot use                                    switch the buds to this Mac
    earshot disconnect                             let go of the buds
    earshot anc [1-20]                             noise cancellation, optionally with a strength
    earshot transparency [regular|voice|ambient]   transparency, optionally with a level
    earshot off                                    turn noise control off
    earshot cycle                                  next noise mode
    earshot eq balanced|voice|bass|treble|custom   equalizer preset
    earshot profile <name>                         apply a saved sound profile
    earshot settings                               show every earbud setting
    earshot dimensional on|off                     dimensional audio
    earshot set <setting> on|off                   \(names(BudToggle.allCases))
    earshot gesture <gesture> left|right|both <action>
        gestures: \(names(BudGesture.allCases))
        actions:  assistant, playPause, previous, next, volumeUp, volumeDown, noiseControl, volume, none
    """

    public init?(words: [String]) {
        guard let verb = words.first?.lowercased() else { return nil }
        let argument = words.count > 1 ? words.dropFirst().joined(separator: " ") : nil
        switch (verb, argument) {
        case ("status", nil): self = .status
        case ("cycle", nil): self = .cycle
        case ("use", nil): self = .use
        case ("disconnect", nil): self = .disconnect
        case ("off", nil): self = .mode(.off)
        case ("anc", nil): self = .mode(.noiseCancelling)
        case ("transparency", nil): self = .mode(.transparency)
        case ("anc", let text?):
            guard let shown = UInt8(text), (1...20).contains(shown) else { return nil }
            self = .strength(shown - 1)
        case ("transparency", let text?):
            guard let level = Self.match(text, TransparencyLevel.allCases) else { return nil }
            self = .transparency(level)
        case ("eq", let text?):
            guard let preset = Self.match(text, EqualizerPreset.allCases) else { return nil }
            self = .equalizer(preset)
        case ("profile", let name?): self = .profile(name)
        case ("settings", nil): self = .settings
        case ("dimensional", let text?):
            guard let isOn = Self.onOrOff(text) else { return nil }
            self = .dimensionalAudio(isOn)
        case ("set", _):
            guard words.count == 3, let toggle = Self.match(words[1], BudToggle.allCases), let isOn = Self.onOrOff(words[2]) else { return nil }
            self = .set(toggle, isOn)
        case ("gesture", _):
            guard words.count == 4, let gesture = Self.match(words[1], BudGesture.allCases), let ear = Self.match(words[2], Ear.allCases),
                  let action = Self.match(words[3], gesture.actions) else { return nil }
            self = .gesture(gesture, ear, action)
        default: return nil
        }
    }

    /// `earshot://anc/15`. Links can come from a web page, so they reach only the everyday controls.
    public init?(url: URL) {
        guard url.scheme?.lowercased() == "earshot", let host = url.host() else { return nil }
        self.init(words: [host] + url.pathComponents.filter { $0 != "/" })
        switch self {
        case .settings, .set, .dimensionalAudio, .gesture: return nil
        default: break
        }
    }

    private static func match<T>(_ text: String, _ cases: [T]) -> T? {
        cases.first { "\($0)".lowercased() == text.lowercased() }
    }

    private static func names<T>(_ cases: [T]) -> String { cases.map { "\($0)" }.joined(separator: ", ") }

    private static func onOrOff(_ text: String) -> Bool? { ["on": true, "off": false][text.lowercased()] }
}
