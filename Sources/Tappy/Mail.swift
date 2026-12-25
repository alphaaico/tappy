import AppKit

/// Email addresses as people say them, and which signed-in account to use.
enum Mail {
    static let pattern = "[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\\.[A-Za-z0-9-]+)*\\.[A-Za-z]{2,}"
    /// “sam at outlook dot com” → “sam@outlook.com”. Only when it ends like an
    /// address, so “meet at noon” stays as it is.
    static func spoken(_ words: String) -> String {
        words.replacingOccurrences(of: "(?i)\\b([a-z0-9._+-]+)\\s+at(?: the rate)?\\s+([a-z0-9-]+)\\s+dot\\s+(com|org|net|in|ai|io|co|edu|gov|uk|me|dev|app)\\b", with: "$1@$2.$3", options: .regularExpression)
            .replacingOccurrences(of: "(?i)\\b([a-z0-9._+-]+)\\s+at(?: the rate)?\\s+((?:gmail|outlook|hotmail|yahoo|icloud|zoho|proton)\\.com)\\b", with: "$1@$2", options: .regularExpression)
    }
    static func addresses(in text: String) -> [String] {
        guard let find = try? NSRegularExpression(pattern: pattern) else { return [] }
        return find.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text).map { text[$0].lowercased() } }
    }

    /// Gmail takes sam.lee@gmail.com and samlee@gmail.com for one address.
    static func plain(_ address: String) -> String {
        let parts = address.lowercased().split(separator: "@").map(String.init)
        guard parts.count == 2, ["gmail.com", "googlemail.com"].contains(parts[1]) else { return address.lowercased() }
        return (parts[0].split(separator: "+").first.map(String.init) ?? "").replacingOccurrences(of: ".", with: "") + "@gmail.com"
    }
    static func same(_ a: String, _ b: String) -> Bool { plain(a) == plain(b) }

    /// Accounts seen signed in, from the title of a mail page. On this Mac only.
    static var accounts: [String] { UserDefaults.standard.stringArray(forKey: "mailAccounts") ?? [] }
    static func notice(_ window: String) {
        guard let account = account(in: window), !accounts.contains(where: { same($0, account) }) else { return }
        UserDefaults.standard.set(accounts + [account], forKey: "mailAccounts")
    }
    /// “Inbox (3) - sam@gmail.com - Gmail” → “sam@gmail.com”.
    static func account(in window: String) -> String? {
        guard window.range(of: " - (Gmail|[^-]* Mail)\\b", options: .regularExpression) != nil, let last = window.range(of: "\(pattern)(?= - )", options: [.regularExpression, .backwards]) else {
            // Backwards search with a pattern isn't given by every system.
            guard window.contains("Gmail") || window.contains(" Mail") else { return nil }
            return addresses(in: window).last
        }
        return addresses(in: String(window[last])).last
    }
    /// The account named: an address, or enough of one (“the alpha ai one”).
    static func which(_ said: String, among known: [String], now: String? = nil, about: String = "") -> String? {
        if let whole = addresses(in: said).first { return whole }
        // “Work email: asha@firm.com”, once told to Tappy.
        let called = Memory.plainName(said).split(separator: " ")
        let told = Set(about.components(separatedBy: "\n").filter { !$0.hasPrefix("People:") }.filter { line in let there = Memory.plainName(line).split(separator: " "); return !called.isEmpty && called.allSatisfy(there.contains) }.flatMap(addresses))
        if told.count == 1 { return told.first }
        let others = known.filter { account in now.map { !same(account, $0) } ?? true }
        let plain = said.lowercased().filter { $0.isLetter || $0.isNumber }
        if said.range(of: "\\b(other|second|different)\\b", options: [.regularExpression, .caseInsensitive]) != nil { return others.count == 1 ? others[0] : nil }
        guard plain.count > 3 else { return nil }
        let hits = known.filter { $0.prefix { $0 != "@" }.filter { $0.isLetter || $0.isNumber }.contains(plain) }
        return hits.count == 1 ? hits[0] : nil
    }
    /// Who it should come from: “email Sam from my alpha ai account saying …”.
    static func sender(in request: String, among known: [String], about: String = "") -> String? {
        if let hit = request.range(of: "(?i)\\b(?:from|using|with|through) (?:my |the )?(?:gmail )?(?:account |id |address )?\(pattern)", options: .regularExpression) { return addresses(in: String(request[hit])).first }
        guard let hit = request.range(of: "(?i)(?<=\\b(?:from|using|with) (?:my|the) )[a-z0-9 .]{3,30}(?= (?:account|gmail|address|id|e-?mail)\\b)", options: .regularExpression) else { return nil }
        return which(String(request[hit]), among: known, about: about)
    }
    /// “Switch to my alpha ai account” → that account. nil when it isn't asked.
    static func switching(_ words: String) -> String? {
        guard let hit = words.range(of: "(?i)^\\W*(?:please |now |then |can you |could you )*(?:switch|change|go|move)(?: over)?(?: (?:the )?(?:gmail |mail |google )?account)? to (?:my |the )?", options: .regularExpression) else { return nil }
        let rest = String(words[hit.upperBound...])
        guard !addresses(in: rest).isEmpty || rest.range(of: "\\baccount\\b", options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
        if let whole = addresses(in: rest).first { return whole }
        return rest.replacingOccurrences(of: "(?i)\\b(gmail|google|mail|account|one|in|on|please)\\b", with: "", options: .regularExpression).trimmingCharacters(in: CharacterSet(charactersIn: " .,!?"))
    }
    /// “… and send it”, at the end, is the only thing that counts as asking.
    static func wantsSending(_ request: String) -> Bool {
        request.range(of: "(?i)(?:\\b(?:and|then)|,) (?:please |just )?send (?:it|this|that|the (?:e-?mail|mail|message))(?: (?:off|now|right away|straight away|please))*\\W*$", options: .regularExpression) != nil
    }
    /// Everyone a Gmail compose page is addressed to, besides its own account.
    static func recipients(on state: ScreenState) -> Set<String> {
        let own = account(in: state.window) ?? ""
        // Everything above the subject: To, Cc and Bcc. A signature under the
        // words may hold addresses too, and those get nothing.
        guard let subject = state.lines.firstIndex(where: { $0.contains("text field \"Subject") }) else { return [] }
        let page = state.lines[..<subject].filter { !$0.contains("Address and search bar") }
        return Set(addresses(in: page.joined(separator: " ")).filter { !same($0, own) }.map(plain))
    }
    /// “Open the first email” → 0. The latest one is at the top.
    static func place(_ words: String) -> Int? {
        let places = ["first": 0, "1st": 0, "top": 0, "latest": 0, "newest": 0, "most recent": 0, "last": 0, "second": 1, "2nd": 1, "third": 2, "3rd": 2, "fourth": 3, "fifth": 4], said = Web.plain(words).text.lowercased()
        guard let regex = try? NSRegularExpression(pattern: "^(?:open|read|show(?: me)?|click|go to)(?: on)? (?:the |my )?(\(places.keys.joined(separator: "|"))) (?:e-?mail|mail|message)$"),
              let m = regex.firstMatch(in: said, range: NSRange(said.startIndex..., in: said)), let r = Range(m.range(at: 1), in: said) else { return nil }
        return places[String(said[r])]
    }
    /// The messages in a mailbox: the longest run of wide, alike rows.
    static func list(_ state: ScreenState) -> [Control] {
        let wide = state.controls.filter { ["row", "menu item", "item"].contains($0.role) && $0.label.count > 24 && $0.frame.width > 240 && (18...170).contains($0.frame.height) }
        let runs = Dictionary(grouping: wide) { "\($0.role)\(Int($0.frame.minX / 8))" }.values
        return (runs.max { $0.count < $1.count } ?? []).sorted { $0.frame.minY < $1.frame.minY }
    }
    static func asksWhich(_ words: String) -> Bool {
        words.range(of: "(?i)^\\W*(?:which|what)(?: gmail| google| mail| email)? (?:account|email)(?: address)? (?:is this|am i (?:using|on|in|signed in(?:to| to| with| as)?)|is (?:active|open|signed in|showing))\\b|^\\W*who am i signed in as\\b", options: .regularExpression) != nil
    }
    /// From the page's title, or the account button Google puts on its pages.
    static func account(on state: ScreenState) -> String? {
        account(in: state.window) ?? state.controls.first { $0.web && $0.label.range(of: "^(Google Account|Account)\\b", options: .regularExpression) != nil && !addresses(in: $0.label).isEmpty }.flatMap { addresses(in: $0.label).first }
    }
    static func gmail(_ account: String?, _ rest: [(String, String)] = []) -> URL? {
        var url = URLComponents(string: "https://mail.google.com/mail/")!
        let items = (account.map { [("authuser", $0)] } ?? []) + rest
        url.percentEncodedQuery = items.map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")" }.joined(separator: "&")
        return url.url
    }
}
