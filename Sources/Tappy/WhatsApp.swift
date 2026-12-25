import AppKit
import ApplicationServices

/// Finds a chat in WhatsApp and its message box, by the names WhatsApp gives
/// its own parts. Its search box doesn't say it takes text until it's pressed.
enum WhatsApp {
    static let id = "net.whatsapp.WhatsApp"
    struct Chat: @unchecked Sendable { let name: String; let element: AXUIElement }

    private static func root(_ app: NSRunningApplication) -> AXUIElement { AXUIElementCreateApplication(app.processIdentifier) }
    /// Everything that fits, without going through the messages themselves.
    private static func find(_ app: NSRunningApplication, _ fits: @escaping @Sendable (String) -> Bool, inside: String? = nil, not: Set<String> = [], first: Bool = false) async -> [AXUIElement] {
        let root = root(app)
        return await Task.detached {
            var out: [AXUIElement] = [], nodes = 0
            func look(_ element: AXUIElement, _ depth: Int, _ within: Bool) {
                nodes += 1; guard depth < 40, nodes < 2500, !first || out.isEmpty else { return }
                // One question for all three, because each one takes time.
                var all: CFArray?
                guard AXUIElementCopyMultipleAttributeValues(element, ["AXIdentifier", kAXRoleAttribute, kAXChildrenAttribute] as CFArray, [], &all) == .success, let raw = all as? [CFTypeRef], raw.count == 3 else { return }
                let id = AX.text(raw[0])
                if id == "ChatMessagesTableView" || not.contains(id) || AX.text(raw[1]) == "AXMenuBar" { return }
                if within, fits(id) { out.append(element); return }
                for child in raw[2] as? [AXUIElement] ?? [] { look(child, depth + 1, within || id == inside) }
            }
            look(root, 0, inside == nil)
            return out
        }.value
    }
    private static func label(_ element: AXUIElement) -> String {
        let text = [kAXTitleAttribute, kAXDescriptionAttribute].lazy.map { AX.string(element, $0) }.first { !$0.isEmpty } ?? ""
        return String(String.UnicodeScalarView(text.unicodeScalars.filter { !(0x200B...0x200C).contains($0.value) && !(0x200E...0x200F).contains($0.value) && !(0x202A...0x202E).contains($0.value) })).trimmingCharacters(in: .whitespaces)
    }
    private static func chats(_ elements: [AXUIElement]) -> [Chat] {
        elements.compactMap { element in
            let name = (label(element).split(separator: ",").first.map(String.init) ?? "").trimmingCharacters(in: .whitespaces)
            return name.isEmpty || !AX.actions(element).contains(kAXPressAction) ? nil : Chat(name: name, element: element)
        }
    }

