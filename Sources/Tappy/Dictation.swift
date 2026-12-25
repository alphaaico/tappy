import Foundation

/// Turns a stream of recognised sentences into what should be typed. It knows
/// a few spoken commands and otherwise keeps every word.
struct Dictation {
    enum Step: Equatable { case type(String), erase(Int), stop }
    private(set) var typed = ""
    private var chunks: [Int] = []

    private static let stopping = "(?:^|[\\s,.!?]+)(?:okay |ok )?(?:stop|end|finish) (?:the )?(?:dictation|dictating)[.!?]*\\s*$"

    /// Whether someone just said “stop dictation”.
    static func wantsStop(_ text: String) -> Bool { text.range(of: stopping, options: [.regularExpression, .caseInsensitive]) != nil }

    /// “start dictation”, and what to do before it, like “open Notes”.
    static func start(_ request: String) -> String? {
        let words = Quick.clean(request)
        let begin = "(?:start|begin|take)(?: a| the)? (?:dictation|dictating)|dictate|take this down|write this down"
        if words.range(of: "^(?:\(begin))$", options: [.regularExpression, .caseInsensitive]) != nil { return "" }
        guard let tail = words.range(of: ",? (?:and|then|and then) (?:\(begin))$", options: [.regularExpression, .caseInsensitive]) else { return nil }
        return String(words[..<tail.lowerBound])
    }

    mutating func hear(_ chunk: String) -> [Step] {
        var text = chunk, stop = false
        if let end = text.range(of: Self.stopping, options: [.regularExpression, .caseInsensitive]) {
            // Keep the full stop of the sentence before.
            let mark = text[end].first.map { ".!?".contains($0) ? String($0) : "" } ?? ""
            text = String(text[..<end.lowerBound]) + mark; stop = true
        }
        let plain = Memory.plainName(text)
        if ["scratch that", "delete that", "undo that"].contains(plain) {
            let last = chunks.popLast() ?? 0
            typed = String(typed.dropLast(last))
            return (last > 0 ? [.erase(last)] : []) + (stop ? [.stop] : [])
        }
        for (said, mark) in [("new paragraph", "\n\n"), ("(?:new line|next line)", "\n")] {
            // Only as a phrase of its own, so “a new line of shoes” stays as words.
            text = text.replacingOccurrences(of: "(^|[.!?,])\\s*\(said)(?:[.!?,]+\\s*|\\s*$)", with: "$1\(mark)", options: [.regularExpression, .caseInsensitive])
        }
        text = text.replacingOccurrences(of: ",\n", with: "\n")
        if typed.isEmpty || typed.last?.isWhitespace == true { text = String(text.drop { $0 == " " }) }
        else if let first = text.first, !first.isWhitespace, !",.!?;:".contains(first) { text = " " + text }
        if text.allSatisfy({ $0 == " " }) { text = "" }
        if !text.isEmpty { typed += text; chunks.append(text.count) }
        return (text.isEmpty ? [] : [.type(text)]) + (stop ? [.stop] : [])
    }
}
