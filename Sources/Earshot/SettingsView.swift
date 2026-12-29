import EarshotCore
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        TabView {
            GeneralTab().tabItem { Label("General", systemImage: "gearshape") }
            EarbudsTab().tabItem { Label("Earbuds", systemImage: "earbuds") }
            SoundTab().tabItem { Label("Sound", systemImage: "slider.vertical.3") }
            RulesTab().tabItem { Label("Rules", systemImage: "wand.and.stars") }
        }
        .frame(width: 560, height: 560)
        .task { await model.loadSettings() }
    }
}

private struct GeneralTab: View {
    @Environment(AppModel.self) private var model
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginProblem: String?

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Switching") {
                Toggle(isOn: $model.preferences.autoSwitch) {
                    Text("Bring the buds here when this Mac starts playing")
                    Text("Connects them if they are on your iPhone. Disconnecting by hand pauses this until you switch back.")
                }
                Toggle(isOn: $model.preferences.keepMacMicrophone) {
                    Text("Keep the Mac's microphone")
                    Text("Using the buds' microphone lowers their sound to phone-call quality.")
                }
            }
            Section("Calls and battery") {
                Toggle(isOn: $model.preferences.callMode) {
                    Text("Transparency during calls")
                    Text("Starts when an app uses a microphone, then goes back to your previous mode.")
                }
                Toggle(isOn: $model.preferences.batteryAlerts) {
                    Text("Battery alerts")
                    Text("At 20%, or when one bud drains much faster than the other.")
                }
            }
            Section("Shortcuts") {
                ForEach(ShortcutAction.allCases, id: \.self) { action in
                    LabeledContent {
                        ShortcutRecorder(action: action)
                    } label: {
                        Text(action.name)
                        if model.refusedShortcuts.contains(action) { Text("Another app already uses this.").foregroundStyle(.orange) }
                    }
                }
            }
            Section {
                Toggle("Open at login", isOn: $opensAtLogin)
                    .onChange(of: opensAtLogin) { _, isOn in
                        do {
                            if isOn { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                            loginProblem = nil
                        } catch {
                            loginProblem = error.localizedDescription
                            opensAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
                if let loginProblem { Text(loginProblem).foregroundStyle(.orange) }
            }
        }
        .formStyle(.grouped)
    }
}

private struct ShortcutRecorder: View {
    @Environment(AppModel.self) private var model
    let action: ShortcutAction
    @State private var monitor: Any?

    var body: some View {
        HStack {
            Button(monitor != nil ? "Press keys…" : model.preferences.shortcuts[action.rawValue]?.label ?? "Record") {
                monitor == nil ? start() : stop()
            }
            if monitor == nil, model.preferences.shortcuts[action.rawValue] != nil {
                Button("Clear", systemImage: "xmark.circle.fill") { model.preferences.shortcuts[action.rawValue] = nil }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
            }
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        model.pauseShortcuts(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { stop() } else if let combo = KeyCombo(event) {
                for (other, used) in model.preferences.shortcuts where used.label == combo.label { model.preferences.shortcuts[other] = nil }
                model.preferences.shortcuts[action.rawValue] = combo
                stop()
            }
            return nil
        }
    }

    private func stop() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        model.pauseShortcuts(false)
    }
}

/// Shown instead of controls that need the buds.
private struct NeedsBuds<Content: View>: View {
    @Environment(AppModel.self) private var model
    @ViewBuilder let content: (EarbudSettings) -> Content

    var body: some View {
        if let settings = model.settings {
            Form {
                if let problem = model.problem { Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                content(settings)
            }
            .formStyle(.grouped)
        } else if model.isReading {
            ProgressView("Reading the buds…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView {
                Label("Settings not loaded", systemImage: "earbuds")
            } description: {
                Text(model.problem ?? "Connect the buds to this Mac to change these settings.")
            } actions: {
                Button("Try Again") { Task { await model.loadSettings() } }
            }
        }
    }
}

private struct EarbudsTab: View {
    @Environment(AppModel.self) private var model
    @State private var fit: String?
    @State private var isTesting = false
    @State private var isFinding = false

