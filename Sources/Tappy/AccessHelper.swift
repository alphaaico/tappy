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
                    Text("Choose Apps: add your apps with + and set each to Always. Override: Tappy can use every app.").font(.system(size: 13)).foregroundStyle(Look.text2)
                }
            }
            Spacer(minLength: 4)
            Button(access.control ? "Done" : "Close", action: close).buttonStyle(MainButton(quiet: !access.control, onPage: true))
        }
        .foregroundStyle(Look.ink).padding(.horizontal, 18).frame(width: 520, height: 96)
        .floating(28).padding(26)
        .onReceive(timer) { _ in access.check() }
    }
}
