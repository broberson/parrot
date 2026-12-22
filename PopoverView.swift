// The menu-bar popover: playback, voice, speed, model downloads and settings.
import AppKit
import SwiftUI

struct PopoverView: View {
    @EnvironmentObject var p: Parrot
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if p.runtimeSetupFailed {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Voice engine setup failed").font(.subheadline.weight(.semibold))
                    Text("Check your internet connection and try again.").font(.caption).foregroundStyle(.secondary)
                    Button("Retry Setup") { p.startRuntime() }.controlSize(.small)
                }
            }
            if p.showSettings {
                Section2(title: "Model") { VStack(spacing: 4) { ForEach(voiceModels) { ModelRow(m: $0) } } }
                Divider()
                settings
            } else {
                if !p.trusted { permissionBanner }
                playback
                Divider()
                Section2(title: "Voice") { VoicePicker() }
                Section2(title: "Speed", trailing: speedLabel(p.speed)) { speedControl }
            }
            Divider()
            footer
        }
        .padding(16)
        .frame(width: 340)
        .overlay(alignment: .bottom) { toast }
        .animation(.easeOut(duration: 0.2), value: p.toast)
    }

    var header: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 1) {
                Text("Parrot").font(.headline)
                Text(statusText).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !p.daemonReady && !p.runtimeSetupFailed { ProgressView().controlSize(.small) }
            Button { p.showSettings.toggle() } label: {
                Image(systemName: p.showSettings ? "chevron.backward" : "gearshape").frame(width: 22, height: 22)
            }
            .buttonStyle(.borderless).help(p.showSettings ? "Back" : "Settings")
        }
    }

    var statusText: String {
        if p.showSettings { return "Settings" }
        if p.settingUpRuntime { return "Downloading the voice engine…" }
        if p.runtimeSetupFailed { return "Voice engine unavailable" }
        if !p.daemonReady { return "Loading voice model…" }
        if let s = ["speaking": "Speaking…", "paused": "Paused"][p.status] { return s }
        if let read = p.keybindings[.readOrStop] { return "Select text anywhere and press \(read.label)" }
        return "Select text anywhere to read"
    }

    var permissionBanner: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 6) {
                Text("Allow Accessibility access").font(.subheadline.weight(.semibold))
                Text("Parrot needs it to read the text you select.").font(.caption).foregroundStyle(.secondary)
                Button("Open System Settings") { p.openAccessibilitySettings() }.controlSize(.small)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    var playback: some View {
        HStack(spacing: 8) {
            if p.status != "idle" {
                IconButton(symbol: "stop.fill", help: p.keybindings[.stopSpeaking].map { "Stop (\($0.label))" } ?? "Stop") { p.stop() }
                IconButton(symbol: "forward.end.fill", help: p.keybindings[.skipSentence].map { "Skip sentence (\($0.label))" } ?? "Skip sentence") { p.skip() }
                IconButton(symbol: p.status == "paused" ? "play.fill" : "pause.fill", help: p.keybindings[.pauseOrResume].map { "Pause or resume (\($0.label))" } ?? "Pause or resume") { p.togglePause() }
            }
            Spacer()
            if p.status == "idle" {
                Button {
                    // Hand focus back to the previous app so its selection can be read.
                    close(); NSApp.hide(nil)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { p.toggleSpeak() }
                } label: {
                    Label("Read Selection", systemImage: "play.fill").frame(minWidth: 130)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(!p.daemonReady)
            }
        }
    }

    var speedControl: some View {
        HStack(spacing: 8) {
            Image(systemName: "tortoise.fill").foregroundStyle(.secondary).font(.caption)
            Slider(value: Binding(get: { p.speed }, set: { p.speed = ($0 * 20).rounded() / 20 }), in: 0.5...2.0)
            Image(systemName: "hare.fill").foregroundStyle(.secondary).font(.caption)
            Button("Reset") { p.speed = 1.25 }.buttonStyle(.link).font(.caption).opacity(p.speed == 1.25 ? 0 : 1)
        }
    }

    var settings: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Launch at login", isOn: Binding(get: { p.launchAtLogin }, set: { p.setLaunchAtLogin($0) }))
                .toggleStyle(.switch).controlSize(.small)
            HStack {
                Text("Accessibility")
                Spacer()
                Label(p.trusted ? "Allowed" : "Not allowed", systemImage: p.trusted ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .foregroundStyle(p.trusted ? .green : .orange).font(.caption)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Shortcuts").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(KeyAction.allCases) { action in ShortcutRow(action: action) }
                Text("Click a shortcut, then press the new keys. For modifiers only, hold them and release. Left and right modifiers are separate keys.")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
            .padding(.top, 2)
        }
        .font(.callout)
    }

    var footer: some View {
        HStack {
            Link("GitHub", destination: URL(string: "https://github.com/brahimhamichan/parrot")!).font(.caption)
            Text("v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")").font(.caption).foregroundStyle(.tertiary)
            Spacer()
            Button("Quit Parrot") { NSApp.terminate(nil) }.controlSize(.small)
        }
    }

    @ViewBuilder var toast: some View {
        if let t = p.toast {
            Text(t).font(.callout.weight(.medium))
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(.thickMaterial, in: Capsule())
                .shadow(radius: 4, y: 2)
                .padding(.bottom, 10)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

/// 1.25 → "1.25×", 1.5 → "1.5×", 2 → "2×"
func speedLabel(_ v: Double) -> String {
    var t = String(format: "%.2f", v)
    while t.hasSuffix("0") { t.removeLast() }
    if t.hasSuffix(".") { t.removeLast() }
    return t + "×"
}

struct Section2<Content: View>: View {
    let title: String
    var trailing: String? = nil
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if let trailing { Text(trailing).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            }
            content
        }
    }
}

struct IconButton: View {
    let symbol: String, help: String, action: () -> Void
    var body: some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 28, height: 22) }
            .buttonStyle(.bordered).controlSize(.large).help(help)
    }
}

