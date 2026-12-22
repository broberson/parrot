// Menu-bar agent that reads the selected text aloud via the local Kokoro daemon (speakd.py).
// ⌥Esc read/stop · ⌥⇧Esc pause/resume · Esc stops while speaking · click the icon for controls and settings.
import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Darwin
import ServiceManagement
import SwiftUI

let daemonURL = URL(string: "http://127.0.0.1:47811")!
let defaults = UserDefaults.standard
let supportDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Parrot")

/// Appends a line to ~/Library/Logs/Parrot.log for troubleshooting (never logs the text itself).
/// Uses O_APPEND so lines from the app and the daemon never overwrite each other.
func dbg(_ fmt: String, _ args: CVarArg...) {
    let line = "\(Date()) " + String(format: fmt, arguments: args) + "\n"
    let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Parrot.log")
    guard let data = line.data(using: .utf8) else { return }
    let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
    if fd >= 0 {
        _ = data.withUnsafeBytes { write(fd, $0.baseAddress!, $0.count) }
        close(fd)
    }
}

func request(_ path: String, body: String = "", method: String = "POST", done: ((String?) -> Void)? = nil) {
    var req = URLRequest(url: daemonURL.appendingPathComponent(path), timeoutInterval: 2)
    req.httpMethod = method
    if method == "POST" { req.httpBody = body.data(using: .utf8) }
    URLSession.shared.dataTask(with: req) { data, _, _ in
        done?(data.flatMap { String(data: $0, encoding: .utf8) })
    }.resume()
}

/// Reads the selection through Accessibility; falls back to a simulated ⌘C that restores the clipboard.
func selectedText() -> String? {
    let system = AXUIElementCreateSystemWide()
    var focused: AnyObject?
    if AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success {
        var value: AnyObject?
        if AXUIElementCopyAttributeValue(focused as! AXUIElement, kAXSelectedTextAttribute as CFString, &value) == .success,
           let text = value as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return text
        }
    }
    let pb = NSPasteboard.general
    let saved = pb.pasteboardItems?.map { item -> NSPasteboardItem in
        let copy = NSPasteboardItem()
        for type in item.types { if let d = item.data(forType: type) { copy.setData(d, forType: type) } }
        return copy
    } ?? []
    let before = pb.changeCount
    let src = CGEventSource(stateID: .combinedSessionState)
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: down)
        e?.flags = .maskCommand
        e?.post(tap: .cghidEventTap)
    }
    for _ in 0..<15 where pb.changeCount == before { usleep(20_000) }
    let text = pb.changeCount != before ? pb.string(forType: .string) : nil
    if pb.changeCount != before { pb.clearContents(); pb.writeObjects(saved) }
    return text
}

// MARK: - Models

struct VoiceModel: Identifiable {
    let id: String, name: String, file: String, sizeMB: Int, blurb: String
    var bundled: Bool { id == "fast" }
    var url: URL {
        bundled ? Bundle.main.resourceURL!.appendingPathComponent("models/\(file)")
                : supportDir.appendingPathComponent("models/\(file)")
    }
    var remote: URL { URL(string: "https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/\(file)")! }
    var installed: Bool { FileManager.default.fileExists(atPath: url.path) }
}

let voiceModels = [
    VoiceModel(id: "fast", name: "Fast", file: "kokoro-v1.0.int8.onnx", sizeMB: 88, blurb: "Built in. Quickest start, great quality."),
    VoiceModel(id: "balanced", name: "Balanced", file: "kokoro-v1.0.fp16.onnx", sizeMB: 169, blurb: "Slightly cleaner audio."),
    VoiceModel(id: "best", name: "Best", file: "kokoro-v1.0.onnx", sizeMB: 310, blurb: "Full precision. Richest sound, slower start."),
]

struct Voice: Identifiable, Hashable {
    let id: String
    var name: String { id.split(separator: "_").last.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? id }
    var accent: String { id.hasPrefix("a") ? "American" : "British" }
    var gender: String { id.dropFirst().hasPrefix("f") ? "Female" : "Male" }
    var flag: String { id.hasPrefix("a") ? "🇺🇸" : "🇬🇧" }
}

// MARK: - State

final class Parrot: NSObject, ObservableObject, URLSessionDownloadDelegate {
    static let shared = Parrot()

