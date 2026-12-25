import AppKit
import SwiftUI

/// Draws on top of other apps to show something: a ring around a control, or
/// a number on each one. Clicks go straight through.
@MainActor
enum Marks {
    private static var panel: NSPanel?
    private static var hiding: Task<Void, Never>?
    private static var watcher: Any?

    static func point(at frame: CGRect, _ label: String) { show([Mark(frame: frame, text: label, number: false)], for: 7) }
    static func number(_ controls: [Control]) { show(controls.filter { !$0.frame.isEmpty }.map { Mark(frame: $0.frame, text: "\($0.id)", number: true) }, for: 30) }
    static func clear() {
        hiding?.cancel(); panel?.orderOut(nil)
        if let watcher { NSEvent.removeMonitor(watcher) }
        watcher = nil
    }
    static var visible: Bool { panel?.isVisible ?? false }

    private static func show(_ marks: [Mark], for seconds: Double) {
        clear()
        guard let first = marks.first, let main = NSScreen.screens.first else { return }
        let flip = { (r: CGRect) in CGRect(x: r.minX, y: main.frame.maxY - r.maxY, width: r.width, height: r.height) }
        let middle = flip(first.frame)
        let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x: middle.midX, y: middle.midY)) } ?? main
        // SwiftUI counts from the top left of the panel.
        let top = main.frame.maxY - screen.frame.maxY
        let local = marks.map { Mark(frame: $0.frame.offsetBy(dx: -screen.frame.minX, dy: -top), text: $0.text, number: $0.number) }
        let made = panel ?? NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        made.isOpaque = false; made.backgroundColor = .clear; made.hasShadow = false
        made.ignoresMouseEvents = true; made.level = .statusBar; made.hidesOnDeactivate = false
        made.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        made.contentView = NSHostingView(rootView: MarksView(marks: local, size: screen.frame.size))
        made.setFrame(screen.frame, display: true); made.orderFrontRegardless()
        panel = made
        // They're out of date as soon as the user clicks or scrolls.
        watcher = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .scrollWheel]) { _ in MainActor.assumeIsolated { clear() } }
        hiding = Task { try? await Task.sleep(for: .seconds(seconds)); if !Task.isCancelled { clear() } }
    }
}

struct Mark { let frame: CGRect, text: String, number: Bool }

struct MarksView: View {
    let marks: [Mark], size: CGSize
    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(marks.indices, id: \.self) { i in
                let mark = marks[i], frame = mark.frame
                if mark.number {
                    Text(mark.text).font(.system(size: 11, weight: .bold)).foregroundStyle(.white).padding(.horizontal, 5).padding(.vertical, 2)
                        .background(Look.blue, in: Capsule()).overlay(Capsule().strokeBorder(.white.opacity(0.9)))
                        .position(x: max(12, frame.minX + 4), y: max(9, frame.minY + 4))
                } else {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Look.blue, lineWidth: 4)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Look.sky.opacity(0.16)))
                        .shadow(color: Look.blue.opacity(0.7), radius: 9)
                        .frame(width: frame.width + 14, height: frame.height + 14).position(x: frame.midX, y: frame.midY)
                }
            }
        }.frame(width: size.width, height: size.height, alignment: .topLeading).accessibilityHidden(true)
    }
}
