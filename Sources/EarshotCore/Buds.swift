/// Reads and changes the buds' settings. Every change is read back, because an accepted write is not proof it took effect.
@MainActor
public final class Buds {
    /// Called when the buds report a new noise mode. They also announce other things each time the channel opens,
    /// so nothing here may trigger another read.
    public var onNoiseChange: ((NoiseState) -> Void)?

    private let session: ControlSession

    public init(transport: any ControlTransport, timeout: Duration = .seconds(2), idleDelay: Duration = .milliseconds(600)) {
        session = ControlSession(transport: transport, timeout: timeout, idleDelay: idleDelay)
        session.onNotification = { [weak self] frame in
            guard frame.opcode == Opcode.configChanged else { return }
            let records = Records.parse(Array(frame.body.dropFirst()), idWidth: 2)
            if let noise = NoiseState(records[ConfigID.noise.rawValue]) { self?.onNoiseChange?(noise) }
        }
    }

    // MARK: Reading

    public func status() async throws -> Status {
        try await session.transaction { [self] in
            let info = Records.parse(try await session.send(Opcode.info, [0xFF, 0xFF, 0xFF, 0xFF]), idWidth: 1)
            let levels = info[7] ?? []
            return Status(
                noise: try await noise(),
                equalizer: try await optionalConfig(.equalizer)?.first.flatMap(EqualizerPreset.init),
                batteries: Batteries(left: levels.first.flatMap(Battery.init),
                                     right: levels.dropFirst().first.flatMap(Battery.init),
                                     chargingCase: levels.dropFirst(2).first.flatMap(Battery.init)),
                firmware: info[1].flatMap { $0.count < 2 ? nil : [$0[0] >> 4, $0[0] & 15, $0[1] >> 4, $0[1] & 15].map(String.init).joined(separator: ".") },
                productID: info[3].flatMap { $0.count == 4 ? UInt16($0[2]) << 8 | UInt16($0[3]) : nil })
        }
    }

    public func settings() async throws -> EarbudSettings {
        try await session.transaction { [self] in
            // Fails here when the buds are not answering at all, instead of timing out once per setting.
            _ = try await noise()
            var settings = EarbudSettings()
            for toggle in BudToggle.allCases { settings.toggles[toggle] = try await optional { try await self.isOn(toggle) } }
            settings.gestures = try await gestures()
            settings.equalizer = try await optionalConfig(.equalizer)?.first.flatMap(EqualizerPreset.init)
            settings.curve = EqualizerCurve(try await optionalConfig(.equalizerCurve))
            settings.dimensionalAudio = try await dimensionalAudio()
            return settings
        }
    }

    // MARK: Changing

    /// Pass `manualStrength` when the user picked an exact ANC strength, which smart ANC would otherwise override.
    @discardableResult
    public func setNoise(_ wanted: NoiseState, manualStrength: Bool = false) async throws -> NoiseState {
        try await session.transaction { [self] in
            if manualStrength, wanted.mode == .noiseCancelling, try await optionalConfig(.adaptiveANC)?.first == 1 {
                try await write(.adaptiveANC, [0]) { $0 == [0] }
            }
            _ = try await session.send(Opcode.setConfig, Records.encode(.noise, [wanted.mode.rawValue, wanted.level]))
            let result = try await noise()
            guard result.mode == wanted.mode, !manualStrength || result.level == wanted.level else { throw BudsError.notConfirmed }
            return result
        }
    }

    public func set(_ toggle: BudToggle, _ isOn: Bool) async throws {
        try await session.transaction { [self] in
            if let config = toggle.config {
                try await write(config, [isOn ? 1 : 0]) { $0 == [isOn ? 1 : 0] }
            } else {
                // The buds store this one inverted.
                _ = try await session.send(Opcode.setRunInfo, [2, 6, isOn ? 0 : 1])
                guard try await self.isOn(toggle) == isOn else { throw BudsError.notConfirmed }
            }
        }
    }

    public func set(_ gesture: BudGesture, _ action: GestureAction, for ear: Ear) async throws {
        guard gesture.actions.contains(action) else { throw BudsError.unsupported }
        try await session.transaction { [self] in
            let before = try await gestures()
            let keep: UInt8 = 0xFF
            _ = try await session.send(Opcode.setConfig, Records.encode(.gestures, [
                gesture.rawValue, ear == .right ? keep : action.rawValue, ear == .left ? keep : action.rawValue]))
            var expected = before
            if ear != .right { expected[gesture]?.left = action }
            if ear != .left { expected[gesture]?.right = action }
            guard before[gesture] != nil, try await gestures() == expected else { throw BudsError.notConfirmed }
        }
    }

    public func set(_ preset: EqualizerPreset) async throws {
        try await session.transaction { [self] in try await write(.equalizer, [preset.rawValue]) { $0 == [preset.rawValue] } }
    }

