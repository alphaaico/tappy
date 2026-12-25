import AppKit

/// What people ask of a browser that has one plain meaning: open a site,
/// search one, take the first result, pause the video.
enum Web {
    private static let browsers = "(?: (?:in|on|with|using) (?:the |my |google |mozilla |microsoft )?(?:chrome|safari|firefox|edge|brave|arc|browser))"
    /// Words without “in Chrome”, and whether that was there.
    static func plain(_ words: String) -> (text: String, named: Bool) {
        let said = Quick.clean(words), cut = said.replacingOccurrences(of: "(?i)\(browsers)(?: browser)?$", with: "", options: .regularExpression)
        return (cut, cut != said)
    }
    /// Sites that can be searched by address.
    private static let searches: [(name: String, link: String)] = [
        ("youtube", "https://www.youtube.com/results?search_query="), ("wikipedia", "https://en.wikipedia.org/w/index.php?search="), ("google maps|maps", "https://www.google.com/maps/search/"),
        ("google images|images", "https://www.google.com/search?udm=2&q="), ("google", "https://www.google.com/search?q="), ("amazon", "https://www.amazon.in/s?k="), ("flipkart", "https://www.flipkart.com/search?q="),
        ("github", "https://github.com/search?q="), ("reddit", "https://www.reddit.com/search/?q="), ("linkedin", "https://www.linkedin.com/search/results/all/?keywords="),
    ]
    static func search(_ words: String, window: String, browser: Bool) -> (url: URL, say: String)? {
        let said = plain(words).text
        func parts(_ pattern: String) -> [String]? {
            guard let regex = try? NSRegularExpression(pattern: "^(?:\(pattern))$", options: .caseInsensitive), let m = regex.firstMatch(in: said, range: NSRange(said.startIndex..., in: said)) else { return nil }
            return (1..<m.numberOfRanges).map { Range(m.range(at: $0), in: said).map { String(said[$0]) } ?? "" }
        }
        // Something more is wanted after the search: that's for the model.
        guard said.range(of: "\\b(?:and|then) (?:play|open|click|tell|then|send|write|read|show|find|add|buy)\\b", options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
        let encode = { (s: String) in s.trimmingCharacters(in: CharacterSet(charactersIn: " .?!\"“”")).addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }
        if let m = parts("(?:search|look|find)(?: in| through)? (?:my |the )?(?:e-?mails?|gmail|inbox|mail)(?: for| about)? (.{2,100})"), browser, window.contains("Gmail") || said.lowercased().contains("gmail") {
            guard let base = Mail.gmail(Mail.account(in: window)) else { return nil }
            return URL(string: base.absoluteString + "#search/" + encode(m[0])).map { ($0, "Gmail is searching for “\(m[0])”.") }
        }
        for (name, link) in searches {
            guard let hit = (parts("(?:search|look on|look through)(?: on| in)? (?:\(name)) for (.{2,120})") ?? parts("(?:search for|look up|look for|find|search) (.{2,120}?) (?:on|in) (?:\(name))"))?.first(where: { !$0.isEmpty }), let url = URL(string: link + encode(hit)) else { continue }
            return (url, "Here’s what I found for “\(hit)”.")
        }
        return nil
    }

    /// “Play the first video” → (0, true).
    static func ordinal(_ words: String) -> (place: Int, video: Bool)? {
        let said = plain(words).text.lowercased(), places = ["first": 0, "1st": 0, "top": 0, "second": 1, "2nd": 1, "third": 2, "3rd": 2, "fourth": 3, "4th": 3, "fifth": 4, "5th": 4]
        guard let regex = try? NSRegularExpression(pattern: "^(?:open|play|click|press|show|watch|go to|choose|pick|start)(?: on)? (?:the )?(\(places.keys.sorted().joined(separator: "|"))) (?:search )?(video|result|link|search result|one)$"),
              let m = regex.firstMatch(in: said, range: NSRange(said.startIndex..., in: said)), let a = Range(m.range(at: 1), in: said), let b = Range(m.range(at: 2), in: said), let place = places[String(said[a])] else { return nil }
        return (place, said[b] == "video" || said.hasPrefix("play") || said.hasPrefix("watch"))
    }
    static func address(_ control: Control) -> URL? {
        guard let value = AX.value(control.element, "AXURL") else { return nil }
        return value as? URL ?? URL(string: AX.text(value))
    }
    /// The results of a page in reading order: videos on YouTube, other sites
    /// on a search page. Adverts and the page's own links don't count.
    static func results(_ state: ScreenState, video: Bool) -> [Control] {
        var seen = Set<String>(), list: [Control] = []
        // An advert has the same address on its picture and on a “Watch” button.
        for control in state.controls where control.web && control.label.range(of: "^(watch|visit( site)?|learn more|shop now|sponsored|install|sign up)\\b.{0,12}$", options: [.regularExpression, .caseInsensitive]) != nil {
            if let id = address(control).flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "v" }?.value }) { seen.insert(id) }
        }
        for control in state.controls where control.web && ["link", "item"].contains(control.role) && control.frame.height > 8 {
            guard let url = address(control), let host = url.host()?.lowercased() else { continue }
            let key: String
            if video || host.hasSuffix("youtube.com") {
                guard host.hasSuffix("youtube.com"), url.path() == "/watch", let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "v" })?.value else { continue }
                key = id
            } else {
                guard !host.contains("google."), !host.contains("bing."), !host.contains("duckduckgo."), !host.contains("doubleclick") else { continue }
                key = host + url.path()
            }
            if seen.insert(key).inserted { list.append(control) }
        }
        return list
    }

    /// The video's own button, when it does what is wanted.
    static func player(_ key: String, _ state: ScreenState) -> (button: Control?, already: Bool)? {
        guard ScreenReader.isBrowser(state.bundleID) else { return nil }
        let names = { (word: String) in state.controls.first { $0.web && $0.role == "button" && Memory.plainName($0.label).range(of: "^\(word)( k| video| keyboard shortcut k)?$", options: .regularExpression) != nil } }
        // The button is named after what pressing it does.
        let pause = names("pause"), play = names("play")
        guard pause != nil || play != nil else { return nil }
        if key == "pause" { return (pause, pause == nil) }
        return (play, play == nil)
    }

    /// “Click the link on this page”, when there is just one.
    static func isOnlyLink(_ control: Control, _ request: String, _ state: ScreenState) -> Bool {
        guard control.web, request.range(of: "\\bthe (?:only )?link\\b", options: [.regularExpression, .caseInsensitive]) != nil else { return false }
        let links = state.controls.filter { $0.web && $0.role == "link" }
        return links.count == 1 && links[0].id == control.id
    }
    static func isResult(_ control: Control, _ request: String, _ state: ScreenState) -> Bool {
        guard ScreenReader.isBrowser(state.bundleID), let want = ordinal(request) else { return false }
        let list = results(state, video: want.video)
        return list.count > want.place && list[want.place].id == control.id
    }
    /// “Open the starred emails” → Gmail's own link for them.
    static func mailbox(_ words: String, _ state: ScreenState) -> Control? {
        guard ScreenReader.isBrowser(state.bundleID), state.window.contains("Gmail") else { return nil }
        let said = plain(words).text.lowercased(), folders = "inbox|starred|sent|drafts?|snoozed|important|scheduled|spam|trash|bin|all mail"
        guard let regex = try? NSRegularExpression(pattern: "^(?:open|show(?: me)?|go to|switch to)(?: up)? (?:the |my )?(\(folders))(?: (?:e-?mails?|mails?|messages|folder|mailbox|items))?(?: in gmail)?$"),
              let m = regex.firstMatch(in: said, range: NSRange(said.startIndex..., in: said)), let r = Range(m.range(at: 1), in: said) else { return nil }
        let name = said[r] == "draft" ? "drafts" : String(said[r])
        return state.controls.first { $0.web && $0.role == "link" && (Memory.plainName($0.label) == name || Memory.plainName($0.label).hasPrefix(name + " ") && $0.label.count < name.count + 16) }
    }
    static func isAddressBar(_ control: Control) -> Bool {
        control.editable && !control.web && control.label.range(of: "address|search with", options: [.regularExpression, .caseInsensitive]) != nil
    }
    static func listens(_ label: String) -> Bool {
        label.range(of: "\\b(search (by|with your) voice|voice search|use microphone|start recording|record audio)\\b", options: [.regularExpression, .caseInsensitive]) != nil
    }
}
