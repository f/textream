import AppKit
import SwiftUI

struct KeyboardShortcutEntry: Identifiable {
    let keys: [String]
    let title: String
    var id: String { title }
}

struct KeyboardShortcutGroup: Identifiable {
    let title: String
    let footer: String?
    let entries: [KeyboardShortcutEntry]
    var id: String { title }
}

/// Everything listed under Help ▸ Keyboard Shortcuts. Keep in sync with
/// `PrompterKeyboardShortcuts`, the app menu commands, and the README.
enum KeyboardShortcutReference {
    static let groups: [KeyboardShortcutGroup] = [
        KeyboardShortcutGroup(
            title: "While Reading",
            footer: "These work while the prompter has keyboard focus. If you've clicked into another app, click the prompter first. Word, sentence and screen jumps stay on the current page and keep it paused if it was paused.",
            entries: [
                KeyboardShortcutEntry(keys: ["Space"], title: "Pause or resume (Classic), mic on or off (other modes)"),
                KeyboardShortcutEntry(keys: ["←"], title: "Start of sentence, then previous sentence"),
                KeyboardShortcutEntry(keys: ["→"], title: "Next sentence"),
                KeyboardShortcutEntry(keys: ["⇧", "←"], title: "Previous word"),
                KeyboardShortcutEntry(keys: ["⇧", "→"], title: "Next word"),
                KeyboardShortcutEntry(keys: ["↑"], title: "Back one screen"),
                KeyboardShortcutEntry(keys: ["↓"], title: "Forward one screen"),
                KeyboardShortcutEntry(keys: ["⌘", "↑"], title: "Beginning of the script"),
                KeyboardShortcutEntry(keys: ["⌘", "←"], title: "Previous page"),
                KeyboardShortcutEntry(keys: ["⌘", "→"], title: "Next page"),
                KeyboardShortcutEntry(keys: ["⌘", "J"], title: "Jump to page"),
                KeyboardShortcutEntry(keys: ["Esc"], title: "Stop reading (or close the page list)"),
            ]
        ),
        KeyboardShortcutGroup(
            title: "Editor",
            footer: nil,
            entries: [
                KeyboardShortcutEntry(keys: ["⌘", "↩"], title: "Start prompter"),
                KeyboardShortcutEntry(keys: ["⌘", "O"], title: "Open file or presentation"),
                KeyboardShortcutEntry(keys: ["⌘", "S"], title: "Save"),
                KeyboardShortcutEntry(keys: ["⇧", "⌘", "S"], title: "Save as"),
                KeyboardShortcutEntry(keys: ["⌘", ","], title: "Settings"),
                KeyboardShortcutEntry(keys: ["⌘", "/"], title: "Keyboard shortcuts"),
            ]
        ),
    ]
}

struct KeyboardShortcutsView: View {
    var body: some View {
        Form {
            ForEach(KeyboardShortcutReference.groups) { group in
                Section {
                    ForEach(group.entries) { entry in
                        LabeledContent(entry.title) {
                            HStack(spacing: 3) {
                                ForEach(Array(entry.keys.enumerated()), id: \.offset) { _, key in
                                    Keycap(label: key)
                                }
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                } header: {
                    Text(group.title)
                } footer: {
                    if let footer = group.footer {
                        Text(footer)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct Keycap: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.system(size: 12, weight: .medium))
            .frame(minWidth: 14)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor))
            )
    }
}

/// Shows the Help ▸ Keyboard Shortcuts window. It's an NSPanel so the code that
/// hides and restores the editor (the first non-panel window) never picks it up.
final class KeyboardShortcutsWindowController {
    static let shared = KeyboardShortcutsWindowController()
    private var panel: NSPanel?

    func show() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 660),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.title = "Keyboard Shortcuts"
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.contentMinSize = NSSize(width: 400, height: 320)
        panel.contentView = NSHostingView(rootView: KeyboardShortcutsView())
        panel.center()
        return panel
    }
}