    @Published var status = "idle" { didSet { if status != oldValue { onStatusChange?() } } }
    @Published var voices: [Voice] = []
    private var skipConfigPush = false
    @Published var voice = defaults.string(forKey: "voice") ?? "af_heart" { didSet { defaults.set(voice, forKey: "voice"); if !skipConfigPush { pushConfig() } } }
    @Published var speed = min(2.0, max(0.5, defaults.object(forKey: "speed") as? Double ?? 1.25)) { didSet { defaults.set(speed, forKey: "speed"); pushConfig() } }
    @Published var model = defaults.string(forKey: "model") ?? "fast" { didSet { defaults.set(model, forKey: "model"); pushConfig() } }
    @Published var downloads: [String: Double] = [:]  // model id → progress 0…1
    @Published var trusted = AXIsProcessTrusted()
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled
    @Published var daemonReady = false
    @Published var settingUpRuntime = false
    @Published var runtimeSetupFailed = false
    @Published var toast: String?
    @Published var showSettings = false
    @Published var keybindings: [KeyAction: KeyShortcut] = KeyBindings.load(from: defaults) {
        didSet { KeyBindings.save(keybindings, to: defaults); onKeybindingsChange?() }
    }
    @Published var isRecordingShortcut = false {
        didSet { if oldValue != isRecordingShortcut { onKeybindingsChange?() } }
    }

    override init() {
        super.init()
        // The voice engine accepts only 0.5–2.0; replace an older out-of-range saved value.
        if let saved = defaults.object(forKey: "speed") as? Double, saved != speed {
            defaults.set(speed, forKey: "speed")
        }
    }

    var onStatusChange: (() -> Void)?
    var onKeybindingsChange: (() -> Void)?
    private var statusSeq = 0
    private var daemon: Process?
    private var runtimeSetup: Process?
    private var tasks: [String: URLSessionDownloadTask] = [:]
    private lazy var session = URLSession(configuration: .default, delegate: self, delegateQueue: .main)

