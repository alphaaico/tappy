import Foundation

/// One stretch of talking with Tappy. The model has no memory of its own: each
/// request is sent with the last few turns, and nothing else is carried over.
/// After a quiet while the turns go, and so does the engine's cache.
@MainActor
final class Conversation: ObservableObject {
    struct Turn { let date: Date, request: String, said: String }

    @Published private(set) var turns: [Turn] = []
    private(set) var id = UUID()
    private(set) var began = Date()
    /// Called when a conversation is over, to clear what the engine kept.
    var ended: () -> Void = {}
    /// Checks move this clock instead of waiting.
    var now: () -> Date = { Date() }
    private var timer: Task<Void, Never>?

    /// Minutes of quiet before a new conversation starts. 0 means only when asked.
    static var quiet: Int { UserDefaults.standard.object(forKey: "chatMinutes") as? Int ?? 10 }
    /// However busy it is, a conversation this old ends at the next pause.
    static let longest = 20.0 * 60, pause = 60.0
    /// How long the microphone stays open for a follow-up. 0 is off.
    static var testWindow: Double?
    static var window: Double { testWindow ?? UserDefaults.standard.object(forKey: "followUp") as? Double ?? 90 }

    var last: Turn? { turns.last }
    /// When this conversation will end if nothing more is said.
    var ends: Date? {
        guard let last, Self.quiet > 0 else { return nil }
        let quiet = last.date.addingTimeInterval(Double(Self.quiet) * 60)
        return min(quiet, max(began.addingTimeInterval(Self.longest), last.date.addingTimeInterval(Self.pause)))
    }

    /// Call before each request, so an old conversation never leaks into it.
    func refresh() { if let ends, now() >= ends { reset() } }

    func add(_ request: String, _ said: String) {
        if turns.isEmpty { began = now() }
        turns.append(Turn(date: now(), request: request, said: said))
        if turns.count > 12 { turns.removeFirst() }
        plan()
    }
    func reset() {
        timer?.cancel()
        guard !turns.isEmpty else { return }
        turns = []; id = UUID(); began = now()
        ended()
    }
    /// Picks up a saved conversation where it stopped.
    func resume(_ entries: [Entry], as chat: UUID) {
        reset()
        id = chat; began = now()
        turns = entries.sorted { $0.date < $1.date }.suffix(12).map { Turn(date: now(), request: $0.request, said: $0.result) }
        plan()
    }
    func plan() {
        timer?.cancel()
        guard let ends else { return }
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(1, ends.timeIntervalSince(self?.now() ?? Date()) + 0.5)))
            if !Task.isCancelled { self?.refresh() }
        }
    }

    /// What the model is told: the last four turns, and only the requests of
    /// the ones before, so a long talk never slows Tappy down.
    var forModel: String {
        let recent = turns.suffix(4), older = turns.dropLast(4)
        return ((older.isEmpty ? [] : ["Before that the user asked: " + older.map { String($0.request.prefix(80)) }.joined(separator: "; ")])
            + recent.map { "User: \($0.request.prefix(400))\nTappy: \($0.said.prefix(300))" }).joined(separator: "\n")
    }

    // MARK: What people say about the conversation itself

    static func wantsNew(_ words: String) -> Bool {
        Memory.plainName(Quick.clean(words)).range(of: "^((start|begin) )?(a )?(new|fresh) (conversation|chat|topic)$|^start (over|fresh)$|^(reset|clear|forget) (the |this |our )?(conversation|chat|context)$", options: .regularExpression) != nil
    }
    static func wantsBack(_ words: String) -> Bool {
        Memory.plainName(Quick.clean(words)).range(of: "^(continue|resume|go back to|pick up|open) (the |our |my )?(last|previous|earlier) (conversation|chat)( again)?$|^(continue|carry on) (from )?where we (left off|stopped)$|^pick up where we left off$", options: .regularExpression) != nil
    }
    static func isFiller(_ words: String) -> Bool {
        Memory.plainName(words).range(of: "^((yeah|yes|yep|yup|ya|no|nope|nah|ok|okay|hmm+|hm|mm+|mhm|uh|um|huh|ah|oh|right|sure|so|well|hello|hi|hey|alright|cool|nice|good|great|wow|really|exactly|i see|i know|the|and|but|you|it|a)( |$))+$", options: .regularExpression) != nil
    }
    /// Begins like something one asks a computer. Only decides whether the bar
    /// shows the words while they're being said.
    nonisolated static func looksLikeRequest(_ words: String) -> Bool {
        Memory.plainName(words).range(of: "^((ok|okay|and|now|then|also|no|actually|please|can you|could you|hey|tappy|happy|i need you to|i want you to) )*(open|close|quit|play|pause|stop|next|send|message|text|whatsapp|tell|reply|email|mail|write|type|dictate|draft|add|make|change|delete|remove|search|google|find|look|show|scroll|click|press|tap|go|switch|turn|set|volume|mute|fill|read|summari[sz]e|translate|copy|paste|undo|save|start|launch|ask|remember|what|when|how|who|where|why)\\b", options: .regularExpression) != nil
    }
    /// “Thanks” after an answer closes the microphone. It isn't a request.
    static func isGoodbye(_ words: String) -> Bool {
        Memory.plainName(words).range(of: "^((ok|okay|great|perfect|no|nope|alright|cool|nice)( |$))*((thanks|thank you|that s all|that is all|that s it|bye|goodbye|all good|i m done|we re done|nothing( else)?)( |$))?((so much|very much|a lot|for now|tappy|bye)( |$))*$", options: .regularExpression) != nil
    }
}
