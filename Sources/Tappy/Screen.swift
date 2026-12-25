import AppKit
import ApplicationServices
import ScreenCaptureKit

/// A control on screen, numbered for the model.
struct Control {
    let id: Int
    let element: AXUIElement
    let role: String
    let label: String
    let value: String
    let frame: CGRect
    let editable: Bool
    let secure: Bool
    let web: Bool
    let state: Bool?
}

struct ScreenState: @unchecked Sendable {
    var app: NSRunningApplication?
    var appName = "Unknown"
    var bundleID = ""
    var window = ""
    var windowFrame = CGRect.zero
    var controls: [Control] = []
    var lines: [String] = []
    /// Text the user selected, for “make this shorter”.
    var selection = ""

    var description: String {
        (["App: \(appName)", "Window: \(window.isEmpty ? "none" : window)"] + (selection.isEmpty ? [] : ["SELECTED TEXT: \"\(selection)\""]) + lines).joined(separator: "\n")
    }
    /// Changes when something visible changed.
    var fingerprint: String { appName + window + lines.joined() }
    /// Buttons the app gives no name. They're left out of the list, and get a
    /// number of their own once there's a picture to see them in.
    var nameless: [Control] = []
    /// Small buttons that do have a name, numbered in the picture when there
    /// are none without.
    var icons: [Control] { nameless.isEmpty && numbered ? controls.filter { $0.role == "button" && (10...48).contains($0.frame.width) && (10...48).contains($0.frame.height) }.prefix(40).map { $0 } : [] }
    var numbered = false
    /// Named buttons that are greyed out. Never offered, only explained.
    var off: [Control] = []
    func control(_ id: Int) -> Control? { controls.first { $0.id == id } ?? nameless.first { $0.id == id } }
}

/// Reads the front window through macOS Accessibility. It is faster and more
/// exact than a picture, and it's how each control gets a real name.
enum ScreenReader {

    static let chromium = ["com.google.Chrome", "com.brave.Browser", "com.microsoft.edgemac", "company.thebrowser", "org.chromium", "com.vivaldi", "com.operasoftware"]
    /// The stand-in app that the test Mac shows in Tappy's own window.
    static var testing: (name: String, id: String)?

    static func isBrowser(_ id: String) -> Bool {
        chromium.contains { id.hasPrefix($0) } || id == "com.apple.Safari" || id.hasPrefix("org.mozilla")
    }

