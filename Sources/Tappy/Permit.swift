import AppKit
import ApplicationServices

/// From macOS 27.3 the user can let Tappy use chosen apps and no others.
/// Access is checked for the app at hand, every time, and asked for by name.
enum Permit {
    /// Whether Tappy may read and use this app.
    static func allows(_ app: NSRunningApplication?) -> Bool {
        guard let app else { return false }
        if app.processIdentifier == getpid() { return true }
        return allows(app.bundleIdentifier ?? "")
    }
    static func allows(_ id: String) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        guard #available(macOS 27.3, *), !id.isEmpty else { return true }
        return AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionTargetBundleIdentifier as String: id] as CFDictionary)
    }
    static var everything: Bool {
        guard #available(macOS 27.3, *) else { return AXIsProcessTrusted() }
        return AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionTargetBundleIdentifier as String: kAXTrustedCheckTargetAllApplications] as CFDictionary)
    }
    /// macOS shows its own question. Only the user can answer it.
    static func ask(_ ids: [String]) {
        var options: [String: Any] = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        if #available(macOS 27.3, *), !ids.isEmpty { options[kAXTrustedCheckOptionTargetBundleIdentifier as String] = ids }
        AXIsProcessTrustedWithOptions(options as CFDictionary)
    }
    /// Whether macOS takes key presses and clicks from Tappy. With chosen apps
    /// only, it may not, and `Quiet` does the work instead.
    static var keys: Bool { silent ? false : CGPreflightPostEventAccess() }
    /// Set by checks to try everything without key presses.
    nonisolated(unsafe) static var silent = false
}

/// Uses an allowed app through Accessibility alone: no key presses, no pointer.
enum Quiet {
    /// Nothing was written, so another way may be tried.
    struct NoWayIn: LocalizedError { let message: String; var errorDescription: String? { message } }
    /// OneNote draws its page itself: there's no text box to find or read.
    static func isCanvas(_ app: NSRunningApplication?) -> Bool { app?.bundleIdentifier == "com.microsoft.onenote.mac" }
    static func type(_ text: String, in app: NSRunningApplication) async throws {
        if isCanvas(app), !Hands.editableFocus(in: app) {
            // What Undo offers tells whether the page took the words.
            let undo = { menuItem("z", ["cmd"], in: app).map { AX.string($0, kAXTitleAttribute) } ?? "" }, before = undo()
            try await paste(text, in: app)
            for _ in 0..<12 { let now = undo(); if now != before || now.localizedCaseInsensitiveContains("paste") { return }; await Hands.pause(150) }
            throw Problem("OneNote didn’t take the words. Click on the page where they should go, then ask again")
        }
        // A new note or message can take a moment to get its cursor.
        let ready = { Hands.editableFocus(in: app) || ScreenReader.focused(in: app).map { AX.string($0, "AXIdentifier").hasPrefix("TokenizedSearchBar") } == true }
        for _ in 0..<10 where !ready() { await Hands.pause(200) }
        let found = ScreenReader.focused(in: app)
        if let found, AX.string(found, kAXSubroleAttribute) == "AXSecureTextField" { throw Problem("that’s a password field, which only you may fill in") }
        guard let field = found else { throw NoWayIn(message: "there’s no text box ready for typing") }
        guard !text.isEmpty else { return }
        let before = AX.string(field, kAXValueAttribute)
        if AX.settable(field, kAXSelectedTextAttribute), await AX.set(field, kAXSelectedTextAttribute, text as CFString) {
            await Hands.pause(60)
            // Some apps say yes and do nothing.
            if before != AX.string(field, kAXValueAttribute) { return }
        }
        try await paste(text, in: app)
        for _ in 0..<10 {
            if let now = ScreenReader.focused(in: app), AX.string(now, kAXValueAttribute) != before { return }
            await Hands.pause(80)
        }
        throw Problem("\(app.localizedName ?? "this app") didn’t take the words")
    }

    /// The app's own Paste menu item. What was on the clipboard goes back after.
    @MainActor
    private static func paste(_ text: String, in app: NSRunningApplication) async throws {
        guard let item = menuItem("v", ["cmd"], in: app) else { throw NoWayIn(message: "\(app.localizedName ?? "this app") doesn’t let Tappy put text in that box") }
        _ = await usable(item)
        let board = NSPasteboard.general
        let kept = (board.pasteboardItems ?? []).map { old in
            let copy = NSPasteboardItem()
            for type in old.types { if let data = old.data(forType: type) { copy.setData(data, forType: type) } }
            return copy
        }
        board.clearContents()
        let ours = NSPasteboardItem()
        ours.setString(text, forType: .string)
        // Clipboard history apps leave out anything with this mark.
        ours.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        board.writeObjects([ours])
        let mine = board.changeCount
        let pressed = await AX.press(item)
        await Hands.pause(500)
        // Something copied meanwhile is newer, so it stays.
        if board.changeCount == mine { board.clearContents(); if !kept.isEmpty { board.writeObjects(kept) } }
        guard pressed else { throw Problem("Paste didn’t work in \(app.localizedName ?? "this app")") }
    }