    var body: some View {
        NeedsBuds { settings in
            Section {
                ForEach(BudToggle.allCases, id: \.self) { toggle in
                    if let isOn = settings.toggles[toggle] {
                        Toggle(isOn: Binding(
                            get: { isOn },
                            set: { value in Task { await model.attempt { try await model.set(toggle, value) } } }
                        )) {
                            Text(toggle.name)
                            Text(toggle.detail)
                        }
                    }
                }
            }
            Section("Gestures") {
                Grid(alignment: .leading, verticalSpacing: 8) {
                    GridRow {
                        Text("")
                        Text("Left").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                        Text("Right").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                    }
                    ForEach(BudGesture.allCases, id: \.self) { gesture in
                        if let actions = settings.gestures[gesture] {
                            GridRow {
                                Text(gesture.name).frame(maxWidth: .infinity, alignment: .leading)
                                actionPicker(gesture, .left, actions.left)
                                actionPicker(gesture, .right, actions.right)
                            }
                        }
                    }
                }
            }
            Section("Tools") {
                LabeledContent {
                    Button(isTesting ? "Testing…" : "Start") { testFit() }.disabled(isTesting)
                } label: {
                    Text("Ear tip fit test")
                    Text(fit ?? "Wear both buds in a quiet place. Plays a sound for a few seconds.")
                }
                LabeledContent {
                    Button(isFinding ? "Stop" : "Play Sound") { find() }
                } label: {
                    Text("Find earphones")
                    Text("Loud. Only plays when neither bud is in an ear.")
                }
            }
        }
        .onDisappear { if isFinding { find() } }
    }

    private func actionPicker(_ gesture: BudGesture, _ ear: Ear, _ action: GestureAction?) -> some View {
        Picker("\(gesture.name), \(ear == .left ? "left" : "right")", selection: Binding(
            get: { action },
            set: { chosen in if let chosen { Task { await model.attempt { try await model.set(gesture, chosen, for: ear) } } } }
        )) {
            if action == nil { Text("Unknown").tag(GestureAction?.none) }
            ForEach(gesture.actions, id: \.self) { Text($0.name).tag(Optional($0)) }
        }
        .labelsHidden()
        .frame(width: 165, alignment: .trailing)
    }

    private func testFit() {
        isTesting = true
        Task {
            fit = nil
            await model.attempt {
                let result = try await model.fitTest()
                fit = "Left: \(result.left.name). Right: \(result.right.name)."
            }
            isTesting = false
        }
    }

    private func find() {
        let start = !isFinding
        Task {
            let worked = await model.attempt { if start { try await model.startFinding(.both) } else { try await model.stopFinding() } }
            if worked { isFinding = start }
        }
    }
}

private struct SoundTab: View {
    @Environment(AppModel.self) private var model
    @State private var editedCurve: EqualizerCurve?
    @State private var profileName = ""

    var body: some View {
        NeedsBuds { settings in
            Section("Equalizer") {
                if let equalizer = settings.equalizer {
                    Picker("Preset", selection: Binding(
                        get: { equalizer },
                        set: { preset in Task { await model.attempt { try await model.set(preset) } } }
                    )) {
                        ForEach(EqualizerPreset.allCases, id: \.self) { Text($0.name) }
                    }
                }
                if let curve = editedCurve ?? settings.curve {
                    HStack(alignment: .bottom, spacing: 4) {
                        ForEach(curve.bands.indices, id: \.self) { index in BandSlider(curve: curve, index: index, change: edit) }
                    }
                    HStack {
                        Text("Applying selects the Custom preset.").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Flat") {
                            var flat = curve
                            for index in flat.bands.indices { flat.bands[index].gain = 0 }
                            editedCurve = flat
                        }
                        Button("Apply") {
                            Task { if await model.attempt({ try await model.set(curve) }) { editedCurve = nil } }
                        }
                        .disabled(editedCurve == nil)
                    }
                }
            }
            if let audio = settings.dimensionalAudio {
                Section("Dimensional audio") {
                    Toggle("Dimensional audio", isOn: dimensional(audio) { $0.isOn = $1 } get: { $0.isOn })
                    if let headTracking = audio.headTracking {
                        Toggle("Head tracking", isOn: dimensional(audio) { $0.headTracking = $1 } get: { _ in headTracking })
                    }
                }
            }
            profiles
        }
    }