    /// Apps like Spotify are built on Chrome's engine and stay blank until they
    /// are asked the way Chrome is.
    static func hasChromeInside(_ app: NSRunningApplication) -> Bool {
        guard let bundle = app.bundleURL else { return false }
        return lock.withLock {
            if let known = chromeInside[bundle.path] { return known }
            // Under whatever name it ships, Chrome's engine brings a renderer.
            let files = FileManager.default, frameworks = bundle.appendingPathComponent("Contents/Frameworks")
            let list = { (folder: URL) in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] }
            let renderer = { (folder: URL) in list(folder).contains { $0.lastPathComponent.contains("Renderer") } }
            let found = renderer(frameworks) || list(frameworks).contains { $0.pathExtension == "framework" && (renderer($0.appendingPathComponent("Helpers")) || renderer($0.appendingPathComponent("Versions/Current/Helpers")) || list($0.appendingPathComponent("Versions")).contains { renderer($0.appendingPathComponent("Helpers")) }) }
            chromeInside[bundle.path] = found
            return found
        }
    }
    /// Spotify's kind only shows its contents when started with this.
    static let showsItself = "--force-renderer-accessibility"
    static func mustStartOpen(_ bundle: URL) -> Bool { FileManager.default.fileExists(atPath: bundle.appendingPathComponent("Contents/Frameworks/Chromium Embedded Framework.framework").path) }
    /// Lets checks play an app that hides what's inside.
    nonisolated(unsafe) static var hidden = false
    private static let lock = NSLock()
    nonisolated(unsafe) private static var chromeInside: [String: Bool] = [:]

    static func read(_ app: NSRunningApplication?) async -> ScreenState {
        await Task.detached(priority: .userInitiated) {
            var state = Walker(app).read()
            // Chrome and Electron build their tree only after someone asks.
            if state.controls.count < 6, let app, app.bundleIdentifier != "com.apple.finder", Permit.allows(app) {
                for _ in 0..<(app.processIdentifier != getpid() && state.controls.isEmpty && hasChromeInside(app) ? 8 : 1) where state.controls.count < 6 {
                    try? await Task.sleep(for: .milliseconds(450))
                    let again = Walker(app).read()
                    if again.controls.count > state.controls.count { state = again }
                }
            }
            return state
        }.value
    }

    /// Waits until two readings in a row match, so a page has finished moving.
    static func settled(_ app: @escaping () -> NSRunningApplication?, atMost seconds: Double) async -> ScreenState {
        let end = Date().addingTimeInterval(seconds)
        var last = await read(app())
        while Date() < end && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(300))
            let next = await read(app())
            if next.fingerprint == last.fingerprint { return next }
            last = next
        }
        return last
    }

    static func focused(in app: NSRunningApplication) -> AXUIElement? {
        AX.element(AXUIElementCreateApplication(app.processIdentifier), kAXFocusedUIElementAttribute)
    }

    /// The name of whatever is under a point, for checking a click on a picture.
    static func name(at point: CGPoint, in app: NSRunningApplication) -> (role: String, label: String)? {
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateApplication(app.processIdentifier), Float(point.x), Float(point.y), &found) == .success, let found else { return nil }
        let label = [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXValueAttribute]
            .lazy.map { AX.string(found, $0) }.first { !$0.isEmpty } ?? ""
        return (AX.string(found, kAXRoleAttribute), label)
    }

    static func picture(of state: ScreenState) async throws -> String {
        guard CGPreflightScreenCaptureAccess() else {
            throw Problem("Tappy can’t see pictures of the screen yet. Turn on Screen Recording in Settings.")
        }
        // macOS sometimes never answers, for example while it shows a question.
        return try await within(5, "macOS didn’t hand over a picture of the screen") { try await capture(state) }
    }

    /// Gives up on work that may never finish and can't be cancelled.
    static func within<T: Sendable>(_ seconds: Double, _ complaint: String, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let once = Once()
            Task { do { let value = try await work(); if once.first() { continuation.resume(returning: value) } } catch { if once.first() { continuation.resume(throwing: error) } } }
            Task { try? await Task.sleep(for: .seconds(seconds)); if once.first() { continuation.resume(throwing: Problem(complaint)) } }
        }
    }
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func first() -> Bool { lock.withLock { defer { done = true }; return !done } }
    }

    /// One button out of a picture, enlarged.
    static func cut(_ control: Control, from picture: String, window: CGRect) -> String? {
        guard let comma = picture.firstIndex(of: ","), let data = Data(base64Encoded: String(picture[picture.index(after: comma)...])), let image = NSBitmapImageRep(data: data)?.cgImage, window.width > 0 else { return nil }
        let scale = CGFloat(image.width) / window.width, frame = control.frame.insetBy(dx: 1, dy: 1)
        guard let part = image.cropping(to: CGRect(x: (frame.minX - window.minX) * scale, y: (frame.minY - window.minY) * scale, width: frame.width * scale, height: frame.height * scale)), part.width > 4, part.height > 4 else { return nil }
        let grow = 224 / CGFloat(max(part.width, part.height)), size = CGSize(width: CGFloat(part.width) * grow, height: CGFloat(part.height) * grow)
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high; context.draw(part, in: CGRect(origin: .zero, size: size))
        return context.makeImage().flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }.map { "data:image/png;base64," + $0.base64EncodedString() }
    }

    /// Writes each nameless button's number beside it, so the model can say
    /// which one it means instead of guessing at a point.
    private static func mark(_ controls: [Control], on image: CGImage, window: CGRect) -> CGImage? {
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let height = CGFloat(image.height), scale = CGFloat(image.width) / window.width
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        NSGraphicsContext.saveGraphicsState(); defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for control in controls {
            let box = CGRect(x: (control.frame.minX - window.minX) * scale, y: height - (control.frame.maxY - window.minY) * scale, width: control.frame.width * scale, height: control.frame.height * scale)
            NSColor.systemRed.setStroke()
            let edge = NSBezierPath(rect: box.insetBy(dx: -2, dy: -2)); edge.lineWidth = 2; edge.stroke()
            let text = NSAttributedString(string: "\(control.id)", attributes: [.font: NSFont.boldSystemFont(ofSize: 15), .foregroundColor: NSColor.white]), size = text.size()
            // Above the button, where it hides nothing, or below at the top edge.
            var tag = CGRect(x: box.midX - size.width / 2 - 3, y: box.maxY + 3, width: size.width + 6, height: size.height)
            if tag.maxY > height { tag.origin.y = box.minY - size.height - 3 }
            NSColor.systemRed.setFill(); tag.fill(); text.draw(at: CGPoint(x: tag.minX + 3, y: tag.minY))
        }
        return context.makeImage()
    }

    private static func capture(_ state: ScreenState) async throws -> String {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let pid = state.app?.processIdentifier
        let windows = content.windows.filter { $0.owningApplication?.processID == pid && $0.windowLayer == 0 && $0.frame.width > 80 }
        guard let window = windows.first(where: { abs($0.frame.minX - state.windowFrame.minX) < 3 && abs($0.frame.minY - state.windowFrame.minY) < 3 }) ?? windows.first else {
            throw Problem("There’s no window to look at.")
        }
        let config = SCStreamConfiguration()
        let scale = min(1, 1280 / max(window.frame.width, window.frame.height))
        config.width = Int(window.frame.width * scale)
        config.height = Int(window.frame.height * scale)
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: config)
        let marks = state.nameless + state.icons
        let marked = marks.isEmpty ? image : mark(marks, on: image, window: window.frame) ?? image
        guard let data = NSBitmapImageRep(cgImage: marked).representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else {
            throw Problem("The picture of the screen didn’t work.")
        }
        return "data:image/jpeg;base64," + data.base64EncodedString()
    }
}

