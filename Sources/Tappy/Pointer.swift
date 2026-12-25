import AppKit
import SwiftUI

/// Tappy's own cursor. It glides to whatever is about to be pressed or typed
/// into, so the user can follow along and stop it in time. The real cursor
/// stays where the user left it, and clicks go straight through this one.
@MainActor
enum Pointer {
    static var on: Bool { UserDefaults.standard.object(forKey: "pointer") as? Bool ?? true }
    /// Checks with a practice Mac don't wait for it, unless they are about it.
    static var alwaysShown = UserDefaults.standard.bool(forKey: "pointerAlways")
    /// The way it last took, for checks.
    private(set) static var path: [CGPoint] = []
    private(set) static var place: CGPoint?
    static var visible: Bool { panel?.isVisible ?? false }

    private static var panel: NSPanel?, leaving: Task<Void, Never>?, pose = PointerPose(), trip = 0
    private static let side: CGFloat = 64
    /// Where the arrow's tip is inside its panel, from the top left.
    private static let tip = CGPoint(x: 18, y: 16)

    static func go(to element: AXUIElement) async {
        guard let frame = AX.frame(element), frame.width > 1, frame.height > 1 else { return }
        await go(to: spot(in: frame))
    }
    /// The middle of a button, the start of a wide box.
    static func spot(in frame: CGRect) -> CGPoint { CGPoint(x: min(frame.midX, frame.minX + 60), y: frame.height > 80 ? frame.minY + 24 : frame.midY) }

    /// `point` counts from the top left of the main screen, like Accessibility
    /// does. Comes back once it's there.
    static func go(to point: CGPoint) async {
        guard on, alwaysShown || Operator.shared.fixture == nil, point.x.isFinite, point.y.isFinite, let main = NSScreen.screens.first else { return }
        let top = main.frame.maxY
        guard NSScreen.screens.contains(where: { $0.frame.insetBy(dx: -4, dy: -4).contains(CGPoint(x: point.x, y: top - point.y)) }) else { return }
        let panel = panel ?? make(); self.panel = panel
        leaving?.cancel(); trip += 1
        let mine = trip
        // First time out, it comes from under the bar at the top.
        let start = panel.isVisible ? place ?? point : (NSApp.delegate as? AppDelegate)?.barMiddle.map { CGPoint(x: $0.x, y: top - $0.y) } ?? CGPoint(x: main.frame.midX, y: 60)
        func put(_ p: CGPoint) { place = p; path.append(p); panel.setFrameOrigin(NSPoint(x: p.x - tip.x, y: top - p.y - (side - tip.y))) }
        path = []; pose.pressing = false
        let calm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, away = hypot(point.x - start.x, point.y - start.y)
        put(calm ? point : start)
        if !panel.isVisible { panel.alphaValue = 1; panel.orderFrontRegardless() }
        if !calm, away > 3 {
            // A long way takes a little longer, never long enough to wait for.
            let length = min(0.42, 0.2 + away / 5000), began = Date(), bend = min(60, away * 0.1)
            let side = CGPoint(x: -(point.y - start.y) / away * bend, y: (point.x - start.x) / away * bend)
            while !Task.isCancelled, mine == trip {
                let t = min(1, Date().timeIntervalSince(began) / length), eased = t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2, arc = sin(.pi * eased)
                put(CGPoint(x: start.x + (point.x - start.x) * eased + side.x * arc, y: start.y + (point.y - start.y) * eased + side.y * arc))
                if t >= 1 { break }
                try? await Task.sleep(for: .milliseconds(8))
            }
        }
        guard mine == trip, !Task.isCancelled else { return }
        put(point); pose.pressing = true
        Ripple.show(at: point)
        try? await Task.sleep(for: .milliseconds(90))
        pose.pressing = false
        rest(mine)
    }
    /// Stays while Tappy works, then goes.
    private static func rest(_ mine: Int) {
        leaving = Task {
            repeat { try? await Task.sleep(for: .milliseconds(900)) } while !Task.isCancelled && Operator.shared.busy
            guard !Task.isCancelled, mine == trip else { return }
            hide()
        }
    }
    static func hide() {
        leaving?.cancel(); trip += 1
        guard let panel, panel.isVisible else { return }
        let mine = trip
        NSAnimationContext.runAnimationGroup { $0.duration = 0.18; panel.animator().alphaValue = 0 }
        Task { try? await Task.sleep(for: .milliseconds(220)); if mine == trip { panel.orderOut(nil); panel.alphaValue = 1 } }
    }
    private static func make() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: side, height: side), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
        panel.ignoresMouseEvents = true; panel.level = .statusBar + 1; panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: PointerView(pose: pose))
        return panel
    }
}

@MainActor final class PointerPose: ObservableObject { @Published var pressing = false }

struct PointerView: View {
    @ObservedObject var pose: PointerPose
    var body: some View {
        Arrow().fill(Look.blue)
            .overlay(Arrow().stroke(.white, style: StrokeStyle(lineWidth: 2.5, lineJoin: .round)))
            .frame(width: 25, height: 29)
            .shadow(color: Look.ink.opacity(0.35), radius: 4, y: 2)
            .scaleEffect(pose.pressing ? 0.8 : 1, anchor: .topLeading)
            .animation(.easeOut(duration: 0.09), value: pose.pressing)
            .padding(.leading, 18).padding(.top, 16)
            .frame(width: 64, height: 64, alignment: .topLeading)
            .accessibilityHidden(true)
    }
    /// A plain arrow with its tip at the top left.
    struct Arrow: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: r.minX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.minY + r.height * 0.62))
            p.addLine(to: CGPoint(x: r.minX + r.width * 0.47, y: r.minY + r.height * 0.68))
            p.addLine(to: CGPoint(x: r.minX + r.width * 0.13, y: r.maxY))
            p.closeSubpath()
            return p
        }
    }
}
