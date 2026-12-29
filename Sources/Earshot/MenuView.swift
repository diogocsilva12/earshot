import EarshotCore
import SwiftUI

struct MenuView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if model.place != .inUse { switchCard }
            if let status = model.status {
                NoiseControls(noise: status.noise)
                Divider()
                soundRow(status)
            } else if model.isReading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reading the buds…").foregroundStyle(.secondary)
                }
            }
            if let problem = model.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            footer
        }
        .padding(16)
        .frame(width: 320)
        .task {
            await model.refresh()
            if model.status != nil { await model.loadSettings() }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Redmi Buds 8 Pro").font(.headline)
                Text(placeText).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let batteries = model.status?.batteries {
                HStack(spacing: 10) {
                    BatteryLabel(name: "L", battery: batteries.left)
                    BatteryLabel(name: "R", battery: batteries.right)
                    if let chargingCase = batteries.chargingCase { BatteryLabel(name: "Case", battery: chargingCase) }
                }
            }
        }
    }

    private var placeText: String {
        switch model.place {
        case .blocked: "Bluetooth access is off"
        case .notPaired: "Not paired with this Mac"
        case .away: "Not connected to this Mac"
        case .connected: "Connected, sound is going elsewhere"
        case .inUse: "In use on this Mac"
        }
    }

    @ViewBuilder private var switchCard: some View {
        switch model.place {
        case .blocked:
            Button("Allow Bluetooth Access…") { open("x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth") }
        case .notPaired:
            Button("Open Bluetooth Settings…") { open("x-apple.systempreferences:com.apple.BluetoothSettings") }
        case .away, .connected, .inUse:
            Button {
                Task { await model.attempt { try await model.useHere() } }
            } label: {
                HStack {
                    if model.isSwitching { ProgressView().controlSize(.small) }
                    Text(model.isSwitching ? "Switching…" : "Use on This Mac").frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(model.isSwitching)
        }
    }

    private func soundRow(_ status: Status) -> some View {
        HStack {
            Picker("Equalizer", selection: Binding(
                get: { status.equalizer },
                set: { preset in if let preset { Task { await model.attempt { try await model.set(preset) } } } }
            )) {
                ForEach(EqualizerPreset.allCases, id: \.self) { Text($0.name).tag(Optional($0)) }
            }
            if !model.preferences.profiles.isEmpty {
                Menu("Profiles") {
                    ForEach(model.preferences.profiles) { profile in
                        Button(profile.name) { Task { await model.attempt { try await model.apply(profile) } } }
                    }
                }
                .fixedSize()
            }
        }
    }

    private var footer: some View {
        HStack {
            Button("Settings…") {
                NSApp.activate()
                openSettings()
            }
            Spacer()
            if model.place == .inUse || model.place == .connected { Button("Disconnect") { model.disconnect() } }
            Button("Quit") { NSApp.terminate(nil) }
        }
        .buttonStyle(.borderless)
    }

    private func open(_ address: String) {
        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
    }
}

private struct BatteryLabel: View {
    let name: String
    let battery: Battery?

    var body: some View {
        VStack(spacing: 1) {
            HStack(spacing: 2) {
                if battery?.isCharging == true { Image(systemName: "bolt.fill").font(.system(size: 8)) }
                Text(battery.map { "\($0.percent)%" } ?? "–").monospacedDigit()
            }
            .font(.callout.weight(.medium))
            .foregroundStyle((battery?.percent ?? 100) <= 20 && battery?.isCharging == false ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
            Text(name).font(.caption2).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct NoiseControls: View {
    @Environment(AppModel.self) private var model
    let noise: NoiseState
    /// Follows the thumb while dragging. The buds get one write at the end.
    @State private var draggedStrength: Double?

    var body: some View {
        VStack(spacing: 14) {
            HStack(alignment: .top, spacing: 0) {
                modeButton(.transparency, "person.and.background.dotted")
                modeButton(.noiseCancelling, "person.crop.circle.fill")
                modeButton(.off, "person.fill")
            }
            switch noise.mode {
            case .off: EmptyView()
            case .noiseCancelling: strength
            case .transparency:
                Picker("Transparency", selection: Binding(
                    get: { noise.level },
                    set: { level in change(NoiseState(mode: .transparency, level: level)) }
                )) {
                    Text("Regular").tag(TransparencyLevel.regular.rawValue)
                    Text("Voice").tag(TransparencyLevel.voice.rawValue)
                    Text("Ambient").tag(TransparencyLevel.ambient.rawValue)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
        }
    }

    private var strength: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let isSmart = model.settings?.toggles[.adaptiveANC] {
                HStack {
                    Text("Smart noise cancellation").accessibilityHidden(true)
                    Spacer()
                    Toggle("Smart noise cancellation", isOn: Binding(
                        get: { isSmart },
                        set: { isOn in Task { await model.attempt { try await model.set(.adaptiveANC, isOn) } } }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
                }
            }
            let shown = draggedStrength ?? Double(noise.level) + 1
            HStack {
                Text("Light").font(.caption).foregroundStyle(.secondary)
                Slider(value: Binding(get: { shown }, set: { draggedStrength = $0.rounded() }), in: 1...20) { isDragging in
                    guard !isDragging, let chosen = draggedStrength else { return }
                    Task {
                        await model.attempt { try await model.setNoise(NoiseState(mode: .noiseCancelling, level: UInt8(chosen) - 1), manualStrength: true) }
                        draggedStrength = nil
                    }
                }
                .accessibilityLabel("Noise cancellation strength")
                Text("Deep").font(.caption).foregroundStyle(.secondary)
                Text("\(Int(shown))").font(.caption.monospacedDigit()).frame(width: 18, alignment: .trailing)
            }
        }
    }

    private func modeButton(_ mode: NoiseMode, _ symbol: String) -> some View {
        let isSelected = noise.mode == mode
        return Button {
            Task { await model.attempt { try await model.setMode(mode) } }
        } label: {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 18))
                    .frame(width: 44, height: 44)
                    .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                    .background(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary), in: .circle)
                Text(mode.name).font(.caption).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func change(_ noise: NoiseState) {
        Task { await model.attempt { try await model.setNoise(noise) } }
    }
}
