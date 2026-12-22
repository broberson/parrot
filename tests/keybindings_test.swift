// Standalone checks for Keybindings.swift: run with tests/run_swift_tests.sh
import AppKit
import Carbon.HIToolbox

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

@main
enum KeybindingsTest {
    static func main() {
        // Defaults keep the original shortcuts.
        let defaults = KeyBindings.defaultShortcuts
        check(defaults[.readOrStop] == KeyShortcut(keyCode: UInt32(kVK_Escape), modifiers: UInt32(optionKey)), "read default")
        check(defaults[.pauseOrResume] == KeyShortcut(keyCode: UInt32(kVK_Escape), modifiers: UInt32(optionKey | shiftKey)), "pause default")
        check(defaults[.stopSpeaking] == KeyShortcut(keyCode: UInt32(kVK_Escape), modifiers: 0), "stop default")
        check(defaults[.skipSentence] == nil && defaults[.faster] == nil && defaults[.slower] == nil, "unbound defaults")

        // Labels.
        check(defaults[.readOrStop]!.label == "⌥ Esc", "read label: \(defaults[.readOrStop]!.label)")
        check(defaults[.pauseOrResume]!.label == "⌥⇧ Esc", "pause label: \(defaults[.pauseOrResume]!.label)")
        check(defaults[.stopSpeaking]!.label == "Esc", "stop label: \(defaults[.stopSpeaking]!.label)")
        let combo = KeyShortcut(keyCode: UInt32(kVK_ANSI_K), modifiers: UInt32(cmdKey | controlKey | shiftKey))
        check(combo.label == "⌃⇧⌘ K", "combo label: \(combo.label)")

        // Modifier-only shortcuts.
        let modOnly = KeyShortcut(keyCode: KeyBindings.modifierOnlyKeyCode, modifiers: KeyBindings.fnKey | UInt32(cmdKey))
        check(modOnly.isModifierOnly && !combo.isModifierOnly, "modifier-only flag")
        check(modOnly.label == "fn ⌘", "modifier-only label: \(modOnly.label)")
        let modOnlySingle = KeyShortcut(keyCode: KeyBindings.modifierOnlyKeyCode, modifiers: UInt32(optionKey))
        check(modOnlySingle.label == "⌥", "single modifier label: \(modOnlySingle.label)")
        let mask = KeyBindings.modifierMask(from: [.function, .command])
        check(mask == KeyBindings.fnKey | UInt32(cmdKey), "modifier mask includes fn")
        let bindings = [KeyAction.faster: modOnly, KeyAction.slower: modOnlySingle]
        check(KeyBindings.modifierOnlyAction(mask: mask, bindings: bindings) == .faster, "modifier-only action match")
        check(KeyBindings.modifierOnlyAction(mask: 0, bindings: bindings) == nil, "zero mask does not match")

        // Modifier conversion from NSEvent flags.
        let flags: NSEvent.ModifierFlags = [.option, .shift, .capsLock]
        check(KeyBindings.carbonModifiers(from: flags) == UInt32(optionKey | shiftKey), "modifier conversion")

        // Persistence round-trip, including clearing a binding.
        let suite = "dev.brahim.parrot.keybindings-test-\(UUID().uuidString)"
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }

        let loadedDefaults = KeyBindings.load(from: store)
        check(loadedDefaults == KeyBindings.defaultShortcuts, "fresh store returns defaults")

        var custom = loadedDefaults
        custom[.readOrStop] = KeyShortcut(keyCode: UInt32(kVK_ANSI_R), modifiers: UInt32(controlKey | optionKey))
        custom.removeValue(forKey: .stopSpeaking)
        custom[.skipSentence] = KeyShortcut(keyCode: UInt32(kVK_RightArrow), modifiers: UInt32(optionKey))
        custom[.faster] = modOnly
        KeyBindings.save(custom, to: store)

        let reloaded = KeyBindings.load(from: store)
        check(reloaded == custom, "custom bindings survive save/load")
        check(reloaded[.stopSpeaking] == nil, "cleared binding stays cleared")
        check(reloaded[.readOrStop]!.label == "⌃⌥ R", "custom label: \(reloaded[.readOrStop]!.label)")
        check(reloaded[.faster] == modOnly, "modifier-only binding survives save/load")

        // Hotkey id mapping is stable and round-trips.
        for action in KeyAction.allCases {
            check(KeyAction(hotKeyID: action.hotKeyID) == action, "hotkey id round-trip for \(action.rawValue)")
        }
        check(Set(KeyAction.allCases.map { $0.hotKeyID }).count == KeyAction.allCases.count, "hotkey ids are unique")

        print("keybindings tests passed")
    }
}
