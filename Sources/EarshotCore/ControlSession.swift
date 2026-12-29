/// The byte pipe to the buds. The app uses Bluetooth and the tests use simulated buds.
@MainActor
public protocol ControlTransport: AnyObject {
    var onData: (([UInt8]) -> Void)? { get set }
    var onClose: (() -> Void)? { get set }
    func open() async throws
    func write(_ bytes: [UInt8]) throws
    func close()
}

public enum BudsError: Error, Equatable, Sendable {
    case notAllowed, notPaired, notConnected, refused, noAnswer, channelClosed, rejected(UInt8), notConfirmed, unsupported, beingWorn

    public var message: String {
        switch self {
        case .notAllowed: "Allow Bluetooth for Earshot in System Settings > Privacy & Security > Bluetooth."
        case .notPaired: "Pair the buds with this Mac in Bluetooth settings first."
        case .notConnected: "The buds are not connected to this Mac."
        case .refused: "The buds refused the control connection. Quit the Xiaomi Earbuds app on your phone. If that does not help, put both buds in the case, close it for 5 seconds and try again."
        case .noAnswer: "The buds did not answer. Try again."
        case .channelClosed: "The buds closed the control connection. Try again."
        case .rejected(let status): "The buds rejected that change (code \(status))."
        case .notConfirmed: "The buds did not confirm the change."
        case .unsupported: "These buds do not support that setting."
        case .beingWorn: "Take both buds out of your ears first. The sound is loud."
        }
    }
}

/// Sends one request at a time and lets go of the channel when idle, because the buds accept only one controller
/// and holding it would lock out the phone app.
@MainActor
public final class ControlSession {
    public var onNotification: ((Frame) -> Void)?

    private struct Pending {
        let sequence: UInt8, opcode: UInt8
        let continuation: CheckedContinuation<[UInt8], any Error>
    }

    private let transport: any ControlTransport
    private let timeout: Duration
    private let idleDelay: Duration
    private var decoder = FrameDecoder()
    private var sequence: UInt8 = 0
    private var pending: Pending?
    private var lastTransaction: Task<Void, Never>?
    private var idleClose: Task<Void, Never>?
    public private(set) var isOpen = false

    public init(transport: any ControlTransport, timeout: Duration = .seconds(2), idleDelay: Duration = .milliseconds(600)) {
        self.transport = transport
        self.timeout = timeout
        self.idleDelay = idleDelay
        transport.onData = { [weak self] in self?.receive($0) }
        transport.onClose = { [weak self] in self?.closed() }
    }

    /// Runs `work` with the channel open and no other transaction in between, so a change and its check stay together.
    /// Do not start a transaction inside another one.
    func transaction<T: Sendable>(_ work: @escaping @MainActor () async throws -> T) async throws -> T {
        let previous = lastTransaction
        let task = Task { @MainActor in
            await previous?.value
            idleClose?.cancel()
            defer { closeWhenIdle() }
            if !isOpen {
                decoder = FrameDecoder()
                try await transport.open()
                isOpen = true
            }
            return try await work()
        }
        lastTransaction = Task { _ = await task.result }
        return try await task.value
    }

    /// Returns the reply's payload. Call it only inside a transaction.
    func send(_ opcode: UInt8, _ payload: [UInt8]) async throws -> [UInt8] {
        guard isOpen else { throw BudsError.channelClosed }
        sequence &+= 1
        let number = sequence
        let expiry = Task { @MainActor in
            try await Task.sleep(for: timeout)
            finish(number, .failure(BudsError.noAnswer))
        }
        defer { expiry.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            pending = Pending(sequence: number, opcode: opcode, continuation: continuation)
            do {
                try transport.write(Frame.request(opcode, sequence: number, payload: payload).encoded)
            } catch {
                finish(number, .failure(error))
            }
        }
    }

    private func receive(_ bytes: [UInt8]) {
        for frame in decoder.append(bytes) {
            if frame.isRequest {
                if let reply = frame.acknowledgement { try? transport.write(reply.encoded) }
                onNotification?(frame)
            } else if frame.body.count >= 2, frame.opcode == pending?.opcode {
                let status = frame.body[0]
                finish(frame.body[1], status == 0 ? .success(Array(frame.body.dropFirst(2))) : .failure(BudsError.rejected(status)))
            }
        }
    }

    private func finish(_ number: UInt8, _ result: Result<[UInt8], any Error>) {
        guard let request = pending, request.sequence == number else { return }
        pending = nil
        request.continuation.resume(with: result)
    }

    private func closed() {
        isOpen = false
        if let pending { finish(pending.sequence, .failure(BudsError.channelClosed)) }
    }

    private func closeWhenIdle() {
        idleClose = Task { @MainActor in
            try? await Task.sleep(for: idleDelay)
            guard !Task.isCancelled, isOpen else { return }
            isOpen = false
            transport.close()
        }
    }
}
