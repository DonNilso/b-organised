import Carbon.HIToolbox
import AppKit

/// Global hotkey via Carbon (no Accessibility permission needed).
enum HotKey {
    private static var handler: (() -> Void)?
    private static var ref: EventHotKeyRef?

    /// Default ⌥Space: keyCode 49, option.
    static func register(keyCode: UInt32 = 49, modifiers: NSEvent.ModifierFlags = [.option], action: @escaping () -> Void) {
        handler = action
        var mods: UInt32 = 0
        if modifiers.contains(.command) { mods |= UInt32(cmdKey) }
        if modifiers.contains(.option) { mods |= UInt32(optionKey) }
        if modifiers.contains(.control) { mods |= UInt32(controlKey) }
        if modifiers.contains(.shift) { mods |= UInt32(shiftKey) }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { HotKey.handler?() }
            return noErr
        }, 1, &spec, nil, nil)
        let id = EventHotKeyID(signature: OSType(0x54534B42) /* TSKB */, id: 1)
        RegisterEventHotKey(keyCode, mods, id, GetApplicationEventTarget(), 0, &ref)
    }
}
