import Testing
@testable import EarshotCore

@Suite struct FrameTests {
    /// Captured from real Buds 8 Pro: ANC at full strength.
    private let reply: [UInt8] = [0xFE, 0xDC, 0xBA, 0x00, 0xF3, 0x00, 0x07, 0x00, 0x02, 0x04, 0x00, 0x0B, 0x01, 0x13, 0xEF]

    @Test func encodesARequest() {
        #expect(Frame.request(0xF3, sequence: 2, payload: [0, 0x0B]).encoded == [0xFE, 0xDC, 0xBA, 0xC0, 0xF3, 0, 3, 2, 0, 0x0B, 0xEF])
    }

    @Test func decodesJoinedSplitAndNoisyInput() {
        var decoder = FrameDecoder()
        #expect(decoder.append(reply + reply).count == 2)
        #expect(reply.flatMap { decoder.append([$0]) }.count == 1)
        #expect(decoder.append([0x00, 0xFE, 0xDC] + reply).count == 1)
    }

    @Test func recoversFromABadLengthOrTrailer() {
        var decoder = FrameDecoder()
        var broken = reply
        broken[14] = 0
        #expect(decoder.append([0xFE, 0xDC, 0xBA, 0, 0xF3, 0xFF, 0xFF] + broken + reply) == decoder.append(reply))
    }

    @Test func acknowledgesOnlyNotificationsThatAsk() {
        #expect(Frame(type: 0xC7, opcode: 0x0E, body: [5, 1]).acknowledgement == Frame(type: 7, opcode: 0x0E, body: [0, 5]))
        #expect(Frame(type: 0x87, opcode: 0x0E, body: [5]).acknowledgement == nil)
        #expect(Frame(type: 0, opcode: 0xF3, body: [0, 5]).acknowledgement == nil)
    }

    @Test func truncatedRecordsAreIgnored() {
        #expect(Records.parse([4, 0, 0x0B, 1, 19, 9, 0], idWidth: 2) == [0x0B: [1, 19]])
        #expect(Records.parse([0, 1, 2], idWidth: 1).isEmpty)
    }

    @Test func batteryBytes() {
        #expect(Battery(0x64) == Battery(percent: 100, isCharging: false))
        #expect(Battery(0xE4) == Battery(percent: 100, isCharging: true))
        #expect(Battery(0xFF) == nil)
    }
}

@MainActor
@Suite struct BudsTests {
    let simulated = SimulatedBuds()
    let buds: Buds

    init() { buds = Buds(transport: simulated, timeout: .milliseconds(60), idleDelay: .milliseconds(20)) }

