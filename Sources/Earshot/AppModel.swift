import AppKit
import CoreAudio
import EarshotCore
import Observation
import OSLog
import UserNotifications

/// Records why the app acted. Read it with `log show --predicate 'subsystem == "local.earshot.Earshot"' --last 10m`.
private let log = Logger(subsystem: "local.earshot.Earshot", category: "app")

@MainActor
@Observable
final class AppModel {
    enum Place { case blocked, notPaired, away, connected, inUse }

    private(set) var place = Place.away
    private(set) var status: Status?
    private(set) var settings: EarbudSettings?
    private(set) var isSwitching = false
    private(set) var isReading = false
    private(set) var problem: String?
    private(set) var refusedShortcuts: Set<ShortcutAction> = []
    var preferences = Preferences.load() {
        didSet {
            guard preferences != oldValue else { return }
            preferences.save()
            if preferences.shortcuts != oldValue.shortcuts { registerShortcuts() }
            surroundingsChanged()
        }
    }

    @ObservationIgnored let surroundings = Surroundings()
    @ObservationIgnored private let link = BluetoothLink()
    @ObservationIgnored private let buds: Buds
    @ObservationIgnored private let audio = AudioMonitor()
    @ObservationIgnored private let hotkeys = Hotkeys()
    @ObservationIgnored private var automation = Automation()
    @ObservationIgnored private var autoSwitch = AutoSwitch()
    @ObservationIgnored private var alerts = BatteryAlerts()
    @ObservationIgnored private var isOnCall = false
    @ObservationIgnored private var microphoneChange: Task<Void, Never>?
    @ObservationIgnored private var nextCheck: Task<Void, Never>?

    init() {
        buds = Buds(transport: link)
    }

    func start() {
        buds.onNoiseChange = { [weak self] in self?.noticed($0) }
        link.onConnectionChange = { [weak self] in self?.connectionChanged() }
        audio.onChange = { [weak self] in self?.surroundingsChanged() }
        surroundings.onChange = { [weak self] in self?.surroundingsChanged() }
        Hotkeys.onPress = { [weak self] action in Task { await self?.run(action.command) } }
        link.start()
        audio.start()
        surroundings.start()
        registerShortcuts()
        Task { @MainActor in
            // Keeps the battery level and the time-based rules current.
            for minute in 1... {
                try? await Task.sleep(for: .seconds(60))
                surroundingsChanged()
                if minute % 5 == 0, place == .inUse { await refresh(quietly: true) }
            }
        }
    }

    // MARK: Switching

    /// Brings the buds and the Mac's sound here, from wherever they are.
    func useHere() async throws {
        guard !isSwitching else { return }
        isSwitching = true
        defer { isSwitching = false }
        // Buds that are busy with the phone can ignore the first attempts.
        for attempt in 1...3 {
            do {
                try await link.connect()
                // macOS adds the audio device a moment after the connection.
                if let output = await firstValue(within: 5, { self.budsAudio(kAudioObjectPropertyScopeOutput) }) {
                    log.notice("The buds are on this Mac, attempt \(attempt)")
                    AudioSystem.setOutput(output)
                    updatePlace()
                    await refresh(quietly: true)
                    return
                }
                // Bluetooth can stay up after the sound part has dropped. Only a fresh connection brings it back.
                log.notice("Connected without sound, reconnecting")
                link.disconnect()
                _ = await firstValue(within: 3) { self.link.isConnected ? nil : true }
            } catch {
                guard attempt < 3, ![.notAllowed, .notPaired].contains(error as? BudsError) else { throw error }
                try await Task.sleep(for: .seconds(1))
            }
        }
        throw BudsError.notConnected
    }

    private func firstValue<T>(within seconds: Double, _ read: () -> T?) async -> T? {
        let deadline = Date.now.addingTimeInterval(seconds)
        while true {
            if let value = read() { return value }
            guard Date.now < deadline else { return nil }
            try? await Task.sleep(for: .milliseconds(150))
        }
    }

