import AppKit

/// An app's own commands: its menu bar, and the menu a right click brings up.
enum Menus {
    static func title(_ item: AXUIElement) -> String { AX.string(item, kAXTitleAttribute).replacingOccurrences(of: "…", with: "").trimmingCharacters(in: .whitespaces) }
    private static func usable(_ item: AXUIElement) -> Bool { AX.number(AX.value(item, kAXEnabledAttribute)) != 0 }

    /// Every command that can be chosen now. The Apple menu isn't the app's.
    static func commands(of app: NSRunningApplication) -> [(name: String, item: AXUIElement)] {
        guard let bar = AX.element(AXUIElementCreateApplication(app.processIdentifier), kAXMenuBarAttribute) else { return [] }
        var all: [(String, AXUIElement)] = []; let end = Date().addingTimeInterval(3)
        func look(_ element: AXUIElement, _ depth: Int) {
            guard depth < 5, Date() < end else { return }
            for child in AX.elements(element, kAXChildrenAttribute) {
                let inside = AX.elements(child, kAXChildrenAttribute), name = title(child)
                if inside.isEmpty { if !name.isEmpty, usable(child) { all.append((name, child)) } } else { look(child, depth + 1) }
            }
        }
        for menu in AX.elements(bar, kAXChildrenAttribute).dropFirst() { look(menu, 1) }
        return all
    }
    static func named(_ wanted: String, in all: [(name: String, item: AXUIElement)]) -> (name: String, item: AXUIElement)? {
        let plain = Memory.plainName(wanted), exact = all.filter { Memory.plainName($0.name) == plain }
        if let one = exact.first { return one }
        let close = all.filter { Memory.plainName($0.name).hasPrefix(plain + " ") }
        return close.count == 1 ? close[0] : nil
    }

    /// Right-clicks something and gives back what its menu offers. The menu stays open.
    static func open(on element: AXUIElement, in app: NSRunningApplication) async -> [(name: String, item: AXUIElement)] {
        // Some apps only answer once their menu has closed again, so nobody waits for that.
        let asking = Task.detached { await Quiet.showMenu(element) }
        defer { _ = asking }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        for _ in 0..<14 {
            await Hands.pause(120)
            var around = [root], item: AXUIElement? = element
            for _ in 0..<5 { if let now = item { around.append(now); item = AX.element(now, kAXParentAttribute) } }
            for place in around { for menu in AX.elements(place, kAXChildrenAttribute) where AX.string(menu, kAXRoleAttribute) == "AXMenu" {
                let items = AX.elements(menu, kAXChildrenAttribute).filter { !title($0).isEmpty && usable($0) }.map { (title($0), $0) }
                if !items.isEmpty { return items }
            } }
        }
        return []
    }
}

/// “Delete this note”: what is meant, and which command does it.
enum Trash {
    static let kinds = "note|email|e-mail|mail|message|file|folder|document|page|event|reminder|task|item|row|entry|photo|picture|song|playlist"
    /// The command for a whole thing. Never one that deletes everything or for good.
    static func isCommand(_ name: String) -> Bool {
        name.range(of: "^(?:delete|move to (?:the )?(?:trash|bin)|remove)(?: (?:this |selected )?(?:\(kinds)))?$", options: [.regularExpression, .caseInsensitive]) != nil
    }
    /// Safe wherever the cursor is, because it names the thing itself.
    static func namesThing(_ name: String) -> Bool { isCommand(name) && name.range(of: "\\b(?:\(kinds)|trash|bin)$", options: [.regularExpression, .caseInsensitive]) != nil }

    /// The one meant, by name or because it's chosen in the list. nil when it isn't clear.
    static func target(_ name: String, in state: ScreenState) -> Control? {
        let rows = state.controls.filter { !$0.editable && ["row", "item", "cell", "list item"].contains($0.role) && !$0.label.isEmpty }
        if !name.isEmpty {
            let wanted = Memory.plainName(name), fits = rows.filter { (Memory.plainName($0.label) + " ").hasPrefix(wanted + " ") }
            return fits.count == 1 ? fits[0] : nil
        }
        // The folder in the sidebar is chosen too. The thing itself is further right.
        let chosen = rows.filter { $0.state == true }
        guard let right = chosen.map(\.frame.minX).max() else { return nil }
        let there = chosen.filter { $0.frame.minX > right - 30 }
        guard there.count == 1, chosen.count > 1 || !isSidebar(there[0], state) else { return nil }
        return there[0]
    }
    private static func isSidebar(_ row: Control, _ state: ScreenState) -> Bool {
        !state.windowFrame.isEmpty && row.frame.maxX < state.windowFrame.minX + min(260, state.windowFrame.width * 0.24)
    }
    /// A page's own Delete button, when there's just one.
    static func button(in state: ScreenState) -> Control? {
        let fits = state.controls.filter { ["button", "menu item"].contains($0.role) && isCommand($0.label) }
        return fits.count == 1 ? fits[0] : nil
    }
    /// The app's own “Are you sure?”. The user has said yes to deleting this one
    /// thing, so that may be confirmed. More than one, or for good, may not.
    static func question(_ state: ScreenState) -> (says: String, yes: Control?)? {
        let buttons = state.controls.filter { $0.role == "button" }
        guard state.controls.count < 9, buttons.contains(where: { $0.label.caseInsensitiveCompare("Cancel") == .orderedSame }) else { return nil }
        let says = state.lines.filter { !$0.hasPrefix("[") }.map { $0.replacingOccurrences(of: "^\\w+ \"(.*)\"$", with: "$1", options: .regularExpression) }.joined(separator: " ")
        let more = says.range(of: "permanent|undo|undone|for ever|forever|\\ball\\b|\\b(?:\(kinds))s\\b|\\b\\d+\\b|shared|everyone|people", options: [.regularExpression, .caseInsensitive]) != nil
        return (says, more ? nil : buttons.first { isCommand($0.label) })
    }
    /// “Weekend plan 14:02 Milk and eggs” is too much for a question.
    static func short(_ label: String) -> String { label.count > 60 ? label.prefix(58) + "…" : label }
}
