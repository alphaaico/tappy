import AppKit

/// Open tabs across every window of the browsers Tappy may use, found by name.
/// It never closes one unless that's what was asked.
struct Tab: @unchecked Sendable {
    let title: String, window: Int, selected: Bool, browser: String
    var app: NSRunningApplication?, element: AXUIElement?, holder: AXUIElement?
}

enum Tabs {
    enum Wish: Equatable { case list, go(String), place(Int), isOpen(String), close(String) }
    enum Fit { case one(Tab), several([Tab]), none }

    /// Browsers add things of their own to a tab's name.
    static func clean(_ title: String) -> String {
        title.replacingOccurrences(of: " [-–—] Google Chrome( [-–—] .*)?$", with: "", options: .regularExpression).replacingOccurrences(of: "(?i) [-–—] (audio playing|audio muted|microphone recording|camera recording|camera and microphone recording|memory usage [-–—].*|high memory usage.*|part of group.*|inactive tab.*|pinned.*|unnamed group.*|network error|crashed)$", with: "", options: .regularExpression)
            .replacingOccurrences(of: "^\\(\\d+\\+?\\) ", with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func wish(_ words: String, inBrowser: Bool) -> Wish? {
        let said = Web.plain(words).text
        func parts(_ pattern: String) -> [String]? {
            guard let regex = try? NSRegularExpression(pattern: "^(?:\(pattern))$", options: .caseInsensitive), let m = regex.firstMatch(in: said, range: NSRange(said.startIndex..., in: said)) else { return nil }
            return (1..<max(1, m.numberOfRanges)).map { Range(m.range(at: $0), in: said).map { String(said[$0]) } ?? "" }
        }
        guard said.range(of: "\\b(and then|then|and (?:open|click|play|send|type|write|find|search|read|tell|close))\\b", options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
        if parts("(?:what|which|how many)(?: browser)? tabs (?:do i have|are|have i got)(?: open)?(?: right now| now)?|(?:list|show|read)(?: me)?(?: all)?(?: my| the)?(?: open)? tabs") != nil { return .list }
        let go = "(?:go|switch|change|jump|move|take me|bring me|get)(?: back| over)? to|open|show(?: me)?|find|bring up|select"
        let numbers = ["first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5, "sixth": 6, "seventh": 7, "eighth": 8]
        if let m = parts("(?:\(go)) (?:the )?(\(numbers.keys.joined(separator: "|"))) tab"), let n = numbers[m[0].lowercased()] { return .place(n) }
        if let m = parts("(?:\(go)) tab (?:number )?(\\d{1,2})"), let n = Int(m[0]), n > 0 { return .place(n) }
        // “Next tab” and “a new tab” have shortcuts of their own.
        let own = "(?!(?:a |the )?(?:new|next|previous|last|other|closed|blank|empty)\\b)"
        if let m = parts("(?:\(go)) (?:the |my )?\(own)(.{2,60}?) tab") ?? parts("(?:\(go)) (?:the |my )?tab (?:with|about|for|called|named|where)(?: the| my)? (.{2,60})") { return .go(m[0]) }
        if let m = parts("close (?:the |my )?\(own)(?!this\\b|that\\b|current\\b|all\\b|every\\b|both\\b)(.{2,60}?) tab") ?? parts("close (?:the |my )?tab (?:with|about|for|called|named)(?: the| my)? (.{2,60})") { return .close(m[0]) }
        if let m = parts("(?:is|do i have)(?: the| my| a| an)? (.{2,60}?)(?: already)? open in (?:a|another|some|one of my) (?:tabs?|windows?)") ?? parts("(?:is there|do i have) a tab (?:open )?(?:with|about|for|called)(?: the| my)? (.{2,60}?)(?: open)?") { return .isOpen(m[0]) }
        if inBrowser, let m = parts("is(?: the| my) (.{2,50}?) already open") { return .isOpen(m[0]) }
        return nil
    }

    /// The best match, or all that fit equally well.
    static func find(_ name: String, in tabs: [Tab]) -> Fit {
        let filler: Set<String> = ["the", "my", "a", "an", "tab", "page", "site", "website", "window", "one", "with", "of", "for"]
        let wanted = Memory.plainName(name).split(separator: " ").map(String.init).filter { !filler.contains($0) }
        guard !wanted.isEmpty else { return .none }
        let phrase = wanted.joined(separator: " ")
        func score(_ tab: Tab) -> Int {
            let title = Memory.plainName(clean(tab.title)), words = title.split(separator: " ").map(String.init)
            if title == phrase { return 5 }
            // Sites put their own name last: “… - YouTube”.
            if words.suffix(wanted.count) == wanted[...] || words.prefix(wanted.count) == wanted[...] { return 4 }
            if " \(title) ".contains(" \(phrase) ") { return 3 }
            if wanted.allSatisfy(words.contains) { return 2 }
            // “You tube” and “YouTube”, “invoice” and “invoices”.
            if title.replacingOccurrences(of: " ", with: "").contains(phrase.replacingOccurrences(of: " ", with: "")) && phrase.count > 3 { return 2 }
            return wanted.allSatisfy { w in words.contains { $0.hasPrefix(w) && w.count > 3 } } ? 1 : 0
        }
        let scored = tabs.map { ($0, score($0)) }, best = scored.map(\.1).max() ?? 0
        guard best > 0 else { return .none }
        let hits = scored.filter { $0.1 == best }.map(\.0)
        return hits.count == 1 ? .one(hits[0]) : .several(hits)
    }

    /// Titles for reading out, shortened. Which window matters only with two.
    static func tell(_ tabs: [Tab]) -> String {
        let windows = Set(tabs.map { "\($0.browser)\($0.window)" }).count
        // The one showing is always in the list.
        let tabs = tabs.count > 20 ? tabs.filter(\.selected) + tabs.filter { !$0.selected } : tabs
        return tabs.prefix(20).enumerated().map { i, tab in
            let title = clean(tab.title); return "\(i + 1). \(title.count > 60 ? title.prefix(60) + "…" : title)\(tab.selected ? " (showing)" : "")\(windows > 1 ? " · \(tab.browser) window \(tab.window + 1)" : "")"
        }.joined(separator: "\n") + (tabs.count > 20 ? "\nand \(tabs.count - 20) more" : "")
    }

    // MARK: Real browsers

    /// The one in front first. Only allowed apps, and never a page's insides.
    static func all(front: NSRunningApplication?) async -> [Tab] {
        await Task.detached(priority: .userInitiated) {
            let apps = NSWorkspace.shared.runningApplications.filter { app in app.activationPolicy == .regular && app.bundleIdentifier.map(ScreenReader.isBrowser) == true && Permit.allows(app) }
                .sorted { a, _ in a == front }
            return apps.flatMap { app -> [Tab] in
                let root = AXUIElementCreateApplication(app.processIdentifier); AXUIElementSetMessagingTimeout(root, 1)
                return AX.elements(root, kAXWindowsAttribute).enumerated().flatMap { place, window in read(window, place, app) }
            }
        }.value
    }
    private static func read(_ window: AXUIElement, _ place: Int, _ app: NSRunningApplication) -> [Tab] {
        var list: [Tab] = [], seen = 0
        func look(_ element: AXUIElement, _ depth: Int, _ inside: Bool) {
            seen += 1
            guard depth < 18, seen < 1500 else { return }
            let role = AX.string(element, kAXRoleAttribute)
            guard role != "AXWebArea" else { return }
            let bar = inside || role == "AXTabGroup" || role == "AXToolbar" && AX.string(element, kAXDescriptionAttribute) + AX.string(element, kAXTitleAttribute) == "Browser tabs"
            if bar, ["AXRadioButton", "AXTab"].contains(role) {
                let title = [AX.string(element, kAXTitleAttribute), AX.string(element, kAXDescriptionAttribute)].first { !$0.isEmpty } ?? ""
                let on = AX.number(AX.value(element, kAXValueAttribute)) == 1 || AX.number(AX.value(element, kAXSelectedAttribute)) == 1
                if !title.isEmpty { list.append(Tab(title: title, window: place, selected: on, browser: app.localizedName ?? "browser", app: app, element: element, holder: window)) }
                return
            }
            AX.elements(element, kAXChildrenAttribute).forEach { look($0, depth + 1, bar) }
        }
        look(window, 0, false)
        // Safari hides the tab bar when there is only one.
        if list.isEmpty { let title = AX.string(window, kAXTitleAttribute); if !title.isEmpty { list = [Tab(title: title, window: place, selected: true, browser: app.localizedName ?? "browser", app: app, element: nil, holder: window)] } }
        return list
    }
    /// Brings it up and makes sure it's really the one showing.
    static func show(_ tab: Tab) async -> Bool {
        guard let app = tab.app, let window = tab.holder else { return false }
        await Hands.activate(app)
        await AX.set(window, kAXMinimizedAttribute, kCFBooleanFalse); _ = await AX.act(window, kAXRaiseAction); await AX.set(window, kAXMainAttribute, kCFBooleanTrue)
        if let element = tab.element, !tab.selected { await Pointer.go(to: element); _ = await AX.press(element) }
        let title = Memory.plainName(clean(tab.title)).prefix(24)
        for _ in 0..<12 {
            await Hands.pause(200)
            let front = AX.element(AXUIElementCreateApplication(app.processIdentifier), kAXFocusedWindowAttribute) ?? window
            let on = tab.element.map { AX.number(AX.value($0, kAXValueAttribute)) == 1 || AX.number(AX.value($0, kAXSelectedAttribute)) == 1 } ?? true
            if CFEqual(front, window), on || Memory.plainName(AX.string(window, kAXTitleAttribute)).contains(title) { return true }
        }
        return false
    }

    // MARK: Browser profiles

    /// “Switch to my work profile”. A profile is a whole browser of its own,
    /// not an account inside a site.
    static func profile(_ words: String) -> String? {
        let said = Web.plain(words).text
        guard let hit = said.range(of: "(?i)^(?:switch|change|go|open|use)(?: over)?(?: (?:the )?(?:chrome |browser )?profile)?(?: to)? (?:my |the )?(?=.+ (?:chrome |browser )?profile$)", options: .regularExpression) else { return nil }
        return String(said[hit.upperBound...]).replacingOccurrences(of: "(?i) (?:chrome |browser )?profile$", with: "", options: .regularExpression)
    }
    static func profiles(of app: NSRunningApplication) -> [(name: String, item: AXUIElement)] {
        guard let bar = AX.element(AXUIElementCreateApplication(app.processIdentifier), kAXMenuBarAttribute),
              let menu = AX.elements(bar, kAXChildrenAttribute).first(where: { AX.string($0, kAXTitleAttribute) == "Profiles" }), let list = AX.elements(menu, kAXChildrenAttribute).first else { return [] }
        // People come first. After the line are “Edit…” and “Add profile…”.
        return AX.elements(list, kAXChildrenAttribute).map { (AX.string($0, kAXTitleAttribute), $0) }.prefix { !$0.0.isEmpty }.filter { $0.0.range(of: "add|edit|manage|guest|…", options: [.regularExpression, .caseInsensitive]) == nil }
    }
}
