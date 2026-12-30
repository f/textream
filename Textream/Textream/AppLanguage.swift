//
//  AppLanguage.swift
//  Textream
//
//  Lets the user pick the interface language. Every localization in the app
//  bundle is offered, so a new translation needs no change here.
//

import SwiftUI

enum AppLanguage {
    /// The same per-app key that System Settings → Language & Region writes.
    private static let key = "AppleLanguages"
    private static let scriptKey = "scriptKeptForRelaunch"

    static var available: [String] {
        Bundle.main.localizations
            .filter { $0 != "Base" }
            .sorted { name(of: $0).localizedStandardCompare(name(of: $1)) == .orderedAscending }
    }

    /// The language chosen for this app, or nil when it follows macOS.
    static var selected: String? {
        get {
            guard let domain = Bundle.main.bundleIdentifier,
                  let languages = UserDefaults.standard.persistentDomain(forName: domain)?[key] as? [String],
                  !languages.isEmpty else { return nil }
            return resolve(languages)
        }
        set {
            if let newValue {
                UserDefaults.standard.set([newValue], forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
    }

    /// macOS loads the interface language at launch, so a change needs a relaunch.
    static func needsRelaunch(for selection: String?) -> Bool {
        let system = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?[key] as? [String]
        let wanted = selection ?? resolve(system ?? [])
        return wanted != Bundle.main.preferredLocalizations.first
    }

    /// Each language in its own words, so it can be found from any language.
    static func name(of identifier: String) -> String {
        let locale = Locale(identifier: identifier)
        guard let name = locale.localizedString(forIdentifier: identifier) else { return identifier }
        return name.prefix(1).uppercased(with: locale) + name.dropFirst()
    }

    /// Reopens the app and carries the script over, saved or not.
    static func relaunch() {
        let pages = TextreamService.shared.pages
        if pages != [ContentView.defaultText] {
            UserDefaults.standard.set(pages, forKey: scriptKey)
        }
        // Settings is a sheet, and AppKit refuses to quit while one is attached.
        for window in NSApp.windows {
            window.preventsApplicationTerminationWhenModal = false
        }
        // Leave the screen first, so the two copies are never seen together.
        NSApp.hide(nil)

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, error in
            DispatchQueue.main.async {
                if error == nil {
                    NSApp.terminate(nil)
                } else {
                    UserDefaults.standard.removeObject(forKey: scriptKey)
                    NSApp.unhide(nil)
                }
            }
        }
    }

    static func restoreScript() {
        guard let pages = UserDefaults.standard.stringArray(forKey: scriptKey) else { return }
        UserDefaults.standard.removeObject(forKey: scriptKey)
        if !pages.isEmpty { TextreamService.shared.pages = pages }
    }

    private static func resolve(_ languages: [String]) -> String? {
        Bundle.preferredLocalizations(from: Bundle.main.localizations, forPreferences: languages).first
    }
}

struct AppLanguageSettingsSection: View {
    @Binding var selection: String?

    @State private var isAskingToReopen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("App Language", systemImage: "globe")
                .font(.system(size: 13, weight: .medium))

            Picker("App Language", selection: $selection) {
                Text("System Default").tag(String?.none)
                Divider()
                ForEach(AppLanguage.available, id: \.self) { language in
                    Text(verbatim: AppLanguage.name(of: language)).tag(Optional(language))
                }
            }
            .labelsHidden()
            .fixedSize()
            .onChange(of: selection) { _, language in
                AppLanguage.selected = language
                isAskingToReopen = AppLanguage.needsRelaunch(for: language)
            }

            if AppLanguage.needsRelaunch(for: selection) {
                HStack {
                    Text("Reopen Textream to change the language.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Reopen Now") { AppLanguage.relaunch() }
                        .controlSize(.small)
                }
            }
        }
        .alert("Reopen Textream to change the language?", isPresented: $isAskingToReopen) {
            Button("Reopen Now") { AppLanguage.relaunch() }
            Button("Later", role: .cancel) {}
        } message: {
            Text("Your script will be kept.")
        }
    }
}