    @Test func readsStatus() async throws {
        simulated.splitsReplies = true
        let status = try await buds.status()
        #expect(status.noise == NoiseState(mode: .noiseCancelling, level: 19))
        #expect(status.batteries == Batteries(left: Battery(percent: 92, isCharging: false), right: Battery(percent: 88, isCharging: false),
                                              chargingCase: Battery(percent: 64, isCharging: true)))
        #expect(status.firmware == "1.2.3.7")
        #expect(status.productID == 0x50E3)
    }

    @Test(arguments: NoiseMode.allCases)
    func changesNoiseMode(mode: NoiseMode) async throws {
        let wanted = NoiseState(mode: mode, level: 2)
        #expect(try await buds.setNoise(wanted) == wanted)
        #expect(simulated.configs[0x0B] == [mode.rawValue, mode == .off ? 0 : 2])
    }

    @Test func manualStrengthTurnsSmartANCOff() async throws {
        simulated.configs[0x25] = [1]
        try await buds.setNoise(NoiseState(mode: .noiseCancelling, level: 5))
        #expect(simulated.configs[0x25] == [1])
        try await buds.setNoise(NoiseState(mode: .noiseCancelling, level: 5), manualStrength: true)
        #expect(simulated.configs[0x25] == [0])
    }

    @Test func anAcceptedWriteThatDidNothingIsAnError() async {
        simulated.ignoresWrites = true
        await #expect(throws: BudsError.notConfirmed) { try await buds.setNoise(NoiseState(mode: .off, level: 0)) }
        await #expect(throws: BudsError.notConfirmed) { try await buds.set(.adaptiveSound, true) }
        await #expect(throws: BudsError.notConfirmed) { try await buds.set(.inEarDetection, false) }
        await #expect(throws: BudsError.notConfirmed) { try await buds.set(.hold, .assistant, for: .left) }
    }

    @Test(arguments: BudToggle.allCases)
    func everyToggleGoesBothWays(toggle: BudToggle) async throws {
        for value in [true, false] {
            try await buds.set(toggle, value)
            #expect(try await buds.settings().toggles[toggle] == value)
        }
    }

    @Test func gestureChangesOnlyTheChosenSide() async throws {
        try await buds.set(.hold, .assistant, for: .left)
        let gestures = try await buds.settings().gestures
        #expect(gestures[.hold] == GestureActions(left: .assistant, right: .noiseControl))
        #expect(gestures[.swipe] == GestureActions(left: .volume, right: .volume))
        await #expect(throws: BudsError.unsupported) { try await buds.set(.swipe, .playPause, for: .both) }
    }

    @Test func equalizerCurveSurvivesARoundTrip() async throws {
        var curve = try #require(try await buds.settings().curve)
        #expect(curve.bands.count == 10 && curve.limit == 6)
        curve.bands[0].gain = -4
        curve.bands[9].gain = 6
        try await buds.set(curve)
        let settings = try await buds.settings()
        #expect(settings.curve == curve)
        #expect(settings.equalizer == .custom)
    }

    @Test func dimensionalAudioKeepsUnknownBits() async throws {
        var audio = try #require(try await buds.settings().dimensionalAudio)
        audio.isOn = true
        audio = try await buds.set(audio)
        #expect(audio.headTracking == false)
        audio.headTracking = true
        #expect(try await buds.set(audio).headTracking == true)
        #expect(simulated.configs[0x1D] == [0b1011])
    }

    /// Seen on real 50E5 buds: `1D` stays zero and `36` changes instead.
    @Test func dimensionalAudioOnTheGlobalVersion() async throws {
        simulated.isGlobalVersion = true
        simulated.configs[0x1D] = [0]
        for isOn in [true, false] {
            var audio = try #require(try await buds.settings().dimensionalAudio)
            audio.isOn = isOn
            #expect(try await buds.set(audio).headTracking == nil)
            #expect(try await buds.settings().dimensionalAudio?.isOn == isOn)
        }
    }

    @Test func missingSettingsAreLeftOut() async throws {
        simulated.configs[0x29] = nil
        simulated.configs[0x37] = nil
        let settings = try await buds.settings()
        #expect(settings.toggles[.adaptiveSound] == nil)
        #expect(settings.curve == nil)
        #expect(settings.toggles[.dualConnection] == true)
    }

    @Test(arguments: [0b0100, 0b1000, 0b1100] as [UInt8])
    func neverPlaysTheFindSoundInAnEar(worn: UInt8) async {
        simulated.configs[0x0C] = [worn]
        await #expect(throws: BudsError.beingWorn) { try await buds.startFinding(.both) }
        simulated.configs[0x0C] = nil
        await #expect(throws: BudsError.self) { try await buds.startFinding(.both) }
        #expect(simulated.configs[0x09] == nil)
    }

    @Test func findsWhenNotWorn() async throws {
        try await buds.startFinding(.right)
        #expect(simulated.configs[0x09] == [1, 2])
        try await buds.stopFinding()
        #expect(simulated.configs[0x09] == [0, 3])
    }

    @Test func fitTestReturnsBothSides() async throws {
        simulated.configs[0x06] = [1, 2]
        let result = try await buds.fitTest(soundLasts: .milliseconds(5))
        #expect(result.left == .good && result.right == .poor)
    }

    @Test func releasesTheChannelWhenIdleAndReopens() async throws {
        _ = try await buds.status()
        #expect(simulated.isOpen)
        try await Task.sleep(for: .milliseconds(200))
        #expect(!simulated.isOpen)
        _ = try await buds.status()
        #expect(simulated.openCount == 2)
    }

    @Test func reportsRefusalSilenceAndDisconnects() async throws {
        simulated.refusesToOpen = true
        await #expect(throws: BudsError.refused) { try await buds.status() }
        simulated.refusesToOpen = false
        simulated.isSilent = true
        await #expect(throws: BudsError.noAnswer) { try await buds.status() }
        let interrupted = Task { try await buds.status() }
        try await Task.sleep(for: .milliseconds(10))
        simulated.drop()
        await #expect(throws: BudsError.channelClosed) { _ = try await interrupted.value }
        simulated.isSilent = false
        #expect(try await buds.status().firmware == "1.2.3.7")
    }

    @Test func parallelRequestsDoNotMix() async throws {
        async let a = buds.setNoise(NoiseState(mode: .transparency, level: 1))
        async let b = buds.settings()
        async let c = buds.setNoise(NoiseState(mode: .off, level: 0))
        _ = try await (a, b, c)
        #expect(simulated.openCount == 1)
    }

    /// Frames captured from real buds. The second one says both are worn and arrives on every connection.
    @Test func acknowledgesPushesAndReportsOnlyNoiseChanges() async throws {
        var changes: [NoiseState] = []
        buds.onNoiseChange = { changes.append($0) }
        _ = try await buds.status()
        simulated.deliver(Frame(type: 0xC7, opcode: 0xF4, body: [3, 4, 0, 0x0B, 2, 2]))
        simulated.deliver(Frame(type: 0xC7, opcode: 0xF4, body: [4, 3, 0, 0x0C, 0x0C]))
        #expect(changes == [NoiseState(mode: .transparency, level: 2)])
        #expect(simulated.received.last == Frame(type: 7, opcode: 0xF4, body: [0, 4]))
    }
}
