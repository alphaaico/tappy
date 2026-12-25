import Foundation

/// Decides when to stop and ask. It looks at the real control and app. The
/// model has no say, so nothing written on a page can talk it out of asking.
enum Risk: String {
    case pay, delete, run, send, agree, unknown, every

    /// Money, deletion and commands need a real click on Allow. A voice in a
    /// video could say “yes”.
    var needsHand: Bool { [.pay, .delete, .run, .unknown].contains(self) }
    var verb: String {
        switch self {
        case .pay: "Pay"
        case .delete: "Delete"
        case .run: "Run"
        case .send: "Send"
        case .agree: "Agree"
        case .unknown, .every: "Allow"
        }
    }

    private static let words: [(Risk, String)] = [
        (.pay, "pay|pay now|payment|buy|buy now|purchase|check ?out|subscribe|donate|transfer|withdraw|bid|book now|book it|reserve|order now|(place|complete|submit|confirm) (your |my |the )?(order|booking|payment|purchase)"),
        (.delete, "delete|remove|erase|trash|discard|uninstall|wipe|destroy|don[’']?t save|clear (all|history|data)|empty (trash|bin)|(close|deactivate) account|reset|unsubscribe|block|leave (group|chat)"),
        (.send, "send|post|publish|share|submit|tweet|reply all|invite|call|video call|start call|join|rsvp|apply|register|sign up|confirm"),
        (.agree, "allow|authori[sz]e|approve|grant|install|sign( now| here| document)?|deploy|merge|i agree|agree|accept( all)?|log ?out|sign out|turn off"),
    ]
    private static let harmless = "^(orders|order (by|history)|posts|bookings|payments|shared|shared with me|move (up|down)|call history|calls|reset zoom|search.*)$"

    static func named(_ label: String) -> Risk? {
        let name = label.lowercased()
        guard name.range(of: harmless, options: .regularExpression) == nil else { return nil }
        // A long label is usually a headline that merely contains the word.
        guard name.split(separator: " ").count <= 7 else { return nil }
        return words.first { name.range(of: "(?<![\\p{L}\\p{N}])(\($0.1))(?![\\p{L}\\p{N}])", options: .regularExpression) != nil }?.0
    }