/// Small helpers over the C Accessibility calls.
enum AX {
    /// A frozen app must never freeze Tappy too.
    static func limitWaiting() { AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1.5) }

    @discardableResult
    static func set(_ element: AXUIElement, _ name: String, _ value: CFTypeRef) async -> Bool {
        if own(element) { return await MainActor.run { AXUIElementSetAttributeValue(element, name as CFString, value) == .success } }
        return AXUIElementSetAttributeValue(element, name as CFString, value) == .success
    }
    static func press(_ element: AXUIElement) async -> Bool { await act(element, kAXPressAction) }
    static func act(_ element: AXUIElement, _ action: String) async -> Bool {
        if own(element) { return await MainActor.run { AXUIElementPerformAction(element, action as CFString) == .success } }
        return AXUIElementPerformAction(element, action as CFString) == .success
    }
    /// Tappy's own windows answer only on the main thread.
    private static func own(_ element: AXUIElement) -> Bool {
        var pid: pid_t = 0
        return AXUIElementGetPid(element, &pid) == .success && pid == getpid()
    }

    static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var out: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &out) == .success ? out : nil
    }
    static func string(_ element: AXUIElement, _ name: String) -> String { text(value(element, name)) }
    static func element(_ element: AXUIElement, _ name: String) -> AXUIElement? { asElement(value(element, name)) }
    static func elements(_ element: AXUIElement, _ name: String) -> [AXUIElement] { value(element, name) as? [AXUIElement] ?? [] }
    static func asElement(_ ref: CFTypeRef?) -> AXUIElement? {
        guard let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return (ref as! AXUIElement)
    }
    static func text(_ ref: CFTypeRef?) -> String {
        guard let ref else { return "" }
        if let s = ref as? String { return s }
        if let s = ref as? NSAttributedString { return s.string }
        return ""
    }
    static func number(_ ref: CFTypeRef?) -> Double? { (ref as? NSNumber)?.doubleValue }
    static func point(_ ref: CFTypeRef?) -> CGPoint? {
        guard let ref, CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(ref as! AXValue, .cgPoint, &p) ? p : nil
    }
    static func size(_ ref: CFTypeRef?) -> CGSize? {
        guard let ref, CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(ref as! AXValue, .cgSize, &s) ? s : nil
    }
    static func frame(_ element: AXUIElement) -> CGRect? {
        guard let p = point(value(element, kAXPositionAttribute)), let s = size(value(element, kAXSizeAttribute)) else { return nil }
        return CGRect(origin: p, size: s)
    }
    static func actions(_ element: AXUIElement) -> [String] {
        var out: CFArray?
        return AXUIElementCopyActionNames(element, &out) == .success ? (out as? [String] ?? []) : []
    }
    static func settable(_ element: AXUIElement, _ name: String) -> Bool {
        var out = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, name as CFString, &out) == .success && out.boolValue
    }
}