    static func keys(_ chord: String, in app: NSRunningApplication) async throws {
        let parts = chord.lowercased().replacingOccurrences(of: " ", with: "").split(separator: "+").map(String.init), key = parts.last ?? ""
        let field = ScreenReader.focused(in: app)
        if parts.count == 1 || (parts.count == 2 && parts[0] == "shift" && ["return", "enter"].contains(key)) {
            switch key {
            case "return", "enter":
                if parts.count == 2 || field.map({ AX.string($0, kAXRoleAttribute) }) == "AXTextArea" && !AX.actions(field!).contains(kAXConfirmAction) { return try await type("\n", in: app) }
                if let field, AX.actions(field).contains(kAXConfirmAction), await AX.act(field, kAXConfirmAction) { return }
                if let window = AX.element(AXUIElementCreateApplication(app.processIdentifier), kAXFocusedWindowAttribute), let button = AX.element(window, kAXDefaultButtonAttribute), await AX.press(button) { return }
            case "escape", "esc":
                if let field, await AX.act(field, kAXCancelAction) { return }
            case "delete", "backspace":
                if let field, await erase(1, field) { return }
            default: break
            }
        } else if parts == ["cmd", "a"], let field, AX.settable(field, kAXSelectedTextRangeAttribute) {
            var all = CFRange(location: 0, length: AX.string(field, kAXValueAttribute).utf16.count)
            if let value = AXValueCreate(.cfRange, &all), await AX.set(field, kAXSelectedTextRangeAttribute, value) { return }
        }
        if parts == ["cmd", "f"], await search(in: app) { return }
        // Every shortcut in a menu can be chosen from that menu.
        if let item = menuItem(key, Set(parts.dropLast()), in: app) {
            // A menu that hasn’t been opened can look greyed out when it isn’t,
            // so it is pressed all the same. Callers check what changed.
            _ = await usable(item)
            if await AX.press(item) { return }
        }
        throw Problem("\(app.localizedName ?? "this app") only takes “\(chord)” from the keyboard, which macOS doesn’t let Tappy use for chosen apps")
    }

    /// A panel over the window, like a contact's details, hides everything
    /// behind it. Closes it with its own button. True when none is left.
    static func closePanels(in app: NSRunningApplication) async -> Bool {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        func panel() -> AXUIElement? {
            guard let window = AX.element(root, kAXMainWindowAttribute) ?? AX.elements(root, kAXWindowsAttribute).first else { return nil }
            return AX.string(window, kAXRoleAttribute) == "AXSheet" ? window : AX.elements(window, kAXChildrenAttribute).first { AX.string($0, kAXRoleAttribute) == "AXSheet" }
        }
        func button(_ element: AXUIElement, _ depth: Int) -> AXUIElement? {
            guard depth < 12 else { return nil }
            if AX.string(element, kAXRoleAttribute) == "AXButton", [AX.string(element, kAXTitleAttribute), AX.string(element, kAXDescriptionAttribute)].contains(where: { ["close", "cancel", "done", "back"].contains(Memory.plainName($0)) }) { return element }
            return AX.elements(element, kAXChildrenAttribute).lazy.compactMap { button($0, depth + 1) }.first
        }
        for _ in 0..<4 {
            guard let open = panel() else { return true }
            if let close = button(open, 0) { _ = await AX.press(close) } else { _ = await AX.act(open, kAXCancelAction) }
            for _ in 0..<10 where panel() != nil { await Hands.pause(150) }
        }
        return panel() == nil
    }