    func disconnect() {
        autoSwitch.userDisconnected()
        link.disconnect()
    }

    private func connectionChanged() {
        updatePlace()
        log.notice("Connection changed, connected: \(self.link.isConnected)")
        if link.isConnected {
            automation = Automation()
            refreshSoon()
        } else {
            status = nil
            settings = nil
        }
        surroundingsChanged()
    }

    private func updatePlace() {
        let output = budsAudio(kAudioObjectPropertyScopeOutput)
        let now: Place = if BluetoothLink.isBlocked { .blocked } else if link.device == nil { .notPaired } else if !link.isConnected { .away }
            else if output != nil, output == AudioSystem.output { .inUse } else { .connected }
        if place != now { place = now }
    }

    private func budsAudio(_ scope: AudioObjectPropertyScope) -> AudioObjectID? {
        link.device?.addressString.flatMap { AudioSystem.device(address: $0, scope: scope) }
    }

    // MARK: Automation

    private func surroundingsChanged() {
        updatePlace()
        keepMacMicrophone()
        followMicrophone()
        switchAutomatically()
        guard place == .inUse, let status else { return }
        let time = Calendar.current.dateComponents([.hour, .minute], from: .now)
        let situation = Situation(app: surroundings.frontmostApp ?? lastApp, network: preferences.rules.contains { $0.network != nil } ? surroundings.network : nil,
                                  minute: (time.hour ?? 0) * 60 + (time.minute ?? 0), isOnCall: isOnCall)
        lastApp = situation.app
        if let sound = automation.change(for: situation, callMode: preferences.callMode, rules: preferences.rules, profiles: preferences.profiles,
                                         levels: preferences.levels, current: status.sound) {
            log.notice("Automatic change, on a call: \(self.isOnCall), to \(String(describing: sound.noise), privacy: .public)")
            Task { await attempt { try await self.apply(sound) } }
        }
    }

    @ObservationIgnored private var lastApp: String?

    /// Using the buds' microphone drops their sound to phone-call quality.
    private func keepMacMicrophone() {
        guard preferences.keepMacMicrophone, let budsMicrophone = budsAudio(kAudioObjectPropertyScopeInput), AudioSystem.input == budsMicrophone,
              let builtIn = AudioSystem.builtInMicrophone else { return }
        AudioSystem.setInput(builtIn)
    }

    /// Waits a moment both ways, so a short recording or a dropped second does not flip the mode.
    private func followMicrophone() {
        let inUse = !AudioSystem.appsUsingMicrophone.isEmpty
        guard inUse != isOnCall else {
            microphoneChange?.cancel()
            microphoneChange = nil
            return
        }
        guard microphoneChange == nil else { return }
        microphoneChange = Task { @MainActor in
            try? await Task.sleep(for: .seconds(inUse ? 1.5 : 3))
            guard !Task.isCancelled else { return }
            microphoneChange = nil
            isOnCall = inUse
            surroundingsChanged()
        }
    }

