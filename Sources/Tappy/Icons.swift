import Foundation

/// People name a button by its picture, apps by what it does. “The paperclip”
/// is “Share media” in WhatsApp and “Attach” elsewhere.
enum Icons {
    /// What each picture usually means, the likeliest first.
    static let meanings: [(picture: String, names: [String])] = [
        ("magnifying glass|search icon|lens", ["search", "find"]),
        ("gear|cog|cogwheel", ["settings", "preferences", "options"]),
        ("paper ?clip", ["attach", "attachment", "share media", "add file", "add files", "upload"]),
        ("plus(?: sign| icon| button)?", ["add", "attach", "share media", "new", "create", "insert"]),
        ("smiley|smiling face|emoji", ["emoji", "emojis", "sticker", "reactions"]),
        ("microphone|mic", ["voice message", "dictate", "dictation", "record", "microphone", "voice", "mute"]),
        ("video camera|camera", ["camera", "take photo", "video call", "video", "photo"]),
        ("phone|telephone|handset", ["voice call", "audio call", "call", "phone"]),
        ("star", ["starred", "star", "favourites", "favorites", "favourite", "favorite", "bookmark"]),
        ("heart", ["like", "liked", "save", "saved", "favourite", "favorite", "liked songs"]),
        ("bell", ["notifications", "notification", "alerts", "what s new"]),
        ("trash ?can|trash|bin|dustbin", ["delete", "trash", "remove", "bin"]),
        ("three dots|three lines|hamburger|ellipsis", ["more", "more options", "menu", "options"]),
        ("pencil|pen", ["edit", "compose", "new chat", "new message", "new note", "rename", "write"]),
        ("printer", ["print"]), ("floppy disk|disk", ["save"]),
        ("house|home icon", ["home"]), ("funnel", ["filter"]), ("padlock|lock", ["lock", "privacy"]),
        ("speaker|loudspeaker", ["volume", "mute", "unmute", "sound"]),
        ("question mark", ["help"]), ("shopping (?:cart|bag|basket)|trolley", ["cart", "basket", "bag"]),
        ("person|head|silhouette|face", ["profile", "account"]), ("paper (?:air)?plane", ["send"]),
        ("cross|x icon", ["close", "dismiss", "clear"]), ("tick|check ?mark", ["done", "confirm", "mark as done"]),
        ("two arrows|crossed arrows|shuffle", ["shuffle"]), ("full ?screen", ["full screen", "enter full screen"]),
    ]
    /// Only when the picture itself is what's named: “click the star icon”, not
    /// “play Star Wars” or “call the phone company”.
    static func names(in words: String) -> [String]? {
        let said = Memory.plainName(words)
        for (picture, names) in meanings {
            let sure = "\\b(?:\(picture))\\b(?: shaped)? (?:icon|symbol|sign|button|logo|picture)\\b|\\b(?:icon|symbol|button) (?:of|with|that looks like|like) (?:a |an |the )?(?:\(picture))\\b"
            let press = "^(?:(?:please|now|then|and|can you|could you) )*(?:click|press|tap|hit|push|choose|pick|select)(?: on)? (?:the |that |this )?(?:\(picture))(?: (?:at|in|on|next to|near|beside|up|down)\\b.*)?$"
            if said.range(of: sure, options: .regularExpression) != nil || said.range(of: press, options: .regularExpression) != nil { return names }
        }
        return nil
    }
    /// “The rocket icon” → “rocket”.
    static func thing(in words: String) -> String? {
        let said = Memory.plainName(words)
        guard let hit = said.range(of: "(?<=\\b(?:the|a|an|that|this) )(?:[a-z]+ ){1,3}(?=(?:icon|symbol|sign|logo)\\b)", options: .regularExpression) else { return nil }
        let thing = said[hit].trimmingCharacters(in: .whitespaces)
        // A colour, a shape or a place says nothing about what it shows.
        return thing.split(separator: " ").allSatisfy { ["red", "green", "blue", "yellow", "orange", "purple", "pink", "black", "white", "grey", "gray", "round", "square", "big", "small", "little", "first", "second", "last", "top", "bottom", "left", "right", "app", "other"].contains(String($0)) } ? nil : thing
    }
    /// The control that does what the picture stands for.
    static func find(_ words: String, in controls: [Control]) -> Control? {
        guard let names = names(in: words) else { return nil }
        let buttons = controls.filter { !$0.label.isEmpty && $0.role != "row" }
        let plain = buttons.map { " " + Memory.plainName($0.label) + " " }
        for name in names {
            // Its whole name, how it begins, or a short name with it inside. A
            // chat called “New phone” is none of these for long.
            for fits in [{ $0 == " \(name) " }, { $0.hasPrefix(" \(name) ") && $0.count < name.count + 30 }, { $0.contains(" \(name) ") && $0.split(separator: " ").count < 9 }] as [(String) -> Bool] {
                let hits = zip(buttons, plain).filter { fits($1) && ($0.frame.height <= 60 || $0.editable) }.map(\.0)
                if let small = hits.first(where: { $0.role == "button" && $0.frame.width <= 60 }) ?? hits.first { return small }
            }
        }
        return nil
    }
}
