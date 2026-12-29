import Foundation

/// The strengths to return to when a mode is switched on, since the buds do not keep them per mode.
public struct NoiseLevels: Codable, Equatable, Sendable {
    public var noiseCancelling: UInt8 = 19
    public var transparency: UInt8 = 0

    public init() {}

    public func state(for mode: NoiseMode) -> NoiseState {
        NoiseState(mode: mode, level: mode == .transparency ? transparency : noiseCancelling)
    }

    public mutating func remember(_ state: NoiseState) {
        switch state.mode {
        case .off: break
        case .noiseCancelling: noiseCancelling = state.level
        case .transparency: transparency = state.level
        }
    }
}

public struct SoundState: Codable, Equatable, Sendable {
    public var noise: NoiseState
    /// Nil leaves the equalizer alone.
    public var equalizer: EqualizerPreset?

    public init(noise: NoiseState, equalizer: EqualizerPreset? = nil) {
        self.noise = noise
        self.equalizer = equalizer
    }
}

public struct SoundProfile: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    public var sound: SoundState

    public init(name: String, sound: SoundState) {
        self.name = name
        self.sound = sound
    }
}

public struct Rule: Codable, Equatable, Identifiable, Sendable {
    public enum Action: Codable, Hashable, Sendable {
        case mode(NoiseMode), profile(UUID)
    }

    public struct App: Codable, Equatable, Sendable {
        public var bundleID: String
        public var name: String

        public init(bundleID: String, name: String) {
            self.bundleID = bundleID
            self.name = name
        }
    }

    /// Minutes since midnight. An end before the start runs past midnight.
    public struct Hours: Codable, Equatable, Sendable {
        public var start, end: Int

        public init(start: Int, end: Int) {
            self.start = start
            self.end = end
        }

        func contains(_ minute: Int) -> Bool {
            start <= end ? (start..<end).contains(minute) : minute >= start || minute < end
        }
    }

    public var id = UUID()
    public var isOn = true
    public var app: App?
    public var network: String?
    public var hours: Hours?
    public var action: Action

    public init(app: App? = nil, network: String? = nil, hours: Hours? = nil, action: Action) {
        self.app = app
        self.network = network
        self.hours = hours
        self.action = action
    }

    /// Every condition that is set must hold. A rule without conditions never applies.
    func matches(_ situation: Situation) -> Bool {
        guard isOn, app != nil || network != nil || hours != nil else { return false }
        return (app == nil || app?.bundleID == situation.app)
            && (network == nil || network == situation.network)
            && (hours?.contains(situation.minute) ?? true)
    }
}

public struct Situation: Equatable, Sendable {
    public var app: String?
    public var network: String?
    public var minute: Int
    public var isOnCall: Bool

    public init(app: String? = nil, network: String? = nil, minute: Int = 0, isOnCall: Bool = false) {
        self.app = app
        self.network = network
        self.minute = minute
        self.isOnCall = isOnCall
    }
}

/// Decides when calls and rules change the sound, and what to go back to afterwards.
public struct Automation: Sendable {
    public enum Source: Equatable, Sendable {
        case user, call, rule(UUID)
    }

    public private(set) var source = Source.user
    private var usersChoice: SoundState?

    public init() {}

    /// The sound to switch to, or nil to leave it. A call beats every rule, and the first matching rule wins.
    public mutating func change(for situation: Situation, callMode: Bool, rules: [Rule], profiles: [SoundProfile],
                                levels: NoiseLevels, current: SoundState) -> SoundState? {
        let rule = rules.first { $0.matches(situation) && Self.sound(for: $0.action, profiles, levels) != nil }
        let next: Source = callMode && situation.isOnCall ? .call : rule.map { .rule($0.id) } ?? .user
        guard next != source else { return nil }
        if source == .user { usersChoice = current }
        source = next

        var target: SoundState?
        switch next {
        case .user:
            target = usersChoice
            usersChoice = nil
        case .call:
            target = SoundState(noise: levels.state(for: .transparency))
        case .rule:
            target = rule.flatMap { Self.sound(for: $0.action, profiles, levels) }
        }
        // A rule's profile may have changed the equalizer, so leaving it puts the user's preset back.
        if target?.equalizer == nil { target?.equalizer = usersChoice?.equalizer }
        return target == current ? nil : target
    }

    /// A manual change wins until the current call or rule ends, and is kept after that.
    public mutating func userChose(_ sound: SoundState) {
        if source != .user { usersChoice = sound }
    }

    private static func sound(for action: Rule.Action, _ profiles: [SoundProfile], _ levels: NoiseLevels) -> SoundState? {
        switch action {
        case .mode(let mode): SoundState(noise: levels.state(for: mode))
        case .profile(let id): profiles.first { $0.id == id }?.sound
        }
    }
}

/// Decides when to fetch buds that are connected elsewhere because this Mac started playing.
public struct AutoSwitch: Sendable {
    /// Long enough to ignore alert sounds.
    static let sustainedPlayback: TimeInterval = 2
    private static let firstRetry: TimeInterval = 30, longestRetry: TimeInterval = 600

    private var playingSince: Date?
    private var nextAttempt = Date.distantPast
    private var retryDelay = Self.firstRetry
    /// Set when the user sends the buds away, so the Mac does not pull them straight back.
    private var isPaused = false

    public init() {}

    public mutating func shouldConnect(isPlaying: Bool, budsConnected: Bool, now: Date) -> Bool {
        if budsConnected {
            self = AutoSwitch()
            return false
        }
        guard isPlaying else {
            playingSince = nil
            return false
        }
        let since = playingSince ?? now
        playingSince = since
        guard !isPaused, now.timeIntervalSince(since) >= Self.sustainedPlayback, now >= nextAttempt else { return false }
        // Looking for absent buds disturbs other Bluetooth devices, so failed attempts get rarer.
        nextAttempt = now.addingTimeInterval(retryDelay)
        retryDelay = min(retryDelay * 2, Self.longestRetry)
        return true
    }

    public mutating func userDisconnected() { isPaused = true }
}

public enum BatteryAlert: Equatable, Sendable {
    case low(percent: Int), uneven(lower: Ear, difference: Int)

    public var message: String {
        switch self {
        case .low(let percent): "\(percent)% left. Put the buds in the case soon."
        case .uneven(let ear, let difference): "The \(ear.rawValue == 1 ? "left" : "right") bud is \(difference) points lower than the other. Check that it charges in the case."
        }
    }
}

/// Warns once per discharge, not on every reading.
public struct BatteryAlerts: Sendable {
    private var warnedLow = false, warnedUneven = false

    public init() {}

    public mutating func alerts(for batteries: Batteries) -> [BatteryAlert] {
        var alerts: [BatteryAlert] = []
        let inUse = [batteries.left, batteries.right].compactMap { $0 }.filter { !$0.isCharging }.map(\.percent)
        if let lowest = inUse.min() {
            if lowest <= 20, !warnedLow { alerts.append(.low(percent: lowest)); warnedLow = true }
            if lowest >= 30 { warnedLow = false }
        }
        if inUse.count == 2, let left = batteries.left?.percent, let right = batteries.right?.percent {
            let difference = abs(left - right)
            if difference >= 25, !warnedUneven { alerts.append(.uneven(lower: left < right ? .left : .right, difference: difference)); warnedUneven = true }
            if difference < 15 { warnedUneven = false }
        }
        return alerts
    }
}