    private func switchAutomatically() {
        guard preferences.autoSwitch, place == .away || place == .connected || place == .inUse else { return }
        let isPlaying = AudioSystem.isPlaying, hasSound = budsAudio(kAudioObjectPropertyScopeOutput) != nil
        if !isSwitching, autoSwitch.shouldConnect(isPlaying: isPlaying, budsConnected: hasSound, now: .now) {
            log.notice("This Mac is playing without the buds, fetching them")
            Task { try? await useHere() }
        }
        nextCheck?.cancel()
        guard isPlaying, !hasSound else { return }
        nextCheck = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.1))
            if !Task.isCancelled { surroundingsChanged() }
        }
    }

    // MARK: Reading

    @ObservationIgnored private var pendingRefresh: Task<Void, Never>?

    private func refreshSoon() {
        pendingRefresh?.cancel()
        pendingRefresh = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { await refresh(quietly: true) }
        }
    }

    /// A quiet refresh keeps failures to itself, because nobody asked for it.
    func refresh(quietly: Bool = false) async {
        guard link.isConnected else { return }
        if !quietly { problem = nil }
        isReading = true
        defer { isReading = false }
        do {
            let latest = try await buds.status()
            noticed(latest.noise)
            status = latest
            problem = nil
            if automation.source == .user { remember(latest.noise) }
            if preferences.batteryAlerts { alerts.alerts(for: latest.batteries).forEach(notify) }
            surroundingsChanged()
        } catch {
            if !quietly { problem = Self.describe(error) }
        }
    }

    /// A mode this app did not set was chosen on the buds or the phone, so it counts as the user's choice.
    private func noticed(_ noise: NoiseState) {
        guard let known = status, known.noise != noise else { return }
        log.notice("Changed outside the app to \(String(describing: noise), privacy: .public)")
        status?.noise = noise
        automation.userChose(SoundState(noise: noise, equalizer: known.equalizer))
        remember(noise)
    }

    func loadSettings() async {
        isReading = true
        defer { isReading = false }
        await attempt { self.settings = try await self.buds.settings() }
    }

    // MARK: Changing

    func setNoise(_ noise: NoiseState, manualStrength: Bool = false) async throws {
        try await apply(SoundState(noise: noise), manualStrength: manualStrength)
        if let status { automation.userChose(status.sound) }
        remember(noise)
    }

    func setMode(_ mode: NoiseMode) async throws { try await setNoise(preferences.levels.state(for: mode)) }

    func apply(_ profile: SoundProfile) async throws {
        try await apply(profile.sound)
        if let status { automation.userChose(status.sound) }
        remember(profile.sound.noise)
    }

    private func apply(_ sound: SoundState, manualStrength: Bool = false) async throws {
        log.notice("Setting \(String(describing: sound.noise), privacy: .public)")
        // Shown at once. A failure below reads the real state again.
        status?.noise = sound.noise
        do {
            status?.noise = try await buds.setNoise(sound.noise, manualStrength: manualStrength)
            if manualStrength { settings?.toggles[.adaptiveANC] = false }
            if let equalizer = sound.equalizer, equalizer != status?.equalizer { try await set(equalizer) }
        } catch {
            await refresh(quietly: true)
            throw error
        }
    }

    func set(_ toggle: BudToggle, _ isOn: Bool) async throws {
        try await buds.set(toggle, isOn)
        settings?.toggles[toggle] = isOn
    }

    func set(_ preset: EqualizerPreset) async throws {
        try await buds.set(preset)
        status?.equalizer = preset
        settings?.equalizer = preset
    }

    func set(_ curve: EqualizerCurve) async throws {
        try await buds.set(curve)
        status?.equalizer = .custom
        settings?.equalizer = .custom
        settings?.curve = curve
    }

    func set(_ dimensionalAudio: DimensionalAudio) async throws {
        settings?.dimensionalAudio = try await buds.set(dimensionalAudio)
    }

    func set(_ gesture: BudGesture, _ action: GestureAction, for ear: Ear) async throws {
        try await buds.set(gesture, action, for: ear)
        if ear != .right { settings?.gestures[gesture]?.left = action }
        if ear != .left { settings?.gestures[gesture]?.right = action }
    }

    func startFinding(_ ear: Ear) async throws { try await buds.startFinding(ear) }
    func stopFinding() async throws { try await buds.stopFinding() }
    func fitTest() async throws -> (left: FitResult, right: FitResult) { try await buds.fitTest() }

    /// Runs a change from the interface and shows what went wrong, if anything.
    @discardableResult
    func attempt(_ change: () async throws -> Void) async -> Bool {
        do {
            try await change()
            problem = nil
            return true
        } catch {
            problem = Self.describe(error)
            return false
        }
    }

    private func remember(_ noise: NoiseState) { preferences.levels.remember(noise) }

    // MARK: Commands

    func run(_ command: Command) async {
        await attempt { _ = try await self.answer(command) }
    }

    /// Carries out a command from a shortcut, a link or the command-line tool, and describes the result.
    func answer(_ command: Command) async throws -> String {
        switch command {
        case .use: try await useHere()
        case .disconnect:
            disconnect()
            return "Disconnected from this Mac."
        case .cycle: try await setMode((try await currentStatus()).noise.mode.next)
        case .mode(let mode): try await setMode(mode)
        case .strength(let level): try await setNoise(NoiseState(mode: .noiseCancelling, level: level), manualStrength: true)
        case .transparency(let level): try await setNoise(NoiseState(mode: .transparency, level: level.rawValue))
        case .equalizer(let preset): try await set(preset)
        case .profile(let name):
            guard let profile = preferences.profiles.first(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
                throw CommandProblem(message: "There is no profile called \(name).")
            }
            try await apply(profile)
        case .set(let toggle, let isOn): try await set(toggle, isOn)
        case .gesture(let gesture, let ear, let action): try await set(gesture, action, for: ear)
        case .dimensionalAudio(let isOn):
            guard var audio = try await buds.settings().dimensionalAudio else { throw BudsError.unsupported }
            audio.isOn = isOn
            try await set(audio)
        case .settings: return describe(try await buds.settings())
        case .status: break
        }
        return describe(try await currentStatus())
    }

    private func currentStatus() async throws -> Status {
        let latest = try await buds.status()
        status = latest
        return latest
    }

    private func describe(_ status: Status) -> String {
        updatePlace()
        let level = switch status.noise.mode {
        case .off: ""
        case .noiseCancelling: " \(status.noise.level + 1)/20"
        case .transparency: TransparencyLevel(rawValue: status.noise.level).map { ", \($0.name.lowercased())" } ?? ""
        }
        let batteries = [("left", status.batteries.left), ("right", status.batteries.right), ("case", status.batteries.chargingCase)]
            .compactMap { name, battery in battery.map { "\(name) \($0.percent)%\($0.isCharging ? " charging" : "")" } }
        return """
        Sound:     \(place == .inUse ? "playing on the buds" : "not going to the buds")
        Noise:     \(status.noise.mode.name)\(level)
        Equalizer: \(status.equalizer?.name ?? "unknown")
        Battery:   \(batteries.joined(separator: ", "))
        Firmware:  \(status.firmware ?? "unknown")
        """
    }

    private func describe(_ settings: EarbudSettings) -> String {
        var lines = BudToggle.allCases.map { "\($0): \(settings.toggles[$0].map { $0 ? "on" : "off" } ?? "not available")" }
        lines.append("dimensional: \(settings.dimensionalAudio.map { $0.isOn ? "on" : "off" } ?? "not available")")
        lines += BudGesture.allCases.compactMap { gesture in
            settings.gestures[gesture].map { "\(gesture): left \($0.left.map { "\($0)" } ?? "unknown"), right \($0.right.map { "\($0)" } ?? "unknown")" }
        }
        return lines.joined(separator: "\n")
    }

    static func describe(_ error: any Error) -> String {
        (error as? BudsError)?.message ?? (error as? CommandProblem)?.message ?? error.localizedDescription
    }

    // MARK: Shortcuts and notifications

    private func registerShortcuts() { refusedShortcuts = hotkeys.register(preferences.shortcuts) }

    /// Lets the settings window record a combination that is already in use here.
    func pauseShortcuts(_ paused: Bool) { paused ? _ = hotkeys.register([:]) : registerShortcuts() }

    private func notify(_ alert: BatteryAlert) {
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = "Redmi Buds battery"
        content.body = alert.message
        Task {
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }
}

struct CommandProblem: Error { let message: String }

extension Status {
    var sound: SoundState { SoundState(noise: noise, equalizer: equalizer) }
}