/// One editable shortcut: click to record the next key press, or clear it.
struct ShortcutRow: View {
    @EnvironmentObject var p: Parrot
    let action: KeyAction
    @State private var recording = false
    @State private var monitor: Any?
    @State private var pendingModifierMask: UInt32 = 0
    @State private var heldModifierKeyCodes: Set<UInt32> = []

    var body: some View {
        HStack(spacing: 6) {
            Text(action.title).font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button {
                if recording { stopRecording() } else { startRecording() }
            } label: {
                Text(recording ? "Press keys…" : p.shortcutLabel(action))
                    .font(.caption.monospaced())
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(recording ? Color.accentColor.opacity(0.25) : Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
            }
            .buttonStyle(.plain)
            .help(recording ? "Press a key combination" : "Click to record a shortcut")
            Button { p.setShortcut(nil, for: action) } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.borderless).foregroundStyle(.secondary)
                .opacity(p.keybindings[action] == nil ? 0 : 1)
                .disabled(p.keybindings[action] == nil)
                .help("Clear shortcut")
        }
        .onDisappear { stopRecording() }
    }

    private func startRecording() {
        guard !recording else { return }
        recording = true
        pendingModifierMask = 0
        heldModifierKeyCodes = []
        p.isRecordingShortcut = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            if event.type == .flagsChanged {
                let mask = KeyBindings.updateHeldModifiers(&heldModifierKeyCodes, keyCode: UInt32(event.keyCode), flags: event.modifierFlags)
                if mask == 0 {
                    if pendingModifierMask != 0 {
                        p.setShortcut(KeyShortcut(keyCode: KeyBindings.modifierOnlyKeyCode, modifiers: pendingModifierMask), for: action)
                        stopRecording()
                    }
                } else if (mask & ~pendingModifierMask) != 0 {
                    // Keep the largest held modifier set until all modifiers are released.
                    pendingModifierMask = mask
                }
                return event
            }
            if event.isARepeat { return nil }
            if let shortcut = KeyShortcut(event: event) { p.setShortcut(shortcut, for: action) }
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        if recording {
            recording = false
            p.isRecordingShortcut = false
        }
        pendingModifierMask = 0
        heldModifierKeyCodes = []
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
    }

}

/// Searchable voice dropdown with a preview button per voice.
struct VoicePicker: View {
    @EnvironmentObject var p: Parrot
    @State private var open = false
    @State private var query = ""

    var current: Voice { Voice(id: p.voice) }
    var filtered: [Voice] {
        query.isEmpty ? p.voices : p.voices.filter {
            "\($0.name) \($0.accent) \($0.gender)".localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        Button { open.toggle() } label: {
            HStack {
                Text(current.flag)
                Text(current.name).fontWeight(.medium)
                Text("\(current.accent) · \(current.gender)").foregroundStyle(.secondary)
                Spacer()
                Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $open, arrowEdge: .trailing) {
            VStack(spacing: 0) {
                TextField("Search voices", text: $query).textFieldStyle(.roundedBorder).padding(10)
                Divider()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(filtered) { v in
                            HStack {
                                Text(v.flag)
                                Text(v.name).fontWeight(v.id == p.voice ? .semibold : .regular)
                                Text(v.gender).font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                Button { p.preview(v) } label: { Image(systemName: "speaker.wave.2.fill") }
                                    .buttonStyle(.borderless).help("Preview")
                                Image(systemName: "checkmark").opacity(v.id == p.voice ? 1 : 0).foregroundStyle(Color.accentColor)
                            }
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .contentShape(Rectangle())
                            .background(v.id == p.voice ? Color.accentColor.opacity(0.12) : .clear)
                            .onTapGesture { p.voice = v.id; open = false }
                        }
                        if filtered.isEmpty { Text("No voices match").foregroundStyle(.secondary).padding() }
                    }
                }
                .frame(height: 280)
            }
            .frame(width: 260)
        }
    }
}

struct ModelRow: View {
    @EnvironmentObject var p: Parrot
    let m: VoiceModel

    var body: some View {
        let inUse = p.model == m.id && m.installed
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: inUse ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(inUse ? Color.accentColor : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(m.name).fontWeight(.medium)
                    Text("\(m.sizeMB) MB").font(.caption).foregroundStyle(.secondary)
                }
                if let progress = p.downloads[m.id] {
                    ProgressView(value: progress).controlSize(.small)
                } else {
                    Text(m.blurb).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            if p.downloads[m.id] != nil {
                Button("Cancel") { p.cancelDownload(m) }.controlSize(.small)
            } else if !m.installed {
                Button { p.download(m) } label: { Label("Download", systemImage: "arrow.down.circle") }.controlSize(.small)
            } else if !inUse {
                if !m.bundled {
                    Button { p.delete(m) } label: { Image(systemName: "trash") }.buttonStyle(.borderless).help("Remove download")
                }
                Button("Use") { p.model = m.id; p.show("Switched to \(m.name)") }.controlSize(.small)
            }
        }
        .padding(8)
        .background(inUse ? Color.accentColor.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
    }
}
