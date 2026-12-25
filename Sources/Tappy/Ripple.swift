import AppKit
import SwiftUI

/// Shows where Tappy is about to press or type, with the ripple from its logo.
/// Clicks go straight through it.
@MainActor
enum Ripple {
    private static var panel: NSPanel?
    private static var hiding: Task<Void, Never>?
    private static let side: CGFloat = 96

    /// `point` counts from the top left of the main screen, like Accessibility does.
    static func show(at point: CGPoint) {
        guard point.x.isFinite, point.y.isFinite, let main = NSScreen.screens.first else { return }
        let panel = panel ?? make(); self.panel = panel
        panel.contentView = NSHostingView(rootView: RippleView().id(UUID()))
        panel.setFrame(NSRect(x: point.x - side / 2, y: main.frame.maxY - point.y - side / 2, width: side, height: side), display: true)
        panel.orderFrontRegardless()
        hiding?.cancel()
        hiding = Task { try? await Task.sleep(for: .milliseconds(750)); if !Task.isCancelled { panel.orderOut(nil) } }
    }
    private static func make() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
        panel.ignoresMouseEvents = true; panel.level = .statusBar; panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        return panel
    }
}

struct RippleView: View {
    /// For pictures.
    var still = false
    @State private var open = false
    @Environment(\.accessibilityReduceMotion) private var calm
    var body: some View {
        ZStack {
            Circle().fill(Look.blue).frame(width: 14, height: 14).overlay(Circle().strokeBorder(.white, lineWidth: 2))
            Circle().strokeBorder(Look.sky, lineWidth: 3.5).frame(width: 34, height: 34).scaleEffect(open || calm || still ? 1 : 0.4)
            Circle().strokeBorder(Look.mint.opacity(0.7), lineWidth: 2.5).frame(width: 58, height: 58).scaleEffect(open || calm || still ? 1 : 0.3)
        }
        .shadow(color: Look.blue.opacity(0.6), radius: 5)
        .opacity(open ? 0 : 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { if !still { withAnimation(.easeOut(duration: 0.65)) { open = true } } }
        .accessibilityHidden(true)
    }
}
