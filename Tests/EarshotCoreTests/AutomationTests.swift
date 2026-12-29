import Foundation
import Testing
@testable import EarshotCore

@Suite struct AutomationTests {
    private let off = SoundState(noise: NoiseState(mode: .off, level: 0), equalizer: .balanced)
    private let editor = Rule(app: .init(bundleID: "editor", name: "Editor"), action: .mode(.noiseCancelling))

    private func change(_ automation: inout Automation, _ situation: Situation, rules: [Rule] = [], profiles: [SoundProfile] = [],
                        callMode: Bool = true, current: SoundState) -> SoundState? {
        automation.change(for: situation, callMode: callMode, rules: rules, profiles: profiles, levels: NoiseLevels(), current: current)
    }

    @Test func aCallUsesTransparencyAndThenGoesBack() throws {
        var automation = Automation()
        let during = try #require(change(&automation, Situation(isOnCall: true), current: off))
        #expect(during.noise.mode == .transparency)
        #expect(change(&automation, Situation(isOnCall: true), current: during) == nil)
        #expect(change(&automation, Situation(), current: during) == off)
    }

    @Test func callModeCanBeTurnedOff() {
        var automation = Automation()
        #expect(change(&automation, Situation(isOnCall: true), callMode: false, current: off) == nil)
    }

    @Test func aManualChangeDuringACallIsKept() throws {
        var automation = Automation()
        _ = change(&automation, Situation(isOnCall: true), current: off)
        let chosen = SoundState(noise: NoiseState(mode: .noiseCancelling, level: 4), equalizer: .balanced)
        automation.userChose(chosen)
        #expect(change(&automation, Situation(isOnCall: true), current: chosen) == nil)
        #expect(change(&automation, Situation(), current: chosen) == nil)
    }

    @Test func aCallInterruptsARuleAndTheRuleResumes() throws {
        var automation = Automation()
        let focused = try #require(change(&automation, Situation(app: "editor"), rules: [editor], current: off))
        #expect(focused.noise.mode == .noiseCancelling)
        let call = try #require(change(&automation, Situation(app: "editor", isOnCall: true), rules: [editor], current: focused))
        #expect(change(&automation, Situation(app: "editor"), rules: [editor], current: call) == focused)
        #expect(change(&automation, Situation(app: "mail"), rules: [editor], current: focused) == off)
    }

    @Test func leavingAProfileRestoresTheEqualizer() throws {
        let profile = SoundProfile(name: "Bass", sound: SoundState(noise: NoiseState(mode: .off, level: 0), equalizer: .bass))
        let rules = [Rule(app: .init(bundleID: "music", name: "Music"), action: .profile(profile.id)), editor]
        var automation = Automation()
        let music = try #require(change(&automation, Situation(app: "music"), rules: rules, profiles: [profile], current: off))
        #expect(music.equalizer == .bass)
        #expect(change(&automation, Situation(app: "editor"), rules: rules, profiles: [profile], current: music)?.equalizer == .balanced)
    }

    @Test func rulesNeedEveryConditionAndAtLeastOne() {
        let hours = Rule.Hours(start: 22 * 60, end: 6 * 60)
        let rule = Rule(network: "Library", hours: hours, action: .mode(.off))
        #expect(rule.matches(Situation(network: "Library", minute: 23 * 60)))
        #expect(rule.matches(Situation(network: "Library", minute: 60)))
        #expect(!rule.matches(Situation(network: "Library", minute: 12 * 60)))
        #expect(!rule.matches(Situation(network: "Home", minute: 60)))
        #expect(!Rule(action: .mode(.off)).matches(Situation()))
        var paused = rule
        paused.isOn = false
        #expect(!paused.matches(Situation(network: "Library", minute: 60)))
    }

    @Test func aRuleWithADeletedProfileIsSkipped() {
        var automation = Automation()
        let orphan = Rule(app: .init(bundleID: "editor", name: "Editor"), action: .profile(UUID()))
        #expect(change(&automation, Situation(app: "editor"), rules: [orphan], current: off) == nil)
        #expect(automation.source == .user)
    }
}

@Suite struct AutoSwitchTests {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    private func asks(_ policy: inout AutoSwitch, playing: Bool = true, connected: Bool = false, at seconds: Double) -> Bool {
        policy.shouldConnect(isPlaying: playing, budsConnected: connected, now: start.addingTimeInterval(seconds))
    }