    func show(_ message: String) {
        toast = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in if self?.toast == message { self?.toast = nil } }
    }

    // Daemon lifecycle
    func startRuntime() {
        guard daemon == nil, runtimeSetup == nil else { return }
        runtimeSetupFailed = false
        guard let bootstrap = Bundle.main.url(forResource: "bootstrap-runtime", withExtension: "sh") else {
            // Source builds use runtime-v1 if present, else the environment installed by install.sh.
            let runtimePython = supportDir.appending(path: "runtime-v1/bin/python")
            startDaemon(with: FileManager.default.isExecutableFile(atPath: runtimePython.path) ? runtimePython : supportDir.appending(path: "venv/bin/python"))
            return
        }

        let runtime = supportDir.appending(path: "runtime-v1")
        let python = runtime.appending(path: "bin/python")
        let files = FileManager.default
        if files.isExecutableFile(atPath: python.path) {
            startDaemon(with: python)
            return
        }

        let staging = supportDir.appending(path: ".runtime-\(UUID().uuidString)")
        let logURL = supportDir.appending(path: "runtime-setup.log")
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": files.homeDirectoryForCurrentUser.path]
        process.arguments = [
            bootstrap.path, Bundle.main.bundleURL.appending(path: "Contents/Helpers/uv").path,
            supportDir.path, staging.path,
            bootstrap.deletingLastPathComponent().appending(path: "requirements-macos.lock").path
        ]

        do {
            try files.createDirectory(at: supportDir, withIntermediateDirectories: true)
            files.createFile(atPath: logURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
            let log = try FileHandle(forWritingTo: logURL)
            process.standardOutput = log
            process.standardError = log
            process.terminationHandler = { [weak self] finished in
                DispatchQueue.main.async {
                    defer { try? files.removeItem(at: staging) }
                    guard let self, self.runtimeSetup === finished else { return }
                    self.runtimeSetup = nil
                    self.settingUpRuntime = false
                    if finished.terminationStatus == 0, !files.isExecutableFile(atPath: python.path) {
                        do {
                            try files.moveItem(at: staging, to: runtime)
                        } catch {
                            dbg("runtime setup could not install the completed environment")
                        }
                    }
                    if files.isExecutableFile(atPath: python.path) {
                        self.startDaemon(with: python)
                    } else {
                        self.runtimeSetupFailed = true
                    }
                }
            }
            try process.run()
            runtimeSetup = process
            settingUpRuntime = true
        } catch {
            runtimeSetupFailed = true
        }
    }

    func stopProcesses() {
        let setup = runtimeSetup
        let runningDaemon = daemon
        runtimeSetup = nil
        daemon = nil
        if setup?.isRunning == true { setup?.terminate() }
        if runningDaemon?.isRunning == true { runningDaemon?.terminate() }
    }

    private func startDaemon(with python: URL) {
        let p = Process()
        p.executableURL = python
        p.arguments = ["-I", Bundle.main.path(forResource: "speakd", ofType: "py")!]
        // Keep daemon output (e.g. audio stream messages) in Parrot.log; O_APPEND avoids clobbering app lines.
        let logURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Parrot.log")
        try? FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let logFD = open(logURL.path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        if logFD >= 0 {
            let log = FileHandle(fileDescriptor: logFD, closeOnDealloc: true)
            p.standardOutput = log; p.standardError = log
        }
        p.terminationHandler = { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                guard let self, self.daemon != nil else { return }
                self.daemonReady = false
                self.startDaemon(with: python)
            }
        }
        do {
            try p.run()
            daemon = p
            syncWhenReady()
        } catch {
            dbg("could not launch Python runtime")
            runtimeSetupFailed = true
        }
    }

    /// Wait for the daemon to come up, then push saved settings and load the voice list.
    func syncWhenReady(attempt: Int = 0) {
        request("voices", method: "GET") { [weak self] list in
            DispatchQueue.main.async {
                guard let self else { return }
                guard let list, !list.isEmpty else {
                    if attempt < 120 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.syncWhenReady(attempt: attempt + 1) } }
                    return
                }
                self.voices = list.split(separator: "\n").map { Voice(id: String($0)) }
                self.daemonReady = true
                self.pushConfig()
            }
        }
    }

    func pushConfig(done: (() -> Void)? = nil) {
        let m = voiceModels.first { $0.id == model && $0.installed } ?? voiceModels[0]
        let path = m.url.path.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        request("config", body: "voice=\(voice)&speed=\(speed)&model=\(path)") { _ in done?() }
    }

    // Status sync: never let a stale poll response overwrite newer local state.
    func setStatus(_ s: String) {
        statusSeq += 1
        if status != s { status = s }
    }
    func pollStatus() {
        statusSeq += 1
        let seq = statusSeq
        request("status", method: "GET") { [weak self] s in
            DispatchQueue.main.async {
                guard let self, let s, seq == self.statusSeq else { return }
                if self.status != s { self.status = s }
            }
        }
    }

    // Keybindings
    func shortcutLabel(_ action: KeyAction) -> String { keybindings[action]?.label ?? "Not set" }
    func setShortcut(_ shortcut: KeyShortcut?, for action: KeyAction) {
        if let shortcut, let other = keybindings.first(where: { $0.key != action && $0.value == shortcut })?.key {
            show("\(shortcut.label) is used for \(other.title)")
            return
        }
        if let shortcut { keybindings[action] = shortcut } else { keybindings.removeValue(forKey: action) }
    }
    func perform(_ action: KeyAction) {
        switch action {
        case .readOrStop: toggleSpeak()
        case .pauseOrResume: togglePause()
        case .stopSpeaking: stop()
        case .skipSentence: skip()
        case .faster: speed = min(2.0, ((speed + 0.25) * 4).rounded() / 4)
        case .slower: speed = max(0.5, ((speed - 0.25) * 4).rounded() / 4)
        }
    }

    // Playback
    func toggleSpeak() {
        dbg("read status=%@ trusted=%d", status, AXIsProcessTrusted())
        guard daemonReady else { NSSound.beep(); return }
        if status != "idle" { stop(); return }
        guard let text = selectedText(), !text.isEmpty else { dbg("no selection"); NSSound.beep(); return }
        dbg("speaking %d chars", text.count)
        request("speak", body: text)
        setStatus("speaking")
    }
    func togglePause() { if status != "idle" { request("toggle-pause"); setStatus(status == "paused" ? "speaking" : "paused") } }
    func skip() { request("skip") }
    func stop() { request("stop"); setStatus("idle") }
    func preview(_ v: Voice) {
        skipConfigPush = true
        voice = v.id
        skipConfigPush = false
        let line = "Hi, I'm \(v.name). This is how I sound."
        // Apply the voice first, then speak, so the preview never races the config request.
        pushConfig { [weak self] in
            request("speak", body: line)
            DispatchQueue.main.async { self?.setStatus("speaking") }
        }
    }

    // Settings
    func setLaunchAtLogin(_ on: Bool) {
        do { try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() }
        catch { show("Couldn't change login item") }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
    func openAccessibilitySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    // Model downloads
    func download(_ m: VoiceModel) {
        try? FileManager.default.createDirectory(at: m.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let task = session.downloadTask(with: m.remote)
        task.taskDescription = m.id
        tasks[m.id] = task
        downloads[m.id] = 0
        task.resume()
    }
    func cancelDownload(_ m: VoiceModel) { tasks[m.id]?.cancel(); tasks[m.id] = nil; downloads[m.id] = nil }
    func delete(_ m: VoiceModel) {
        try? FileManager.default.removeItem(at: m.url)
        if model == m.id { model = "fast" }
        objectWillChange.send()
        show("\(m.name) model removed")
    }

    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten w: Int64, totalBytesExpectedToWrite e: Int64) {
        if let id = t.taskDescription, e > 0 { downloads[id] = Double(w) / Double(e) }
    }
    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = t.taskDescription, let m = voiceModels.first(where: { $0.id == id }) else { return }
        guard (t.response as? HTTPURLResponse)?.statusCode == 200 else { return }
        try? FileManager.default.removeItem(at: m.url)
        try? FileManager.default.moveItem(at: location, to: m.url)
    }
    func urlSession(_ s: URLSession, task t: URLSessionTask, didCompleteWithError error: Error?) {
        guard let id = t.taskDescription, let m = voiceModels.first(where: { $0.id == id }) else { return }
        tasks[id] = nil; downloads[id] = nil
        if m.installed { model = id; show("\(m.name) model ready") }
        else if (error as? URLError)?.code != .cancelled { show("Download failed. Check your connection.") }
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    let parrot = Parrot.shared
    var item: NSStatusItem!
    let popover = NSPopover()
    lazy var anchor: NSWindow = {
        let w = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        w.isOpaque = false; w.backgroundColor = .clear; w.level = .statusBar; w.ignoresMouseEvents = true
        return w
    }()
    var hotKeys: [UInt32: EventHotKeyRef] = [:]
    private var modifierMonitors: [Any] = []
    private var heldModifierKeyCodes: Set<UInt32> = []
    private var lastModifierMask: UInt32 = 0
    private var modifierShortcutArmed = true

    func applicationDidFinishLaunching(_ n: Notification) {
        dbg("launched trusted=%d", AXIsProcessTrusted())
        // Prompt for Accessibility once; needed to read selections and post ⌘C.
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
        if !defaults.bool(forKey: "didSetLoginItem") { parrot.setLaunchAtLogin(true); defaults.set(true, forKey: "didSetLoginItem") }
        parrot.startRuntime()

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.action = #selector(togglePopover)
        item.button?.target = self
        popover.behavior = .transient
        let host = NSHostingController(rootView: PopoverView(close: { [weak self] in self?.popover.performClose(nil) }).environmentObject(parrot))
        host.sizingOptions = .preferredContentSize  // popover follows the SwiftUI size, e.g. when switching pages
        popover.contentViewController = host
        parrot.onStatusChange = { [weak self] in self?.statusChanged() }
        parrot.onKeybindingsChange = { [weak self] in self?.applyKeybindings(notify: true) }

        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            if let action = KeyAction(hotKeyID: id.id) { Parrot.shared.perform(action) }
            return noErr
        }, 1, &spec, nil, nil)
        // Carbon hotkeys need a normal key, so modifier-only shortcuts (e.g. fn+Command) are watched here.
        if let local = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] event in
            self?.modifierFlagsChanged(event)
            return event
        }) { modifierMonitors.append(local) }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] event in
            self?.modifierFlagsChanged(event)
        }) { modifierMonitors.append(global) }

        statusChanged()

        // Poll so the icon, popover and shortcuts track playback and permission changes.
        Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            guard let p = self?.parrot else { return }
            if p.trusted != AXIsProcessTrusted() { p.trusted.toggle() }
            p.pollStatus()
        }
    }

    /// Fire a modifier-only shortcut once when its exact modifier set is pressed.
    func modifierFlagsChanged(_ event: NSEvent) {
        let mask = KeyBindings.updateHeldModifiers(&heldModifierKeyCodes, keyCode: UInt32(event.keyCode), flags: event.modifierFlags)
        if mask == 0 {
            heldModifierKeyCodes.removeAll()
            lastModifierMask = 0
            modifierShortcutArmed = true
            return
        }
        guard mask != lastModifierMask else { return }
        lastModifierMask = mask
        guard modifierShortcutArmed, !parrot.isRecordingShortcut,
              let action = KeyBindings.modifierOnlyAction(mask: mask, bindings: parrot.keybindings) else { return }
        modifierShortcutArmed = false
        if action == .stopSpeaking && parrot.status == "idle" { return }
        parrot.perform(action)
    }

    /// Re-register every configured shortcut. "Stop while speaking" is only active while audio plays,
    /// so a bare Esc never steals Esc from other apps.
    func applyKeybindings(notify: Bool = false) {
        for ref in hotKeys.values { UnregisterEventHotKey(ref) }
        hotKeys.removeAll()
        guard !parrot.isRecordingShortcut else { return }
        for action in KeyAction.allCases {
            if action == .stopSpeaking && parrot.status == "idle" { continue }
            guard let sc = parrot.keybindings[action], !sc.isModifierOnly else { continue }
            var ref: EventHotKeyRef?
            let err = RegisterEventHotKey(sc.keyCode, sc.modifiers, EventHotKeyID(signature: 0x50525254, id: action.hotKeyID), GetApplicationEventTarget(), 0, &ref)
            if err == noErr, let ref { hotKeys[action.hotKeyID] = ref }
            else {
                dbg("hotkey register failed action=%@ err=%d", action.rawValue, Int(err))
                if notify { parrot.show("Couldn't register \(sc.label)") }
            }
        }
    }

    func statusChanged() {
        let symbol = ["speaking": "waveform.circle.fill", "paused": "pause.circle.fill"][parrot.status] ?? "waveform"
        item.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Parrot")
        applyKeybindings()
    }

    @objc func togglePopover() {
        if popover.isShown { popover.performClose(nil); return }
        parrot.trusted = AXIsProcessTrusted()
        // Measure before showing so the popover is positioned for its real height.
        if let view = popover.contentViewController?.view { view.layoutSubtreeIfNeeded(); popover.contentSize = view.fittingSize }
        if let button = item.button, let w = button.window, w.occlusionState.contains(.visible), w.frame.maxX <= (w.screen?.frame.maxX ?? .infinity) {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        } else {
            // Icon hidden (e.g. behind the notch): anchor to a tiny window at the top centre of the screen.
            let screen = NSScreen.main!.visibleFrame
            anchor.setFrame(NSRect(x: screen.midX, y: screen.maxY - 1, width: 1, height: 1), display: false)
            anchor.orderFrontRegardless()
            popover.show(relativeTo: anchor.contentView!.bounds, of: anchor.contentView!, preferredEdge: .minY)
        }
        popover.contentViewController?.view.window?.makeKey()
    }

    /// parrot://speak|open|settings|pause|stop|skip|faster|slower|voice?af_heart|speed?1.5 — used by launchers such as Tinycast.
    func application(_ app: NSApplication, open urls: [URL]) {
        for url in urls {
            let arg = url.query ?? ""
            switch url.host {
            case "speak": parrot.toggleSpeak()
            case "open", "settings":
                parrot.showSettings = url.host == "settings"
                if !popover.isShown { togglePopover() }
            case "pause": parrot.perform(.pauseOrResume)
            case "stop": parrot.perform(.stopSpeaking)
            case "skip": parrot.perform(.skipSentence)
            case "faster": parrot.perform(.faster)
            case "slower": parrot.perform(.slower)
            case "speed": if let v = Double(arg) { parrot.speed = min(2.0, max(0.5, v)) }
            case "voice": if parrot.voices.contains(where: { $0.id == arg }) { parrot.voice = arg }
            default: break
            }
        }
    }

    func applicationWillTerminate(_ n: Notification) { parrot.stopProcesses() }
}

@main
enum Main {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
