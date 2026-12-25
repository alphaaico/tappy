import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Presses, types and scrolls. Every input checks that the app it was meant
/// for is still in front, so words never land somewhere else.
enum Hands {
    static let mark: Int64 = 0x7A99
    private static let source = CGEventSource(stateID: .combinedSessionState)

    /// When the person last clicked or typed, so Tappy can wait for them.
    @MainActor static var lastTouch = Date.distantPast
    /// True while Tappy is putting words on the screen.
    @MainActor private(set) static var typing = false
    /// Lets a click reach what's under Tappy's own bar.
    @MainActor static var passThrough: (Bool) -> Void = { _ in }

    static func waitForUser() async throws {
        for _ in 0..<150 {
            // Without key presses of its own, any recent input is the user's.
            let system = Permit.keys || testing != nil ? 99 : [CGEventType.keyDown, .leftMouseDown, .scrollWheel].map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? 99
            guard await min(system, Date().timeIntervalSince(lastTouch)) < 0.7 else { return }
            try Task.checkCancellation()
            await pause(100)
        }
        throw Problem("you were busy in the app, so Tappy stopped")
    }

    static func activate(_ app: NSRunningApplication) async {
        guard testing == nil, NSWorkspace.shared.frontmostApplication != app else { return }
        app.activate(options: [.activateAllWindows])
        for _ in 0..<20 where NSWorkspace.shared.frontmostApplication != app { await pause(100) }
    }

    static func press(_ control: Control, in app: NSRunningApplication) async throws {
        let there = AX.frame(control.element)
        if let there { await Pointer.go(to: Pointer.spot(in: there)); try Task.checkCancellation() }
        if control.editable { try await focus(control, in: app); return }
        if await AX.press(control.element) { return }
        if control.role == "row", await AX.set(control.element, kAXSelectedAttribute, kCFBooleanTrue) { return }
        guard let frame = AX.frame(control.element) else {
            // It was there a moment ago: the press worked and took it away.
            if there != nil { return }
            throw Problem("that control is gone")
        }
        try await click(CGPoint(x: frame.midX, y: frame.midY), in: app)
    }

