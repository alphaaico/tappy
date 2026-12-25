import AVFoundation
import Speech

/// Finds “Hey Tappy” in what was heard.
enum Wake {
    /// The name as Apple's recognizer writes it, including its usual slips and
    /// the half-finished spellings it shows while someone is still talking.
    /// “Hey, happy” is left out on purpose: people really say that.
    private static let name = "\\b(?:hey|hay|hi|ok|okay)[,.!\\s]+(?:t[aeo]?p{1,5}(?:y|ie|i|ey|ee)|cha?p{2,5}(?:y|ie))\\b[,.!?;:\\s]*"
    /// From far away or next to a fan it comes out as “Taffy”, “Pappy” or even
    /// “Happy”. That only counts with a command right behind it, so “hey, happy
    /// birthday” and “hey Taffy, come here” wake nobody.
    private static let nearly = "\\b(?:hey|hay)[,.!\\s]+[tcph][a-z]{0,2}?(?:p|ff|bb)+(?:y|ie|i)(?:p+y)*[,.!?;:\\s]+(?=(?:open|type|write|send|email|message|ask|search|google|fill|click|press|scroll|start|stop|cancel|close|quit|play|pause|turn|switch|reply|draft|dictate|remember|delete|mute|launch)\\b)"

    /// Some voices come out as “Eat happy”, “It happy” or “Heat, happy”. While
    /// waiting, that counts only as the start of a sentence with a request after.
    /// Spoken softly it can be “Hey, Tati”, “K Tati” or “KTAP”.
    private static let accented = "(?:^|[.!?]\\s*)(?:(?:hey|hay|eat|heat|it|heed|hate)[,.!\\s]+(?:happy|tapp?[iy]|tabb?[iy]|tabby|tac?k(?:y|i|ie)|tat+(?:i|y|ie))|k[\\s-]*ta(?:p{0,3}|p+[iy]|t+(?:i|y|ie)))[,.!?;:\\s]+(?=(?:(?:can|could|will|would) you|please|i need you|i want you|open|type|write|send|email|message|ask|search|play|pause|close|start|show)\\b)"
    /// How it comes out for the user who recorded the voice test: “Hit happy”,
    /// “Ate happy”, “Yet happy”, “Hit App E”, “Hita P”. Only at the start of a
    /// sentence, with a pause and then a request behind it.
    private static let slurred = "(?:^|[.!?]\\s*)(?:hey|hay|he|hit|eat|ate|eight|it|heat|heed|hate|yet|get)[,.!\\s]*(?:t?happy|t?app?[iy]|a?\\s?app?[\\s-]?(?:e|p|y|ie)|a\\s?p|tapp?[iy]|tabb?[iy])[,.!?;:]+\\s*(?=(?:(?:can|could|will|would) you|please|i need you|i want you|open|type|write|right here|send|email|message|ask|search|play|pause|close|start|show|tell|draft|reply|scroll|go to|call|stop)\\b)"
    /// The name and nothing else, then silence. With no other words to go by,
    /// anything that sounds close counts: some voices come out as “Heat, happy”.
    static func isAlone(_ heard: String) -> Bool {
        let words = Memory.plainName(heard)
        guard words.range(of: "^(hey |hay |hi )(puppy|poppy|copy|coffee|kathy|patty|abby|toby)$", options: .regularExpression) == nil else { return false }
        return words.range(of: "^((hey|hay|hi|eat|heat|it|heed|hate|ok|okay) ){1,2}(t|d|h|p|ch|th|st)?[aeou]{1,2}(p|b|ff){1,2}(y|ie|i|ey|ee|ing)$|^(hey|hay) ta(k|ck)(y|i|ie)$|^((a|at|he|hit|had|head) )?t[aeo]p{1,2}(y|ie|i|ey|ee)$|^((hey )?t[aeo]p{1,2}(y|ie|i|ey|ee) ?){2,3}$", options: .regularExpression) != nil
    }
    /// “Tappy, open Notes”, without the “hey”.
    private static let bare = "(?:^|[.!?]\\s*)(?:t[ae]pp?(?:y|ie|i|ey)|tabb?[iy])[,.!?;:\\s]+(?=(?:(?:can|could|will|would) you|please|i need you|i want you|open|type|write|send|email|message|ask|search|play|pause|close|start|show|go to|stop|scroll|click|tell|reply)\\b)"