    static func isTerminal(_ id: String) -> Bool {
        id.range(of: "terminal|iterm|warp|ghostty|kitty|alacritty|wezterm|hyper|vscode|todesktop|windsurf|vscodium|zed|jetbrains|scripteditor|claude", options: [.regularExpression, .caseInsensitive]) != nil
    }
    /// Words typed into an open file run nothing. A terminal or a chat box in
    /// the same app might, so the box has to carry the open file's name.
    static func typing(in state: ScreenState, field: Control?) -> Risk? {
        guard isTerminal(state.bundleID), !isComposer(state, field) else { return nil }
        guard state.bundleID.range(of: "vscode|vscodium|windsurf|todesktop|zed", options: [.regularExpression, .caseInsensitive]) != nil, let field, field.role == "text area" else { return .run }
        let file = String(field.label.split(separator: ",").first ?? "").trimmingCharacters(in: .whitespaces)
        guard file.count > 2, state.window.hasPrefix(file) || state.window.hasPrefix("● " + file), field.label.range(of: "\\b(terminal|shell|zsh|bash|console|chat|agent|command)\\b", options: [.regularExpression, .caseInsensitive]) == nil else { return .run }
        return nil
    }
    /// The box for a message in Claude's own app. Words in it do nothing until
    /// they're sent. Its terminal and its file editor aren't this.
    static func isComposer(_ state: ScreenState, _ field: Control?) -> Bool {
        guard state.bundleID.localizedCaseInsensitiveContains("claude"), let field, field.editable, !field.secure else { return false }
        return field.label.range(of: "^(?:prompt|message|reply|write (?:your|a) (?:prompt|message)|ask|how can i help)\\b", options: [.regularExpression, .caseInsensitive]) != nil && field.label.range(of: "terminal|shell|command|editor|file", options: [.regularExpression, .caseInsensitive]) == nil
    }
    static func isMessenger(_ id: String) -> Bool {
        id.range(of: "mobilesms|whatsapp|telegram|signal|slack|discord|teams|messenger|wechat|line|viber|skype|zoom", options: [.regularExpression, .caseInsensitive]) != nil
    }
    static func isMail(_ id: String) -> Bool {
        id.range(of: "apple\\.mail|outlook|thunderbird|spark|airmail|zoho", options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func click(_ control: Control) -> Risk? {
        if control.editable { return nil }
        if control.label.isEmpty { return .unknown }
        return named(control.label)
    }

    /// Return does whatever the focused field does, so where it goes matters.
    static func submit(in state: ScreenState, field: Control?, text: String, request: String) -> Risk? {
        // Words sent to Claude can set work going, so that always gets a question.
        if isComposer(state, field) { return .send }
        if isTerminal(state.bundleID) { return .run }
        let label = (field?.label ?? "").lowercased()
        if isFinder(label) { return nil }
        if isMessenger(state.bundleID) || isMail(state.bundleID) { return .send }
        if ScreenReader.isBrowser(state.bundleID) || isBot(state) {
            // Chatbots: fine when these are the user's own words.
            return isBot(state) && comesFrom(request, text) ? nil : .send
        }
        return nil
    }
    /// ChatGPT, Claude and the like, as an app or in a browser. A page that
    /// only mentions one of them in another app doesn't count.
    static func isBot(_ state: ScreenState) -> Bool {
        let place = state.bundleID + " " + state.appName + (ScreenReader.isBrowser(state.bundleID) ? " " + state.window : "")
        return place.range(of: "chatgpt|openai\\.chat|claude|gemini|perplexity|copilot|grok", options: [.regularExpression, .caseInsensitive]) != nil
    }
    /// “Write here …” isn't “send”. In a chat, Return sends, so it takes a word for that.
    static func wantsSending(_ request: String) -> Bool {
        request.range(of: "\\b(?:send|ask|asking|submit|post|enter|return|message|tell|text|reply|search|prompt)\\b", options: [.regularExpression, .caseInsensitive]) != nil
    }
    /// A box to look something up in. “Email address” and a street address
    /// belong to a form, and Return there sends it.
    static func isFinder(_ label: String) -> Bool {
        label.range(of: "search|\\burl\\b|address bar|(?:web|site|website|page) address|enter address|\\bfind\\b|filter|go to|look up", options: [.regularExpression, .caseInsensitive]) != nil
    }
    /// Return after typing sends a form. Fine in a search box, or when asked for.
    static func mayFinish(_ field: Control?, _ request: String) -> Bool {
        wantsSending(request) || isFinder(field?.label ?? "")
            || request.range(of: "\\b(?:go to|find|look|open|play|google|start|run|log in|sign (?:in|up)|add|save|create|rename)\\b", options: [.regularExpression, .caseInsensitive]) != nil
    }
    static func holdsBack(_ state: ScreenState, _ request: String) -> Bool { (isBot(state) || isMessenger(state.bundleID)) && !wantsSending(request) }

    static func press(_ keys: String, in state: ScreenState, request: String, field: Control? = nil) -> Risk? {
        let chord = keys.lowercased().replacingOccurrences(of: " ", with: "")
        let key = chord.split(separator: "+").last.map(String.init) ?? ""
        if ["return", "enter"].contains(key) {
            if chord.contains("shift+") && !chord.contains("cmd") { return nil }
            if chord.contains("+") { return .send }
            return submit(in: state, field: field, text: field?.value ?? "", request: request)
        }
        if key == "space", !chord.contains("+") { return .unknown }
        if ["delete", "backspace"].contains(key), chord.contains("cmd") { return .delete }
        if key == "d", chord.contains("cmd"), chord.contains("shift"), isMail(state.bundleID) { return .send }
        if key == "q", chord.contains("cmd") { return .agree }
        if key == "v", isTerminal(state.bundleID) { return .run }
        return nil
    }

    /// Whether most of the words were in the request, rather than picked up
    /// from the screen.
    static func comesFrom(_ request: String, _ text: String) -> Bool {
        let list = { (s: String) in Set(Memory_plain(s).split(separator: " ").filter { $0.count > 3 }.map(String.init)) }
        let written = list(text), asked = list(request)
        guard !written.isEmpty else { return true }
        return Double(written.intersection(asked).count) / Double(written.count) >= 0.6
    }
    private static func Memory_plain(_ s: String) -> String {
        s.lowercased().map { $0.isLetter || $0.isNumber ? $0 : " " }.reduce(into: "") { $0.append($1) }
    }
}