private final class Walker {
    private static let attributes = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute,
        kAXPlaceholderValueAttribute, kAXHelpAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute,
        kAXEnabledAttribute, kAXTitleUIElementAttribute, kAXSelectedAttribute,
    ]
    private static let names: [String: String] = [
        "AXButton": "button", "AXLink": "link", "AXCheckBox": "checkbox", "AXRadioButton": "radio button",
        "AXPopUpButton": "pop up button", "AXMenuButton": "menu button", "AXMenuItem": "menu item", "AXSwitch": "switch",
        "AXTextField": "text field", "AXTextArea": "text area", "AXComboBox": "combo box", "AXTab": "tab",
        "AXSlider": "slider", "AXDisclosureTriangle": "disclosure", "AXRow": "row", "AXDateField": "date field",
    ]
    private static let clickableIfNamed: Set<String> = ["AXGroup", "AXImage", "AXCell", "AXStaticText"]
    private static let maxControls = 130, maxCharacters = 8000, maxNodes = 5000, mostRead = 80_000

    /// “-stopsEarly YES” reads as it once did, to compare in checks.
    private static let stopsEarly = UserDefaults.standard.bool(forKey: "stopsEarly")

    private let app: NSRunningApplication?
    private var state = ScreenState()
    private var nodes = 0, characters = 0
    private var lastText = ""
    private var deadline = Date()
    private var focused: AXUIElement?

    init(_ app: NSRunningApplication?) { self.app = app }

    func read() -> ScreenState {
        state.app = app
        guard let app else { return state }
        state.appName = app.localizedName ?? "Unknown"
        state.bundleID = app.bundleIdentifier ?? ""
        guard Permit.allows(app), !ScreenReader.hidden else { return state }
        if let testing = ScreenReader.testing, app.processIdentifier == getpid() { state.appName = testing.name; state.bundleID = testing.id }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 1)
        AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        if ScreenReader.isBrowser(state.bundleID) || ScreenReader.hasChromeInside(app) {
            AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
        focused = AX.element(root, kAXFocusedUIElementAttribute)
        if let focused, AX.string(focused, kAXSubroleAttribute) != "AXSecureTextField" {
            state.selection = AX.string(focused, kAXSelectedTextAttribute).trimmingCharacters(in: .whitespacesAndNewlines)
            if state.selection.count > 2400 { state.selection = "" }
        }
        guard let window = AX.element(root, kAXFocusedWindowAttribute) ?? AX.element(root, kAXMainWindowAttribute)
                ?? AX.elements(root, kAXWindowsAttribute).first else { return state }
        state.window = clean(AX.string(window, kAXTitleAttribute), 120)
        state.windowFrame = AX.frame(window) ?? .zero
        deadline = Date().addingTimeInterval(2.5)
        // Open menus hang off the app rather than the window.
        for child in AX.elements(root, kAXChildrenAttribute) where AX.string(child, kAXRoleAttribute) == "AXMenu" {
            walk(child, depth: 0, web: false, clip: nil)
        }
        walk(window, depth: 0, web: false, clip: state.windowFrame.isEmpty ? nil : state.windowFrame)
        if !Self.stopsEarly { addFocused(); shorten() }
        return state
    }

    /// The box with the cursor in it always counts, even in a window so full
    /// that the reading stopped before it.
    private func addFocused() {
        guard let focused, !state.controls.contains(where: { CFEqual($0.element, focused) }) else { return }
        let role = AX.string(focused, kAXRoleAttribute)
        guard let kind = Self.names[role], ["AXTextField", "AXTextArea", "AXComboBox"].contains(role), let frame = AX.frame(focused), frame.width > 1 else { return }
        let secure = AX.string(focused, kAXSubroleAttribute) == "AXSecureTextField", value = secure ? "" : AX.string(focused, kAXValueAttribute)
        let label = clean(first(AX.string(focused, kAXTitleAttribute), AX.string(focused, kAXDescriptionAttribute), AX.string(focused, kAXPlaceholderValueAttribute)), 110)
        let id = state.controls.count + 1
        state.controls.append(Control(id: id, element: focused, role: kind, label: label, value: value, frame: frame, editable: true, secure: secure, web: ScreenReader.hasChromeInside(app!), state: nil))
        add("[\(id)] \(secure ? "password field" : kind) \"\(label)\"" + (value.isEmpty ? "" : " = \"\(clean(value, 1500))\"") + " (cursor here)")
    }
    /// A long chat or page is cut in its middle, never at the end: that's where
    /// the newest message and the box to write in are. Only text goes, no control.
    private func shorten() {
        var extra = characters - Self.maxCharacters
        guard extra > 0 else { return }
        var text = state.lines.indices.filter { state.lines[$0].hasPrefix("text ") }
        // The first and the last part stay.
        var kept = 0; while let i = text.first, kept < 2500 { kept += state.lines[i].count; text.removeFirst() }
        kept = 0; while let i = text.last, kept < 3000 { kept += state.lines[i].count; text.removeLast() }
        var gone = Set<Int>()
        for i in text where extra > 0 { extra -= state.lines[i].count; gone.insert(i) }
        guard let start = gone.min() else { return }
        state.lines = state.lines.enumerated().compactMap { $0.offset == start ? "(some text left out here)" : gone.contains($0.offset) ? nil : $0.element }
    }

    private func walk(_ element: AXUIElement, depth: Int, web: Bool, clip: CGRect?) {
        nodes += 1
        guard depth < 60, nodes < Self.maxNodes, characters < (Self.stopsEarly ? Self.maxCharacters : Self.mostRead), Date() < deadline else { return }
        var out: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, Self.attributes as CFArray, [], &out) == .success,
              let raw = out as? [CFTypeRef], raw.count == Self.attributes.count else { return }
        let role = AX.text(raw[0]), subrole = AX.text(raw[1])
        // The window's own buttons only distract the model. “Close this window” works without them.
        if ["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton"].contains(subrole) { return }
        guard !["AXScrollBar", "AXMenuBar", "AXGrowArea", "AXSplitter"].contains(role) else { return }
        let position = AX.point(raw[7]), size = AX.size(raw[8])
        var frame = position.flatMap { p in size.map { CGRect(origin: p, size: $0) } } ?? .zero
        // Chrome's kind works positions out late and leaves some out of a big
        // read. Asked for one alone, it answers.
        if web, frame.width <= 1 || frame.height <= 1, Self.names[role] != nil { frame = AX.frame(element) ?? frame }
        // Groups on web pages can be empty while their children aren't.
        if let clip, frame.width > 1, frame.height > 1, !clip.intersects(frame) { return }
        let inWeb = web || role == "AXWebArea"
        let children = raw[9] as? [AXUIElement] ?? []
        let enabled = AX.number(raw[10]).map { $0 != 0 } ?? true
        let editable = ["AXTextField", "AXTextArea", "AXComboBox"].contains(role)

        // Titles of videos, news and products are often a link inside a heading.
        let leads = role == "AXHeading" && children.prefix(6).contains { child in
            func link(_ e: AXUIElement) -> Bool { ["AXLink", "AXButton"].contains(AX.string(e, kAXRoleAttribute)) }
            return link(child) || AX.elements(child, kAXChildrenAttribute).prefix(3).contains(where: link)
        }
        if (role == "AXStaticText" || role == "AXHeading") && !leads {
            let own = AX.text(raw[4])
            // Many Mac apps give a heading only a description, and web pages
            // give its level as the value.
            let words = role == "AXHeading" ? first(AX.text(raw[2]), first(AX.text(raw[3]), Int(own) == nil ? own : "")) : first(own, first(AX.text(raw[2]), AX.text(raw[3])))
            if !words.isEmpty { addText(words); return }
        }

        var kind = Self.names[role]
        var label = clean(first(AX.text(raw[2]), AX.text(raw[3])), 110)
        if kind == nil, !label.isEmpty, Self.clickableIfNamed.contains(role),
           // Firefox calls its whole window one named, clickable group.
           frame.width * frame.height < 0.6 * state.windowFrame.width * state.windowFrame.height || state.windowFrame.isEmpty, AX.actions(element).contains(kAXPressAction) {
            kind = "item"
        }
        if let kind, !enabled, !editable, !label.isEmpty, frame.width > 1, frame.height > 1, state.off.count < 40 {
            state.off.append(Control(id: 300 + state.off.count + 1, element: element, role: kind, label: label, value: "", frame: frame, editable: false, secure: false, web: inWeb, state: nil))
        }
        if let kind, enabled, frame.width > 1, frame.height > 1, state.controls.count < Self.maxControls {
            let secure = subrole == "AXSecureTextField"
            if label.isEmpty, let title = AX.asElement(raw[11]) {
                label = clean(first(AX.string(title, kAXValueAttribute), AX.string(title, kAXTitleAttribute)), 110)
            }
            if label.isEmpty { label = clean(AX.text(raw[5]), 110) }
            if label.isEmpty && !editable { label = clean(innerText(children, 0), 110) }
            if label.isEmpty { label = clean(AX.text(raw[6]), 110) }
            // Mac search boxes often have no name, only a Search button inside.
            if label.isEmpty, editable, subrole == "AXSearchField" || children.contains(where: { AX.string($0, kAXRoleAttribute) == "AXButton" && [AX.string($0, kAXTitleAttribute), AX.string($0, kAXDescriptionAttribute)].contains("Search") }) { label = "Search" }
            // An unnamed field usually has its caption right before it.
            if label.isEmpty && editable { label = lastText }
            var checked: Bool?
            if ["checkbox", "radio button", "switch"].contains(kind) { checked = AX.number(raw[4]).map { $0 != 0 } }
            else if kind == "tab" || kind == "row", AX.number(raw[12]) == 1 { checked = true }
            let value = secure ? "" : AX.text(raw[4])
            let shown = kind == "pop up button" || editable || kind == "slider" ? clean(kind == "text area" ? value.replacingOccurrences(of: "\n", with: " ⏎ ") : value, kind == "text area" ? 1500 : 160) : ""
            if label.isEmpty, !editable, kind != "row", (10...160).contains(frame.width), (10...160).contains(frame.height), state.nameless.count < 40 {
                state.nameless.append(Control(id: 200 + state.nameless.count + 1, element: element, role: kind, label: "", value: value, frame: frame, editable: false, secure: false, web: inWeb, state: checked))
            }
            if !label.isEmpty || editable {
                let id = state.controls.count + 1
                state.controls.append(Control(id: id, element: element, role: kind, label: label, value: value,
                                              frame: frame, editable: editable, secure: secure, web: inWeb, state: checked))
                var line = "[\(id)] \(secure ? "password field" : kind) \"\(label)\""
                if !shown.isEmpty { line += " = \"\(shown)\"" }
                if let checked { line += checked ? " = on" : " = off" }
                if let focused, CFEqual(focused, element) { line += " (cursor here)" }
                add(line)
            }
            // What's inside a button or link is already its name.
            // A video player is one clickable group with its own buttons inside.
            let holds = kind == "item" && frame.width > 300 && frame.height > 150
            if !holds, !["row", "text area", "combo box"].contains(kind) { return }
            if kind == "row" && !hasControls(children, 0) { return }
        }
        let visible = role == "AXTable" || role == "AXOutline" || role == "AXList" ? AX.elements(element, "AXVisibleRows") : []
        for child in visible.isEmpty ? children : visible {
            walk(child, depth: depth + 1, web: inWeb, clip: clip)
        }
    }

    private func hasControls(_ elements: [AXUIElement], _ depth: Int) -> Bool {
        guard depth < 3 else { return false }
        return elements.prefix(12).contains {
            ["AXButton", "AXCheckBox", "AXTextField", "AXPopUpButton"].contains(AX.string($0, kAXRoleAttribute))
                || hasControls(AX.elements($0, kAXChildrenAttribute), depth + 1)
        }
    }

    private func innerText(_ elements: [AXUIElement], _ depth: Int) -> String {
        guard depth < 5 else { return "" }
        var parts: [String] = []
        for element in elements.prefix(12) {
            nodes += 1
            let own = first(AX.string(element, kAXValueAttribute), AX.string(element, kAXTitleAttribute), AX.string(element, kAXDescriptionAttribute))
            parts.append(own.isEmpty ? innerText(AX.elements(element, kAXChildrenAttribute), depth + 1) : own)
            if parts.joined().count > 110 { break }
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " ")
    }


    private func addText(_ words: String) {
        let text = clean(words, 700)
        guard text.count > 1, text != lastText else { return }
        lastText = String(text.prefix(110))
        add("text \"\(text)\"")
    }
    private func add(_ line: String) { state.lines.append(line); characters += line.count }
    private func first(_ options: String...) -> String { options.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? "" }
    private func clean(_ text: String, _ limit: Int) -> String {
        // Invisible direction marks are common in chat apps.
        let plain = text.unicodeScalars.filter { !(0x200B...0x200F).contains($0.value) && !(0x202A...0x202E).contains($0.value) && $0.value != 0xFFFC }
        let words = String(String.UnicodeScalarView(plain)).split(whereSeparator: \.isWhitespace).joined(separator: " ").replacingOccurrences(of: "\"", with: "'")
        return words.count > limit ? words.prefix(limit) + "…" : words
    }
}
