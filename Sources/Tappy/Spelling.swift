import AppKit

/// Puts names and words from the dictionary right in what was heard. Only for
/// speech: what the user types is never changed.
struct Spelling {
    private var swaps: [(NSRegularExpression, String)] = []
    /// How a word sounds, and the one way to write it. Two ways means neither.
    private var sounds: [String: Set<String>] = [:]
    private var known = Set<String>()
    /// Dictionary words long enough to be found by ear, even across a word break.
    private var long: [(word: String, letters: [Character], sound: [Character])] = []
    /// Everything worth listening for.
    private(set) var words: [String] = []

    init(terms: [Term], names: [String]) {
        for term in terms where !term.word.trimmingCharacters(in: .whitespaces).isEmpty {
            let word = term.word.trimmingCharacters(in: .whitespaces)
            words.append(word)
            let letters = Self.letters(word), sound = Array(Self.sound(String(letters)))
            if letters.count > 5, sound.count > 2 { long.append((word, letters, sound)) }
            for heard in term.heard.split(whereSeparator: { ",;".contains($0) }).map({ $0.trimmingCharacters(in: .whitespaces) }) where !heard.isEmpty { swap(NSRegularExpression.escapedPattern(for: heard).replacingOccurrences(of: "\\ ", with: "\\s+").replacingOccurrences(of: " ", with: "\\s+"), word) }
        }
        for name in names where !name.trimmingCharacters(in: .whitespaces).isEmpty { words.append(name.trimmingCharacters(in: .whitespaces)) }
        for word in words {
            // “alpha ai”, “AlphaAI” and “Alpha A.I.” are all one name.
            let pieces = Self.pieces(word)
            if pieces.count > 1 || !Self.isOrdinary(word) { swap(pieces.map { piece in piece.count < 4 && piece == piece.uppercased() ? "(?:" + piece + "|" + piece.map { "\($0)\\." }.joined() + ")" : NSRegularExpression.escapedPattern(for: piece) }.joined(separator: "[\\s\\-]*"), word) }
            for part in word.split(separator: " ").map(String.init) where part.count > 3 {
                known.insert(part.lowercased())
                let key = Self.sound(part); if key.count > 1 { sounds[key, default: []].insert(part) }
            }
        }
    }
    private mutating func swap(_ pattern: String, _ word: String) {
        if let regex = try? NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}])" + pattern + "(?![\\p{L}\\p{N}])", options: .caseInsensitive) { swaps.append((regex, word)) }
    }

    /// Apps whose names no recognizer gets right every time.
    static let apps = [Term(word: "WhatsApp", heard: "what's app, what’s app, whats up app, what's happen, hearts app, vhearts app, vhats app, vats app, vhats up, vharts app, vhartz app, vhartzapp, varts app, wats app"),
                       Term(word: "ChatGPT", heard: "chat g p t, chatgft, chat gft, chat gbt, chad gpt, char gpt, chat jpt, chargy pity, chargy pt"), Term(word: "Spotify", heard: "spot if i, spotty fy")]

    func fix(_ text: String) -> String {
        guard !words.isEmpty, !text.isEmpty else { return text }
        var text = text
        for (regex, word) in swaps { text = regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: NSRegularExpression.escapedTemplate(for: word)) }
        text = byEar(text)
        // A word that isn't one, but sounds like a name we know: “Preya”.
        guard let regex = try? NSRegularExpression(pattern: "\\p{L}{4,}") else { return text }
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let range = Range(match.range, in: text) else { continue }
            let word = String(text[range])
            guard !known.contains(word.lowercased()), let ways = sounds[Self.sound(word)], ways.count == 1, let way = ways.first, abs(way.count - word.count) < 3, !Self.isOrdinary(word) else { continue }
            text.replaceSubrange(range, with: way)
        }
        return text
    }

    /// “Cuban Eats” for Kubernetes, “0 Dhar” for Zerodha. Compares each run of
    /// words with the long dictionary words, by letters and by sound.
    private func byEar(_ text: String) -> String {
        guard !long.isEmpty, let regex = try? NSRegularExpression(pattern: "[\\p{L}\\p{N}’']+") else { return text }
        let tokens = regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text) }
        // Names that are right already keep to themselves.
        var settled: [Range<String.Index>] = []
        for word in words where word.count > 3 {
            var from = text.startIndex
            while let hit = text.range(of: word, range: from..<text.endIndex) { settled.append(hit); from = hit.upperBound }
        }
        var found: [(Range<String.Index>, String, Double)] = []
        for item in long {
            let most = item.word.split(separator: " ").count + 2
            for start in tokens.indices { for end in start..<min(tokens.count, start + most) {
                let range = tokens[start].lowerBound..<tokens[end].upperBound, piece = String(text[range])
                if end > start, piece.contains(where: { ".,;:!?\n".contains($0) }) { break }
                if settled.contains(where: { $0.overlaps(range) }) { break }
                let letters = Self.letters(piece)
                guard abs(letters.count - item.letters.count) < 4, letters != item.letters else { continue }
                let sound = Array(Self.sound(String(letters))), size = Double(max(letters.count, item.letters.count))
                let spelled = 1 - Double(Self.distance(letters, item.letters)) / size, heard = 1 - Double(Self.distance(sound, item.sound)) / Double(max(sound.count, item.sound.count, 1))
                // Both have to be close. Short words have to be closer.
                let score = (spelled + heard) / 2
                guard spelled >= 0.6, heard >= 0.66, score >= (item.letters.count > 8 ? 0.7 : 0.77) else { continue }
                if start == end, Self.isOrdinary(piece) { continue }
                found.append((range, item.word, score))
            } }
        }
        var text = text, taken: [Range<String.Index>] = []
        for (range, word, _) in found.sorted(by: { $0.2 > $1.2 }) where !taken.contains(where: { $0.overlaps(range) }) { taken.append(range); _ = word }
        for (range, word, _) in found.sorted(by: { $0.0.lowerBound > $1.0.lowerBound || $0.0.lowerBound == $1.0.lowerBound && $0.2 > $1.2 }) where taken.contains(range) { taken.removeAll { $0 == range }; text.replaceSubrange(range, with: word) }
        return text
    }
    private static let digits = ["0": "zero", "1": "one", "2": "two", "3": "three", "4": "four", "5": "five", "6": "six", "7": "seven", "8": "eight", "9": "nine"]
    private static func letters(_ text: String) -> [Character] {
        Array(text.lowercased().folding(options: .diacriticInsensitive, locale: nil).split(separator: " ").map { digits[String($0)] ?? String($0) }.joined().replacingOccurrences(of: "ph", with: "f").replacingOccurrences(of: "ck", with: "k").replacingOccurrences(of: "c", with: "k").filter(\.isLetter))
    }
    private static func distance(_ a: [Character], _ b: [Character]) -> Int {
        var row = Array(0...b.count)
        for i in a.indices { var last = row[0]; row[0] = i + 1; for j in b.indices { let up = row[j + 1]; row[j + 1] = min(up + 1, row[j] + 1, last + (a[i] == b[j] ? 0 : 1)); last = up } }
        return row[b.count]
    }

    private static func pieces(_ word: String) -> [String] {
        var out: [String] = [], piece = "", last: Character?
        for c in word {
            if c == " " || c == "-" { if !piece.isEmpty { out.append(piece) }; piece = "" }
            else { if let last, last.isLowercase, c.isUppercase { out.append(piece); piece = "" }; piece.append(c) }
            last = c
        }
        if !piece.isEmpty { out.append(piece) }
        return out
    }
    /// A plain word, like “will” or “swift”, that must stay as it was said.
    static func isOrdinary(_ word: String) -> Bool {
        NSSpellChecker.shared.checkSpelling(of: word.lowercased(), startingAt: 0, language: "en", wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
    }
    /// The consonants you hear, so spelling differences drop out.
    static func sound(_ word: String) -> String {
        var s = word.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        for (a, b) in [("ph", "f"), ("qu", "kv"), ("ck", "k"), ("sh", "$"), ("ch", "$"), ("q", "k"), ("c", "k"), ("z", "s"), ("w", "v"), ("x", "ks"), ("h", "")] { s = s.replacingOccurrences(of: a, with: b) }
        var out = ""
        for (i, c) in s.enumerated() { let vowel = "aeiouy".contains(c); if vowel { if i == 0 { out.append("a") } } else if out.last != c { out.append(c) } }
        return out
    }
}

extension Memory {
    /// The dictionary, and the names under Details and People.
    var spelling: Spelling {
        let own = store.facts.filter { ["name", "company", "city"].contains($0.label.lowercased()) }.map(\.value)
        return Spelling(terms: store.terms + Spelling.apps, names: own + store.people.map(\.name))
    }
}