    /// The chats in the list on the left.
    static func listed(_ app: NSRunningApplication) async -> [Chat] {
        chats(await find(app, { $0.isEmpty || $0 == "ChatListView_Row" }, inside: "ChatListView_TableView").flatMap { AX.actions($0).contains(kAXPressAction) ? [$0] : AX.elements($0, kAXChildrenAttribute) })
    }
    /// Goes back to the chats from Calls, Updates or the like.
    static func showChats(_ app: NSRunningApplication) async {
        if let tab = await find(app, { $0 == "SidebarButton_Chats" }, first: true).first { _ = await AX.press(tab) }
    }
    /// Who the open chat is with.
    static func open(_ app: NSRunningApplication) async -> String? {
        await find(app, { $0 == "NavigationBar_HeaderViewButton" }, not: ["ChatListView_TableView"], first: true).first.map(label).flatMap { $0.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) } }
    }
    static func composer(_ app: NSRunningApplication) async -> AXUIElement? { await find(app, { $0 == "ChatBar_ComposerTextView" }, not: ["ChatListView_TableView"], first: true).first }

    /// Looks someone up in WhatsApp's own search.
    static func search(_ name: String, in app: NSRunningApplication, pages: Int = 1) async throws -> [Chat] {
        await endSearch(app)
        guard let bar = await find(app, { $0 == "TokenizedSearchBar_TextView" }, not: ["ChatListView_TableView"], first: true).first else { throw Problem("WhatsApp’s search wasn’t found") }
        await Pointer.go(to: bar); try Task.checkCancellation()
        if await !AX.press(bar) { await AX.set(bar, kAXFocusedAttribute, kCFBooleanTrue) }
        var field: AXUIElement?
        for _ in 0..<15 {
            await Hands.pause(100)
            if let now = ScreenReader.focused(in: app), AX.string(now, "AXIdentifier").hasPrefix("TokenizedSearchBar") || AX.string(now, kAXSubroleAttribute) == "AXSearchField" || AX.string(now, kAXDescriptionAttribute).contains("Search") { field = now; break }
        }
        guard let field else { throw Problem("WhatsApp’s search didn’t open") }
        if !AX.string(field, kAXValueAttribute).isEmpty { await AX.set(field, kAXValueAttribute, "" as CFString); await Hands.pause(150) }
        // Straight in where that works, which is much quicker than Paste.
        await AX.set(field, kAXValueAttribute, name as CFString)
        if await !took(field, name) {
            // The search box may refuse both that and Paste, but it takes keys.
            if Permit.keys, app.processIdentifier != getpid() { try await Hands.strike(name, in: app) } else { try await Hands.type(name, in: app) }
            await Hands.pause(150)
        }
        let typed = Memory.plainName(AX.string(field, kAXValueAttribute))
        guard typed.isEmpty || typed == Memory.plainName(name) else { throw Problem("WhatsApp’s search still holds something else") }
        var last: [Chat] = [], same = 0
        for _ in 0..<14 {
            await Hands.pause(200); try Task.checkCancellation()
            let now = await shown(app)
            same = now.map(\.name) == last.map(\.name) ? same + 1 : 0
            last = now
            if same >= (now.isEmpty ? 5 : 2) { break }
        }
        // Only what's on the screen is there to read, so more takes scrolling.
        for _ in 1..<max(2, pages) where pages > 1 && last.count > 3 {
            guard let list = await results(app), await AX.act(list, "AXScrollDownByPage") else { break }
            await Hands.pause(350)
            let more = await shown(app).filter { new in !last.contains { $0.name == new.name } }
            if more.isEmpty { break }
            last += more
        }
        await note(last)
        return last
    }
    private static func shown(_ app: NSRunningApplication) async -> [Chat] {
        // The practice WhatsApp keeps its results inside the list.
        let list: Set<String> = app.processIdentifier == getpid() ? [] : ["ChatListView_TableView"]
        return chats(await find(app, { $0.hasPrefix("ChatListSearchView_") && $0.hasSuffix("Result") && !$0.contains("Message") }, not: list))
    }
    private static func results(_ app: NSRunningApplication) async -> AXUIElement? {
        guard var up = await find(app, { $0.hasPrefix("ChatListSearchView_") }).first else { return nil }
        for _ in 0..<4 { if AX.actions(up).contains("AXScrollDownByPage") && label(up) == "Search results" { return up }; guard let next = AX.element(up, kAXParentAttribute) else { return nil }; up = next }
        return nil
    }
    /// Names seen since Tappy started, for telling who a misheard name was.
    /// Never written down.
    @MainActor private(set) static var known: [String] = []
    @MainActor static func note(_ chats: [Chat]) { for chat in chats where !known.contains(chat.name) { known.append(chat.name) } }
    /// What to type for a spoken name: “mom” for “my mum”.
    static func query(_ said: String) -> String { let mine = plain(said); return mine == Memory.plainName(said) ? said : mine }
    /// Other ways WhatsApp may have a spoken name.
    static func spellings(_ said: String) -> [String] {
        let mine = plain(said), first = String(Memory.plainName(said).split(separator: " ").first ?? "")
        return (mine == Memory.plainName(said) ? [] : [Memory.plainName(said)]) + (first.count > 3 ? [String(first.prefix(3))] : []) + (first.count > 1 ? [String(first.prefix(2))] : [])
    }

    static func took(_ field: AXUIElement, _ text: String) async -> Bool {
        for _ in 0..<4 { if AX.string(field, kAXValueAttribute).filter({ !$0.isWhitespace }) == text.filter({ !$0.isWhitespace }) { return true }; await Hands.pause(60) }
        return false
    }
    static func endSearch(_ app: NSRunningApplication) async {
        guard let field = await find(app, { $0 == "TokenizedSearchBar_TextView" }, not: ["ChatListView_TableView"], first: true).first else { return }
        let results = await find(app, { $0.hasPrefix("ChatListSearchView_") })
        guard !AX.string(field, kAXValueAttribute).isEmpty || !results.isEmpty else { return }
        await AX.set(field, kAXValueAttribute, "" as CFString); _ = await AX.act(field, kAXCancelAction)
    }

    /// The user's own messages in the open chat, newest last. WhatsApp keeps
    /// them in bubbles that read “Your message, …”. nil if there are no bubbles
    /// to look at.
    static func mine(_ app: NSRunningApplication) async -> [String]? {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        return await Task.detached {
            var found: [String] = [], bubbles = 0, looked = 0
            func walk(_ e: AXUIElement, _ depth: Int) {
                looked += 1
                guard depth < 40, looked < 6000 else { return }
                if AX.string(e, kAXIdentifierAttribute).hasPrefix("WAMessageBubble") {
                    bubbles += 1
                    let text = AX.string(e, kAXDescriptionAttribute)
                    if let hit = text.range(of: "your message", options: .caseInsensitive) { found.append(String(text[hit.upperBound...])) }
                }
                AX.elements(e, kAXChildrenAttribute).forEach { walk($0, depth + 1) }
            }
            walk(root, 0)
            return bubbles == 0 ? nil : found
        }.value
    }
    static func same(_ a: String, _ b: String) -> Bool {
        let x = Memory.plainName(a), y = Memory.plainName(b)
        // A name of nothing but emoji has no letters to compare.
        return x.isEmpty || y.isEmpty ? a == b : x == y
    }

    /// Whoever a spoken name fits best. More than one when it fits them equally.
    /// `exact` is false when the name only sounds like it.
    static func match(_ said: String, _ names: [String]) -> (names: [String], exact: Bool) {
        var seen = Set<String>(); let names = names.filter { seen.insert($0).inserted }
        let wanted = plain(said); guard !wanted.isEmpty else { return ([], false) }
        let words = wanted.split(separator: " ").map(String.init)
        let steps: [(String) -> Bool] = [
            { plain($0) == wanted }, { (plain($0) + " ").hasPrefix(wanted + " ") }, { Set(words).isSubset(of: plain($0).split(separator: " ").map(String.init)) },
        ]
        for step in steps { let fit = names.filter(step); if !fit.isEmpty { return (fit, true) } }
        // “Wix” for Wiggs, “Malinee” for Malini.
        let scored = names.map { name -> (String, Double) in
            let parts = plain(name).split(separator: " ").map(String.init)
            guard parts.count >= words.count, !parts.isEmpty else { return (name, 0) }
            let best = (0...(parts.count - words.count)).map { start in
                zip(words, parts[start...]).map { alike($0, $1) }.min()! - (start == 0 ? 0 : 0.05)
            }.max()!
            return (name, best)
        }.filter { $0.1 >= 0.7 }.sorted { $0.1 > $1.1 }
        guard let top = scored.first else { return ([], false) }
        return (scored.filter { top.1 - $0.1 < 0.06 }.map(\.0), false)
    }
    /// A name without its emoji, for typing into the search.
    static func letters(_ name: String) -> String {
        let kept = String(name.map { $0.isLetter || $0.isNumber || ".-+'’|&".contains($0) ? $0 : " " }).split(separator: " ").joined(separator: " ")
        return kept.isEmpty ? name : kept
    }
    private static func plain(_ name: String) -> String {
        var words = Memory.plainName(name).split(separator: " ").map(String.init)
        while words.count > 1, ["my", "the", "to"].contains(words[0]) { words.removeFirst() }
        while words.count > 1, ["group", "chat"].contains(words[words.count - 1]) { words.removeLast() }
        return words.map { ["mum": "mom", "mother": "mom", "mummy": "mom", "father": "dad"][$0] ?? $0 }.joined(separator: " ")
    }
    /// 0 to 1: how much two words are alike, by letters and by sound.
    static func alike(_ a: String, _ b: String) -> Double {
        let spelled = near(Array(a), Array(b)), x = hum(a), y = hum(b)
        guard x.count > 1, y.count > 1, a.first == b.first || x.first == y.first else { return a.count > 3 ? spelled - 0.1 : 0 }
        return x == y ? max(0.8, spelled) : (spelled + near(x, y)) / 2
    }
    /// Sounds that a recognizer mixes up count as one.
    private static func hum(_ word: String) -> [Character] {
        Array(Spelling.sound(word)).map { ["g": "k", "b": "p", "d": "t", "v": "f", "j": "$"][$0] ?? $0 }.reduce(into: []) { if $0.last != $1 { $0.append($1) } }
    }
    private static func near(_ a: [Character], _ b: [Character]) -> Double {
        var row = Array(0...b.count)
        for i in a.indices { var last = row[0]; row[0] = i + 1; for j in b.indices { let up = row[j + 1]; row[j + 1] = min(up + 1, row[j] + 1, last + (a[i] == b[j] ? 0 : 1)); last = up } }
        return 1 - Double(row[b.count]) / Double(max(a.count, b.count, 1))
    }
}