    /// Drops the name from the front of something said to Tappy, however it was heard.
    static func withoutName(_ heard: String) -> String {
        let pattern = "^\\W*(?:(?:hey|hay|hi|ok|okay|eat|heat|it|heed|hate|he|at|head)[,.!\\s]+(?:happy(?!\\s+(?:birthday|new|diwali|holi|eid|christmas|anniversary|holidays|to|with|about|that|hour))|t[aeo]?p{1,5}(?:y|ie|i|ey|ee)|tabb?(?:y|i|ie)|taffy)|tappy)\\b[,.!?;:\\s]*"
        // Woken halfway through the name, its last sound is left: “E, open Notes”.
        guard let match = heard.range(of: pattern, options: [.regularExpression, .caseInsensitive]) ?? heard.range(of: slurred, options: [.regularExpression, .caseInsensitive, .anchored])
            ?? heard.range(of: "^\\W*(?:e|ee|y)[,.]\\s+(?=[a-z])", options: [.regularExpression, .caseInsensitive]) else { return heard }
        return String(heard[match.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What follows the last “Hey Tappy”, or nil if nobody said it.
    static func command(in heard: String) -> String? {
        var end: String.Index?, from = heard.startIndex
        while let match = heard.range(of: "(?:\(name)|\(nearly)|\(accented)|\(slurred)|\(bare))", options: [.regularExpression, .caseInsensitive], range: from..<heard.endIndex) { end = match.upperBound; from = match.upperBound }
        return end.map { end in
            // Right after the name, “type I …” and “type …” lose their p.
            String(heard[end...]).trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "^tai[,\\s]*(?:bai|ai|kai|tai)\\b", with: "type I", options: [.regularExpression, .caseInsensitive])
                .replacingOccurrences(of: "^(?:tai|taip|tie|typ)\\b,?(?=\\s)", with: "type", options: [.regularExpression, .caseInsensitive])
        }
    }
    /// Worth a second look: something near the name in the first few words, or a
    /// request with nothing in front, as when the name was swallowed. Only
    /// decides whether Whisper is asked.
    static func mayBe(_ heard: String) -> Bool {
        let plain = Memory.plainName(heard)
        return plain.replacingOccurrences(of: " ", with: "").range(of: "^.{0,7}[aeiouy](?:p|b|f|tt|ck)+(?:[aeiy]|$)", options: .regularExpression) != nil || Conversation.looksLikeRequest(heard)
    }
    static func saysName(_ heard: String) -> Bool { heard.range(of: "\\btapp?(?:y|ie|i)\\b", options: [.regularExpression, .caseInsensitive]) != nil }
    static func isStop(_ words: String) -> Bool {
        Memory.plainName(words).range(of: "^(please )?(stop|cancel|never ?mind|forget it|be quiet|quiet|shut up)( it| that| now| please| tappy| listening| talking| typing)*$", options: .regularExpression) != nil
    }
    static var on: Bool { UserDefaults.standard.object(forKey: "wake") as? Bool ?? true }
}

/// Sits between the microphone and the recognizer. While Tappy waits for its
/// name, only sound that stands out from the room goes through, so a quiet room
/// costs next to nothing. Runs on the audio thread.
final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var before: [AnalyzerInput] = [], room = -50.0, hangover = 0.0
    private var open = false
    private(set) var passed = 0.0, heard = 0.0

    /// Lets everything through, once Tappy is really listening.
    func hold() { lock.withLock { open = true } }

    func filter(_ buffer: AVAudioPCMBuffer, decibels: Double) -> [AnalyzerInput] {
        lock.withLock {
            let seconds = Double(buffer.frameLength) / buffer.format.sampleRate, input = AnalyzerInput(buffer: buffer)
            heard += seconds
            if open { passed += seconds; return [input] }
            // The room's own level: quick to drop, slow to rise.
            room = decibels < room ? room * 0.7 + max(decibels, -75) * 0.3 : min(room + 1.5 * seconds, -30)
            if decibels > max(room + 7, -62) { hangover = 1.2 }
            guard hangover > 0 else {
                // Keep a moment from before, so the first sound of “hey” isn't cut.
                before.append(input)
                while Double(before.count) * seconds > 0.6 { before.removeFirst() }
                return []
            }
            hangover -= seconds
            let out = before + [input]
            before = []
            passed += seconds * Double(out.count)
            return out
        }
    }
    /// Long sessions are renewed in a quiet moment.
    var stale: Bool { lock.withLock { !open && hangover <= 0 && passed > 180 } }
}
