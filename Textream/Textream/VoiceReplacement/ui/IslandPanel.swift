import SwiftUI
import AppKit

final class IslandPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    private weak var session: VoiceSession?

    init(session: VoiceSession) {
        self.session = session
        let screen = NSScreen.main?.visibleFrame ?? .zero
        let rect = NSRect(x: screen.midX - 165, y: screen.maxY - 53, width: 330, height: 48)
        super.init(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        backgroundColor = .clear
        isOpaque = false
        level = .statusBar
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentView = NSHostingView(rootView: VoiceIsland(session: session))
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            if event.locationInWindow.x > frame.width - 44 { session?.returnToSettings() }
            else { session?.click(at: event.timestamp) }
        case .leftMouseUp: break
        default: super.sendEvent(event)
        }
    }
}

private struct VoiceIsland: View {
    let session: VoiceSession
    var body: some View {
        HStack {
            Image(systemName: session.phase == .recording ? "stop.circle.fill" : "mic.fill")
                .scaleEffect(1 + session.level * 0.3)
                .foregroundStyle(session.phase == .recording ? Color.red : Color.mint)
            Text(session.status).font(.callout).lineLimit(2)
            Spacer()
            Image(systemName: "gearshape").foregroundStyle(.secondary)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .frame(width: 330, height: 48)
        .background(.black, in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(session.status)
        .help("\(session.status) · ⌃⌥D to dictate · Triple-click for Settings")
        .accessibilityAction { session.trigger() }
        .accessibilityAction(named: "Settings") { session.returnToSettings() }
    }
}
