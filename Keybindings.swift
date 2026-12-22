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

    /// Action bound to a modifier-only shortcut with exactly this held mask, if any.
    static func modifierOnlyAction(mask: UInt32, bindings: [KeyAction: KeyShortcut]) -> KeyAction? {
        guard mask != 0 else { return nil }
        for action in KeyAction.allCases {
            if let sc = bindings[action], sc.isModifierOnly, sc.modifiers == mask { return action }
        }
        return nil
    }

    static func label(keyCode: UInt32, modifiers: UInt32) -> String {
        var parts: [String] = []
        if modifiers & fnKey != 0 { parts.append("fn") }
        var symbols = ""
        if modifiers & UInt32(controlKey) != 0 { symbols += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { symbols += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { symbols += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { symbols += "⌘" }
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
