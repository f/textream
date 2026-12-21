import AppKit
import SwiftUI
#if canImport(TextreamVoice)
import TextreamVoice
#endif

/// The settings window and the island for an engine. The engine never needs it.
@Observable public final class VoiceInterface: NSObject, NSWindowDelegate {
    public let engine: VoiceEngine
    let settings = SettingsState()
    @ObservationIgnored private var window: NSWindow?
    @ObservationIgnored private var island: IslandPanel?
    @ObservationIgnored private var clicks = IslandClicks()
    @ObservationIgnored private var pendingClick: Task<Void, Never>?

    public init(engine: VoiceEngine) {
        self.engine = engine
        super.init()
        engine.shortcutAction = { [weak self] in self?.shortcutPressed() }
        engine.enableShortcut()
    }

    var shortcutLabel: String { (engine.configuration.shortcut ?? .standard).label }

    var islandText: String {
        if let status = engine.status { return status }
        if !engine.permissions.accessibility { return "Enable Accessibility in Settings" }
        return engine.shortcutReady ? "Click or \(shortcutLabel) to dictate" : "Click to dictate · shortcut in use"
    }

    public func showSettings() {
        if island != nil { engine.cancel() }
        pendingClick?.cancel()
        clicks = IslandClicks()
        island?.orderOut(nil)
        island = nil
        engine.refresh()
        let window = window ?? makeWindow()
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    public func showIsland() {
        guard engine.phase == .ready, island == nil else { return }
        endShortcutRecording()
        engine.cancel()
        engine.refresh()
        window?.orderOut(nil)
        let panel = IslandPanel(interface: self)
        panel.orderFrontRegardless()
        island = panel
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        engine.cancel()
        showIsland()
        return false
    }

    /// The current shortcut is released while recording so it can be pressed again.
    func recordShortcut() {
        guard settings.keyMonitor == nil else { return }
        engine.disableShortcut()
        settings.keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 53 { endShortcutRecording(); return nil }
            guard let shortcut = KeyShortcut(event: event) else { NSSound.beep(); return nil }
            engine.configuration.shortcut = shortcut
            endShortcutRecording()
            return nil
        }
    }

    func endShortcutRecording() {
        guard let monitor = settings.keyMonitor else { return }
        NSEvent.removeMonitor(monitor)
        settings.keyMonitor = nil
        engine.enableShortcut()
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 720),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Textream Voice — Settings"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentMinSize = NSSize(width: 500, height: 410)
        window.contentView = NSHostingView(rootView: VoiceSettings(interface: self))
        window.center()
        return window
    }

    private func shortcutPressed() {
        guard !engine.isEnrolling else { return }
        if island == nil {
            guard !NSApp.isActive, engine.phase == .ready else { return }
            showIsland()
        }
        toggle()
    }

    func toggle() {
        pendingClick?.cancel()
        clicks = IslandClicks()
        engine.toggle()
    }

    func click(at time: TimeInterval) {
        let window = engine.configuration.clickWindowMS
        pendingClick?.cancel()
        if clicks.register(time, windowMS: window) { showSettings(); return }
        pendingClick = Task {
            try? await Task.sleep(for: .milliseconds(window))
            if !Task.isCancelled { toggle() }
        }
    }
}

struct IslandClicks {
    private var times: [TimeInterval] = []
    mutating func register(_ time: TimeInterval, windowMS: Int) -> Bool {
        times.removeAll { time - $0 > Double(windowMS) / 1000 }
        times.append(time)
        guard times.count >= 3 else { return false }
        times.removeAll()
        return true
    }
}