    private var profiles: some View {
        Section {
            ForEach(model.preferences.profiles) { profile in
                LabeledContent {
                    Button("Use") { Task { await model.attempt { try await model.apply(profile) } } }
                    Button("Delete", role: .destructive) { model.preferences.profiles.removeAll { $0.id == profile.id } }
                } label: {
                    Text(profile.name)
                    Text([profile.sound.noise.mode.name, profile.sound.equalizer?.name].compactMap { $0 }.joined(separator: ", "))
                }
            }
            HStack {
                TextField("Name", text: $profileName, prompt: Text("New profile name"))
                Button("Save Current Sound") {
                    guard let sound = model.status?.sound else { return }
                    model.preferences.profiles.append(SoundProfile(name: trimmedName, sound: sound))
                    profileName = ""
                }
                .disabled(trimmedName.isEmpty || model.status == nil || model.preferences.profiles.contains { $0.name.lowercased() == trimmedName.lowercased() })
            }
        } header: {
            Text("Profiles")
        } footer: {
            Text("A profile keeps the noise mode, its strength and the equalizer preset.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var trimmedName: String { profileName.trimmingCharacters(in: .whitespaces) }

    private func edit(_ curve: EqualizerCurve) { editedCurve = curve }

    private func dimensional(_ audio: DimensionalAudio, set: @escaping (inout DimensionalAudio, Bool) -> Void,
                             get: @escaping (DimensionalAudio) -> Bool) -> Binding<Bool> {
        Binding(get: { get(audio) }, set: { value in
            var changed = audio
            set(&changed, value)
            Task { [changed] in await model.attempt { try await model.set(changed) } }
        })
    }
}

private struct BandSlider: View {
    let curve: EqualizerCurve
    let index: Int
    let change: (EqualizerCurve) -> Void

    var body: some View {
        let band = curve.bands[index], limit = Double(curve.limit)
        VStack(spacing: 4) {
            Text(band.gain > 0 ? "+\(band.gain)" : "\(band.gain)").font(.caption2.monospacedDigit())
            Slider(value: Binding(get: { Double(band.gain) }, set: { value in
                var changed = curve
                changed.bands[index].gain = Int(value.rounded())
                change(changed)
            }), in: -limit...limit)
            .labelsHidden()
            .frame(width: 120)
            .rotationEffect(.degrees(-90))
            .frame(width: 36, height: 120)
            Text(band.frequency >= 1000 ? "\(band.frequency / 1000)k" : "\(band.frequency)").font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(band.frequency) hertz")
    }
}

private struct RulesTab: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                if model.preferences.rules.isEmpty { Text("No rules yet.").foregroundStyle(.secondary) }
                Button("Add Rule") { model.preferences.rules.append(Rule(action: .mode(.noiseCancelling))) }
            } footer: {
                Text("The first rule that fits applies while the buds are in use here. Your previous mode comes back when it ends.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach($model.preferences.rules) { $rule in
                RuleSection(rule: $rule) { model.preferences.rules.removeAll { $0.id == rule.id } }
            }
        }
        .formStyle(.grouped)
    }
}

private struct RuleSection: View {
    @Environment(AppModel.self) private var model
    @Binding var rule: Rule
    let delete: () -> Void

    var body: some View {
        Section {
            Picker("Switch to", selection: $rule.action) {
                ForEach(NoiseMode.allCases, id: \.self) { Text($0.name).tag(Rule.Action.mode($0)) }
                ForEach(model.preferences.profiles) { Text($0.name).tag(Rule.Action.profile($0.id)) }
            }
            LabeledContent("When this app is in front") {
                Menu(rule.app?.name ?? "Any app") {
                    Button("Any app") { rule.app = nil }
                    Divider()
                    ForEach(runningApps, id: \.bundleID) { app in Button(app.name) { rule.app = app } }
                }
                .fixedSize()
            }
            LabeledContent("On this Wi-Fi network") {
                if let network = rule.network {
                    Text(network)
                    Button("Clear") { rule.network = nil }
                } else if model.surroundings.needsLocationPermission {
                    Button("Allow Network Names…") { model.surroundings.askForLocationPermission() }
                } else {
                    Button("Use Current Network") { rule.network = model.surroundings.network }
                }
            }
            Toggle("Between these times", isOn: Binding(
                get: { rule.hours != nil },
                set: { rule.hours = $0 ? .init(start: 9 * 60, end: 18 * 60) : nil }
            ))
            if let hours = rule.hours {
                HStack {
                    DatePicker("From", selection: time(hours.start) { rule.hours?.start = $0 }, displayedComponents: .hourAndMinute)
                    DatePicker("to", selection: time(hours.end) { rule.hours?.end = $0 }, displayedComponents: .hourAndMinute)
                }
            }
            HStack {
                Toggle("Active", isOn: $rule.isOn)
                Button("Delete", role: .destructive, action: delete)
            }
            if rule.app == nil, rule.network == nil, rule.hours == nil {
                Text("Choose at least one condition.").foregroundStyle(.orange)
            }
        }
    }

    private var runningApps: [Rule.App] {
        NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
            .compactMap { app in app.bundleIdentifier.map { Rule.App(bundleID: $0, name: app.localizedName ?? $0) } }
            .sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
    }

    private func time(_ minute: Int, set: @escaping (Int) -> Void) -> Binding<Date> {
        let calendar = Calendar.current
        return Binding(get: { calendar.startOfDay(for: .now).addingTimeInterval(Double(minute) * 60) }, set: { date in
            let parts = calendar.dateComponents([.hour, .minute], from: date)
            set((parts.hour ?? 0) * 60 + (parts.minute ?? 0))
        })
    }
}
