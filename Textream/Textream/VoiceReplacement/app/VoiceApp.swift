import AppKit
#if canImport(TextreamVoice)
import TextreamVoice
import TextreamVoiceUI
#endif

/// Runs the library. Without `-UI` it has no window, Dock icon or island.
@main final class VoiceApp: NSObject, NSApplicationDelegate {
    private let engine: VoiceEngine
    private var interface: VoiceInterface?

    private init(engine: VoiceEngine) {
        self.engine = engine
        super.init()
    }

    static func main() {
        let command: VoiceCommand
        do { command = try VoiceCommand(Array(CommandLine.arguments.dropFirst())) } catch {
            VoiceCommand.exit(with: error)
        }
        // The app bundle turns the interface on, because Finder passes no arguments.
        let showsUI = command.showsUI || (command.action == .run && Bundle.main.object(forInfoDictionaryKey: "TextreamVoiceUI") as? Bool == true)
        let app = NSApplication.shared
        do {
            let delegate = VoiceApp(engine: try command.makeEngine())
            app.setActivationPolicy(showsUI ? .regular : .prohibited)
            if showsUI {
                app.delegate = delegate
            } else {
                Task { await command.run(delegate.engine) }
            }
            withExtendedLifetime(delegate) { app.run() }
        } catch { VoiceCommand.exit(with: error) }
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
        interface = VoiceInterface(engine: engine)
        settings()
    }

    @objc private func settings() { interface?.showSettings() }
    func applicationDidBecomeActive(_ notification: Notification) { engine.refresh() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settings()
        return false
    }
    func applicationWillTerminate(_ notification: Notification) { engine.shutdown() }
}
