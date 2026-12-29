/// One message on the buds' control channel: `FE DC BA`, type, opcode, big-endian body length, body, `EF`.
public struct Frame: Equatable, Sendable {
    public var type: UInt8
    public var opcode: UInt8
    public var body: [UInt8]

    static let header: [UInt8] = [0xFE, 0xDC, 0xBA]
    static let trailer: UInt8 = 0xEF

    public init(type: UInt8, opcode: UInt8, body: [UInt8]) {
        self.type = type
        self.opcode = opcode
        self.body = body
    }

    public static func request(_ opcode: UInt8, sequence: UInt8, payload: [UInt8]) -> Frame {
        Frame(type: 0xC0, opcode: opcode, body: [sequence] + payload)
    }

    /// Bit 7 marks a request, bit 6 asks for a reply and the low three bits name the target app.
    public var isRequest: Bool { type & 0x80 != 0 }
    public var wantsReply: Bool { type & 0x40 != 0 }

    /// The empty reply that stops the buds from repeating a notification.
    public var acknowledgement: Frame? {
        guard isRequest, wantsReply, let sequence = body.first else { return nil }
        return Frame(type: type & 0x07, opcode: opcode, body: [0, sequence])
    }

    public var encoded: [UInt8] {
        Self.header + [type, opcode, UInt8(body.count >> 8), UInt8(body.count & 0xFF)] + body + [Self.trailer]
    }
}

/// Rebuilds frames from a byte stream that can split one frame or join several.
public struct FrameDecoder: Sendable {
    private static let longestBody = 4096
    private var buffer: [UInt8] = []

    public init() {}

    public mutating func append(_ bytes: [UInt8]) -> [Frame] {
        buffer += bytes
        var frames: [Frame] = []
        while let start = headerIndex() {
            buffer.removeFirst(start)
            guard buffer.count >= 8 else { return frames }
            let length = Int(buffer[5]) << 8 | Int(buffer[6])
            guard length <= Self.longestBody else { buffer.removeFirst(); continue }
            guard buffer.count >= 8 + length else { return frames }
            guard buffer[7 + length] == Frame.trailer else { buffer.removeFirst(); continue }
            frames.append(Frame(type: buffer[3], opcode: buffer[4], body: Array(buffer[7..<(7 + length)])))
            buffer.removeFirst(8 + length)
        }
        // The last two bytes may be the beginning of the next header.
        buffer = Array(buffer.suffix(2))
        return frames
    }

    private func headerIndex() -> Int? {
        guard buffer.count >= 3 else { return nil }
        return (0...(buffer.count - 3)).first { Array(buffer[$0..<($0 + 3)]) == Frame.header }
    }
}

/// `[length, id, value...]` records, where the length covers the id and the value.
enum Records {
    static func parse(_ bytes: [UInt8], idWidth: Int) -> [UInt16: [UInt8]] {
        var records: [UInt16: [UInt8]] = [:]
        var index = 0
        while index < bytes.count {
            let length = Int(bytes[index])
            guard length >= idWidth, index + length < bytes.count else { break }
            let id = bytes[(index + 1)...(index + idWidth)].reduce(UInt16(0)) { $0 << 8 | UInt16($1) }
            records[id] = Array(bytes[(index + 1 + idWidth)..<(index + 1 + length)])
            index += 1 + length
        }
        return records
    }

    static func encode(_ id: ConfigID, _ value: [UInt8]) -> [UInt8] {
        [UInt8(value.count + 2)] + id.bytes + value
    }
}

/// Settings stored in the buds, read with opcode `F3` and written with `F2`.
enum ConfigID: UInt16, CaseIterable {
    case gestures = 0x02, autoAnswer = 0x03, dualConnection = 0x04, fitTest = 0x05, fitResult = 0x06
    case equalizer = 0x07, find = 0x09, noiseCycle = 0x0A, noise = 0x0B, worn = 0x0C, dimensionalAudio = 0x1D
    case adaptiveANC = 0x25, adaptiveSound = 0x29, lowLatency = 0x2F, dimensionalState = 0x36, equalizerCurve = 0x37

    var bytes: [UInt8] { [UInt8(rawValue >> 8), UInt8(rawValue & 0xFF)] }
}

enum Opcode {
    static let info: UInt8 = 0x02, setRunInfo: UInt8 = 0x08, runInfo: UInt8 = 0x09
    static let setConfig: UInt8 = 0xF2, getConfig: UInt8 = 0xF3, configChanged: UInt8 = 0xF4
}
