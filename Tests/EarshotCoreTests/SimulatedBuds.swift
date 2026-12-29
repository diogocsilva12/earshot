@testable import EarshotCore

/// Behaves like a pair of Buds 8 Pro on the control channel.
@MainActor
final class SimulatedBuds: ControlTransport {
    var onData: (([UInt8]) -> Void)?
    var onClose: (() -> Void)?

    var configs: [UInt16: [UInt8]] = [
        0x02: [4, 1, 1, 1, 3, 3, 2, 2, 2, 3, 6, 6, 5, 11, 11], 0x03: [0], 0x04: [1], 0x06: [1, 1], 0x07: [0], 0x0A: [6, 6],
        0x0B: [1, 19], 0x0C: [0], 0x1D: [0b0010], 0x25: [0], 0x29: [0], 0x2F: [0], 0x36: [0, 1],
        0x37: [1, 10, 6, 6, 1, 0, 10] + [62, 125, 250, 500, 1000, 2000, 4000, 8000, 12000, 16000].flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF), 0] },
    ]
    var inEarDetectionOff: UInt8 = 0
    var batteries: [UInt8] = [92, 88, 0x80 | 64]
    // Faults for tests.
    var refusesToOpen = false
    var isSilent = false
    /// The global version reports dimensional audio only through `36`.
    var isGlobalVersion = false
    var ignoresWrites = false
    var splitsReplies = false
    private(set) var openCount = 0
    private(set) var isOpen = false
    private(set) var received: [Frame] = []
    private var decoder = FrameDecoder()

    init() {}

    func open() async throws {
        if refusesToOpen { throw BudsError.refused }
        openCount += 1
        isOpen = true
    }

    func close() { isOpen = false }

    func write(_ bytes: [UInt8]) throws {
        guard isOpen else { throw BudsError.channelClosed }
        for frame in decoder.append(bytes) {
            received.append(frame)
            guard frame.isRequest, !isSilent, let sequence = frame.body.first else { continue }
            let (status, payload) = answer(frame.opcode, Array(frame.body.dropFirst()))
            deliver(Frame(type: 0, opcode: frame.opcode, body: [status, sequence] + payload))
        }
    }

    func deliver(_ frame: Frame) {
        let bytes = frame.encoded
        if splitsReplies { bytes.forEach { onData?([$0]) } } else { onData?(bytes) }
    }

    func drop() {
        isOpen = false
        onClose?()
    }

    private func answer(_ opcode: UInt8, _ payload: [UInt8]) -> (UInt8, [UInt8]) {
        switch opcode {
        case Opcode.info:
            return (0, [5, 1, 0x12, 0x37, 0x12, 0x37, 5, 3, 0x27, 0x17, 0x50, 0xE3, 4, 7] + batteries)
        case Opcode.runInfo:
            return (0, [2, 0x0A, inEarDetectionOff])
        case Opcode.setRunInfo where payload.count == 3 && payload[1] == 6:
            if !ignoresWrites { inEarDetectionOff = payload[2] }
            return (0, [])
        case Opcode.getConfig where payload.count == 2:
            let id = UInt16(payload[0]) << 8 | UInt16(payload[1])
            guard let value = configs[id] else { return (9, []) }
            return (0, [UInt8(value.count + 2)] + payload + value)
        case Opcode.setConfig:
            if !ignoresWrites { Records.parse(payload, idWidth: 2).forEach(store) }
            return (0, [])
        default:
            return (2, [])
        }
    }

    private func store(_ id: UInt16, _ value: [UInt8]) {
        switch ConfigID(rawValue: id) {
        case .gestures:
            guard value.count == 3, var all = configs[id], let at = stride(from: 0, to: all.count, by: 3).first(where: { all[$0] == value[0] }) else { return }
            for side in 1...2 where value[side] != 0xFF { all[at + side] = value[side] }
            configs[id] = all
        case .equalizerCurve:
            configs[id] = [1, value[1], 6, 6, 1, 0] + value.dropFirst(6)
        case .dimensionalAudio where isGlobalVersion:
            configs[0x36] = [value[0] & 1, 1]
        default:
            configs[id] = value
        }
    }
}
