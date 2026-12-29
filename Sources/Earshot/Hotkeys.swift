import AppKit
import Carbon.HIToolbox
import EarshotCore

/// System-wide shortcuts. The Carbon API is the one that needs no Accessibility permission.
@MainActor
final class Hotkeys {
    static var onPress: ((ShortcutAction) -> Void)?
    private static let signature: OSType = 0x4561_7253
    private var registered: [EventHotKeyRef] = []

    init() {
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            MainActor.assumeIsolated { Hotkeys.onPress?(ShortcutAction.allCases[Int(id.id)]) }
            return noErr
        }, 1, &pressed, nil, nil)
    }

    /// Replaces every shortcut and returns the ones macOS refused.
    @discardableResult
    func register(_ shortcuts: [String: KeyCombo]) -> Set<ShortcutAction> {
        registered.forEach { UnregisterEventHotKey($0) }
        registered = []
        var refused: Set<ShortcutAction> = []
        for (index, action) in ShortcutAction.allCases.enumerated() {
            guard let combo = shortcuts[action.rawValue] else { continue }
            var reference: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: UInt32(index))
            if RegisterEventHotKey(combo.keyCode, combo.modifiers, id, GetEventDispatcherTarget(), 0, &reference) == noErr, let reference {
                registered.append(reference)
            } else {
                refused.insert(action)
            }
        }
        return refused
    }
}

extension KeyCombo {
    /// Nil without Control, Option or Command, which would swallow normal typing.
    init?(_ event: NSEvent) {
        let symbols: [(NSEvent.ModifierFlags, Int, String)] = [(.control, controlKey, "⌃"), (.option, optionKey, "⌥"), (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘")]
        let held = symbols.filter { event.modifierFlags.contains($0.0) }
        guard held.contains(where: { $0.1 != shiftKey }) else { return nil }
        let named = [kVK_Space: "Space", kVK_Return: "↩", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓"]
        guard let key = named[Int(event.keyCode)] ?? event.charactersIgnoringModifiers?.uppercased(), !key.isEmpty else { return nil }
        self.init(keyCode: UInt32(event.keyCode), modifiers: UInt32(held.reduce(0) { $0 | $1.1 }), label: held.map(\.2).joined() + key)
    }
}
