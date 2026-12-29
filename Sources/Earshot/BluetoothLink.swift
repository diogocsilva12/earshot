import CoreBluetooth
import EarshotCore
import IOBluetooth

/// Finds the paired buds, connects them to this Mac and carries the control channel.
@MainActor
final class BluetoothLink: NSObject, ControlTransport {
    var onData: (([UInt8]) -> Void)?
    var onClose: (() -> Void)?
    var onConnectionChange: (() -> Void)?

    private static let savedAddress = "budsAddress"
    private static let controlService = IOBluetoothSDPUUID(uuid16: 0xFD2D)
    private static let usualChannel: BluetoothRFCOMMChannelID = 28

    private var channel: IOBluetoothRFCOMMChannel?
    private var opening: CheckedContinuation<Void, any Error>?
    private var connecting: CheckedContinuation<Void, any Error>?
    private var connectNotification: IOBluetoothUserNotification?
    private var disconnectNotification: IOBluetoothUserNotification?
    private var permission: CBCentralManager?

    /// Shows the Bluetooth prompt on first launch. IOBluetooth alone only returns an empty device list.
    func start() {
        permission = CBCentralManager(delegate: self, queue: .main)
    }

    /// Also true until the person answers the first prompt. macOS asks again after an update, because the app is not notarized.
    static var isBlocked: Bool { CBManager.authorization != .allowedAlways }

    /// Matched by name once, then by address so renaming the buds does not lose them.
    var device: IOBluetoothDevice? {
        guard !Self.isBlocked else { return nil }
        let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []
        let saved = UserDefaults.standard.string(forKey: Self.savedAddress)
        if let known = paired.first(where: { $0.addressString == saved }) { return known }
        let found = paired.first { ($0.name ?? "").localizedCaseInsensitiveContains("Buds 8 Pro") }
        if let found { UserDefaults.standard.set(found.addressString, forKey: Self.savedAddress) }
        return found
    }

    var isConnected: Bool { device?.isConnected() ?? false }

    func connect() async throws {
        guard let device else { throw Self.isBlocked ? BudsError.notAllowed : BudsError.notPaired }
        guard !device.isConnected() else { return }
        guard connecting == nil else { throw BudsError.notConnected }
        try await withCheckedThrowingContinuation { continuation in
            connecting = continuation
            if device.openConnection(self) != kIOReturnSuccess { finishConnecting(.failure(BudsError.notConnected)) }
        }
        watchForDisconnect(device)
    }

    func disconnect() {
        close()
        device?.closeConnection()
    }

    // MARK: Control channel

    func open() async throws {
        guard let device else { throw Self.isBlocked ? BudsError.notAllowed : BudsError.notPaired }
        guard device.isConnected() else { throw BudsError.notConnected }
        var id = Self.usualChannel
        device.getServiceRecord(for: Self.controlService)?.getRFCOMMChannelID(&id)

        // macOS never reports a refused channel, so silence has to count as a refusal.
        let deadline = Task { @MainActor in
            try await Task.sleep(for: .seconds(3))
            finishOpening(.failure(BudsError.refused))
        }
        defer { deadline.cancel() }
        do {
            try await withCheckedThrowingContinuation { continuation in
                opening = continuation
                var opened: IOBluetoothRFCOMMChannel?
                let result = device.openRFCOMMChannelAsync(&opened, withChannelID: id, delegate: self)
                channel = opened
                if result != kIOReturnSuccess { finishOpening(.failure(BudsError.refused)) }
            }
        } catch {
            close()
            throw error
        }
    }

    func write(_ bytes: [UInt8]) throws {
        guard let channel, channel.isOpen() else { throw BudsError.channelClosed }
        // The asynchronous call keeps a pointer to the data until it completes.
        let copy = UnsafeMutablePointer<UInt8>.allocate(capacity: bytes.count)
        copy.initialize(from: bytes, count: bytes.count)
        guard channel.writeAsync(copy, length: UInt16(bytes.count), refcon: copy) == kIOReturnSuccess else {
            copy.deallocate()
            throw BudsError.channelClosed
        }
    }

    func close() {
        let closing = channel
        channel = nil
        closing?.setDelegate(nil)
        closing?.close()
    }

    private func finishOpening(_ result: Result<Void, any Error>) {
        opening?.resume(with: result)
        opening = nil
    }

    private func finishConnecting(_ result: Result<Void, any Error>) {
        connecting?.resume(with: result)
        connecting = nil
    }

    // MARK: Connection changes

    private func watchForDisconnect(_ device: IOBluetoothDevice) {
        disconnectNotification?.unregister()
        disconnectNotification = device.register(forDisconnectNotification: self, selector: #selector(disconnected(_:device:)))
    }

    @objc private func connected(_ notification: IOBluetoothUserNotification, device connected: IOBluetoothDevice) {
        guard connected.addressString == device?.addressString else { return }
        watchForDisconnect(connected)
        onConnectionChange?()
    }

    @objc private func disconnected(_ notification: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        notification.unregister()
        disconnectNotification = nil
        channel = nil
        onClose?()
        onConnectionChange?()
    }
}

extension BluetoothLink: @preconcurrency CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if !Self.isBlocked, connectNotification == nil {
            connectNotification = IOBluetoothDevice.register(forConnectNotifications: self, selector: #selector(connected(_:device:)))
            if let device, device.isConnected() { watchForDisconnect(device) }
        }
        onConnectionChange?()
    }
}

extension BluetoothLink: @preconcurrency IOBluetoothRFCOMMChannelDelegate {
    func rfcommChannelOpenComplete(_ opened: IOBluetoothRFCOMMChannel!, status: IOReturn) {
        finishOpening(status == kIOReturnSuccess ? .success(()) : .failure(BudsError.refused))
    }

    func rfcommChannelData(_ source: IOBluetoothRFCOMMChannel!, data: UnsafeMutableRawPointer!, length: Int) {
        onData?(Array(UnsafeRawBufferPointer(start: data, count: length)))
    }

    func rfcommChannelWriteComplete(_ source: IOBluetoothRFCOMMChannel!, refcon: UnsafeMutableRawPointer!, status: IOReturn) {
        refcon?.deallocate()
    }

    func rfcommChannelClosed(_ closed: IOBluetoothRFCOMMChannel!) {
        channel = nil
        finishOpening(.failure(BudsError.channelClosed))
        onClose?()
    }
}

extension BluetoothLink: @preconcurrency IOBluetoothDeviceAsyncCallbacks {
    func connectionComplete(_ device: IOBluetoothDevice!, status: IOReturn) {
        finishConnecting(status == kIOReturnSuccess ? .success(()) : .failure(BudsError.notConnected))
    }

    func remoteNameRequestComplete(_ device: IOBluetoothDevice!, status: IOReturn) {}
    func sdpQueryComplete(_ device: IOBluetoothDevice!, status: IOReturn) {}
}
