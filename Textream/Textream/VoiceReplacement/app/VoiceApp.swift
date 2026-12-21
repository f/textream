import SwiftUI
import AppKit

@main @MainActor final class VoiceApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let session = VoiceSession()
    private var window: NSWindow!

    static func main() {
        let app = NSApplication.shared
        let delegate = VoiceApp()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        let appMenu = NSMenu()
        menu.addItem(withTitle: "Textream Voice", action: nil, keyEquivalent: "").submenu = appMenu
        appMenu.addItem(withTitle: "Settings…", action: #selector(settings), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Textream Voice", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = NSMenu(title: "Edit")
        menu.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
        for (title, key) in [("Cut","x"), ("Copy","c"), ("Paste","v"), ("Select All","a")] {
            let action = title == "Select All" ? "selectAll:" : title.lowercased() + ":"
            edit.addItem(withTitle: title, action: NSSelectorFromString(action), keyEquivalent: key)
        }
        NSApp.mainMenu = menu
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 700),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "Textream Voice — Settings"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentMinSize = NSSize(width: 475, height: 410)
        window.contentView = NSHostingView(rootView: VoiceSettings(session: session))
        window.center()
        session.attach(window)
        settings()
    }

    @objc private func settings() { session.returnToSettings() }
    func applicationDidBecomeActive(_ notification: Notification) { session.refresh() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settings()
        return false
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        session.cancel()
        session.showIsland()
        return false
    }
    func applicationWillTerminate(_ notification: Notification) { session.shutdown() }
}
