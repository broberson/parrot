// Customizable global shortcuts: actions, key shortcuts, persistence and display names.
import AppKit
import Carbon.HIToolbox

enum KeyAction: String, CaseIterable, Identifiable, Codable {
    case readOrStop
    case pauseOrResume
    case stopSpeaking
    case skipSentence
    case faster
    case slower

    var id: String { rawValue }

    var title: String {
        switch self {
        case .readOrStop: return "Read selection / stop"
        case .pauseOrResume: return "Pause / resume"
        case .stopSpeaking: return "Stop while speaking"
        case .skipSentence: return "Skip sentence"
        case .faster: return "Speed up"
        case .slower: return "Slow down"
        }
    }

    /// Stable id used with Carbon's RegisterEventHotKey.
    var hotKeyID: UInt32 {
        switch self {
        case .readOrStop: return 1
        case .pauseOrResume: return 2
        case .stopSpeaking: return 3
        case .skipSentence: return 4
        case .faster: return 5
        case .slower: return 6
        }
    }

    init?(hotKeyID: UInt32) {
        guard let action = KeyAction.allCases.first(where: { $0.hotKeyID == hotKeyID }) else { return nil }
        self = action
    }
}

struct KeyShortcut: Codable, Equatable, Hashable {
    var keyCode: UInt32
    /// Carbon modifier mask (cmdKey, shiftKey, optionKey, controlKey).
    var modifiers: UInt32

    init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    init?(event: NSEvent) {
        guard event.type == .keyDown else { return nil }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        self.init(keyCode: UInt32(event.keyCode), modifiers: KeyBindings.carbonModifiers(from: flags))
    }

    var isModifierOnly: Bool { keyCode == KeyBindings.modifierOnlyKeyCode }

    var label: String { KeyBindings.label(keyCode: keyCode, modifiers: modifiers) }
}

enum KeyBindings {
    static let storageKey = "keybindings"
    /// keyCode marker for shortcuts made only of modifier keys (e.g. Fn+Command).
    static let modifierOnlyKeyCode = UInt32.max
    /// Extra modifier bit for the Fn key, which Carbon's modifier mask does not include.
    static let fnKey: UInt32 = 1 << 20
    /// Side bits distinguish the left and right copy of modifiers used as shortcuts.
    static let leftControlBit: UInt32 = 1 << 21
    static let rightControlBit: UInt32 = 1 << 22
    static let leftOptionBit: UInt32 = 1 << 23
    static let rightOptionBit: UInt32 = 1 << 24
    static let leftShiftBit: UInt32 = 1 << 25
    static let rightShiftBit: UInt32 = 1 << 26
    static let leftCommandBit: UInt32 = 1 << 27
    static let rightCommandBit: UInt32 = 1 << 28

    /// Side bit for a modifier key code. flagsChanged events carry the key's own keyCode,
    /// which is how the left and right copies are told apart; modifierFlags cannot do that.
    static func sideBit(for keyCode: UInt32) -> UInt32? {
        switch Int(keyCode) {
        case kVK_Control: return leftControlBit
        case kVK_RightControl: return rightControlBit
        case kVK_Option: return leftOptionBit
        case kVK_RightOption: return rightOptionBit
        case kVK_Shift: return leftShiftBit
        case kVK_RightShift: return rightShiftBit
        case kVK_Command: return leftCommandBit
        case kVK_RightCommand: return rightCommandBit
        default: return nil
        }
    }

    /// Modifier flag that a modifier key code controls.
    static func modifierKind(for keyCode: UInt32) -> NSEvent.ModifierFlags? {
        switch sideBit(for: keyCode) {
        case leftControlBit?, rightControlBit?: return .control
        case leftOptionBit?, rightOptionBit?: return .option
        case leftShiftBit?, rightShiftBit?: return .shift
        case leftCommandBit?, rightCommandBit?: return .command
        default: break
        }
        switch Int(keyCode) {
        case kVK_Function: return .function
        case kVK_CapsLock: return .capsLock
        default: return nil
        }
    }

    /// Defaults keep the original hard-coded shortcuts.
    static let defaultShortcuts: [KeyAction: KeyShortcut] = [
        .readOrStop: KeyShortcut(keyCode: UInt32(kVK_Escape), modifiers: UInt32(optionKey)),
        .pauseOrResume: KeyShortcut(keyCode: UInt32(kVK_Escape), modifiers: UInt32(optionKey | shiftKey)),
        .stopSpeaking: KeyShortcut(keyCode: UInt32(kVK_Escape), modifiers: 0),
    ]

