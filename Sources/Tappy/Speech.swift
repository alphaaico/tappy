import AVFoundation

/// Says short things out loud: answers, questions and what went wrong. It says
/// nothing after a plain action, because the user can see that.
@MainActor
final class Speech: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = Speech()
    static let voiceID = "com.apple.ttsbundle.gryphon-neural_Simone_en-US_premium"
    /// The one the user chose, or none. A robotic one instead would be worse
    /// than text. Checks name another with “-voice”.
    static var voice: AVSpeechSynthesisVoice? { AVSpeechSynthesisVoice(identifier: UserDefaults.standard.string(forKey: "voice") ?? voiceID) }
    static var on: Bool { UserDefaults.standard.object(forKey: "speaks") as? Bool ?? true }

    /// What is being said now.
    private(set) var line = ""
    private var ended = Date.distantPast, last = ""
    /// Called when it's quiet again after finishing on its own.
    var finished: () -> Void = {}
    /// Checks collect the lines here instead of hearing them.
    var silent = false
    private(set) var log: [String] = []

    private let speaker = AVSpeechSynthesizer()
    private var guardian: Task<Void, Never>?
    override init() { super.init(); speaker.delegate = self }

    /// What the microphone may be picking up from the speaker right now, with
    /// the moment it takes the last word to be read.
    var echo: String { !line.isEmpty ? line : Date().timeIntervalSince(ended) < 1.2 ? last : "" }

    func say(_ text: String) {
        guard Self.on, !text.isEmpty else { return }
        log.append(text)
        guard !silent, let voice = Self.voice else { return }
        stop()
        line = text; last = text
        let words = AVSpeechUtterance(string: text); words.voice = voice
        Log.trace("says: \(text)")
        speaker.speak(words)
        // If macOS never says it's done, listening mustn't stay deaf.
        guardian = Task { try? await Task.sleep(for: .seconds(3 + Double(text.count) / 9)); if !Task.isCancelled { over() } }
    }
    func stop() {
        guard !line.isEmpty else { return }
        line = ""; ended = Date(); guardian?.cancel()
        speaker.stopSpeaking(at: .immediate)
    }
    private func over() {
        guard !line.isEmpty else { return }
        line = ""; ended = Date(); guardian?.cancel()
        Log.trace("said it")
        finished()
    }
    /// For checks: acts as if this was being said, or had just ended.
    func pretend(_ text: String) { if text.isEmpty { over() } else { line = text; last = text } }
    nonisolated func speechSynthesizer(_ speaker: AVSpeechSynthesizer, didFinish words: AVSpeechUtterance) {
        let text = words.speechString
        Task { @MainActor in if self.line == text { self.over() } }
    }

    /// The part of an answer worth saying, or "" to stay quiet.
    static func line(for said: String, request: String, worked: Bool) -> String {
        let first = said.components(separatedBy: "\n").first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
        let plain = String(first.replacingOccurrences(of: "https?://\\S+", with: "", options: .regularExpression).replacingOccurrences(of: "[*_`#]", with: "", options: .regularExpression)
            .unicodeScalars.filter { !($0.properties.isEmojiPresentation) }).trimmingCharacters(in: .whitespaces)
        guard plain.contains(where: \.isLetter) || plain.contains(where: \.isNumber) else { return "" }
        let asked = Operator.isQuestion(request) || request.range(of: "\\b(tell me|read (?:me|it|this|that|out)|summari[sz]e|explain|how (?:much|many|do|is))\\b", options: [.regularExpression, .caseInsensitive]) != nil
        let question = plain.hasSuffix("?")
        guard !worked || asked || question || Operator.isGivingUp(said) else { return "" }
        var parts: [String] = []
        plain.enumerateSubstrings(in: plain.startIndex..., options: .bySentences) { part, _, _, _ in if let part { parts.append(part.trimmingCharacters(in: .whitespaces)) } }
        if plain.count <= 120 { return plain }
        let one = question ? parts.last ?? plain : parts.first ?? plain
        return one.count <= 200 ? one : "It’s on your screen."
    }
}

/// Tells the user's words from Tappy's own, coming back through the microphone.
enum Echo {
    private static let numbers: Set<String> = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "twenty", "thirty", "forty", "fifty", "hundred", "thousand", "point", "percent"]
    /// Enough on their own to cut in.
    private static let cuts: Set<String> = ["stop", "no", "yes", "yeah", "wait", "cancel", "tappy", "okay"]

    /// Where the user's own words begin in what was heard, or nil when all of
    /// it is Tappy. One odd word is a misreading, two in a row are a person.
    static func start(of heard: String, over said: String) -> Int? {
        let words = heard.split(separator: " ").map { Memory.plainName(String($0)).replacingOccurrences(of: " ", with: "") }, isOwn = own(said)
        var begin = words.count
        while begin > 0, !isOwn(words[begin - 1]) { begin -= 1 }
        let mine = words[begin...].filter { !$0.isEmpty }
        if mine.count >= 2 || mine.count == 1 && cuts.contains(mine[0]) { return begin }
        return nil
    }
    static func isOnly(_ heard: String, _ said: String) -> Bool {
        let words = heard.split(separator: " ").map { Memory.plainName(String($0)).replacingOccurrences(of: " ", with: "") }, isOwn = own(said)
        return words.allSatisfy(isOwn)
    }
    private static func own(_ said: String) -> (String) -> Bool {
        let own = Memory.plainName(said).split(separator: " ").map(String.init), joined = own.joined()
        let digits = said.contains(where: \.isNumber)
        return { word in
            if word.isEmpty { return true }
            if cuts.contains(word) { return own.contains(word) }
            if own.contains(word) || word.count > 3 && joined.contains(word) { return true }
            if digits, numbers.contains(word) || word.contains(where: \.isNumber) { return true }
            return word.count > 3 && own.contains { $0.count > 3 && ($0.prefix(3) == word.prefix(3) || $0.suffix(4) == word.suffix(4)) }
        }
    }
}