    /// Puts the cursor in the app's own search box.
    static func search(in app: NSRunningApplication) async -> Bool {
        guard let box = await ScreenReader.read(app).controls.first(where: { $0.editable && $0.label.localizedCaseInsensitiveContains("search") }) else { return false }
        return await AX.set(box.element, kAXFocusedAttribute, kCFBooleanTrue)
    }
    /// Return only starts a new line here, so the Send button does the sending.
    /// Callers have the user's yes already.
    static func send(in app: NSRunningApplication) async throws {
        guard let button = await sendButton(in: app), await AX.press(button) else { throw Problem("the Send button wasn’t found") }
    }
    static func sendButton(in app: NSRunningApplication) async -> AXUIElement? {
        await ScreenReader.read(app).controls.last { $0.role == "button" && (["send", "send message", "send prompt", "submit"].contains($0.label.lowercased()) || AX.string($0.element, "AXIdentifier") == "ChatBar_SendButton") }?.element
    }
    /// Opens, or shows the menu of, something that names those actions itself.
    static func click(_ element: AXUIElement, right: Bool, times: Int) async -> Bool {
        var item: AXUIElement? = element
        for _ in 0..<4 {
            guard let now = item else { return false }
            let known = AX.actions(now)
            for action in right ? ["AXShowMenu"] : times > 1 ? ["AXOpen"] : [kAXPressAction] where known.contains(action) { if await AX.act(now, action) { return true } }
            item = AX.element(now, kAXParentAttribute)
        }
        return false
    }

    static func showMenu(_ element: AXUIElement) async { _ = await click(element, right: true, times: 1) }

    private static func erase(_ count: Int, _ field: AXUIElement) async -> Bool {
        guard let ref = AX.value(field, kAXSelectedTextRangeAttribute), CFGetTypeID(ref) == AXValueGetTypeID() else { return false }
        var range = CFRange()
        guard AXValueGetValue(ref as! AXValue, .cfRange, &range) else { return false }
        if range.length == 0 { guard range.location >= count else { return true }; range = CFRange(location: range.location - count, length: count) }
        guard let value = AXValueCreate(.cfRange, &range), await AX.set(field, kAXSelectedTextRangeAttribute, value) else { return false }
        return await AX.set(field, kAXSelectedTextAttribute, "" as CFString)
    }

    /// Menus catch up with the cursor a moment late.
    private static func usable(_ item: AXUIElement) async -> Bool {
        for _ in 0..<6 {
            if AX.number(AX.value(item, kAXEnabledAttribute)) != 0 { return true }
            await Hands.pause(120)
        }
        return false
    }

    static func menuItem(_ key: String, _ held: Set<String>, in app: NSRunningApplication) -> AXUIElement? {
        guard held.contains("cmd"), key.count == 1, let bar = AX.element(AXUIElementCreateApplication(app.processIdentifier), kAXMenuBarAttribute) else { return nil }
        // Shift is 1, option 2 and control 4. Command is taken for granted.
        let wanted = (held.contains("shift") ? 1 : 0) + (held.contains("option") || held.contains("alt") ? 2 : 0) + (held.contains("ctrl") || held.contains("control") ? 4 : 0)
        func look(_ element: AXUIElement, _ depth: Int) -> AXUIElement? {
            guard depth < 6 else { return nil }
            for child in AX.elements(element, kAXChildrenAttribute) {
                if AX.string(child, kAXMenuItemCmdCharAttribute).lowercased() == key, Int(AX.number(AX.value(child, kAXMenuItemCmdModifiersAttribute)) ?? 0) == wanted { return child }
                if let found = look(child, depth + 1) { return found }
            }
            return nil
        }
        return look(bar, 0)
    }

    static func scroll(down: Bool, in app: NSRunningApplication) async throws {
        guard let window = AX.element(AXUIElementCreateApplication(app.processIdentifier), kAXFocusedWindowAttribute) else { throw Problem("there’s no window to scroll") }
        var areas: [(AXUIElement, CGFloat)] = [], seen = 0
        func look(_ element: AXUIElement, _ depth: Int) {
            seen += 1
            guard depth < 14, seen < 900 else { return }
            if AX.string(element, kAXRoleAttribute) == "AXScrollArea", AX.element(element, kAXVerticalScrollBarAttribute) != nil, let frame = AX.frame(element) { areas.append((element, frame.width * frame.height)) }
            AX.elements(element, kAXChildrenAttribute).forEach { look($0, depth + 1) }
        }
        look(window, 0)
        guard let area = areas.max(by: { $0.1 < $1.1 })?.0 else { throw Problem("nothing here scrolls") }
        if await AX.act(area, down ? "AXScrollDownByPage" : "AXScrollUpByPage") { return }
        guard let bar = AX.element(area, kAXVerticalScrollBarAttribute), let now = AX.number(AX.value(bar, kAXValueAttribute)),
              await AX.set(bar, kAXValueAttribute, NSNumber(value: min(1, max(0, now + (down ? 0.2 : -0.2))))) else { throw Problem("this window didn’t scroll") }
    }
}
