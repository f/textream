//
//  TextreamApp.swift
//  Textream
//
//  Created by Fatih Kadir Akın on 8.02.2026.
//

import SwiftUI
import OSLog
import TranscribeCpp

extension Notification.Name {
    static let openSettings = Notification.Name("openSettings")
    static let openAbout = Notification.Name("openAbout")
    static let startPrompter = Notification.Name("startPrompter")
}

class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let lifecycleLogger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "dev.fka.textream",
        category: "AppLifecycle"
    )

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        let launchedByURL: Bool
        if let event = NSAppleEventManager.shared().currentAppleEvent {
            launchedByURL = event.eventClass == kInternetEventClass
        } else {
            launchedByURL = false
        }
        if launchedByURL {
            TextreamService.shared.launchedExternally = true
            NSApp.setActivationPolicy(.accessory)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = TextreamService.shared
        NSUpdateDynamicServices()

        // Route native transcribe.cpp diagnostics to the system log. ggml emits
        // verbose per-kernel detail at info level; keep only warnings/errors.
        let logSubsystem = Bundle.main.bundleIdentifier ?? "dev.fka.textream"
        Transcribe.setLogHandler { level, message in
            guard level == .warn || level == .error else { return }
            let logger = Logger(subsystem: logSubsystem, category: "LocalSpeech")
            if level == .error {
                logger.error("\(message, privacy: .public)")
            } else {
                logger.warning("\(message, privacy: .public)")
            }
        }

        if TextreamService.shared.launchedExternally {
            TextreamService.shared.hideMainWindow()
        }

        #if !APP_STORE
        // Direct-download builds check GitHub for updates. App Store builds are
        // updated exclusively through the App Store.
        UpdateChecker.shared.checkForUpdates(silent: true)
        #endif

        // Start browser server if enabled
        TextreamService.shared.updateBrowserServer()

        // Start director server if enabled
        TextreamService.shared.updateDirectorServer()

        // Start MCP server if enabled
        TextreamService.shared.updateMCPServer()

        // Set window delegate to intercept close, disable tabs and fullscreen
        DispatchQueue.main.async {
            for window in NSApp.windows where !(window is NSPanel) {
                window.delegate = self
                window.tabbingMode = .disallowed
                window.collectionBehavior.remove(.fullScreenPrimary)
                window.collectionBehavior.insert(.fullScreenNone)
            }
            self.removeUnwantedMenus()
        }
    }

    private func removeUnwantedMenus() {
        guard let mainMenu = NSApp.mainMenu else { return }
        // Remove View and Window menus (keep Edit for copy/paste)
        let menusToRemove = ["View", "Window"]
        for title in menusToRemove {
            if let index = mainMenu.items.firstIndex(where: { $0.title == title }) {
                mainMenu.removeItem(at: index)
            }
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if TextreamService.shared.hasUnsavedChanges {
            guard TextreamService.shared.confirmDiscardIfNeeded() else { return false }
        }
        NSApp.terminate(nil)
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard
            TextreamService.shared.overlayController.isShowing,
            let event = NSAppleEventManager.shared().currentAppleEvent,
            event.eventClass == kCoreEventClass,
            event.eventID == kAEQuitApplication,
            event.paramDescriptor(forKeyword: kAEQuitReason) == nil
        else {
            return .terminateNow
        }

        let senderPID = event.attributeDescriptor(forKeyword: keySenderPIDAttr)?.int32Value ?? 0
        let runningApplication = NSRunningApplication(processIdentifier: pid_t(senderPID))
        let senderName = runningApplication?.localizedName ?? "unknown"
        let senderBundleIdentifier = runningApplication?.bundleIdentifier ?? "unknown"

        lifecycleLogger.warning(
            "Blocked external quit while teleprompter is active; senderPID=\(senderPID, privacy: .public) sender=\(senderName, privacy: .public) bundleIdentifier=\(senderBundleIdentifier, privacy: .public)"
        )
        return .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Release the local model while the process is still fully alive: the
        // native Metal backend asserts if its device tears down during static
        // destruction while a model is still loaded (upstream ggml constraint).
        LocalSpeechEngine.shared.unloadModelSynchronously()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if TextreamService.shared.launchedExternally {
            TextreamService.shared.launchedExternally = false
            NSApp.setActivationPolicy(.regular)
        }
        if !flag {
            // Show existing window instead of letting SwiftUI create a duplicate
            for window in NSApp.windows where !(window is NSPanel) {
                window.makeKeyAndOrderFront(nil)
                return false
            }
        }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if url.pathExtension == "textream" {
                TextreamService.shared.openFileAtURL(url)
                // Show the main window for file opens
                for window in NSApp.windows where !(window is NSPanel) {
                    window.makeKeyAndOrderFront(nil)
                }
                NSApp.activate(ignoringOtherApps: true)
            } else {
                let wasExternal = TextreamService.shared.launchedExternally
                TextreamService.shared.launchedExternally = true
                if !wasExternal {
                    NSApp.setActivationPolicy(.accessory)
                }
                TextreamService.shared.hideMainWindow()
                TextreamService.shared.handleURL(url)
            }
        }
    }
}

@main
struct TextreamApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
                .onOpenURL { url in
                    if url.pathExtension == "textream" {
                        TextreamService.shared.openFileAtURL(url)
                    } else {
                        TextreamService.shared.handleURL(url)
                    }
                }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)

        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Textream") {
                    NotificationCenter.default.post(name: .openAbout, object: nil)
                }
                #if !APP_STORE
                Divider()
                Button("Check for Updates…") {
                    UpdateChecker.shared.checkForUpdates()
                }
                #endif
            }
            CommandGroup(after: .appSettings) {
                Button("Settings…") {
                    NotificationCenter.default.post(name: .openSettings, object: nil)
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(replacing: .newItem) {
                Button("Open File or Presentation…") {
                    TextreamService.shared.openFile()
                }
                .keyboardShortcut("o", modifiers: .command)

                Divider()

                Button("Save") {
                    TextreamService.shared.saveFile()
                }
                .keyboardShortcut("s", modifiers: .command)

                Button("Save As…") {
                    TextreamService.shared.saveFileAs()
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])

                Divider()

                Button("Start Prompter") {
                    NotificationCenter.default.post(name: .startPrompter, object: nil)
                }
                .keyboardShortcut(.return, modifiers: .command)
            }
            CommandGroup(replacing: .windowArrangement) { }
            CommandGroup(replacing: .help) {
                Button("Textream Help") {
                    if let url = URL(string: "https://github.com/f/textream") {
                        NSWorkspace.shared.open(url)
                    }
                }
                Button("Keyboard Shortcuts") {
                    KeyboardShortcutsWindowController.shared.show()
                }
                .keyboardShortcut("/", modifiers: .command)
            }
        }
    }
}