    /// Also selects the custom preset, since the buds only play the curve while it is active.
    public func set(_ curve: EqualizerCurve) async throws {
        try await session.transaction { [self] in
            try await write(.equalizer, [EqualizerPreset.custom.rawValue]) { $0 == [EqualizerPreset.custom.rawValue] }
            try await write(.equalizerCurve, curve.encoded) { EqualizerCurve($0)?.bands == curve.bands }
        }
    }

    /// Returns what the buds report afterwards, which tells whether they support head tracking.
    public func set(_ audio: DimensionalAudio) async throws -> DimensionalAudio {
        try await session.transaction { [self] in
            _ = try await session.send(Opcode.setConfig, Records.encode(.dimensionalAudio, [audio.encoded]))
            guard let result = try await dimensionalAudio(), result.isOn == audio.isOn,
                  audio.headTracking == nil || result.headTracking == nil || result.headTracking == audio.headTracking else {
                throw BudsError.notConfirmed
            }
            return result
        }
    }

    /// Plays a loud tone. Refuses unless the buds confirm that neither is in an ear.
    public func startFinding(_ ear: Ear) async throws {
        try await session.transaction { [self] in
            guard let worn = try await config(.worn).first, worn & 0b1100 == 0 else { throw BudsError.beingWorn }
            _ = try await session.send(Opcode.setConfig, Records.encode(.find, [1, ear.rawValue]))
        }
    }

    public func stopFinding() async throws {
        try await session.transaction { [self] in
            _ = try await session.send(Opcode.setConfig, Records.encode(.find, [0, Ear.both.rawValue]))
        }
    }

    /// Plays a test sound for a few seconds, then waits for a result from each bud.
    public func fitTest(soundLasts: Duration = .seconds(5)) async throws -> (left: FitResult, right: FitResult) {
        try await session.transaction { [self] in
            _ = try await session.send(Opcode.setConfig, Records.encode(.fitTest, [1]))
            try await Task.sleep(for: soundLasts)
            for _ in 0..<8 {
                let value = try await config(.fitResult)
                if value.count == 2, let left = FitResult(rawValue: value[0]), let right = FitResult(rawValue: value[1]) {
                    return (left, right)
                }
                try await Task.sleep(for: soundLasts / 5)
            }
            throw BudsError.noAnswer
        }
    }

    // MARK: Requests, only inside a transaction

    private func config(_ id: ConfigID) async throws -> [UInt8] {
        guard let value = Records.parse(try await session.send(Opcode.getConfig, id.bytes), idWidth: 2)[id.rawValue] else {
            throw BudsError.unsupported
        }
        return value
    }

    private func write(_ id: ConfigID, _ value: [UInt8], confirm: ([UInt8]) -> Bool) async throws {
        _ = try await session.send(Opcode.setConfig, Records.encode(id, value))
        guard confirm(try await config(id)) else { throw BudsError.notConfirmed }
    }

    /// Nil when the buds do not have the setting. A lost connection still throws.
    private func optional<T>(_ read: () async throws -> T) async throws -> T? {
        do {
            return try await read()
        } catch let error as BudsError {
            switch error {
            case .unsupported, .rejected, .noAnswer: return nil
            default: throw error
            }
        }
    }

    private func optionalConfig(_ id: ConfigID) async throws -> [UInt8]? {
        try await optional { try await config(id) }
    }

    private func noise() async throws -> NoiseState {
        guard let state = NoiseState(try await config(.noise)) else { throw BudsError.unsupported }
        return state
    }

    private func dimensionalAudio() async throws -> DimensionalAudio? {
        DimensionalAudio(config: try await optionalConfig(.dimensionalAudio), state: try await optionalConfig(.dimensionalState))
    }

    private func isOn(_ toggle: BudToggle) async throws -> Bool {
        if let id = toggle.config {
            guard let value = try await config(id).first, value <= 1 else { throw BudsError.unsupported }
            return value == 1
        }
        let reply = Records.parse(try await session.send(Opcode.runInfo, [0, 0, 4, 0]), idWidth: 1)
        guard let value = reply[0x0A]?.first, value <= 1 else { throw BudsError.unsupported }
        return value == 0
    }

    private func gestures() async throws -> [BudGesture: GestureActions] {
        let value = try await optionalConfig(.gestures) ?? []
        var result: [BudGesture: GestureActions] = [:]
        for start in stride(from: 0, to: value.count - value.count % 3, by: 3) {
            guard let gesture = BudGesture(rawValue: value[start]) else { continue }
            result[gesture] = GestureActions(left: GestureAction(rawValue: value[start + 1]), right: GestureAction(rawValue: value[start + 2]))
        }
        return result
    }
}
