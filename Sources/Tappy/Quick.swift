import Foundation

/// Requests with one plain meaning run at once, without asking the model.
/// The whole sentence has to match. Anything else goes to the model.
enum Quick {
    /// Spotify's “Liked Songs” is easily heard as “light songs”. Put right only
    /// in a request to play it, never in something to be written.
    static func likedSongs(_ words: String) -> String {
        words.replacingOccurrences(of: "^((?:(?:can|could) you |please )?(?:open spotify,? (?:and )?)?(?:play|shuffle|start) (?:my |the )?)(?:light|like|lied) songs?\\b", with: "$1liked songs", options: [.regularExpression, .caseInsensitive])
    }
    static func clean(_ request: String) -> String {
        var text = request.trimmingCharacters(in: .whitespacesAndNewlines)
        for pattern in ["^(hey |hi |ok |okay )?(tappy|tapi|tappi|tabby)[,. ]+", "^(?:now|and now|and|then|okay now|ok now),? (?=(?:delete|remove|trash)\\b)", "^(can|could|would|will) you (please )?", "^please ", "^i (?:need|want|would like) you to ", "[ ,]+please[.!?]?$", "[.!?]+$"] {
            text = text.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        // “Type, I’m on my way”: the comma is only a breath.
        text = text.replacingOccurrences(of: "^(type|write|dictate)[,:] ", with: "$1 ", options: [.regularExpression, .caseInsensitive])
        return text.trimmingCharacters(in: .whitespaces)
    }

    private static let shortcuts: [(String, String)] = [
        ("(open )?(a )?new tab", "cmd+t"), ("(open )?(a )?new window", "cmd+n"), ("close (this |the )?(tab|window)", "cmd+w"),
        ("reopen (the )?(last |closed )*tab", "cmd+shift+t"), ("(go to (the )?)?next tab", "ctrl+tab"), ("(go to (the )?)?(previous|last) tab", "ctrl+shift+tab"),
        ("go back|back", "cmd+["), ("go forward|forward", "cmd+]"), ("reload|refresh( the page| this page)?", "cmd+r"),
        ("copy( that| this| it)?", "cmd+c"), ("paste( that| this| it)?", "cmd+v"), ("undo( that| this| it)?", "cmd+z"), ("redo( that| it)?", "cmd+shift+z"),
        ("select (all|everything)", "cmd+a"), ("save( it| this| the file)?", "cmd+s"), ("zoom in", "cmd+="), ("zoom out", "cmd+-"), ("reset zoom|actual size", "cmd+0"),
        ("(go |make it |enter |exit )?full ?screen", "ctrl+cmd+f"), ("minimi[sz]e( this| the window| it)?", "cmd+m"), ("find on (this |the )?page", "cmd+f"),
        ("press (enter|return)|hit (enter|return)", "return"), ("press escape", "escape"), ("press tab", "tab"),
        ("take a screenshot|screenshot", "cmd+shift+3"), ("switch apps?|(go to |switch to )?the (last|previous|other) app", "cmd+tab"),
        ("(scroll |go )?(back )?to the top", "cmd+up"), ("(scroll |go )?to the (bottom|end)", "cmd+down"),
        ("(make (it|this|that|the selection) )?bold( (it|this|that|the selection))?", "cmd+b"), ("(make (it|this|that|the selection) )?italic(s|i[sz]e)?( (it|this|that|the selection))?", "cmd+i"), ("underline( (it|this|that|the selection))?", "cmd+u"),
    ]

    static func match(_ request: String, in state: ScreenState) -> Action? {
        let text = clean(request), low = text.lowercased()
        func full(_ pattern: String) -> [String]? {
            guard let regex = try? NSRegularExpression(pattern: "^(?:\(pattern))$", options: [.caseInsensitive, .dotMatchesLineSeparators]),
                  let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
            return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
        }

        if full("(stop|cancel|never ?mind|nothing|forget it)") != nil { return Action(name: "nothing") }
        // The model fills an empty note with words of its own.
        if full("(?:make|create|open|start|add)(?: me)? (?:a |an |another )?(?:(?:new|blank|empty)(?: blank| empty)? )?note(?: in (?:the )?notes?(?: app)?)?") != nil, state.bundleID != "com.microsoft.onenote.mac" { return Action(name: "note", args: ["title": "", "text": ""]) }
        // The first of these stands for a new window in a browser or Finder.
        if state.bundleID == "com.microsoft.onenote.mac", full("(?:make|create|open|start|add)(?: me)? (?:a |an )?(?:new|blank|empty)(?: blank| empty)? (?:page|note)") != nil { return Action(name: "press", args: ["keys": "cmd+n"]) }
        if !ScreenReader.isBrowser(state.bundleID), state.bundleID != "com.apple.finder", !Risk.isMail(state.bundleID), full("(?:make|create|open|start|add)(?: me)? (?:a |an )?(?:new|blank|empty)(?: blank| empty| text)? (?:file|document|doc)") != nil { return Action(name: "press", args: ["keys": "cmd+n"]) }
        for (pattern, keys) in shortcuts where full(pattern) != nil { return Action(name: "press", args: ["keys": keys]) }
        if let m = full("(?:scroll|page) (up|down)(?: a (?:bit|little))?") { return Action(name: "scroll", args: ["direction": m[1].lowercased()]) }
        if full("(a (little|bit) )?more|keep (going|scrolling)|further") != nil { return Action(name: "scroll", args: ["direction": "more"]) }
        if full("(show|label)( me)?( the)? numbers|number (the )?(buttons|everything)") != nil { return Action(name: "numbers") }
        if full("hide( the)? numbers") != nil { return Action(name: "numbers", args: ["hide": true]) }
        if let m = full("(?:(?:click|press|tap|hit|choose|select)(?: on)?(?: number)?|number) (\\d{1,3})"), let id = Int(m[1]) { return Action(name: "pick", args: ["number": id]) }
        if let m = full("(?:turn (?:the )?)?volume (up|down)|turn (?:it|the volume) (up|down)") { return Action(name: "volume", args: ["change": (m[1] + m[2]).lowercased()]) }
        if let m = full("(?:set |turn )?(?:the )?volume (?:to |at )?(\\d{1,3})(?: ?%| percent)?"), let level = Int(m[1]) { return Action(name: "volume", args: ["level": min(100, level)]) }
        if let m = full("(mute|unmute)(?: (?:the )?(?:sound|volume|mac))?") { return Action(name: "volume", args: ["change": m[1].lowercased()]) }
        if let m = full("(play|pause|resume|stop)( the)?( music| song| songs| video)?"), !(m[1].lowercased() == "stop" && m[0].split(separator: " ").count < 2) { return Action(name: "media", args: ["key": ["pause", "stop"].contains(m[1].lowercased()) ? "pause" : "play"]) }
        if full("(next|skip)( this| the)?( song| track)?") != nil { return Action(name: "media", args: ["key": "next"]) }
        if full("(previous|last) (song|track)") != nil { return Action(name: "media", args: ["key": "previous"]) }
        if full("what(?:['’]s| is) the time|what time is it") != nil { return Action(name: "done", args: ["say": "It’s \(Date().formatted(date: .omitted, time: .shortened))."]) }
        if full("what(?:['’]s| is) (?:the date|today['’]?s date)|what day is it(?: today)?") != nil { return Action(name: "done", args: ["say": "It’s \(Date().formatted(.dateTime.weekday(.wide).day().month(.wide).year()))."]) }
        if let m = full("remember (?:that )?(.{4,200})") { return Action(name: "remember", args: ["fact": m[1]]) }
        if let m = full("(?:google|search (?:google|the web|the internet|online) for) (.{2,120})") { return Action(name: "search_web", args: ["query": m[1]]) }
        // “… in the new file” says where, not what.
        if let m = full("(?:type|dictate|write) (.+?) (?:in|into|on|onto|to) (?:it|here|(?:the|this|that)(?: new| blank| empty| open)? (?:file|document|doc|note|page))"), !low.hasPrefix("write") || state.bundleID == "com.microsoft.VSCode", m[1].range(of: "^(a|an|the|some|my)\\b", options: [.regularExpression, .caseInsensitive]) == nil { return Action(name: "dictate", args: ["text": m[1]]) }
        // “Write here build the site”: the words themselves. “Write here a poem” has to be made up first.
        if let m = full("(?:write|type|put|enter|add) (?:(?:it |this |down )?(?:in |into |over |right )?here|in (?:this|the) (?:chat|box|field|message|chat box|text box))[,:]?(?: (?:to|that|saying|the words?|the text))?[,:]? (.{2,}?)"),
           m[1].range(of: "^(?:an?|some|my|something|the|\\w+ (?:poem|paragraphs?|sentences?|lines?|words))\\b|\\band (?:then|send|press|submit|open)\\b", options: [.regularExpression, .caseInsensitive]) == nil {
            return Action(name: "dictate", args: ["text": m[1].prefix(1).uppercased() + m[1].dropFirst()])
        }
        if let m = full("(?:type|dictate) (.+)"), !low.contains(" in the "), !low.contains(" into ") { return Action(name: "dictate", args: ["text": m[1]]) }

        // Deleting takes the app's own command. Clicking the thing only opens it.
        if state.selection.isEmpty, let m = full("(?:delete|remove|trash|get rid of|throw away) (?:it|this|that|(?:this|that|the)(?: current| open| selected| new)? (?:\(Trash.kinds)))(?: (?:now|for me|too|as well))?") ?? full("(?:delete|remove|trash|get rid of) (?:the |my )?(?:\(Trash.kinds)) (?:called|named|titled|about|with the (?:name|title)) (.{2,60})") ?? full("(?:delete|remove|trash|get rid of) (?:the |my )(.{2,50}) (?:\(Trash.kinds))") {
            let name = m.count > 1 ? m[1] : ""
            if Trash.target(name, in: state) != nil || name.isEmpty && Trash.button(in: state) != nil { return Action(name: "delete", args: ["name": name]) }
        }

        // Two requests in one sentence belong to the model.
        guard low.range(of: "\\b(and|then|after)\\b", options: .regularExpression) == nil else { return nil }
        if let m = full("(?:quit|close) (.{2,40})"), let app = Apps.find(m[1]) { return Action(name: "quit", args: ["app": app.name]) }
        if let m = full("minimi[sz]e (?:the |my )?(.{2,40}?)(?: app| window| application)?"), let app = Apps.find(m[1]) { return Action(name: "minimize", args: ["app": app.name]) }
        // “Open YouTube in Chrome” is the site, also when there's an app.
        let web = Web.plain(text)
        if web.named, let hit = web.text.range(of: "^(?:open|launch|start|go to|show me|bring up)(?: up)? ", options: [.regularExpression, .caseInsensitive]) {
            let name = String(web.text[hit.upperBound...]).lowercased().replacingOccurrences(of: " dot ", with: ".")
            if let site = Apps.site(name) { return Action(name: "open_url", args: ["url": site.absoluteString]) }
            if name.range(of: "^[a-z0-9.-]+\\.[a-z]{2,}(/\\S*)?$", options: .regularExpression) != nil { return Action(name: "open_url", args: ["url": name]) }
        }
        if let m = full("(?:open|launch|start|switch to|go to|show me|bring up)(?: up)? (.{2,60})") {
            if let app = Apps.find(m[1]) { return Action(name: "open_app", args: ["app": app.name]) }
            if let site = Apps.site(m[1]) { return Action(name: "open_url", args: ["url": site.absoluteString]) }
            if Apps.folder(m[1]) != nil { return Action(name: "open_item", args: ["name": m[1]]) }
            let site = m[1].lowercased().replacingOccurrences(of: " dot ", with: ".")
            if !site.contains(" "), site.range(of: "^[a-z0-9.-]+\\.[a-z]{2,}(/\\S*)?$", options: .regularExpression) != nil { return Action(name: "open_url", args: ["url": site]) }
        }
        if let m = full("(double|right)[- ]?click(?: on)?(?: the)? (.{1,60}?)(?: button| link| icon| row)?"), let one = only(m[2], state) { return Action(name: m[1].lowercased() + "_click", args: one.args) }
        // “Show me next week” wants to see it. “Show me the export button” wants to know where it is.
        if let m = full("show me(?: the)? (.{1,60}?)"), m[1].range(of: "\\b(button|link|icon|field|box|menu|switch|where|how)\\b", options: [.regularExpression, .caseInsensitive]) == nil, let one = only(m[1], state) { return one }
        if let m = full("(?:point (?:to|at|out)|where(?:['’]s| is)|show me)(?: the)? (.{1,60}?)(?: button| link| icon| field| box| menu)?"), let one = only(m[1], state, editable: true) { return Action(name: "point", args: ["id": one.int("id") ?? 0, "say": "Here it is."]) }
        if let m = full("(?:turn|switch) (on|off)(?: the| my)? (.{2,40})") ?? full("(?:turn|switch)(?: the| my)? (.{2,40}) (on|off)").map({ [$0[0], $0[2], $0[1]] }) {
            // Said as one word and written with a dash, or the other way round.
            let squeeze = { (s: String) in Memory.plainName(s).replacingOccurrences(of: " ", with: "") }
            let fits = state.controls.filter { ["checkbox", "switch"].contains($0.role) && squeeze($0.label) == squeeze(m[2]) }
            if fits.count == 1 { return Action(name: "turn", args: ["id": fits[0].id, "on": m[1].lowercased() == "on"]) }
        }
        // “Click Reports” and “submit it” work when exactly one control fits.
        if let m = full("(?:click|press|tap|hit|select|choose)(?: on)?(?: the)? (.{1,60}?)(?: button| link| tab)?") { return only(m[1], state) }
        if let m = full("(submit|send|save|continue|next)(?: it| this| that| the form| the email| the message| form| now)*") { return only(m[1], state) }
        return nil
    }

    private static func only(_ label: String, _ state: ScreenState, editable: Bool = false) -> Action? {
        let wanted = Memory.plainName(label)
        guard !wanted.isEmpty else { return nil }
        let named = state.controls.filter { editable || !$0.editable }
        let exact = named.filter { Memory.plainName($0.label) == wanted }
        let close = exact.isEmpty ? named.filter { Memory.plainName($0.label).hasPrefix(wanted + " ") && $0.label.count < wanted.count + 24 } : exact
        return close.count == 1 ? Action(name: "click", args: ["id": close[0].id]) : nil
    }
}
