import Carbon.HIToolbox
import Foundation

/// System-wide shortcut choices for showing and hiding the desktop overlay.
///
/// Registering one exact hot key through Carbon avoids a keyboard event tap, so Spectra
/// does not need Accessibility or Input Monitoring permission just to toggle its panel.
enum GlobalOverlayShortcut: String, Codable, CaseIterable, Identifiable {
    case commandShiftO
    case optionShiftO
    case controlOptionO

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .commandShiftO: "Command-Shift-O"
        case .optionShiftO: "Option-Shift-O"
        case .controlOptionO: "Control-Option-O"
        }
    }

    var symbol: String {
        switch self {
        case .commandShiftO: "⌘⇧O"
        case .optionShiftO: "⌥⇧O"
        case .controlOptionO: "⌃⌥O"
        }
    }

    fileprivate var keyCode: UInt32 { UInt32(kVK_ANSI_O) }

    fileprivate var modifiers: UInt32 {
        switch self {
        case .commandShiftO: UInt32(cmdKey | shiftKey)
        case .optionShiftO: UInt32(optionKey | shiftKey)
        case .controlOptionO: UInt32(controlKey | optionKey)
        }
    }
}

enum GlobalShortcutRegistrationStatus: Equatable {
    case disabled
    case active(GlobalOverlayShortcut)
    case unavailable(GlobalOverlayShortcut, OSStatus)

    var message: String {
        switch self {
        case .disabled:
            "The global overlay shortcut is off."
        case .active(let shortcut):
            "Press \(shortcut.symbol) from any app to show or hide the overlay."
        case .unavailable(let shortcut, _):
            "\(shortcut.symbol) is already reserved or unavailable. Choose another shortcut."
        }
    }
}

/// Owns one process-wide Carbon hot-key registration.
///
/// Carbon's hot-key API is intentionally narrower than a global keyboard monitor: Spectra
/// receives only the configured chord and cannot observe typed text.
final class GlobalOverlayShortcutController {
    private static let signature: OSType = 0x5350_4354 // "SPCT"

    private var handler: EventHandlerRef?
    private var hotKey: EventHotKeyRef?
    private var registeredShortcut: GlobalOverlayShortcut?
    private let action: @MainActor () -> Void

    init(action: @escaping @MainActor () -> Void) {
        self.action = action
    }

    deinit {
        unregister()
        if let handler { RemoveEventHandler(handler) }
    }

    func sync(shortcut: GlobalOverlayShortcut?) -> GlobalShortcutRegistrationStatus {
        guard let shortcut else {
            unregister()
            return .disabled
        }
        if shortcut == registeredShortcut, hotKey != nil {
            return .active(shortcut)
        }

        unregister()
        let handlerStatus = installHandlerIfNeeded()
        guard handlerStatus == noErr else {
            return .unavailable(shortcut, handlerStatus)
        }

        var reference: EventHotKeyRef?
        let identifier = EventHotKeyID(signature: Self.signature, id: 1)
        let status = RegisterEventHotKey(
            shortcut.keyCode,
            shortcut.modifiers,
            identifier,
            GetApplicationEventTarget(),
            0,
            &reference
        )
        guard status == noErr, let reference else {
            return .unavailable(shortcut, status)
        }

        hotKey = reference
        registeredShortcut = shortcut
        return .active(shortcut)
    }

    private func installHandlerIfNeeded() -> OSStatus {
        guard handler == nil else { return noErr }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        return InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, context in
                guard let context else { return OSStatus(paramErr) }
                let controller = Unmanaged<GlobalOverlayShortcutController>
                    .fromOpaque(context)
                    .takeUnretainedValue()
                Task { @MainActor in controller.action() }
                return noErr
            },
            1,
            &eventType,
            Unmanaged.passUnretained(self).toOpaque(),
            &handler
        )
    }

    private func unregister() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
        registeredShortcut = nil
    }
}
