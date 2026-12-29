import CoreAudio
import Foundation

/// Reads and changes the Mac's sound input and output.
enum AudioSystem {
    fileprivate static let system = AudioObjectID(kAudioObjectSystemObject)

    static var output: AudioObjectID { value(system, kAudioHardwarePropertyDefaultOutputDevice, 0) }
    static var input: AudioObjectID { value(system, kAudioHardwarePropertyDefaultInputDevice, 0) }

    static func setOutput(_ device: AudioObjectID) {
        set(kAudioHardwarePropertyDefaultOutputDevice, device)
        set(kAudioHardwarePropertyDefaultSystemOutputDevice, device)
    }

    static func setInput(_ device: AudioObjectID) { set(kAudioHardwarePropertyDefaultInputDevice, device) }

    static var isPlaying: Bool { value(output, kAudioDevicePropertyDeviceIsRunningSomewhere, UInt32(0)) != 0 }

    /// Bluetooth devices carry their address in the UID, with separate devices for listening and talking.
    static func device(address: String, scope: AudioObjectPropertyScope) -> AudioObjectID? {
        let wanted = address.lowercased().replacingOccurrences(of: ":", with: "-")
        return devices.first { uid($0).lowercased().hasPrefix(wanted) && hasStreams($0, scope) }
    }

    static var builtInMicrophone: AudioObjectID? {
        devices.first {
            value($0, kAudioDevicePropertyTransportType, UInt32(0)) == kAudioDeviceTransportTypeBuiltIn && hasStreams($0, kAudioObjectPropertyScopeInput)
        }
    }

    /// Bundle IDs of apps recording right now, without the system services that listen for "Siri".
    static var appsUsingMicrophone: [String] {
        processes.filter { value($0, kAudioProcessPropertyIsRunningInput, UInt32(0)) != 0 }
            .map { string($0, kAudioProcessPropertyBundleID) }
            .filter { !["com.apple.CoreSpeech", "com.apple.corespeechd", "com.apple.SiriNCService"].contains($0) }
    }

    fileprivate static var devices: [AudioObjectID] { objects(kAudioHardwarePropertyDevices) }
    fileprivate static var processes: [AudioObjectID] { objects(kAudioHardwarePropertyProcessObjectList) }

    private static func uid(_ device: AudioObjectID) -> String { string(device, kAudioDevicePropertyDeviceUID) }

    private static func hasStreams(_ device: AudioObjectID, _ scope: AudioObjectPropertyScope) -> Bool {
        var address = address(kAudioDevicePropertyStreams, scope), size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr && size > 0
    }

    fileprivate static func address(_ selector: AudioObjectPropertySelector,
                                    _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func value<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ fallback: T) -> T {
        var address = address(selector), size = UInt32(MemoryLayout<T>.size), value = fallback
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : fallback
    }

    private static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String {
        var address = address(selector), size = UInt32(MemoryLayout<CFString?>.size)
        var text: Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &text) == noErr else { return "" }
        return text?.takeRetainedValue() as String? ?? ""
    }

    private static func objects(_ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var address = address(selector), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var found = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &found) == noErr else { return [] }
        return Array(found.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func set(_ selector: AudioObjectPropertySelector, _ device: AudioObjectID) {
        var address = address(selector), device = device
        AudioObjectSetPropertyData(system, &address, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &device)
    }
}

/// Reports when the input, the output, playback or microphone use changes.
@MainActor
final class AudioMonitor {
    private struct Key: Hashable {
        let object: AudioObjectID, selector: AudioObjectPropertySelector
    }

    var onChange: (() -> Void)?
    private var watched: Set<Key> = []
    private var isScheduled = false
    private lazy var listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        MainActor.assumeIsolated { self?.schedule() }
    }

    func start() { update() }

    /// One change often arrives as several notifications.
    private func schedule() {
        guard !isScheduled else { return }
        isScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [self] in
            isScheduled = false
            update()
            onChange?()
        }
    }

    private func update() {
        var wanted = Set([kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultInputDevice,
                          kAudioHardwarePropertyProcessObjectList].map { Key(object: AudioSystem.system, selector: $0) })
        wanted.formUnion(AudioSystem.devices.map { Key(object: $0, selector: kAudioDevicePropertyDeviceIsRunningSomewhere) })
        wanted.formUnion(AudioSystem.processes.map { Key(object: $0, selector: kAudioProcessPropertyIsRunningInput) })
        for key in watched.subtracting(wanted) {
            var address = AudioSystem.address(key.selector)
            AudioObjectRemovePropertyListenerBlock(key.object, &address, .main, listener)
        }
        for key in wanted.subtracting(watched) {
            var address = AudioSystem.address(key.selector)
            AudioObjectAddPropertyListenerBlock(key.object, &address, .main, listener)
        }
        watched = wanted
    }
}