    static func click(_ point: CGPoint, in app: NSRunningApplication, right: Bool = false, times: Int = 1) async throws {
        // The checks come after the way there, when it counts.
        await Pointer.go(to: point); try Task.checkCancellation()
        try check(app)
        if !Permit.keys, testing == nil || Permit.silent {
            var under: AXUIElement?
            if AXUIElementCopyElementAtPosition(AXUIElementCreateApplication(app.processIdentifier), Float(point.x), Float(point.y), &under) == .success, let under {
                if await Quiet.click(under, right: right, times: times) { return }
            }
            throw Problem("that can only be clicked with the pointer, which macOS doesn’t let Tappy use for chosen apps")
        }
        await MainActor.run { passThrough(true) }
        let before = testing == nil ? CGEvent(source: nil)?.location : nil
        post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left))
        await pause(40)
        for count in 1...times {
            for type in right ? [CGEventType.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp] {
                let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: right ? .right : .left)
                event?.setIntegerValueField(.mouseEventClickState, value: Int64(count))
                post(event)
                await pause(40)
            }
        }
        if let before { CGWarpMouseCursorPosition(before) }
        await MainActor.run { passThrough(false) }
    }

    static func focus(_ control: Control, in app: NSRunningApplication) async throws {
        if isFocused(control, in: app) { return }
        await AX.set(control.element, kAXFocusedAttribute, kCFBooleanTrue)
        await pause(80)
        if isFocused(control, in: app) { return }
        guard let frame = AX.frame(control.element) else { throw Problem("that field is gone") }
        try await click(CGPoint(x: frame.midX, y: frame.midY), in: app)
        await pause(150)
        guard isFocused(control, in: app) || editableFocus(in: app) else { throw Problem("the cursor wouldn’t go into that field") }
    }

    private static func isFocused(_ control: Control, in app: NSRunningApplication) -> Bool {
        ScreenReader.focused(in: app).map { CFEqual($0, control.element) } ?? false
    }
    static func editableFocus(in app: NSRunningApplication) -> Bool {
        guard let element = ScreenReader.focused(in: app) else { return false }
        return ["AXTextField", "AXTextArea", "AXComboBox"].contains(AX.string(element, kAXRoleAttribute))
    }

    /// Returns whether the field shows the text afterwards.
    @discardableResult
    static func write(_ text: String, into control: Control, replacing: Bool, in app: NSRunningApplication, softReturn: Bool = false) async throws -> Bool {
        if control.secure { throw Problem("that’s a password field, which only the user may fill in") }
        if ["checkbox", "switch", "radio button"].contains(control.role) { return try await set(control, to: text, in: app) }
        if control.role == "pop up button" || control.role == "menu button" { return try await choose(text, from: control, in: app) }
        guard control.editable else { throw Problem("[\(control.id)] isn’t a text field") }
        await Pointer.go(to: control.element); try Task.checkCancellation()

        // Native fields take the text directly. Web pages need real key presses.
        if !control.web {
            let name = replacing || control.role != "text area" ? kAXValueAttribute : kAXSelectedTextAttribute
            if AX.settable(control.element, name) {
                await AX.set(control.element, kAXFocusedAttribute, kCFBooleanTrue)
                if await AX.set(control.element, name, text as CFString) {
                    await pause(60)
                    if holds(control, text) { return true }
                }
            }
        }
        try await focus(control, in: app)
        if (replacing || control.role != "text area") && !AX.string(control.element, kAXValueAttribute).isEmpty {
            try await keys("cmd+a", in: app)
        }
        try await type(text, in: app, softReturn: softReturn)
        await pause(150)
        return holds(control, text)
    }

    /// Puts new words in place of the selected ones, if they're still selected.
    static func replace(_ old: String, with text: String, in app: NSRunningApplication, softReturn: Bool) async throws {
        guard let element = ScreenReader.focused(in: app), editableFocus(in: app) else { throw Problem("the selected text can’t be edited there. Give the new text in done instead") }
        guard AX.string(element, kAXSelectedTextAttribute).trimmingCharacters(in: .whitespacesAndNewlines) == old else { throw Problem("the selection changed") }
        // Typing over a selection works everywhere and can be undone.
        try await type(text, in: app, softReturn: softReturn)
    }

    static func holds(_ control: Control, _ text: String) -> Bool {
        let flat = { (s: String) in s.filter { !$0.isWhitespace } }
        return flat(AX.string(control.element, kAXValueAttribute)).contains(flat(text))
    }

    private static func set(_ control: Control, to text: String, in app: NSRunningApplication) async throws -> Bool {
        let on = ["on", "yes", "true", "checked", "1", "x"].contains(text.lowercased())
        if control.state == on { return true }
        try await press(control, in: app)
        await pause(150)
        return AX.number(AX.value(control.element, kAXValueAttribute)).map { ($0 != 0) == on } ?? false
    }

    private static func choose(_ option: String, from control: Control, in app: NSRunningApplication) async throws -> Bool {
        _ = await AX.press(control.element)
        await pause(350)
        let root = AXUIElementCreateApplication(app.processIdentifier)
        let menus = (AX.elements(control.element, kAXChildrenAttribute) + AX.elements(root, kAXChildrenAttribute))
            .filter { AX.string($0, kAXRoleAttribute) == "AXMenu" }
        let items = menus.flatMap { AX.elements($0, kAXChildrenAttribute) }
        let titles = items.map { AX.string($0, kAXTitleAttribute) }
        let wanted = option.lowercased()
        guard let index = titles.firstIndex(where: { $0.lowercased() == wanted }) ?? titles.firstIndex(where: { !$0.isEmpty && ($0.lowercased().hasPrefix(wanted) || wanted.hasPrefix($0.lowercased())) }) ?? onlyWhole(wanted, in: titles) else {
            try await keys("escape", in: app)
            let list = titles.filter { !$0.isEmpty }.prefix(12).joined(separator: ", ")
            throw Problem("“\(option)” isn’t in that menu." + (list.isEmpty ? "" : " It offers: \(list)"))
        }
        _ = await AX.press(items[index])
        await pause(250)
        // Some menus don't say what they're set to. Those that do are checked.
        let now = AX.string(control.element, kAXValueAttribute)
        return now.isEmpty || now == titles[index]
    }

    /// “Chrome” means Google Chrome, as long as only one option has that word.
    static func onlyWhole(_ wanted: String, in titles: [String]) -> Int? {
        let words = Set(Memory.plainName(wanted).split(separator: " "))
        let fits = titles.indices.filter { !words.isEmpty && words.isSubset(of: Set(Memory.plainName(titles[$0]).split(separator: " "))) }
        return fits.count == 1 ? fits[0] : nil
    }

    static func type(_ text: String, in app: NSRunningApplication, softReturn: Bool = false) async throws {
        if testing == nil || Permit.silent {
            try check(app)
            // Words go straight in even when key presses are allowed: typed ones
            // get autocorrected. Keys are only for apps with no other way in,
            // never after an attempt that may have worked, or it lands twice.
            do { try await Quiet.type(text, in: app); return }
            catch let problem as Quiet.NoWayIn { guard Permit.keys else { throw Problem(problem.message) } }
        }
        try await strike(text, in: app, softReturn: softReturn)
    }
    /// Real key presses, one after another.
    static func strike(_ text: String, in app: NSRunningApplication, softReturn: Bool = false) async throws {
        await MainActor.run { typing = true }
        defer { Task { @MainActor in typing = false } }
        for (index, line) in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n").enumerated() {
            if index > 0 { try await keys(softReturn ? "shift+return" : "return", in: app) }
            var units = Array(line.utf16)[...]
            while !units.isEmpty {
                try check(app)
                try Task.checkCancellation()
                if IsSecureEventInputEnabled() { throw Problem("a password field is active, so Tappy stopped typing") }
                // Never split a surrogate pair, which would break an emoji.
                var length = min(16, units.count)
                if length < units.count, UTF16.isLeadSurrogate(units[units.startIndex + length - 1]) { length -= 1 }
                let chunk = Array(units.prefix(length))
                units = units.dropFirst(length)
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                    event?.flags = []
                    event?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                    post(event)
                }
                await pause(12)
            }
        }
    }

    static func keys(_ chord: String, in app: NSRunningApplication?) async throws {
        if let app { try check(app); if !Permit.keys, testing == nil || Permit.silent { try await Quiet.keys(chord, in: app); return } }
        guard let (code, flags) = parse(chord) else { throw Problem("“\(chord)” isn’t a key Tappy knows") }
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            event?.flags = flags
            post(event)
            await pause(25)
        }
    }

    static func scroll(down: Bool, over state: ScreenState) async throws {
        guard let app = state.app else { throw Problem("there’s no window to scroll") }
        try check(app)
        if !Permit.keys, testing == nil || Permit.silent { try await Quiet.scroll(down: down, in: app); return }
        let before = testing == nil ? CGEvent(source: nil)?.location : nil
        if testing == nil, !state.windowFrame.isEmpty { CGWarpMouseCursorPosition(CGPoint(x: state.windowFrame.midX, y: state.windowFrame.midY)) }
        let distance = Int32(max(240, state.windowFrame.height * 0.7)) / 8
        for _ in 0..<8 {
            post(CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 1, wheel1: down ? -distance : distance, wheel2: 0, wheel3: 0))
            await pause(16)
        }
        if let before { CGWarpMouseCursorPosition(before) }
    }

    /// Volume and playback keys on the keyboard's top row.
    static func media(_ key: Int32) {
        for down in [true, false] {
            let state = down ? 0xA : 0xB
            let event = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state << 8)),
                                           timestamp: 0, windowNumber: 0, context: nil, subtype: 8, data1: Int(key) << 16 | state << 8, data2: -1)
            post(event?.cgEvent)
        }
    }

    static func parse(_ chord: String) -> (CGKeyCode, CGEventFlags)? {
        var flags = CGEventFlags()
        var code: CGKeyCode?
        for part in chord.lowercased().replacingOccurrences(of: " ", with: "").split(separator: "+").map(String.init) {
            switch part {
            case "cmd", "command", "meta", "⌘": flags.insert(.maskCommand)
            case "shift", "⇧": flags.insert(.maskShift)
            case "ctrl", "control", "⌃": flags.insert(.maskControl)
            case "alt", "option", "opt", "⌥": flags.insert(.maskAlternate)
            default:
                guard code == nil, let found = codes[part] else { return nil }
                code = CGKeyCode(found)
            }
        }
        return code.map { ($0, flags) }
    }

    private static let codes: [String: Int] = {
        var map: [String: Int] = [
            "return": kVK_Return, "enter": kVK_Return, "tab": kVK_Tab, "space": kVK_Space, "escape": kVK_Escape, "esc": kVK_Escape,
            "delete": kVK_Delete, "backspace": kVK_Delete, "forwarddelete": kVK_ForwardDelete, "up": kVK_UpArrow, "down": kVK_DownArrow,
            "left": kVK_LeftArrow, "right": kVK_RightArrow, "home": kVK_Home, "end": kVK_End, "pageup": kVK_PageUp, "pagedown": kVK_PageDown,
            ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period, "/": kVK_ANSI_Slash, "-": kVK_ANSI_Minus, "=": kVK_ANSI_Equal,
            "[": kVK_ANSI_LeftBracket, "]": kVK_ANSI_RightBracket, ";": kVK_ANSI_Semicolon, "'": kVK_ANSI_Quote, "`": kVK_ANSI_Grave,
        ]
        let letters: [Character: Int] = [
            "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F, "g": kVK_ANSI_G, "h": kVK_ANSI_H,
            "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L, "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P,
            "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
            "y": kVK_ANSI_Y, "z": kVK_ANSI_Z, "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4,
            "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
        ]
        for (key, value) in letters { map[String(key)] = value }
        return map
    }()

    /// The test Mac takes input here instead of the real screen.
    static var testing: ((CGEvent) -> Void)?

    private static func check(_ app: NSRunningApplication) throws {
        if testing != nil, app.processIdentifier == getpid() { return }
        guard Permit.allows(app) else { throw Problem("macOS doesn’t let Tappy use \(app.localizedName ?? "this app") yet") }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else {
            throw Problem("another app came to the front, so Tappy stopped")
        }
    }
    private static func post(_ event: CGEvent?) {
        event?.setIntegerValueField(.eventSourceUserData, value: mark)
        if let testing { if let event { testing(event) }; return }
        event?.post(tap: .cghidEventTap)
    }
    static func pause(_ milliseconds: Int) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }
}
