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

        // Left/right modifier sides.
        check(KeyBindings.sideBit(for: UInt32(kVK_Option)) == KeyBindings.leftOptionBit, "left option side bit")
        check(KeyBindings.sideBit(for: UInt32(kVK_RightOption)) == KeyBindings.rightOptionBit, "right option side bit")
        check(KeyBindings.sideBit(for: UInt32(kVK_RightOption)) != KeyBindings.sideBit(for: UInt32(kVK_Option)), "sides differ")
        var heldSides: Set<UInt32> = []
        var sideMask = KeyBindings.updateHeldModifiers(&heldSides, keyCode: UInt32(kVK_Option), flags: [.option])
        check(sideMask == UInt32(optionKey) | KeyBindings.leftOptionBit, "left option held mask: \(sideMask)")
        let leftOpt = KeyShortcut(keyCode: KeyBindings.modifierOnlyKeyCode, modifiers: sideMask)
        check(leftOpt.label == "Left ⌥", "left option label: \(leftOpt.label)")
        let rightOpt = KeyShortcut(keyCode: KeyBindings.modifierOnlyKeyCode, modifiers: UInt32(optionKey) | KeyBindings.rightOptionBit)
        check(rightOpt.label == "Right ⌥", "right option label: \(rightOpt.label)")
        check(leftOpt != rightOpt, "left and right are different shortcuts")
        // Hold left Option, then press right Option: both are held; release left: right stays held.
        sideMask = KeyBindings.updateHeldModifiers(&heldSides, keyCode: UInt32(kVK_RightOption), flags: [.option])
        check(sideMask == UInt32(optionKey) | KeyBindings.leftOptionBit | KeyBindings.rightOptionBit, "both options held: \(sideMask)")
        sideMask = KeyBindings.updateHeldModifiers(&heldSides, keyCode: UInt32(kVK_Option), flags: [.option])
        check(sideMask == UInt32(optionKey) | KeyBindings.rightOptionBit, "left released, right held: \(sideMask)")
        sideMask = KeyBindings.updateHeldModifiers(&heldSides, keyCode: UInt32(kVK_RightOption), flags: [])
        check(sideMask == 0 && heldSides.isEmpty, "all released")
        // Side-specific shortcut fires only for its own side.
        let sideBindings = [KeyAction.faster: leftOpt, KeyAction.slower: rightOpt]
        check(KeyBindings.modifierOnlyAction(mask: UInt32(optionKey) | KeyBindings.leftOptionBit, bindings: sideBindings) == .faster, "left option action")
        check(KeyBindings.modifierOnlyAction(mask: UInt32(optionKey) | KeyBindings.rightOptionBit, bindings: sideBindings) == .slower, "right option action")
        // Legacy shortcut without side bits still matches either side.
        let legacyBindings = [KeyAction.faster: modOnlySingle]
        check(KeyBindings.modifierOnlyAction(mask: UInt32(optionKey) | KeyBindings.leftOptionBit, bindings: legacyBindings) == .faster, "legacy matches left")
        check(KeyBindings.modifierOnlyAction(mask: UInt32(optionKey) | KeyBindings.rightOptionBit, bindings: legacyBindings) == .faster, "legacy matches right")
        check(KeyBindings.modifierOnlyAction(mask: UInt32(cmdKey) | KeyBindings.leftCommandBit, bindings: legacyBindings) == nil, "legacy does not match other modifier")
        // Exact side binding wins over legacy binding for the same held modifier.
        let mixedBindings = [KeyAction.faster: modOnlySingle, KeyAction.slower: rightOpt]
        check(KeyBindings.modifierOnlyAction(mask: UInt32(optionKey) | KeyBindings.rightOptionBit, bindings: mixedBindings) == .slower, "exact side wins")
        check(KeyBindings.modifierOnlyAction(mask: UInt32(optionKey) | KeyBindings.leftOptionBit, bindings: mixedBindings) == .faster, "legacy covers other side")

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
        custom[.slower] = leftOpt
        KeyBindings.save(custom, to: store)

        let reloaded = KeyBindings.load(from: store)
        check(reloaded == custom, "custom bindings survive save/load")
        check(reloaded[.stopSpeaking] == nil, "cleared binding stays cleared")
        check(reloaded[.readOrStop]!.label == "⌃⌥ R", "custom label: \(reloaded[.readOrStop]!.label)")
        check(reloaded[.faster] == modOnly, "modifier-only binding survives save/load")
        check(reloaded[.slower] == leftOpt, "left-side binding survives save/load")
        check(reloaded[.slower]!.label == "Left ⌥", "left-side label survives save/load")

        // Hotkey id mapping is stable and round-trips.
        for action in KeyAction.allCases {
            check(KeyAction(hotKeyID: action.hotKeyID) == action, "hotkey id round-trip for \(action.rawValue)")
        }
        check(Set(KeyAction.allCases.map { $0.hotKeyID }).count == KeyAction.allCases.count, "hotkey ids are unique")

        print("keybindings tests passed")
    }
}
