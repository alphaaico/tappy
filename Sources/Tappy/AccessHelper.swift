import AppKit
import SwiftUI

/// Floats at the bottom of the screen while macOS asks what Tappy may use, and
/// points to the choice that keeps the rest of the Mac protected.
@MainActor
enum AccessHelper {
    private static var panel: NSPanel?

    static func show() {
        if panel == nil {
            let made = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            made.isOpaque = false; made.backgroundColor = .clear; made.hasShadow = false
            made.level = .floating; made.hidesOnDeactivate = false; made.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let host = NSHostingView(rootView: AccessHelperView(close: hide))
            made.contentView = host; made.setContentSize(host.fittingSize)
            panel = made
        }
        guard let panel, let area = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else { return }
        panel.setFrameOrigin(NSPoint(x: area.midX - panel.frame.width / 2, y: area.minY + 12))
        panel.orderFrontRegardless()
    }
    /// A running app can go on being told no after it was allowed. A new start asks again.
    static func restart() {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Waits until this one is gone, so there are never two.
        p.arguments = ["-c", "for i in $(seq 100); do kill -0 \"$1\" 2>/dev/null || break; sleep 0.1; done; exec /usr/bin/open \"$2\"", "sh", "\(getpid())", Bundle.main.bundlePath]
        guard (try? p.run()) != nil else { return }
        Log.write("restarted, because macOS still said Tappy may not use other apps")
        NSApp.terminate(nil)
    }
    static func hide() { panel?.orderOut(nil) }
}

struct AccessHelperView: View {
    var close: () -> Void = {}
    @ObservedObject private var access = Access.shared
    private let timer = Timer.publish(every: 0.7, on: .main, in: .common).autoconnect()
    var body: some View {
        HStack(spacing: 16) {
            if access.control {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 38)).foregroundStyle(Look.ok)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Tappy can work in your apps now").font(.system(size: 15, weight: .semibold))
                    Text("To stop macOS asking every day, press the i next to Tappy and set each app to Always.").font(.system(size: 13)).foregroundStyle(Look.text2)
                }
            } else {
                Badge(size: 58).onDrag { NSItemProvider(object: Bundle.main.bundleURL as NSURL) }.help("Drag into the list").accessibilityLabel("Tappy app, drag into the list")
                VStack(alignment: .leading, spacing: 3) {
                    Text("Press + under the list and pick Tappy").font(.system(size: 15, weight: .semibold))
                    Text("Already in the list? Then nothing is left to do there. Press Restart Tappy.").font(.system(size: 13)).foregroundStyle(Look.text2)
                }
            }
            Spacer(minLength: 4)
            if !access.control { Button("Restart Tappy", action: AccessHelper.restart).buttonStyle(MainButton()) }
            Button(access.control ? "Done" : "Close", action: close).buttonStyle(MainButton(quiet: !access.control, onPage: true))
        }
        .foregroundStyle(Look.ink).padding(.horizontal, 18).frame(width: access.control ? 520 : 640, height: 96).frame(width: 640)
        .floating(28).padding(26)
        .onReceive(timer) { _ in access.check() }
    }
}
