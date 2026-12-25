import AppKit

/// What counts as a sign that something worked, or didn't.
enum Proof {
    /// A browser's own words for a page that didn't come.
    static func isErrorPage(_ state: ScreenState) -> Bool {
        let pattern = "^(?:failed to open page|problem loading page|server not found|privacy error)|(?:site|page) can['’]t be reached|can['’]t open (?:the|this) page|can['’]t connect to the server|unable to connect|no internet|you(?:['’]re| are) (?:offline|not connected)|took too long to respond|\\bERR_[A-Z_]+|dns_probe"
        return ([state.window] + state.lines.prefix(60)).contains { $0.count < 260 && $0.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
    }
    private static func flat(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
    /// The words of a message, somewhere in the chat.
    static func shows(_ text: String, on state: ScreenState) -> Bool { shows(text, among: state.lines) }
    static func shows(_ text: String, among lines: [String]) -> Bool {
        let wanted = String(flat(text).prefix(40))
        // Nothing but emoji leaves nothing to look for.
        return wanted.isEmpty || lines.contains { flat($0).contains(wanted) }
    }
    /// Says that something didn't happen, so it needs no correcting.
    static func admits(_ said: String) -> Bool {
        said.range(of: "\\b(?:didn|couldn|wasn|weren|isn|can|hasn|haven)['’]t\\b|\\b(?:not|nothing|failed|unable)\\b", options: [.regularExpression, .caseInsensitive]) != nil
    }
    /// Claims of things only a button does, with what its name must say.
    private static let claims: [(claim: String, button: String)] = [
        ("submitted", "submit|send|continue|finish|done|apply|book|register|sign up"), ("(?:bought|purchased|ordered|placed (?:the|your) order|clicked buy)", "buy|order|purchase|pay|checkout|place"),
        ("(?:deleted|removed)", "delete|remove|trash|bin|discard|clear"), ("(?:booked|reserved)", "book|reserve|confirm|submit"), ("(?:posted|published)", "post|publish|share|send"), ("(?:uploaded)", "upload|attach|open|choose"),
    ]
    /// The first claim that nothing pressed can account for.
    static func unearned(_ said: String, pressed: [String], did: [String]) -> String? {
        guard !admits(said) else { return nil }
        for (claim, button) in claims {
            guard let hit = said.range(of: "\\b(?:i(?:['’]ve| have)?|has been|have been|was|were|is|are|and|been|you(?:['’]ve| have)|,) (?:successfully |now )?\(claim)\\b", options: [.regularExpression, .caseInsensitive]) else { continue }
            let earned = (pressed + did).contains { $0.range(of: "\\b(?:\(button))", options: [.regularExpression, .caseInsensitive]) != nil }
            if !earned { return String(said[hit]) }
        }
        return nil
    }
    static func buys(_ text: String) -> Bool {
        text.range(of: "\\b(?:buy|purchase|pay|payment|check ?out|subscribe|place (?:an |the |your |my )?order|order (?:now|it|this|these|them)|donate|bid)\\b", options: [.regularExpression, .caseInsensitive]) != nil
    }
    /// A button whose whole name was said, and that does something by itself.
    static func isAll(_ label: String, of request: String) -> Bool {
        let said = Set(Memory.plainName(request).replacingOccurrences(of: "put", with: "add").split(separator: " ")), name = Memory.plainName(label).split(separator: " ").filter { !["to", "the", "a", "my", "in", "of"].contains($0) }
        return name.count > 2 && ["add", "turn", "save", "mark", "archive", "download"].contains(name[0]) && name.allSatisfy(said.contains)
    }
    /// “A”, “B” and “C”
    static func list(_ names: [String]) -> String {
        let quoted = names.map { "“\($0.prefix(50))”" }
        return quoted.count < 2 ? quoted.first ?? "" : quoted.dropLast().joined(separator: ", ") + " and " + quoted.last!
    }
}