    @Test func ignoresShortSoundsThenConnectsAndBacksOff() {
        var policy = AutoSwitch()
        #expect(!asks(&policy, at: 0))
        #expect(!asks(&policy, playing: false, at: 1))
        #expect(!asks(&policy, at: 2))
        #expect(asks(&policy, at: 4))
        #expect(!asks(&policy, at: 20))
        #expect(asks(&policy, at: 35))
        #expect(!asks(&policy, at: 70))
        #expect(asks(&policy, at: 96))
    }

    @Test func neverFightsTheUser() {
        var policy = AutoSwitch()
        #expect(!asks(&policy, connected: true, at: 0))
        #expect(!asks(&policy, connected: true, at: 10))
        policy.userDisconnected()
        #expect(!asks(&policy, at: 20))
        #expect(!asks(&policy, at: 900))
        _ = asks(&policy, connected: true, at: 1000)
        _ = asks(&policy, at: 1001)
        #expect(asks(&policy, at: 1004))
    }
}

@Suite struct AlertAndCommandTests {
    private func buds(_ left: Int, _ right: Int, charging: Bool = false) -> Batteries {
        Batteries(left: Battery(percent: left, isCharging: charging), right: Battery(percent: right, isCharging: charging))
    }

    private func check(_ alerts: inout BatteryAlerts, _ batteries: Batteries) -> [BatteryAlert] { alerts.alerts(for: batteries) }

    @Test func warnsOncePerDischarge() {
        var alerts = BatteryAlerts()
        #expect(check(&alerts, buds(40, 40)).isEmpty)
        #expect(check(&alerts, buds(20, 24)) == [.low(percent: 20)])
        #expect(check(&alerts, buds(18, 22)).isEmpty)
        #expect(check(&alerts, buds(19, 23, charging: true)).isEmpty)
        _ = check(&alerts, buds(90, 90))
        #expect(check(&alerts, buds(15, 16)) == [.low(percent: 15)])
    }

    @Test func warnsWhenOneBudDrainsFaster() {
        var alerts = BatteryAlerts()
        #expect(check(&alerts, buds(80, 50)) == [.uneven(lower: .right, difference: 30)])
        #expect(check(&alerts, buds(75, 40)).isEmpty)
        #expect(check(&alerts, Batteries(left: Battery(percent: 60, isCharging: false))).isEmpty)
    }

    @Test func parsesCommandsAndLinks() throws {
        #expect(Command(words: ["anc"]) == .mode(.noiseCancelling))
        #expect(Command(words: ["ANC", "20"]) == .strength(19))
        #expect(Command(words: ["anc", "21"]) == nil)
        #expect(Command(words: ["anc", "0"]) == nil)
        #expect(Command(words: ["transparency", "voice"]) == .transparency(.voice))
        #expect(Command(words: ["eq", "bass"]) == .equalizer(.bass))
        #expect(Command(words: ["profile", "Deep", "work"]) == .profile("Deep work"))
        #expect(Command(words: ["off", "now"]) == nil)
        #expect(Command(words: ["set", "adaptivesound", "on"]) == .set(.adaptiveSound, true))
        #expect(Command(words: ["gesture", "hold", "left", "assistant"]) == .gesture(.hold, .left, .assistant))
        #expect(Command(words: ["gesture", "swipe", "left", "assistant"]) == nil)
        #expect(Command(url: try #require(URL(string: "earshot://set/dualConnection/off"))) == nil)
        #expect(Command(words: []) == nil)
        #expect(Command(url: try #require(URL(string: "earshot://anc/15"))) == .strength(14))
        #expect(Command(url: try #require(URL(string: "earshot://profile/Deep%20work"))) == .profile("Deep work"))
        #expect(Command(url: try #require(URL(string: "https://anc/15"))) == nil)
    }

    @Test func savedPreferencesSurviveMissingAndBrokenFields() throws {
        let old = Data(#"{"callMode":false,"rules":"broken"}"#.utf8)
        let loaded = try JSONDecoder().decode(Preferences.self, from: old)
        #expect(!loaded.callMode && loaded.autoSwitch && loaded.rules.isEmpty)
        #expect(loaded.shortcuts == Preferences.defaultShortcuts)
        #expect(try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(loaded)) == loaded)
    }
}