    static func load(from defaults: UserDefaults) -> [KeyAction: KeyShortcut] {
        guard let data = defaults.data(forKey: storageKey),
              let stored = try? JSONDecoder().decode([String: KeyShortcut].self, from: data) else {
            return defaultShortcuts
        }
        var result: [KeyAction: KeyShortcut] = [:]
        for (key, value) in stored {
            if let action = KeyAction(rawValue: key) { result[action] = value }
        }
        return result
    }

    static func save(_ bindings: [KeyAction: KeyShortcut], to defaults: UserDefaults) {
        var stored: [String: KeyShortcut] = [:]
        for (action, shortcut) in bindings { stored[action.rawValue] = shortcut }
        if let data = try? JSONEncoder().encode(stored) {
            defaults.set(data, forKey: storageKey)
        }
    }

    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var mask: UInt32 = 0
        if flags.contains(.control) { mask |= UInt32(controlKey) }
        if flags.contains(.option) { mask |= UInt32(optionKey) }
        if flags.contains(.shift) { mask |= UInt32(shiftKey) }
        if flags.contains(.command) { mask |= UInt32(cmdKey) }
        return mask
    }

    /// Modifier mask for matching modifier-only shortcuts; includes the Fn key.
    static func modifierMask(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var mask = carbonModifiers(from: flags)
        if flags.contains(.function) { mask |= fnKey }
        return mask
    }

    /// Update the held modifier key codes from a flagsChanged event and return the held mask
    /// (Carbon modifiers plus Fn bit plus the side bits of the held modifier keys).
    @discardableResult
    static func updateHeldModifiers(_ held: inout Set<UInt32>, keyCode: UInt32, flags: NSEvent.ModifierFlags) -> UInt32 {
        // A flagsChanged event toggles the key it names. Check the held set first so that
        // releasing the left Option key while the right Option key stays down still releases it.
        if held.contains(keyCode) {
            held.remove(keyCode)
        } else if let kind = modifierKind(for: keyCode), flags.contains(kind) {
            held.insert(keyCode)
        }
        // Drop entries whose modifier is no longer held (e.g. after a missed release).
        held = held.filter { code in
            guard let kind = modifierKind(for: code) else { return false }
            return flags.contains(kind)
        }
        return heldMask(from: flags, heldKeyCodes: held)
    }

    static func heldMask(from flags: NSEvent.ModifierFlags, heldKeyCodes: Set<UInt32>) -> UInt32 {
        var mask = modifierMask(from: flags)
        for code in heldKeyCodes { mask |= sideBit(for: code) ?? 0 }
        return mask
    }

    static let sideGroups: [(UInt32, UInt32, UInt32)] = [
        (UInt32(controlKey), leftControlBit, rightControlBit),
        (UInt32(optionKey), leftOptionBit, rightOptionBit),
        (UInt32(shiftKey), leftShiftBit, rightShiftBit),
        (UInt32(cmdKey), leftCommandBit, rightCommandBit),
    ]

    /// True if a held modifier mask satisfies a shortcut's modifier mask. Shortcuts saved before
    /// side bits existed (no side bit for a modifier) match either side of that modifier.
    static func modifiersMatch(shortcut: UInt32, held: UInt32) -> Bool {
        var normalized = held
        for (_, left, right) in sideGroups where shortcut & (left | right) == 0 {
            normalized &= ~(left | right)
        }
        return normalized == shortcut
    }

    /// Action bound to a modifier-only shortcut with this held mask, if any.
    static func modifierOnlyAction(mask: UInt32, bindings: [KeyAction: KeyShortcut]) -> KeyAction? {
        guard mask != 0 else { return nil }
        let candidates = KeyAction.allCases.compactMap { action -> (KeyAction, KeyShortcut)? in
            guard let sc = bindings[action], sc.isModifierOnly else { return nil }
            return (action, sc)
        }
        // Prefer an exact side-specific match over a legacy shortcut that accepts either side.
        if let exact = candidates.first(where: { $0.1.modifiers == mask }) { return exact.0 }
        return candidates.first(where: { modifiersMatch(shortcut: $0.1.modifiers, held: mask) })?.0
    }

    static func label(keyCode: UInt32, modifiers: UInt32) -> String {
        var parts: [String] = []
        if modifiers & fnKey != 0 { parts.append("fn") }
        var symbols = ""
        let order: [(UInt32, UInt32, UInt32, String)] = [
            (UInt32(controlKey), leftControlBit, rightControlBit, "⌃"),
            (UInt32(optionKey), leftOptionBit, rightOptionBit, "⌥"),
            (UInt32(shiftKey), leftShiftBit, rightShiftBit, "⇧"),
            (UInt32(cmdKey), leftCommandBit, rightCommandBit, "⌘"),
        ]
        for (base, left, right, symbol) in order where modifiers & base != 0 {
            if modifiers & left != 0 { parts.append("Left \(symbol)") }
            else if modifiers & right != 0 { parts.append("Right \(symbol)") }
            else { symbols += symbol }
        }
        if !symbols.isEmpty { parts.append(symbols) }
        let prefix = parts.joined(separator: " ")
        if keyCode == modifierOnlyKeyCode { return prefix.isEmpty ? "Not set" : prefix }
        let key = keyName(for: keyCode)
        return prefix.isEmpty ? key : "\(prefix) \(key)"
    }

    static func keyName(for keyCode: UInt32) -> String {
        keyNames[keyCode] ?? "Key \(keyCode)"
    }

    static let keyNames: [UInt32: String] = {
        var names: [UInt32: String] = [
            UInt32(kVK_Escape): "Esc",
            UInt32(kVK_Space): "Space",
            UInt32(kVK_Return): "Return",
            UInt32(kVK_Tab): "Tab",
            UInt32(kVK_Delete): "Delete",
            UInt32(kVK_ForwardDelete): "Forward Delete",
            UInt32(kVK_LeftArrow): "←",
            UInt32(kVK_RightArrow): "→",
            UInt32(kVK_UpArrow): "↑",
            UInt32(kVK_DownArrow): "↓",
            UInt32(kVK_Home): "Home",
            UInt32(kVK_End): "End",
            UInt32(kVK_PageUp): "Page Up",
            UInt32(kVK_PageDown): "Page Down",
            UInt32(kVK_F1): "F1", UInt32(kVK_F2): "F2", UInt32(kVK_F3): "F3",
            UInt32(kVK_F4): "F4", UInt32(kVK_F5): "F5", UInt32(kVK_F6): "F6",
            UInt32(kVK_F7): "F7", UInt32(kVK_F8): "F8", UInt32(kVK_F9): "F9",
            UInt32(kVK_F10): "F10", UInt32(kVK_F11): "F11", UInt32(kVK_F12): "F12",
            UInt32(kVK_ANSI_0): "0", UInt32(kVK_ANSI_1): "1", UInt32(kVK_ANSI_2): "2",
            UInt32(kVK_ANSI_3): "3", UInt32(kVK_ANSI_4): "4", UInt32(kVK_ANSI_5): "5",
            UInt32(kVK_ANSI_6): "6", UInt32(kVK_ANSI_7): "7", UInt32(kVK_ANSI_8): "8",
            UInt32(kVK_ANSI_9): "9",
            UInt32(kVK_ANSI_A): "A", UInt32(kVK_ANSI_B): "B", UInt32(kVK_ANSI_C): "C",
            UInt32(kVK_ANSI_D): "D", UInt32(kVK_ANSI_E): "E", UInt32(kVK_ANSI_F): "F",
            UInt32(kVK_ANSI_G): "G", UInt32(kVK_ANSI_H): "H", UInt32(kVK_ANSI_I): "I",
            UInt32(kVK_ANSI_J): "J", UInt32(kVK_ANSI_K): "K", UInt32(kVK_ANSI_L): "L",
            UInt32(kVK_ANSI_M): "M", UInt32(kVK_ANSI_N): "N", UInt32(kVK_ANSI_O): "O",
            UInt32(kVK_ANSI_P): "P", UInt32(kVK_ANSI_Q): "Q", UInt32(kVK_ANSI_R): "R",
            UInt32(kVK_ANSI_S): "S", UInt32(kVK_ANSI_T): "T", UInt32(kVK_ANSI_U): "U",
            UInt32(kVK_ANSI_V): "V", UInt32(kVK_ANSI_W): "W", UInt32(kVK_ANSI_X): "X",
            UInt32(kVK_ANSI_Y): "Y", UInt32(kVK_ANSI_Z): "Z",
            UInt32(kVK_ANSI_Minus): "-", UInt32(kVK_ANSI_Equal): "=",
            UInt32(kVK_ANSI_LeftBracket): "[", UInt32(kVK_ANSI_RightBracket): "]",
            UInt32(kVK_ANSI_Backslash): "\\", UInt32(kVK_ANSI_Semicolon): ";",
            UInt32(kVK_ANSI_Quote): "'", UInt32(kVK_ANSI_Comma): ",",
            UInt32(kVK_ANSI_Period): ".", UInt32(kVK_ANSI_Slash): "/",
            UInt32(kVK_ANSI_Grave): "`",
        ]
        names.reserveCapacity(80)
        return names
    }()
}