/// “Send a message to Sam saying …”, taken apart without the model, which
/// tended to click around and then say it was ready.
struct Errand: Equatable {
    /// Empty means whoever the conversation or the open chat is about.
    var to = ""
    var text = ""
    /// The words need turning round first: “tell her to call me”.
    var compose = false
    /// What the user called them before saying who that is.
    var asked = ""

    private static let gap = "(?:[,:]?\\s+(saying|that says|which says|to say|and say|and tell (?:him|her|them)|telling (?:him|her|them)|asking|about|to ask|and ask|that|to let (?:him|her|them) know)(?: that)?[,:]?|\\s*:)\\s+"
    private static let note = "(?:an? |the |another |one |my )?(?:quick |short |new |small |whatsapp )*(?:message|messages|msg|text|reply|whatsapp|dm)"

    /// `here` is true with WhatsApp in front.
    static func read(_ request: String, here: Bool) -> Errand? {
        var said = Quick.clean(request)
        func cut(_ pattern: String) -> Bool {
            guard let hit = said.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else { return false }
            said.replaceSubrange(hit, with: ""); return true
        }
        _ = cut("^(?:(?:ok|okay|so|now|then|and|also|yeah|yes|no|please|just)[,\\s]+)+")
        _ = cut("^(?:i (?:need|want) (?:you )?to|i['’]?d like (?:you )?to|can you|could you) (?:please )?")
        var named = cut("^(?:(?:open|go to|launch|use)(?: up)? whatsapp[,.]?(?: and| then| and then)?|(?:in|on|from|using) whatsapp,?)\\s+(?=\\S)")
        _ = cut("^(?:please |then |just )+")
        if cut("\\s+(?:on|in|via|over|through|using) (?:my )?whatsapp(?=\\s|$|[,.:])") { named = true }
        if said.range(of: "^(?:send )?(?:an? )?whatsapp\\b", options: [.regularExpression, .caseInsensitive]) != nil { named = true }
        // A contact may be called “Teams” or “Open Mic and Play”. Saying WhatsApp settles it.
        guard named || said.range(of: "\\b(slack|telegram|signal|imessage|teams|discord|messenger|instagram|linkedin|e-?mail|gmail|outlook)\\b", options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
        // A second job in the same breath is for the model.
        guard said.range(of: "\\b(?:and|then)(?: then)? (?:open|play|close|search|pause|launch|scroll)\\b", options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
        func full(_ pattern: String) -> [String]? {
            guard let regex = try? NSRegularExpression(pattern: "^(?:\(pattern))$", options: [.caseInsensitive, .dotMatchesLineSeparators]), let m = regex.firstMatch(in: said, range: NSRange(said.startIndex..., in: said)) else { return nil }
            return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: said).map { String(said[$0]) } ?? "" }
        }
        let who = "(\\S+(?:\\s+\\S+){0,\(named ? 8 : 4)}?)"
        func make(_ to: String, _ how: String, _ text: String, _ turn: Bool = false) -> Errand? {
            let to = to.trimmingCharacters(in: CharacterSet(charactersIn: " ,.:;")), low = to.lowercased()
            guard !["me", "us", "myself", "tappy", "siri", "it", "everyone"].contains(low), named || !Operator.namesChatbot(to) else { return nil }
            let how = how.lowercased(), other = text.range(of: "\\b(he|she|they|him|her|his|their|them)\\b", options: [.regularExpression, .caseInsensitive]) != nil
            let pronoun = ["her", "him", "them", "this person", "that person", "this chat"].contains(low)
            var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let first = text.first, first.isLowercase { text = first.uppercased() + text.dropFirst() }
            return Errand(to: pronoun ? "" : to, text: text, compose: !text.isEmpty && (turn || other || how.contains("ask") || how == "about"))
        }
        let write = "(?:send|write|drop|shoot|type)(?: out)?"
        if let m = full("\(write) \(note) (?:to|for) \(who)(?:\(gap)(.+))?") { return make(m[1], m[2], m[3]) }
        if let m = full("\(write) \(who) \(note)(?:\(gap)(.+))?"), !["a", "an", "the", "this", "that", "my"].contains(m[1].lowercased()) { return make(m[1], m[2], m[3]) }
        if let m = full("reply(?: back)? to \(who)(?:\(gap)(.+))?"), here || named { return make(m[1], m[2], m[3]) }
        if let m = full("reply(?: back)?(?:\(gap)|\\s+)(?!to )(.+)"), here { return make("them", m[1], m[2]) }
        if let m = full("(?:message|msg|text|whatsapp|ping) \(who)\(gap)(.+)") { return make(m[1], m[2], m[3]) }
        if let m = full("(?:message|msg|whatsapp|ping) (\\S+(?: \\S+)?)"), m[1].range(of: "^(?:is|not|box|history|app|web|settings)\\b", options: [.regularExpression, .caseInsensitive]) == nil { return make(m[1], "", "") }
        if here || named, let m = full("(?:tell|let) \(who)(?: know)? (that|about|to) (.+)") { return make(m[1], m[2], m[3], m[2].lowercased() == "to") }
        return nil
    }
}
