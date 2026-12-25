import AppKit
import AVFoundation

struct Approval: Identifiable {
    let id = UUID()
    let risk: Risk
    let title: String
    let detail: String
}

/// Carries out a request: look at the screen, choose a step, check that it's
/// safe, do it, look again.
@MainActor
final class Operator: ObservableObject {
    enum Mode: Equatable { case idle, listening, working(String), asking, answer(String, Bool) }
    static let shared = Operator()

    @Published private(set) var mode: Mode = .idle
    @Published private(set) var approval: Approval?
    @Published private(set) var request = ""
    /// Words said without the name, while it's decided whether they're for
    /// Tappy, and for a moment after if they weren't.
    @Published private(set) var aside: (words: String, skipped: Bool)?
    /// What the bar says: the user's own words first, then what happens with them.
    var shown: (words: String, note: String) {
        if mode == .asking { return ("", "") }
        if voice.listening, !voice.words.isEmpty { return (voice.words + (voice.expectsMore ? " …" : ""), "") }
        if voice.transcribing { return (voice.words, "Transcribing") }
        if case .working(let note) = mode { return (request, note) }
        if voice.listening, !followingUp || voice.held { return ("", dictating ? "Dictating. Say “stop dictation” to finish" : "Listening") }
        if let aside, mode == .idle { return (aside.words, aside.skipped ? "Not for me? Then ignore this. If it was, say “Hey Tappy” first" : "One moment") }
        return ("", "")
    }
    private func judge(_ words: String, _ work: @escaping () async -> Void) {
        aside = (words, false)
        task = Task { await work(); if aside?.skipped == false { aside = nil } }
    }
    private func skip(_ words: String) async {
        ignored += 1; aside = (words, true)
        Task { try? await Task.sleep(for: .seconds(5)); if aside?.words == words { aside = nil } }
        await keepListening()
    }
    /// True while spoken words go straight onto the page.
    @Published private(set) var dictating = false
    let voice = Voice()
    private let engine = Engine.shared, memory = Memory.shared
    private var task: Task<Void, Never>?
    private var answerApproval: ((Bool) -> Void)?
    let talk = Conversation()
    /// The microphone is open for a follow-up, and no name is needed.
    @Published var followingUp = false
    private var spoken = false
    private var lastScroll = (date: Date.distantPast, way: "down")
    private var numbered: [Control] = []
    /// What has been typed for this request, and where.
    private var written: [(AXUIElement, String)] = []
    /// Whether the request may ask for more than one thing.
    private var isCompound: Bool { Self.isCompound(request) }
    private static func isCompound(_ words: String) -> Bool { words.range(of: "\\b(and|then|also|after)\\b", options: [.regularExpression, .caseInsensitive]) != nil }
    /// A name that was looked for and not found.
    private var sought: String?
    /// Who the last message was for, so “send her another” works.
    private var lastPerson: String?
    /// A message that still lacks its words, or its person.
    private struct Half {
        var to: String, text: String, options: [String], since = Date()
        /// The name as it was said, when nobody fitted it.
        var asked = ""
        /// The email request that waits for this answer.
        var mail: String?
    }
    /// Whether to remember a name the user just explained. Nothing is saved
    /// without a yes.
    private struct Offer { let asked: String, chosen: String, address: String, since = Date() }
    private var offer: Offer?
    /// The last message, for “no, I meant Sam”.
    private var lastErrand: (job: Errand, at: Date)?
    /// The same, but only if nothing else was asked in between.
    private var justSent: (job: Errand, at: Date)?
    private var lastMail: (words: String, at: Date)?, justMailed: (words: String, at: Date)?
    /// The question just answered would only make the model ask it again.
    private var clarified = false
    /// The address this request's email goes to, once that's been settled.
    private var pinned: String?
    private var half: Half?
    /// What Tappy left unsent in a chat box, which it may replace.
    private var leftover = ""
    /// For checks with real contacts: finds the chat and goes no further.
    var onlyFinding = false
    static let notAMessage = "That wasn’t understood as a message."
    private(set) var foundName = ""
    /// For trying real apps: says what it would do, and does none of it.
    var wouldDo: ((Action, Control?) -> Void)?
    /// Switches already pressed for this request.
    private var flipped: [AXUIElement] = []
    /// The app the user was in. Tappy's own windows never count.
    private(set) var target: NSRunningApplication?
    func follow(_ app: NSRunningApplication) { target = app }
    /// Lets the test window stand in for another app.
    var fixture: NSRunningApplication?
    var willAct: () -> Void = {}

    var busy: Bool { if case .working = mode { return true }; return mode == .asking }

    init() {
        voice.freed = { [weak self] in self?.rearm() }
        voice.carry = { [weak self] in self?.goesOn($0) ?? false }
        voice.echo = { Speech.shared.echo }
        voice.cutIn = { Speech.shared.stop() }
        Speech.shared.finished = { [weak self] in Task { try? await Task.sleep(for: .milliseconds(300)); self?.voice.forgetEcho() } }
        voice.isUrgent = { [weak self] in self?.isUrgent($0) ?? false }
        // An app nobody has heard of was probably misheard.
        voice.looksWrong = { Apps.asked($0).map { !Apps.isKnown($0) } ?? false }
        voice.isWhole = { [weak self] in await self?.isWhole($0) ?? nil }
        // Waiting for the name must never quietly stop working.
        Task { [weak self] in
            while true {
                try? await Task.sleep(for: .seconds(3))
                guard let self else { return }
                if !self.voice.revive() { self.standBy() }
            }
        }
        talk.ended = { [weak self] in
            self?.numbered = []; self?.lastScroll = (.distantPast, "down"); self?.lastPerson = nil; self?.half = nil; self?.offer = nil; self?.lastErrand = nil; self?.lastMail = nil
            Task { await Engine.shared.clearCache() }
        }
        track(NSWorkspace.shared.frontmostApplication)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.track(app) }
        }
    }
    private func track(_ app: NSRunningApplication?) {
        if let app, app.processIdentifier != getpid() { target = app }
    }
    private var front: NSRunningApplication? { fixture ?? target }

    // MARK: Starting and stopping

    func listen(held: Bool = false) {
        Log.trace("asked to listen by the shortcut or a button")
        Speech.shared.stop()
        // Holding the shortcut during a follow-up simply keeps it open.
        if followingUp, voice.listening { voice.held = held; return }
        if voice.listening { return }
        let approving = mode == .asking
        if busy && !approving { return }
        if !approving { mode = .listening; look() }
        voice.held = held
        // Warm the model up while the user is still talking.
        Task { try? await engine.wake() }
        let hints = listenFor()
        Task {
            do {
                try await voice.start(hints: hints) { [weak self] words in
                    guard let self else { return }
                    let words = Wake.withoutName(words)
                    if approving { self.answerByVoice(words) }
                    else if words.isEmpty || self.isFiller(words) { self.mode = .idle }
                    else { self.run(words, spoken: true) }
                }
            } catch { mode = .answer(error.localizedDescription, false) }
        }
    }

    // MARK: “Hey Tappy”

    /// False while the screen is locked, when nobody at the Mac is asking.
    var mayWait = true { didSet { mayWait ? standBy() : lockUp() } }
    private var again: Task<Void, Never>?

    /// Whoever unlocks the Mac next starts a conversation of their own.
    private func lockUp() {
        if voice.standby || followingUp { voice.cancel() }
        followingUp = false
        if !busy { talk.reset(); if case .answer = mode { mode = .idle } }
    }

    /// Names and words to expect, the user's own first. Also loads their spelling.
    private func listenFor(apps: Bool = true) -> [String] {
        let spelling = memory.spelling
        voice.spelling = spelling
        return ["Tappy"] + spelling.words + (apps ? ["WhatsApp", "ChatGPT", "Claude", "Gemini", "Perplexity", "Gmail"] + Apps.all.map(\.name) : [])
    }
    /// The dictionary word being taught by voice right now, and what came of it.
    @Published private(set) var teaching: UUID?
    @Published var taught = ""
    /// Notes how the user's own voice comes out, so it can be put right later.
    func teach(_ id: UUID) {
        if teaching != nil { voice.cancel(); teaching = nil; return }
        guard !busy, let word = memory.store.terms.first(where: { $0.id == id })?.word, !word.isEmpty else { return }
        dismiss(); taught = ""; teaching = id; voice.spelling = nil
        Task {
            do {
                try await voice.start(hints: [], patience: 6) { [weak self] heard in
                    guard let self, self.teaching == id else { return }
                    self.teaching = nil; self.learn(heard, for: id)
                }
            } catch { teaching = nil; taught = error.localizedDescription }
        }
    }
    func learn(_ heard: String, for id: UUID) {
        guard let place = memory.store.terms.firstIndex(where: { $0.id == id }) else { return }
        let term = memory.store.terms[place], heard = heard.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).replacingOccurrences(of: ",", with: "")
        if heard.isEmpty { taught = "Nothing was heard. Try again." }
        else if memory.spelling.fix(heard) == term.word { taught = "“\(term.word)” already comes out right." }
        else if !heard.contains(" "), Spelling.isOrdinary(heard) { taught = "It sounded like “\(heard)”, a common word, so it wasn’t added. Try saying the full name." }
        else { memory.store.terms[place].heard = term.heard.isEmpty ? heard : term.heard + ", " + heard; taught = "Heard “\(heard)”. From now on that becomes “\(term.word)”." }
    }

    /// Words put in the bar to look over before sending.
    @Published var draft = ""

    /// Starts waiting for the name, if the user wants that and may be heard.
    func standBy() {
        again?.cancel()
        guard Wake.on, mayWait, !voice.listening, !voice.standby, voice.source != nil || AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }
        let hints = listenFor()
        Task {
            do { try await voice.wait(hints: hints, woken: { [weak self] in self?.woken() ?? false }, done: { [weak self] in self?.called($0) }) }
            catch { Log.write("waiting for the name: \(error.localizedDescription)") }
        }
    }
    func wakeChanged() { Wake.on ? standBy() : voice.standby ? voice.cancel() : () }
    private func rearm() {
        again?.cancel()
        // A short rest, so a missing microphone doesn't turn into a busy loop.
        again = Task { try? await Task.sleep(for: .milliseconds(400)); if !Task.isCancelled { standBy(); try? await Task.sleep(for: .seconds(8)); if !Task.isCancelled { standBy() } } }
    }
    // MARK: Hearing the whole request

    /// Asked while someone pauses. Answers and orders with one plain meaning
    /// are whole. For the rest the model reads what was said so far.
    func isWhole(_ heard: String) async -> Bool? {
        guard mode != .asking, teaching == nil else { return true }
        let words = Wake.withoutName(carried.isEmpty ? heard : Self.join(carried, heard))
        if words.isEmpty || isFiller(words) || Wake.isStop(words) || Conversation.isGoodbye(words) || Quick.match(words, in: ScreenState()) != nil { return true }
        if let job = Errand.read(words, here: true) { return !job.text.isEmpty && !Voice.isUnfinished(words) }
        if Voice.isUnfinished(words) { return false }
        let began = Date()
        let whole = await engine.isFinished(words, after: talk.last.map { "\($0.request.prefix(200))\nTappy: \($0.said.prefix(160))" } ?? "")
        Log.trace(String(format: "whole? \(whole.map { $0 ? "yes" : "no" } ?? "can’t tell") in %.2f s: \(words)", Date().timeIntervalSince(began)))
        return whole
    }

    // MARK: Going on after a pause

    /// The request just heard, while nothing has been done about it yet.
    private var fresh: (words: String, since: Date)?
    private var carried = ""
    /// Someone stopped for breath and goes on. What was begun is dropped, and
    /// both halves become one request.
    private func goesOn(_ words: String) -> Bool {
        guard let first = fresh, busy, mode != .asking, Wake.command(in: words) == nil, words.split(separator: " ").count > 1, !Conversation.isFiller(words) else { return false }
        // Right away it's nearly always the same person going on. Later it has
        // to sound like it, or talk in the room would stop a job.
        guard acted.isEmpty && Date().timeIntervalSince(first.since) < 4 || Self.continues(words) || words.split(separator: " ").count > 2 && Conversation.looksLikeRequest(words) else { return false }
        fresh = nil; carried = first.words
        // Something half written would be left behind, so that step may finish.
        // Nothing after it starts, and nothing is sent.
        if isWriting { holding = true } else { task?.cancel() }
        mode = .listening
        return true
    }
    /// Begins the way the second half of a sentence does.
    static func continues(_ words: String) -> Bool {
        words.range(of: "^\\W*(and|also|then|plus|saying|say that|with|asking|including|after that|actually|no wait|sorry,? i me[ae]nt?|i me[ae]nt?|make sure|but don['’]?t|don['’]?t)\\b", options: [.regularExpression, .caseInsensitive]) != nil
    }
    /// What has been done for the request in hand. Kept when it grows.
    private var acted: [String] = []
    private var isWriting = false, holding = false
    private func heldUp() throws { try Task.checkCancellation(); if holding { throw CancellationError() } }

    /// What was on screen as the user began to talk.
    private var glimpse: Task<Glimpse?, Never>?
    private func look() {
        let app = front
        glimpse?.cancel(); glimpse = Task { await Glimpse.take(app) }
    }
    /// The email in front. What was seen when the user began to talk is used
    /// if it's still the same one.
    private func openEmail() async -> Glimpse? {
        let app = front, early = await glimpse?.value
        glimpse = nil
        guard let now = await Glimpse.take(app, picture: false) else { return nil }
        if let early, early.shot != nil, early.bundle == now.bundle, early.window == now.window, early.text == now.text, early.frame == now.frame { return early }
        return await Glimpse.take(app)
    }

    /// Writing is its own step, with the whole email in view and nothing else
    /// to decide.
    private func compose(_ words: String, _ email: Glimpse) async -> String? {
        mode = .working("Writing")
        let facts = memory.store.facts.filter { !$0.value.isEmpty && !$0.label.isEmpty }.map { "\($0.label): \($0.value)" }.joined(separator: "\n") + "\nToday: \(Date().formatted(date: .complete, time: .omitted)). \(Memory.week())"
        let pictures = await email.pictureText()
        Log.trace("writing: \(email.text.count) characters of email, \(pictures.count) from pictures")
        guard var text = await engine.write(Reply.question(email, pictures, words, facts)), !text.isEmpty else { return nil }
        let known = email.text + pictures + words + facts, wrong = Reply.invented(text, from: known)
        if !wrong.isEmpty, let again = await engine.write(Reply.question(email, pictures, words, facts, "Your last try said \(wrong.joined(separator: ", ")), which is nowhere in the email. Copy exactly, or leave it out.")), !again.isEmpty, Reply.invented(again, from: known).count < wrong.count { text = again }
        return text
    }

    /// What Tappy wrote last, so “make it shorter” knows what “it” is.
    private var lastDraft = ""
    /// Changes the last draft in place, if it's still there as it was written.
    private func revise(_ words: String, _ state: ScreenState) async throws -> String? {
        guard lastDraft.count > 15, Reply.isChange(words), state.selection.isEmpty, let app = state.app,
              let box = state.controls.last(where: { $0.role == "text area" && !$0.secure && $0.value.contains(lastDraft) }) else { return nil }
        mode = .working("Writing")
        guard let text = await engine.change(lastDraft, words), !text.isEmpty else { return nil }
        guard Glimpse.flat(text) != Glimpse.flat(lastDraft) else { return nil }
        try heldUp()
        // Changed by hand meanwhile: that must not be lost.
        guard AX.string(box.element, kAXValueAttribute) == box.value else { throw Problem("the text changed while I was writing, so I left it alone") }
        isWriting = true; defer { isWriting = false }
        _ = try await Hands.write(box.value.replacingOccurrences(of: lastDraft, with: text), into: box, replacing: true, in: app, softReturn: false)
        await Hands.pause(150)
        guard Hands.holds(box, text) else { return "I couldn’t confirm the change. Here is the new text:\n\n\(text)" }
        lastDraft = text; acted.append("changed the draft: \(words)")
        return "Changed. It isn’t sent."
    }

    private static func replyButton(_ state: ScreenState) -> Control? {
        state.controls.first { !$0.editable && ["reply", "reply to sender"].contains(Memory.plainName($0.label)) }
    }

    /// Opens the reply and writes it there. Never sends.
    private func reply(_ words: String, _ open: ScreenState, _ given: String = "") async throws -> Outcome? {
        guard let app = open.app, Risk.isMail(open.bundleID) || ScreenReader.isBrowser(open.bundleID),
              Self.replyButton(open) != nil else { return nil }
        let email = await openEmail()
        // Someone else's email is open, so the right one has to be found first.
        if let email, given.isEmpty, let name = Reply.read(words), !name.isEmpty, !Glimpse.flat(email.text).contains(Glimpse.flat(name)) { return nil }
        var text = given
        if let email, email.text.count > 20, let written = await compose(words, email) { text = written }
        guard !text.isEmpty else { return nil }
        try heldUp()
        // Writing took a few seconds. The same email has to be open still.
        guard let button = Self.replyButton(await ScreenReader.read(app)) else { throw Problem("the email was closed while I was writing. Open it and ask again") }
        if let email, let now = await Glimpse.take(app, picture: false), now.text != email.text, !Glimpse.flat(now.text).contains(Glimpse.flat(String(email.text.prefix(300)))) { throw Problem("another email was opened while I was writing, so nothing was written") }
        try await Hands.press(button, in: app)
        await Hands.pause(500)
        let draft = await ScreenReader.settled({ app }, atMost: 4)
        let boxes = draft.controls.filter { $0.editable && !$0.secure && $0.label.range(of: "^(to|cc|bcc|from|subject)\\b|search|address", options: [.regularExpression, .caseInsensitive]) == nil }
        let landed: Bool
        if let box = boxes.filter({ $0.role == "text area" }).last ?? boxes.last {
            Log.trace("reply: \(text)")
            _ = try await Hands.write(text + "\n", into: box, replacing: false, in: app, softReturn: false)
            await Hands.pause(150)
            landed = Hands.holds(box, text)
        } else if let focus = ScreenReader.focused(in: app), AX.string(focus, kAXRoleAttribute) == "AXWebArea" || Hands.editableFocus(in: app) {
            // Mail's own editor is a small web page with the cursor in it.
            try await Hands.type(text + "\n", in: app)
            await Hands.pause(300)
            landed = Glimpse.flat(await Glimpse.take(app, picture: false)?.text ?? "").contains(Glimpse.flat(text))
        } else { landed = false }
        guard landed else { return Outcome(note: "the reply's text box couldn't be checked", said: "The reply opened, but I couldn’t confirm the text is in it. Here it is:\n\n\(text)", final: true) }
        lastDraft = text
        return Outcome(note: "The reply is written but NOT sent. Only if the request clearly says to send it now, click Send. Otherwise choose done.", said: "Your reply is written. Check it, then say “send it”.")
    }

    private func isUrgent(_ words: String) -> Bool { Wake.isStop(words) || mode == .asking && Self.isAnswer(Wake.withoutName(words)) }

    /// “Write here …” sounds just like “right here …”. An order can't begin with
    /// the second one, so at the start it's always the first.
    /// “Open Notes and write. Call the plumber”: a breath before the words,
    /// not the end of a sentence.
    static func joined(_ words: String) -> String {
        ["write", "type", "say"].reduce(words) { $0.replacingOccurrences(of: "\\b(and|then) \($1)[.,:…]+ +(?=\\S)", with: "$1 \($1) ", options: [.regularExpression, .caseInsensitive]) }
    }
    static func asOrder(_ words: String) -> String {
        joined(Apps.claude(Apps.spelled(words))).replacingOccurrences(of: "^(\\W*(?:(?:can|could) you |please |and |then |now |okay,? |ok,? )*)(?:right|rite)(?=,? (?:here|down|in|on|a|an|the|this|that|to|my|me|some|about|hello)\\b)(?! (?:here|now|away|there)[?!.]*$)(?! (?:on|in) (?:time|front)\\b)", with: "$1write", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "^write", with: "Write", options: .regularExpression)
            // “ask ChatGPT to …” runs together.
            .replacingOccurrences(of: "^asked(?= \\S+(?: \\S+)? (?:to|for|about|what|how|why|if)\\b)", with: "ask", options: [.regularExpression, .caseInsensitive])
    }
    /// Leaves out “um” and words said twice by accident.
    static func tidy(_ words: String) -> String {
        words.replacingOccurrences(of: "(?:^|(?<=\\s))(?:um+|uh+|erm+|uhm+|hmm+)\\b[,.]?\\s*", with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "\\b(the|a|an|to|and|i|my|in|on|of|for|is|it)\\s+\\1\\b", with: "$1", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Shows the bar, the moment the name is heard.
    var awoke: (() -> Void)?
    private func woken() -> Bool {
        Speech.shared.stop()
        if !busy { mode = .listening }
        awoke?()
        if !busy { look() }
        if fixture == nil { NSSound(named: "Pop")?.play() }
        Task { try? await engine.wake() }
        Task { await Whisper.shared.prepare() }
        return true
    }
    /// The request that came with the name.
    func called(_ heard: String) {
        var words = heard
        if !carried.isEmpty {
            words = Self.join(carried, heard); carried = ""
            // The step that was allowed to finish comes first.
            let before = task, already = acted
            holding = true; mode = .working("Thinking")
            task = Task {
                await before?.value
                if Task.isCancelled { return }
                holding = false; mode = .idle
                run(words, spoken: true, after: acted.count > already.count ? acted : already)
            }
            return
        }
        if words.isEmpty || mode != .asking && isFiller(words) { if mode == .listening { mode = .idle }; return }
        if Wake.isStop(words) {
            // “Stop” ends the job, not the conversation.
            let talking = busy
            stop(); if talking { spoken = true; waitForMore() }
            return
        }
        if mode == .asking {
            if Self.isAnswer(words) { answerByVoice(words); return }
            // An unclear yes is not a yes. The question stays up.
            if words.range(of: "^\\W*(yes|yeah|yep|ok|okay|sure)\\b", options: [.regularExpression, .caseInsensitive]) != nil { return }
        }
        // “Hey Tappy, no, open Mail instead” replaces what it was doing.
        if busy { interrupt() }
        run(words, spoken: true)
    }
    private static func isAnswer(_ words: String) -> Bool {
        Memory.plainName(words).range(of: "^(yes|yeah|yep|ok|okay|sure|send|send it|allow|go ahead|do it|no|nope|don t|do not|not now)( please| thanks)?$", options: .regularExpression) != nil
    }

    @discardableResult private func answerByVoice(_ words: String) -> Bool {
        guard let approval else { return true }
        let said = Memory.plainName(words)
        if said.range(of: "^(no|nope|don t|do not|stop|cancel|not now)\\b", options: .regularExpression) != nil { decide(false); return true }
        else if !approval.risk.needsHand, said.range(of: "^(yes|yeah|yep|ok|okay|sure|send|send it|allow|go ahead|do it)( please)?$", options: .regularExpression) != nil { decide(true); return true }
        return false
    }

    /// What a request would lead to, without doing any of it. For the voice test.
    func wouldDo(_ heard: String, named: Bool) async -> String {
        let words = Quick.likedSongs(Mail.spoken(Self.tidy(heard)))
        if words.isEmpty { return "nothing" }
        if !named, !(await engine.isForTappy(words, after: "open Notes\nTappy: Notes is open.")) { return "leaves it alone" }
        if let job = Errand.read(words, here: false) { return "message to \(job.to): \(job.text)" }
        var state = ScreenState(); state.appName = "Notes"; state.bundleID = "com.apple.Notes"; state.window = "Notes"
        if let action = Quick.match(words, in: state) { return action.summary }
        if Reply.read(words) != nil { return "writes a reply" }
        let list = await jobs(in: words)
        if list.count > 1 { return "jobs: " + list.joined(separator: " | ") }
        guard let reply = try? await engine.decide(user: prompt(words, state, []), image: nil, hasControls: false), let action = Action(json: reply) else { return "can’t tell" }
        return action.summary
    }
    /// Shows a state for the design pictures.
    func preview(_ mode: Mode, _ approval: Approval?, _ request: String = "") { self.request = request; self.mode = mode; self.approval = approval }

    /// For the test Mac: a clean start, follow-ups, and what each step was.
    func forget() { talk.reset(); trail = []; mode = .idle; half = nil; tabChoice = nil; lastPerson = nil; leftover = ""; lastDraft = ""; offer = nil; lastErrand = nil; lastMail = nil }
    func keep(_ words: String, _ said: String) { remember(words, said) }
    func clearTrail() { trail = [] }
    private(set) var trail: [String] = [] { didSet { times = trail.isEmpty ? [] : times + [Date()] } }
    private(set) var times: [Date] = []

    func decide(_ allow: Bool) { answerApproval?(allow) }

    func stop() {
        Pointer.hide()
        Speech.shared.stop()
        fresh = nil; carried = ""; holding = false; isWriting = false; 
        voice.cancel(); followingUp = false; until = .distantPast
        task?.cancel(); task = nil
        answerApproval?(false)
        approval = nil
        mode = .idle
    }
    /// Stops for a new request, and lets the model know what was cut short.
    func interrupt() {
        let unfinished = request
        stop()
        if !unfinished.isEmpty { remember(unfinished, "Interrupted by the user before it was finished.") }
    }
    /// The user started typing while Tappy was typing.
    func giveWay() {
        interrupt()
        mode = .answer("You started typing, so I stopped.", false)
    }
    static func join(_ first: String, _ rest: String) -> String {
        guard !rest.isEmpty else { return first }
        let head = first.replacingOccurrences(of: "[.!?…,]+\\s*$", with: "", options: .regularExpression)
        // The second half got a capital only because it was heard on its own.
        let word = rest.split(separator: " ").first.map(String.init) ?? "", small = ["And", "Then", "Saying", "That", "To", "With", "For", "In", "On", "About", "But", "So", "Asking", "Because", "From", "At", "Or"].contains(word)
        return head + " " + (small ? rest.prefix(1).lowercased() + rest.dropFirst() : rest)
    }
    private func remember(_ words: String, _ said: String) {
        talk.add(words, said)
    }

    /// Makes sure there's a cursor. One obvious place to write is as good as one.
    private func findPage(in app: NSRunningApplication, _ state: ScreenState) async throws {
        if Hands.editableFocus(in: app) || Quiet.isCanvas(app) { return }
        let pages = state.controls.filter { $0.role == "text area" && !$0.secure }, boxes = state.controls.filter { $0.editable && !$0.secure }
        guard let page = pages.count == 1 ? pages[0] : boxes.count == 1 ? boxes[0] : nil else { throw Problem("Click where the words should go, then ask again.") }
        try await Hands.focus(page, in: app)
    }

    // MARK: Dictation

    /// Types what the user says, sentence by sentence, until they say “stop
    /// dictation”, press the shortcut or press Esc.
    /// Sentences the test Mac "says" in place of the microphone.
    var testing: [String]?

    private func dictate() async throws -> String {
        try await permit(front)
        let state = await ScreenReader.read(front), app = try need(state)
        let into = await focus(in: app)
        guard !Risk.isTerminal(state.bundleID) || Risk.isComposer(state, into) else { throw Problem("Dictation is off in terminals and code editors, where a word could run something.") }
        try await findPage(in: app, state)
        let soft = Risk.isMessenger(state.bundleID) || Risk.isBot(state) || ScreenReader.isBrowser(state.bundleID)
        let (sentences, feed) = AsyncStream<String>.makeStream()
        dictating = true; mode = .listening
        defer { dictating = false; if voice.listening { voice.cancel() } }
        if let testing { for line in testing { feed.yield(line) }; feed.finish() }
        else { try await voice.start(hints: listenFor(apps: false), sentence: { feed.yield($0) }, done: { _ in feed.finish() }) }
        var page = Dictation(), left = ""
        for await sentence in sentences {
            try Task.checkCancellation()
            for step in page.hear(sentence) {
                switch step {
                case .stop: await voice.end()
                case .erase(let count):
                    guard left.isEmpty else { left = String(left.dropLast(count)); continue }
                    for _ in 0..<count { try await Hands.keys("delete", in: app) }
                case .type(let text):
                    guard left.isEmpty else { left += text; continue }
                    do { try await Hands.waitForUser(); try await Hands.type(text, in: app, softReturn: soft) }
                    catch let problem as Problem {
                        // Never lose what was said. It goes in the answer instead.
                        left = text; Log.write("dictation: \(problem.message)")
                        await voice.end()
                    }
                }
            }
        }
        try Task.checkCancellation()
        guard left.isEmpty else { return "I stopped because another app came to the front. This part isn’t on the page yet:\n\n\(left)" }
        return ""
    }

    func dismiss() { Speech.shared.stop(); if !busy { glimpse?.cancel(); glimpse = nil; if followingUp { followingUp = false; task?.cancel(); voice.cancel() }; mode = .idle } }

    /// `after` is what was already done, when a request grew while it ran.
    func run(_ words: String, spoken: Bool = false, after: [String] = []) {
        let words = spoken ? Self.tidy(words) : words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, !busy else { return }
        // Typing during a follow-up closes the microphone.
        if voice.listening { voice.cancel() }
        Speech.shared.stop()
        followingUp = false
        self.spoken = spoken
        Log.trace("begins: \(words)")
        talk.refresh()
        if Conversation.wantsNew(words) { newConversation(); return }
        if Conversation.wantsBack(words) { continueLast(); return }
        request = words; aside = nil
        mode = .working("Thinking")
        acted = after; isWriting = false; holding = false
        earlier = after.isEmpty ? [] : ["Already done for this request, don’t do it again: " + after.joined(separator: "; ")]
        resumed = !after.isEmpty
        fresh = spoken ? (words, Date()) : nil
        // Open the microphone again at once, in case there's more to come.
        if spoken { standBy() }
        task = Task {
            var said = "", worked = true
            defer { earlier = []; resumed = false }
            do {
                if let routine = routine(named: words) {
                    for line in routine.lines { said = try await perform(line) }
                    said = "Finished \(routine.name)."
                } else { said = try await perform(words) }
            } catch is CancellationError { return } catch let error as URLError where error.code == .cancelled { return } catch {
                said = error.localizedDescription; worked = false
            }
            if Task.isCancelled { return }
            glimpse = nil
            finish(words, said, worked && !failed)
        }
    }

    /// Runs one request and returns what to tell the user. Also used by tests.
    static var locked: Bool { (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Int == 1 }
    func perform(_ given: String) async throws -> String {
        let words = Quick.likedSongs(Mail.spoken(given))
        guard fixture != nil || !Self.locked else { return "The screen is locked, so I can’t use your apps. Unlock it and ask me again." }
        request = words
        flipped = []; written = []; sought = nil; pinned = nil
        failed = false; idle = []; unkept = []
        justSent = lastErrand; lastErrand = nil; justMailed = lastMail; lastMail = nil; clarified = false
        if !inJobs, !resumed { pressed = [] }
        try heldUp()
        willAct()
        if let app = front, NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid(), fixture == nil { await Hands.activate(app) }
        let state = await ScreenReader.read(front)
        if let before = Dictation.start(words) {
            if !before.isEmpty { _ = try await perform(before); try Task.checkCancellation(); await Hands.pause(500) }
            return try await dictate()
        }
        if ScreenReader.isBrowser(state.bundleID) { Mail.notice(state.window) }
        if let said = Mail.switching(words) {
            let now = Mail.account(in: state.window)
            guard let account = Mail.which(said, among: Mail.accounts, now: now, about: memory.about) else {
                return "Which account? " + (Mail.accounts.isEmpty ? "Say its email address." : "I know \(Mail.accounts.joined(separator: ", ")).")
            }
            if let now, Mail.same(account, now) { return "This is already \(account)." }
            // Open already: go there, without another tab.
            if fixture == nil, let tab = await Tabs.all(front: state.app).first(where: { !$0.title.hasPrefix("Compose") && Mail.account(in: $0.title).map { Mail.same($0, account) } == true }), await Tabs.show(tab) {
                if let app = tab.app { target = app }
                trail.append("tab of that account"); return "Gmail now shows \(account)."
            }
            show(Action(name: "open_url", args: ["url": "Gmail as \(account)"]), state)
            guard let url = Mail.gmail(account) else { throw Problem("that isn’t an email address") }
            _ = try await open(url, "")
            // Google shows another account, or a sign-in page, when it isn't signed in.
            for _ in 0..<30 { await Hands.pause(400); try Task.checkCancellation(); if let there = Mail.account(in: await ScreenReader.read(front).window), Mail.same(there, account) { return "Gmail now shows \(account)." } }
            return "I opened Gmail for \(account), but it didn’t come up. It may not be signed in here."
        }
        if fixture == nil, Risk.isMail(state.bundleID) || state.window.contains("Gmail"), let app = state.app {
            if let place = Mail.place(words) {
                let mails = Mail.list(state)
                if place < mails.count {
                    show(Action(name: "click", args: ["id": mails[place].id]), state)
                    try await Hands.press(mails[place], in: app)
                    await Hands.pause(800); return "It’s open."
                }
            }
            var boxes = state.controls.filter { $0.editable && $0.label.range(of: "^search", options: [.regularExpression, .caseInsensitive]) != nil }
            // After a search, Zoho's box is named after the folder it looked in.
            if boxes.isEmpty, !state.controls.contains(where: { $0.editable && $0.label.hasPrefix("Subject") }) { boxes = state.controls.filter { $0.editable && $0.frame.minY - state.windowFrame.minY < 110 && $0.frame.width > 40 }
                // It splits in two then; the words belong in the larger one.
                boxes = Array((boxes.filter { $0.role == "text area" } + boxes).prefix(1)) }
            if Risk.isMail(state.bundleID), boxes.count == 1, let hit = Quick.clean(words).range(of: "^(?:search|look)(?: (?:my |the )?(?:e-?mails?|mail|inbox))? for ", options: [.regularExpression, .caseInsensitive]) {
                let what = String(Quick.clean(words)[hit.upperBound...])
                show(Action(name: "type", args: ["id": boxes[0].id, "text": what]), state)
                guard try await Hands.write(what, into: boxes[0], replacing: true, in: app) else { throw Problem("the search box didn’t take “\(what)”") }
                try await Hands.keys("return", in: app)
                return "Searching for “\(what)”."
            }
        }
        if let said = answered(words) { return said }
        if let said = try await tabs(words, state) { return said }
        if let there = Web.search(words, window: state.window, browser: ScreenReader.isBrowser(state.bundleID)) {
            show(Action(name: "open_url", args: ["url": there.url.host() ?? ""]), state)
            _ = try await open(there.url, ""); return there.say
        }
        if let box = Web.mailbox(words, state) {
            let action = Action(name: "click", args: ["id": box.id])
            show(action, state)
            if let app = state.app { try await Hands.press(box, in: app) }
            return "\(box.label.prefix { !$0.isNumber }.trimmingCharacters(in: .whitespaces)) is open."
        }
        if ScreenReader.isBrowser(state.bundleID), let want = Web.ordinal(words) {
            // A page of results fills in bit by bit.
            var page = state, list = Web.results(page, video: want.video)
            for turn in 0..<9 where list.count <= want.place {
                // A big advert can push the first one out of sight.
                if turn == 3 || turn == 6 { try? await Hands.scroll(down: true, over: page) }
                await Hands.pause(500); try Task.checkCancellation(); page = await ScreenReader.read(front); list = Web.results(page, video: want.video)
            }
            if list.count > want.place {
                let action = Action(name: "click", args: ["id": list[want.place].id])
                show(action, page)
                let outcome = try await execute(action, page)
                return outcome.final ? outcome.said ?? outcome.note : "Opened “\(list[want.place].label.prefix(80))”."
            }
        }
        if let said = try await errand(words, state) { return said }
        // Nothing after this only looks: it writes, presses and types.
        if onlyFinding { return Self.notAMessage }
        if let said = try await checkedMail(words, state) { return said }
        if let action = Quick.match(words, in: state) {
            show(action, state)
            return try await friendly(action, execute(action, state))
        }
        if let said = try await revise(words, state) { return said }
        if Reply.read(words) != nil {
            isWriting = true; defer { isWriting = false }
            if let done = try await reply(words, state) { acted.append("wrote the reply, not sent"); return done.said ?? done.note }
        }
        // There, but greyed out: another button wouldn't do instead.
        if !isCompound, Icons.find(words, in: state.controls) == nil, let button = Icons.find(words, in: state.off) {
            trail.append("greyed out")
            return "“\(button.label)” is greyed out in \(state.appName) right now, so I can’t press it."
        }
        // “Click the paperclip”: known by what it does, without guessing.
        if !isCompound, let button = Icons.find(words, in: state.controls), words.range(of: "^\\W*(?:where|which|show me|point|find)\\b", options: [.regularExpression, .caseInsensitive]) != nil {
            let action = Action(name: "point", args: ["id": button.id, "say": "It’s “\(button.label)”."])
            show(action, state)
            let outcome = try await execute(action, state)
            return outcome.said ?? outcome.note
        }
        if !isCompound, let button = Icons.find(words, in: state.controls), words.range(of: "\\b(click|press|tap|hit|push|open|choose|pick|select)\\b", options: [.regularExpression, .caseInsensitive]) != nil {
            let action = Action(name: "click", args: ["id": button.id])
            show(action, state)
            let outcome = try await execute(action, state)
            return outcome.final ? outcome.said ?? outcome.note : "Pressed “\(button.label)”."
        }
        // “Make a new file and type hello in it” needs no planning.
        if let cut = words.range(of: "(?i),? (?:and|then|and then) (?=(?:type|dictate) )", options: .regularExpression), let first = Quick.match(String(words[..<cut.lowerBound]), in: state), first.name == "press",
           case let second = Quick.match(String(words[cut.upperBound...]), in: state), let second, second.name == "dictate" {
            show(first, state); _ = try await execute(first, state)
            await Hands.pause(900); try Task.checkCancellation()
            let next = await ScreenReader.read(front)
            show(second, next)
            return try await friendly(second, execute(second, next))
        }
        if let jobs = await split(words) { return try await inOrder(jobs, of: words) }
        if let there = inSight(words, state) {
            // Pressing an open folder would close it.
            if AX.number(AX.value(there.element, kAXExpandedAttribute)) == 1 { return "\(there.label) is already open." }
            let action = Action(name: "click", args: ["id": there.id])
            show(action, state)
            let outcome = try await execute(action, state)
            return outcome.final ? outcome.said ?? outcome.note : "\(there.label.split(separator: ",").first.map(String.init) ?? there.label) is open."
        }
        return try await loop(words, state)
    }

    /// Turned off to compare in checks: “-jobs NO”, “-peek NO”.
    private static let splits = UserDefaults.standard.object(forKey: "jobs") == nil || UserDefaults.standard.bool(forKey: "jobs")
    private static let peeks = UserDefaults.standard.object(forKey: "peek") == nil || UserDefaults.standard.bool(forKey: "peek")
    private var inJobs = false, resumed = false
    /// Buttons already pressed for this request, across all its jobs.
    private var pressed: [Control] = []
    /// Jobs may only speak of what the user did. A small model can turn
    /// “Grievous Angel” into “Grover”.
    static func faithful(_ jobs: [String], to said: String) -> Bool {
        let known: Set<String> = ["open", "make", "turn", "switch", "play", "write", "find", "tell", "send", "email", "mail", "message", "whatsapp", "form", "this", "that", "page", "with", "from", "into", "what", "when", "show", "search", "system", "settings", "calendar", "notes", "current", "then", "default", "browser", "cart", "website", "text", "note", "item", "list", "chat", "folder", "file", "button", "playlist", "song", "songs", "the", "for", "and", "set", "add", "app", "his", "her", "him", "them", "their", "chatgpt"]
        let heard = Memory.plainName(said).split(separator: " ").map(String.init), joined = heard.joined()
        return jobs.allSatisfy { job in Memory.plainName(job).split(separator: " ").map(String.init).allSatisfy { word in
            word.count < 3 || known.contains(word) || joined.contains(word) || heard.contains { $0.count > 3 && word.count > 3 && $0.prefix(4) == word.prefix(4) }
        } }
    }
    /// What was already done within the same request. Never what is still to
    /// come, or it would be done now and then once more.
    private var earlier: [String] = []
    /// The last real answer within the same request, not “Notes is open.”
    private var lastAnswer = ""

    /// Several things asked for at once become a list before anything starts.
    private func split(_ words: String) async -> [String]? {
        guard Self.splits, !inJobs, isCompound || words.split(separator: " ").count > 18, words.split(separator: " ").count > 3 else { return nil }
        mode = .working("Planning")
        try? await engine.wake()
        let found = await jobs(in: words)
        guard !Task.isCancelled else { return nil }
        // Asking a chatbot opens it, so opening it first isn't a job.
        let jobs = found.enumerated().filter { place, job in
            // Open already, before the request grew.
            if resumed, let hit = job.range(of: "(?<=^open ).+$", options: [.regularExpression, .caseInsensitive]), acted.contains(where: { $0.lowercased().hasPrefix("open_app \(job[hit].lowercased()):") }) { return false }
            guard place + 1 < found.count, let bot = job.range(of: "(?<=^open )(chatgpt|claude|gemini|perplexity)$", options: [.regularExpression, .caseInsensitive]) else { return true }
            return found[place + 1].range(of: "^(ask|tell|have|get) \(job[bot])\\b", options: [.regularExpression, .caseInsensitive]) == nil
        }.map(\.element)
        Log.trace("jobs: \(jobs)")
        guard Self.faithful(jobs, to: words + " " + (talk.last.map { $0.request + " " + $0.said } ?? "")) else { Log.trace("not what was said"); return nil }
        return jobs.count > 1 || resumed && jobs.count == 1 && found.count > 1 ? jobs : nil
    }
    private func jobs(in words: String) async -> [String] {
        await engine.jobs(in: words, after: talk.last.map { "User: \($0.request.prefix(200))\nTappy: \($0.said.prefix(200))" } ?? "", done: acted.joined(separator: "\n"))
    }
    private func inOrder(_ jobs: [String], of whole: String) async throws -> String {
        trail.append("jobs: " + jobs.joined(separator: " | "))
        inJobs = true
        let before = earlier
        defer { inJobs = false; earlier = []; lastAnswer = ""; request = whole }
        var said: [String] = []
        for (place, job) in jobs.enumerated() {
            try heldUp()
            earlier = before + zip(jobs, said).map { "Already done: \($0) → \($1.prefix(200))" }
            let answer: String
            do {
                // “Turn off the wifi in System Settings” starts by going there.
                if let place = job.range(of: "(?<= in )(?:the )?[^,]{3,30}$", options: [.regularExpression, .caseInsensitive]), let app = Apps.find(String(job[place])), Errand.read(job, here: true) == nil,
                   Memory.plainName(await ScreenReader.read(front).appName) != Memory.plainName(app.name) { _ = try await perform("open \(app.name)"); _ = await ScreenReader.settled({ [weak self] in self?.front }, atMost: 3) }
                answer = try await perform(job)
            } catch let error where !(error is CancellationError) {
                throw Problem((said.filter { !$0.isEmpty } + ["\(error.localizedDescription)\(place + 1 < jobs.count ? " So I stopped before “\(jobs[place + 1])”." : "")"]).joined(separator: " "))
            }
            said.append(answer)
            if answer.count > 12, answer.range(of: "^\\S+(?: \\S+){0,4} is (?:in front|open)\\.$", options: .regularExpression) == nil { lastAnswer = answer }
            // The rest may depend on what just didn't work.
            if place + 1 < jobs.count {
                if Self.isGivingUp(answer) || answer.hasSuffix("?") || answer == Self.declined.said || answer.hasPrefix("I didn’t send") || answer.hasPrefix("I haven’t sent") || answer.hasPrefix("I did part") || answer.hasPrefix("I stopped after") { return (said.dropLast().filter { !$0.isEmpty } + [answer]).joined(separator: " ") }
                _ = await ScreenReader.settled({ [weak self] in self?.front }, atMost: 2)
            }
        }
        // Opening something on the way there isn't news.
        let news = said.filter { !$0.isEmpty }, told = news.filter { $0.range(of: "^\\S+(?: \\S+){0,4} is (?:in front|open)\\.$", options: .regularExpression) == nil }
        return (told.isEmpty ? news.suffix(1) : told[...]).joined(separator: " ")
    }

    /// Messages to people, start to finish. nil when the request isn't one.
    private func errand(_ words: String, _ state: ScreenState) async throws -> String? {
        let waiting = half.flatMap { Date().timeIntervalSince($0.since) < 120 ? $0 : nil }
        half = nil
        if !onlyFinding, let waiting, let mail = waiting.mail { return try await answer(words, to: waiting, for: mail, state) }
        // In another messenger, or answering an email, “reply” means there.
        if Risk.isMessenger(state.bundleID) && state.bundleID != WhatsApp.id || Risk.isMail(state.bundleID) && words.range(of: "\\breply\\b", options: [.regularExpression, .caseInsensitive]) != nil { return nil }
        var job: Errand
        if let read = Errand.read(words, here: state.bundleID == WhatsApp.id) { job = read }
        else if let waiting, Quick.match(words, in: ScreenState()) == nil, inSight(words, state) == nil {
            let answer = Quick.clean(words)
            if waiting.text.isEmpty {
                // Whatever comes next is the message. It's shown before it goes.
                let text = answer.replacingOccurrences(of: "^(?:(?:just )?say(?:ing)?|tell (?:him|her|them)|that)(?: that)?[,:]?\\s+", with: "", options: [.regularExpression, .caseInsensitive])
                job = Errand(to: waiting.to, text: (text.first.map { $0.uppercased() } ?? "") + text.dropFirst())
            } else {
                let name = answer.replacingOccurrences(of: "^(?:(?:no|yes|yeah|sorry|um|uh|i meant?|i said|it['’]?s|to|the one (?:called|named)|the)[,\\s]+)+", with: "", options: [.regularExpression, .caseInsensitive])
                let place = ["first": 0, "second": 1, "third": 2, "fourth": 3].first { name.lowercased().hasPrefix($0.key) }?.value
                if let place, waiting.options.indices.contains(place) { job = Errand(to: waiting.options[place], text: waiting.text) }
                else if let one = WhatsApp.match(name, waiting.options).names.first { job = Errand(to: one, text: waiting.text) }
                else if waiting.options.isEmpty, name.split(separator: " ").count < 5 { job = Errand(to: name, text: waiting.text) }
                else { return nil }
            }
            job.asked = waiting.asked
        } else if let last = justSent, Date().timeIntervalSince(last.at) < 120, let name = Self.correction(words) {
            job = last.job; job.asked = last.job.to; job.to = name
        } else if let told = People.told(words, memory.known) {
            guard told.people.count == 1 else {
                half = Half(to: "", text: told.text, options: told.people.map(\.chatName)); return Self.which(told.people)
            }
            let one = told.people[0]
            if one.way == "email" || one.way.isEmpty && one.phone.isEmpty && one.chat.isEmpty && !one.email.isEmpty && !WhatsApp.known.contains(where: { WhatsApp.same($0, one.name) }) {
                if onlyFinding { return Self.notAMessage }
                pinned = one.email.isEmpty ? nil : one.email
                request = "email \(one.name) \(told.how == "that" ? "saying" : told.how == "to" ? "asking them to" : "about") \(told.text)"
                trail.append("by email")
                return pinned == nil ? try await checkedMail(request, state) : try await loop(request, state)
            }
            let other = told.text.range(of: "\\b(he|she|they|him|her|his|their|them)\\b", options: [.regularExpression, .caseInsensitive]) != nil
            job = Errand(to: told.said, text: (told.text.first.map { $0.uppercased() } ?? "") + told.text.dropFirst(), compose: told.how != "that" || other)
        } else { return nil }
        if job.to.isEmpty {
            var open: String?
            if state.bundleID == WhatsApp.id, let app = state.app { _ = await Quiet.closePanels(in: app); open = await WhatsApp.open(app) }
            guard let who = lastPerson ?? open else { half = Half(to: "", text: job.text, options: []); return job.text.isEmpty ? nil : "Who should I send it to?" }
            job.to = who
        }
        guard !job.text.isEmpty else {
            half = Half(to: job.to, text: "", options: [])
            return "What should I say to \(job.to)?"
        }
        if job.compose {
            mode = .working("Writing to \(job.to)")
            try await engine.wake()
            let reply = try await engine.decide(user: "ABOUT THE USER\n\(memory.about(for: words + " " + job.to))\n\nREQUEST\n\(words)\n\nDONE SO FAR\nNothing yet.\n\nWrite the message to \(job.to), speaking to them directly as the user.", image: nil, only: "message")
            if let text = Action(json: reply)?.string("text"), !text.isEmpty { job.text = text }
        }
        let action = Action(name: "message", args: ["to": job.to, "text": job.text])
        show(action, state)
        let asked = job.asked
        job.asked = ""; lastErrand = (job, Date())
        let outcome = try await execute(action, state)
        if half != nil, half?.asked.isEmpty == true { half?.asked = asked.isEmpty ? job.to : asked }
        let said = outcome.said ?? outcome.note
        return said.hasPrefix("Sent to ") ? said + offering(asked, foundName.isEmpty ? job.to : foundName) : said
    }

    // MARK: Who it's for

    static func which(_ people: [Person]) -> String {
        let same = Set(people.map { Memory.plainName($0.name) }).count < people.count
        return "Which one: \(people.map { same && !$0.company.isEmpty ? "\($0.name) at \($0.company)" : $0.name }.joined(separator: ", "))?"
    }
    /// “No, I meant Sam Mehta”
    static func correction(_ words: String) -> String? {
        let said = Quick.clean(words)
        guard let lead = said.range(of: "^(?:(?:no|sorry|oops|wait|actually|not (?:him|her|them|that one))[,.\\s]+)*(?:i meant?|i said|it should be|it['’]?s for)\\s+(?:to )?", options: [.regularExpression, .caseInsensitive]) else { return nil }
        let name = said[lead.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " .,!?"))
        return name.isEmpty || name.split(separator: " ").count > 5 ? nil : name
    }
    /// Offers to keep what the user just explained, if it's news.
    private func offering(_ asked: String, _ chosen: String, address: String = "") -> String {
        if !address.isEmpty { offer = Offer(asked: "", chosen: chosen, address: address); return " Should I remember \(address) for \(chosen)?" }
        let name = Memory.plainName(asked)
        guard !name.isEmpty, name != Memory.plainName(chosen), !Memory.plainName(chosen).split(separator: " ").contains(Substring(name)), memory.known(asked).isEmpty else { return "" }
        offer = Offer(asked: asked, chosen: chosen, address: "")
        return " Should I remember that “\(asked)” is \(chosen)?"
    }
    /// The yes or no to that. Anything else leaves it unsaved.
    private func answered(_ words: String) -> String? {
        guard let open = offer else { return nil }
        offer = nil
        guard Date().timeIntervalSince(open.since) < 120 else { return nil }
        let said = Memory.plainName(words)
        if said.range(of: "^(?:yes|yeah|yep|sure|ok|okay|please do|do that|remember (?:it|that))(?: (?:please|do|remember|it|that|sure|thanks|tappy))*$", options: .regularExpression) != nil {
            if open.address.isEmpty { memory.alias(open.asked, for: open.chosen); return "I’ll remember that “\(open.asked)” is \(open.chosen)." }
            return memory.learn("\(open.chosen)’s email is \(open.address)") ?? "I couldn’t tell who that is, so nothing was saved."
        }
        return said.range(of: "^(?:no|nope|don t|do not|not now|never mind)(?: (?:thanks|thank you|remember|it|that|please|don t))*$", options: .regularExpression) != nil ? "Okay, I won’t." : nil
    }

    /// Before an email is written: is it clear who gets it, and where?
    private func checkedMail(_ words: String, _ state: ScreenState) async throws -> String? {
        if let last = justMailed, Date().timeIntervalSince(last.at) < 120, let name = Self.correction(words), let part = People.addressee(last.words) {
            let people = memory.who(name).people
            clarified = !people.isEmpty
            if people.count > 1 { half = Half(to: "", text: "", options: people.map(\.name), mail: last.words); return Self.which(people) }
            if let one = people.first, !one.email.isEmpty { return try await write(to: one, last.words, part, state) }
            if let one = people.first { half = Half(to: one.name, text: "", options: [], mail: last.words); return "I don’t have an email address for \(one.name). What is it, or should I leave it blank?" }
        }
        guard pinned == nil, let part = People.addressee(words) else { return nil }
        let name = String(words[part]), fit = memory.who(name)
        // Several people at once are for the model.
        if words[part.upperBound...].range(of: "^,? and (?!(?:say|tell|ask|let|add|send|open|then|put|include|make|write|mention)\\b)", options: [.regularExpression, .caseInsensitive]) != nil { return nil }
        if fit.people.count > 1 {
            half = Half(to: "", text: "", options: fit.people.map(\.name), mail: words); trail.append("asked who")
            return Self.which(fit.people)
        }
        guard let one = fit.people.first else {
            guard name.range(of: "^my ", options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
            half = Half(to: "", text: "", options: [], asked: name, mail: words)
            return "I don’t know who \(name.replacingOccurrences(of: "^my ", with: "your ", options: [.regularExpression, .caseInsensitive])) is. What’s their name or email address?"
        }
        guard !one.email.isEmpty else {
            half = Half(to: one.name, text: "", options: [], mail: words)
            return "I don’t have an email address for \(one.name). What is it, or should I leave it blank?"
        }
        if words[part.upperBound...].allSatisfy({ !$0.isLetter }) {
            half = Half(to: one.name, text: one.email, options: [], mail: words)
            return "What should the email to \(one.name) say?"
        }
        let said = try await write(to: one, words, part, state)
        return fit.guessed ? "I took “\(name)” as \(one.name). \(said)" : said
    }
    private func write(to one: Person, _ words: String, _ part: Range<String.Index>, _ state: ScreenState) async throws -> String {
        pinned = one.email
        request = words.replacingCharacters(in: part, with: one.name)
        trail.append("checked who")
        lastMail = (request, Date())
        // With more to do in one breath, the rest still has to be planned.
        if let jobs = await split(request) { let address = pinned; defer { pinned = nil }; pinned = address; return try await inOrder(jobs, of: request) }
        return try await loop(request, state)
    }
    /// The missing piece of an email: which person, the address, or the words.
    private func answer(_ words: String, to waiting: Half, for mail: String, _ state: ScreenState) async throws -> String? {
        guard let part = People.addressee(mail) else { return nil }
        clarified = true
        let said = Quick.clean(words).replacingOccurrences(of: "^(?:(?:no|yes|yeah|sorry|um|uh|i meant?|i said|it['’]?s|it is|to|their address is|use)[,\\s]+)+", with: "", options: [.regularExpression, .caseInsensitive])
        // The person was clear, only the words were missing.
        if !waiting.text.isEmpty {
            guard People.addressee(words) == nil, Quick.match(words, in: ScreenState()) == nil else { clarified = false; return nil }
            pinned = waiting.text; request = "\(mail) saying \(said)"
            return try await loop(request, state)
        }
        if let address = Mail.addresses(in: said).first {
            // An address can come with a whole new request.
            guard said.split(separator: " ").count < 6 else { clarified = false; return nil }
            let name = waiting.to.isEmpty ? address : waiting.to
            let outcome = try await write(to: Person(name: name, email: address), mail, part, state)
            return outcome.hasPrefix("The draft is ready") && !waiting.to.isEmpty ? outcome + offering("", name, address: address) : outcome
        }
        if said.range(of: "^(?:please )?(?:leave|just leave|skip|without|no address|i don['’]?t (?:know|have))\\b", options: [.regularExpression, .caseInsensitive]) != nil { pinned = ""; request = mail; return try await loop(mail, state) }
        let place = ["first": 0, "second": 1, "third": 2].first { said.lowercased().replacingOccurrences(of: "the ", with: "").hasPrefix($0.key) }?.value
        let among = waiting.options.isEmpty ? memory.who(said).people : People.fit(place.flatMap { waiting.options.indices.contains($0) ? waiting.options[$0] : nil } ?? said, in: memory.who(String(mail[part])).people).people
        if among.count > 1 { half = Half(to: "", text: "", options: among.map(\.name), mail: mail); return Self.which(among) }
        guard let one = among.first else { clarified = false; return nil }
        guard !one.email.isEmpty else { half = Half(to: one.name, text: "", options: [], mail: mail); return "I don’t have an email address for \(one.name). What is it, or should I leave it blank?" }
        return try await write(to: one, mail, part, state)
    }

    private func routine(named words: String) -> Routine? {
        let said = Memory.plainName(Quick.clean(words).replacingOccurrences(of: "^(run|start|do|play)( the| my)?( routine)? ", with: "", options: [.regularExpression, .caseInsensitive]))
        let whole = Memory.plainName(Quick.clean(words))
        return memory.store.routines.first { let name = Memory.plainName($0.name); return !name.isEmpty && !$0.lines.isEmpty && (name == said || name == whole) }
    }

    private func finish(_ words: String, _ said: String, _ worked: Bool) {
        remember(words, said)
        Log.trace("answered: \(said.prefix(80))")
        memory.record(words, said, worked: worked, chat: talk.id)
        mode = said.isEmpty ? .idle : .answer(said, worked)
        // Typed requests get their answer in writing.
        if spoken { Speech.shared.say(Speech.line(for: said, request: words, worked: worked)) }
        // The Mac was locked meanwhile, so nothing carries over.
        if !mayWait { talk.reset(); return }
        if spoken, Dictation.start(words) == nil { waitForMore() }
    }

    // MARK: The conversation

    /// When the open microphone closes, counted from the last request.
    private var until = Date.distantPast

    /// Keeps the microphone open for a minute or two after a spoken request, so
    /// the whole conversation needs the name only once.
    private func waitForMore() {
        guard Conversation.window > 0, mayWait else { return }
        until = Date().addingTimeInterval(Conversation.window)
        followingUp = true
        task = Task { await keepListening() }
    }
    /// For checks: the open microphone of a conversation, with the next recording.
    func listenAgain() { followingUp = true; task = Task { await keepListening() } }
    private func keepListening() async {
        let left = until.timeIntervalSinceNow
        guard left > 1, !Task.isCancelled, !busy, mayWait else { if !busy { followingUp = false }; return }
        guard !voice.listening else { return }
        if voice.goOnListening(patience: left, done: { [weak self] in self?.followedUp($0) }) { return }
        do {
            try await voice.start(hints: listenFor(), patience: left) { [weak self] in self?.followedUp($0) }
        } catch { followingUp = false; Log.write("follow-up: \(error.localizedDescription)") }
    }
    func followedUp(_ heard: String) {
        // People say the name out of habit.
        let rest = Wake.withoutName(heard), named = Wake.command(in: heard) ?? (rest != heard ? rest : nil), words = named ?? heard
        if words.isEmpty {
            // The name on its own keeps it open. Silence to the end closes it.
            if named != nil { until = Date().addingTimeInterval(Conversation.window) }
            task = Task { await keepListening() }
            return
        }
        if Wake.isStop(words) || Conversation.isGoodbye(words) { dismiss(); return }
        // “… saying I'm late”, just after the first half was carried out.
        if let last = talk.last, talk.now().timeIntervalSince(last.date) < 12, Self.continues(words), !isFiller(words), half == nil {
            let rest = words.replacingOccurrences(of: "^\\W*(?:(?:and|also|then|plus|after that)\\W+)+", with: "", options: [.regularExpression, .caseInsensitive])
            if Conversation.looksLikeRequest(rest) { run(rest, spoken: true); return }
            let already = acted.isEmpty ? ["\(last.request): \(last.said.prefix(160))"] : acted
            judge(words) { [self] in
                let meant = await engine.isForTappy(words, after: "\(last.request)\nTappy: \(last.said.prefix(160))")
                guard !Task.isCancelled, followingUp, !busy else { return }
                if meant { run(Self.join(last.request, words), spoken: true, after: already) } else { await skip(words) }
            }
            return
        }
        if isFiller(words) { ignored += 1; task = Task { await keepListening() }; return }
        let fresh = talk.last.map { talk.now().timeIntervalSince($0.date) < 20 } ?? false
        // “Next” or “back” right after a request is for Tappy. Later it's just talk.
        let plain = Quick.match(words, in: ScreenState()).map { _ in fresh || Conversation.looksLikeRequest(words) && words.split(separator: " ").count > 1 } ?? false
        if named != nil || half != nil && fresh || Conversation.wantsNew(words) || Conversation.wantsBack(words) || plain || Errand.read(words, here: false) != nil { run(words, spoken: true); return }
        // With the microphone open this long, other talk is heard as well.
        judge(words) { [self] in
            let meant = await engine.isForTappy(words, after: talk.last.map { "\($0.request)\nTappy: \($0.said.prefix(160))" } ?? "")
            guard !Task.isCancelled, followingUp, !busy else { return }
            if meant { run(words, spoken: true) } else { await skip(words) }
        }
    }
    private(set) var ignored = 0
    /// “Yeah” or “hmm” asks for nothing, unless Tappy just asked something.
    private func isFiller(_ words: String) -> Bool {
        guard Conversation.isFiller(words) else { return false }
        return !(half != nil || talk.last.map { $0.said.hasSuffix("?") && talk.now().timeIntervalSince($0.date) < 30 } ?? false)
    }

    /// Puts an answer away once it's been read, without ending the conversation.
    func settle() { if case .answer = mode { mode = .idle } }

    /// In a spoken conversation a question can be answered with a plain yes or no.
    /// Only for 20 seconds: after that a “yes” is likely to be for someone else.
    private var hearUntil = Date.distantPast
    private func hearAnswer() {
        guard Conversation.window > 0, mayWait, let asked = approval?.id else { return }
        Task {
            guard approval?.id == asked, !voice.listening, hearUntil.timeIntervalSinceNow > 1 else { return }
            try? await voice.start(hints: ["yes", "no", "send it", "don’t send"], patience: hearUntil.timeIntervalSinceNow) { [weak self] heard in
                guard let self, self.approval?.id == asked else { return }
                if !self.answerByVoice(Wake.command(in: heard) ?? Wake.withoutName(heard)), !heard.isEmpty { self.hearAnswer() }
            }
        }
    }

    func newConversation() {
        talk.reset()
        mode = .answer("New conversation. I’ve let go of the last one.", true)
        if spoken { waitForMore() }
    }
    /// The newest saved conversation that isn't this one.
    func continueLast() {
        guard let chat = memory.store.history.first(where: { $0.chat != nil && $0.chat != talk.id })?.chat else { mode = .answer("There’s no earlier conversation to go back to.", false); return }
        resume(chat)
        if spoken { waitForMore() }
    }
    func resume(_ chat: UUID) {
        guard !busy else { return }
        talk.resume(memory.store.history.filter { $0.chat == chat }, as: chat)
        guard let last = talk.last else { return }
        mode = .answer("We’re back at “\(last.request)”. \(last.said)", true)
    }

    private func show(_ action: Action, _ state: ScreenState) { trail.append(action.summary); if trail.count > 20 { trail.removeFirst() }; mode = .working(action.note(in: state)) }

    private func friendly(_ action: Action, _ result: Outcome) -> String {
        switch action.name {
        case "nothing", "scroll", "press", "volume", "media", "click", "dictate", "double_click", "right_click", "pick", "numbers", "point", "turn": return result.said ?? ""
        case "open_app": return result.final ? result.said ?? "" : "\(action.string("app")) is open."
        default: return result.said ?? result.note
        }
    }

    // MARK: The loop

    struct Outcome {
        /// Told to the model on the next step.
        var note: String
        /// Set when this is also a good answer for the user.
        var said: String?
        /// Ends the request.
        var final = false
        var image: String?
        /// How long a page or app may need before the next look.
        var settle = 1.2
    }

    private func loop(_ words: String, _ first: ScreenState) async throws -> String {
        looping = true; defer { looping = false }
        var checkedClaim = false
        mode = .working(engine.phase == .ready ? "Thinking" : "Waking the model")
        try await engine.wake()
        var state = first, done: [String] = [], seen: [String: Int] = [:], finished: [String: String] = [:]
        // An app that names almost nothing gets looked at instead.
        var image: String? = !isBlind(first) && first.controls.count < 3 && !first.controls.contains(where: \.editable) && first.app != nil ? try? await ScreenReader.picture(of: first) : nil
        var misses = 0, nudged = false, unplayed = false, peeked = 0, seenIn: Set<Int> = []
        /// Has a look when the list of controls isn't enough to go on.
        var lastPicture: (String, CGRect)?, wrongLooks = 0
        func peek(_ why: String) async {
            guard Self.peeks, peeked < 2, image == nil, !isBlind(state), state.app != nil, engine.phase == .ready else { return }
            mode = .working("Taking a closer look")
            state.numbered = true
            guard let picture = try? await ScreenReader.picture(of: state) else { return }
            lastPicture = (picture, state.windowFrame); peeked += 1; image = picture; seenIn = Set(state.nameless.map(\.id))
            done.append("\(why) \(Self.about(picture: state))"); trail.append("looked: \(why)")
        }
        if image != nil { peeked = 1; seenIn = Set(first.nameless.map(\.id)) }
        else if Self.needsEyes(words) { await peek("The request is about how things look.") }
        if image != nil { done.append("0. look. Result: SCREEN names few controls. \(Self.about(picture: first))") }
        /// Steps in a row that changed nothing, and since when.
        var stuck = 0, mark = "", moved = Date()
        for step in 1...14 {
            try heldUp()
            let now = state.fingerprint + "\(acted.count) \(written.count)"
            if now != mark { mark = now; stuck = 0; moved = Date() } else { stuck += 1 }
            // Thinking on and on helps nobody. Say so and hand it back.
            if stuck >= 4 || stuck >= 2 && Date().timeIntervalSince(moved) > 25 {
                failed = true; trail.append("stuck")
                return "I couldn’t work out how to do that in \(state.appName), so I stopped. Try naming the button or the box."
            }
            mode = .working(step == 1 ? "Thinking" : "Working out step \(step)")
            let reply = try await engine.decide(user: prompt(words, state, done), image: image, hasControls: !state.controls.isEmpty || !seenIn.isEmpty)
            try Task.checkCancellation()
            image = nil
            guard var action = Action(json: reply) else {
                misses += 1
                if misses > 1 { throw Problem("The model lost its way. Try saying it a little differently.") }
                done.append("\(step). Your last reply was cut off. Nothing ran."); continue
            }
            if action.name == "point", words.range(of: "\\b(where|how|show|point|find|highlight|which)\\b", options: [.regularExpression, .caseInsensitive]) == nil {
                sought = sought ?? words
                done.append("\(step). point. Result: nothing was shown. The user wants it done, not explained. Click what fits. If nothing in SCREEN has that name, scroll or search once, then choose done and say it isn’t there."); continue
            }
            // “Ready to send” isn't sent, and a claim isn't either.
            if action.name == "done", action.string("say").range(of: "\\bready to send\\b|\\b(?:message|reply|text) (?:was|has been|is) sent\\b|\\bI(?:['’]ve| have)? sent\\b", options: [.regularExpression, .caseInsensitive]) != nil, finished.isEmpty, !done.contains(where: { $0.contains("sent it") || $0.contains("clicked “Send") }) {
                if done.contains(where: { $0.contains("Nothing was sent.") }) { return "I haven’t sent anything. Say it like this: “message Sam saying I’m on my way”." }
                done.append("\(step). done. Result: Nothing was sent. To send a message to a person, use the message action with their name and the words."); continue
            }
            // “Playing” is only true once Play was pressed.
            if action.name == "done", !unplayed, words.range(of: "^\\W*(?:(?:can|could) you |please )*(play|put on|start playing|listen to)\\b", options: [.regularExpression, .caseInsensitive]) != nil,
               !done.contains(where: { $0.contains("clicked “Play") }), let button = Self.named(words, in: state).first(where: { Memory.plainName($0.label).hasPrefix("play ") }) {
                unplayed = true
                done.append("\(step). done. Result: it isn’t playing yet. Click [\(button.id)] “\(button.label)”."); continue
            }
            // “Submitted”, when nothing like Submit was pressed.
            if action.name == "done", !Self.isQuestion(words), let claim = Proof.unearned(action.string("say"), pressed: pressed.map(\.label).filter { !idle.contains($0) }, did: acted) {
                if checkedClaim { failed = true; return "I did part of this, but I can’t confirm the rest. Take a look at the screen." }
                checkedClaim = true
                done.append("\(step). done. Result: “\(claim)” is not true, no such button was pressed. If the request asks for it, do it. If not, choose done and say only what was really done."); continue
            }
            // Giving up while the way on is in plain sight, or out of sight.
            if action.name == "done", !nudged, Self.isGivingUp(action.string("say")), !Self.isQuestion(words) {
                nudged = true
                sought = sought ?? words
                if isBlind(state) { action = Action(name: "look") }
                else if let there = Self.named(words, in: state).first {
                    done.append("\(step). You wanted to stop, but [\(there.id)] \(there.role) “\(there.label)” is in SCREEN and fits the request. Click it, then go on until the request is done."); continue
                } else if peeked == 0 {
                    await peek("\(step). You wanted to stop because it isn’t in SCREEN.")
                    if image != nil { continue }
                }
            }
            // Small models like to repeat what they just did.
            let once = ["email", "message", "ask_ai", "remember"].contains(action.name) ? action.name + Memory.plainName(action.string("to") + action.string("service") + action.string("fact")) : ""
            if let said = finished[once] { return said }
            let key = action.signature + (["scroll", "wait", "press"].contains(action.name) ? "\(step)" : state.fingerprint)
            seen[key, default: 0] += 1
            if seen[key]! > 1 {
                if seen[key]! > 2 { return "I did part of this but I’m not sure it’s finished. Take a look at the screen." }
                done.append("\(step). \(action.summary). Result: already tried, nothing changed. Try something else, or choose done.")
                await peek("Trying the same again didn’t help."); continue
            }
            // A number from a picture that's no longer the one in front.
            if let id = action.int("id"), id > 200, !seenIn.contains(id) { done.append("\(step). \(action.summary). Result: failed, there is no control with that id in SCREEN"); continue }
            // Its name has nothing to do with the request, and there are buttons
            // without names. One of those may be what's meant, so look first.
            if action.name == "click", peeked == 0, !state.nameless.isEmpty, let id = action.int("id"), let picked = state.control(id), !Self.shares(picked.label, words), !Self.leadsOn(picked) {
                await peek("\(step). [\(id)] “\(picked.label)” was not clicked, because its name doesn’t fit the request.")
                if image != nil { continue }
            }
            // Asked for a rocket, it may pick a camera sooner than say there is none.
            if ["click", "point"].contains(action.name), let thing = Icons.thing(in: words), let (picture, window) = lastPicture, let id = action.int("id"), let picked = state.control(id), !picked.editable, !Self.shares(picked.label, thing),
               let button = ScreenReader.cut(picked, from: picture, window: window), let seen = await engine.shows(button, thing) {
                trail.append("up close [\(id)]: \(seen.what), \(seen.is ? "fits" : "doesn’t fit")")
                if !seen.is {
                    wrongLooks += 1
                    if wrongLooks > 1 { return "I can’t see a \(thing) icon here." }
                    done.append("\(step). [\(id)] was not clicked: up close it shows \(seen.what), not a \(thing). If no other button looks like a \(thing), choose done and say it isn’t there."); image = picture; continue
                }
            }
            show(action, state)
            let before = state.fingerprint, seen0 = state
            do {
                let outcome = try await execute(action, state)
                if outcome.final { return action.name == "done" ? honest(outcome.said ?? outcome.note) : outcome.said ?? outcome.note }
                if !once.isEmpty { finished[once] = outcome.said ?? outcome.note }
                // One thing was asked for and it's done, so don't think again.
                if let said = outcome.said, !once.isEmpty, !isCompound { return said }
                done.append("\(step). \(action.summary). Result: \(outcome.note)")
                trail.append("→ \(outcome.note.prefix(160))")
                image = outcome.image
                if image != nil { peeked += 1; seenIn = Set(state.nameless.map(\.id)) } else { seenIn = [] }
                if image == nil { state = await ScreenReader.settled({ [weak self] in self?.front }, atMost: outcome.settle) }
                // It only took its time.
                if action.name == "click", let last = idle.last, action.int("id").flatMap({ seen0.control($0) })?.label == last, state.fingerprint != before { idle.removeLast() }
                // “Add oat milk to the cart”, and that very button did something.
                if action.name == "click", !isCompound, idle.isEmpty, state.fingerprint != before, let label = action.int("id").flatMap({ seen0.control($0) })?.label, Proof.isAll(label, of: words) { return "Pressed “\(label.prefix(60))”." }
                // One press was asked for, and that was it.
                if let id = action.int("id"), id > 200, !isCompound { return "Pressed it." }
                if ["click", "click_at"].contains(action.name), seenIn.isEmpty, !outcome.note.hasPrefix("clicked number"), state.fingerprint == before { await peek("Nothing in SCREEN changed after that.") }
            } catch let problem as Problem {
                done.append("\(step). \(action.summary). Result: failed, \(problem.message)")
                state = await ScreenReader.read(front); seenIn = []
                if ["click", "click_at", "type", "fill", "press"].contains(action.name) { await peek("That step failed.") }
            }
        }
        return "I stopped after 14 steps. Check the screen, then tell me what’s left."
    }

    static func shares(_ label: String, _ words: String) -> Bool {
        let stems = { (text: String) in Set(Memory.plainName(text).split(separator: " ").filter { $0.count > 2 }.map { String($0.prefix(5)) }) }
        return !stems(label).isDisjoint(with: stems(words))
    }
    /// “The red button” can only be found by looking.
    static func needsEyes(_ words: String) -> Bool {
        words.range(of: "\\b(red|green|blue|yellow|orange|purple|pink|black|white|gr[ae]y) (?:one|button|icon|circle|box|square|dot|thing|arrow)\\b|\\b(?:icon|symbol|logo|arrow|gear|cog|heart|star|bin|trash ?can|magnifying glass|three dots|plus sign)\\b|\\b(?:picture|photo|image|chart|graph|thumbnail|poster)\\b|\\bwhat (?:do|can) you see\\b|\\blooks? like\\b", options: [.regularExpression, .caseInsensitive]) != nil
    }
    private static func about(picture state: ScreenState) -> String {
        let numbers = state.nameless.map(\.id)
        if numbers.isEmpty, !state.icons.isEmpty { return "A picture of the window is attached. Small buttons have their number from SCREEN in red. Find the picture the user described, then click that number. If no button looks like it, choose done and say it isn’t there. Don’t pick another one." }
        return "A picture of the window is attached. " + (numbers.isEmpty ? "" : "Buttons without a name have a red number in it (\(numbers.prefix(12).map(String.init).joined(separator: ", "))): click works with those numbers as id. ") + "Use click_at only for things without any number."
    }

    /// “That date” in “write that date down”.
    private static func pointer(_ words: String) -> String {
        words.range(of: "\\b(?:that|this|those|these|the) (?:answer|result|date|day|time|price|total|name|number|amount|code)\\b|\\b(?:that|this|it|those|these|them)\\b", options: [.regularExpression, .caseInsensitive]).map { String(words[$0]) } ?? "that"
    }
    private func prompt(_ words: String, _ state: ScreenState, _ done: [String]) -> String {
        let recent = ([clarified ? "" : talk.forModel] + earlier).filter { !$0.isEmpty }.joined(separator: "\n")
        let screen = !isBlind(state) ? state.description : "App: \(state.appName)\nTappy can’t see inside this app yet. If the request needs anything in this app, such as opening, playing or pressing something, choose look. Opening other apps and pages, email, ask_ai and answering work without it."
        // “Write that date down” needs the date, right where it's asked for.
        let points = !earlier.isEmpty && words.range(of: "\\b(that|this|it|those|these|them|the (?:answer|result|date|time|price|total|name|number))\\b", options: [.regularExpression, .caseInsensitive]) != nil
        let words = points && !lastAnswer.isEmpty ? "\(words)\n(Just found out: “\(lastAnswer.prefix(400))” Where the request says “\(Self.pointer(words))”, it means this. Write the actual words from it, such as the date or the number, together with anything else asked for.)" : words
        return "ABOUT THE USER\n\(memory.about(for: words + "\n" + recent))\n\n" + (recent.isEmpty ? "" : "EARLIER\n\(recent)\n\n")
            + "SCREEN\n\(screen)\(hint(words, state))\n\nREQUEST\n\(words)\n\nDONE SO FAR\n\(done.isEmpty ? "Nothing yet." : done.joined(separator: "\n"))\n\nChoose the next action for this request."
    }

    /// Points the model at what the request names, when that's on screen.
    private func hint(_ words: String, _ state: ScreenState) -> String {
        guard !isBlind(state), !Self.isQuestion(words), words.split(separator: " ").count < 16 else { return "" }
        let there = Self.named(words, in: state).prefix(3)
        return there.isEmpty ? "" : "\nNAMED IN THE REQUEST: " + there.map { "[\($0.id)] “\($0.label.prefix(60))”" }.joined(separator: ", ")
    }

    // MARK: Asking first

    private func allow(_ risk: Risk?, _ title: String, _ detail: String = "") async throws -> Bool {
        guard let risk else { return true }
        try heldUp()
        let answer = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            var open = true
            let settle: (Bool) -> Void = { yes in
                guard open else { return }
                open = false
                continuation.resume(returning: yes)
            }
            answerApproval = settle
            approval = Approval(risk: risk, title: title, detail: detail)
            mode = .asking
            if spoken { Speech.shared.say(title.count < 140 ? title : "May I do this?"); hearUntil = Date().addingTimeInterval(22); hearAnswer() }
            // No answer means no.
            Task { try? await Task.sleep(for: .seconds(120)); settle(false) }
        }
        answerApproval = nil; approval = nil
        Speech.shared.stop()
        // Answered with a click: stop listening for a yes.
        if voice.listening { voice.cancel() }
        try Task.checkCancellation()
        mode = .working("Working")
        willAct()
        if let app = front, fixture == nil { await Hands.activate(app) }
        return answer
    }

    /// A new note, with only what the user gave for it.
    private func note(_ action: Action) async throws -> Outcome {
        guard let notes = Apps.find("Notes") else { throw Problem("Notes isn’t installed") }
        if await ScreenReader.read(front).bundleID != "com.apple.Notes", let running = try await Apps.open(notes.url), fixture == nil { target = running }
        func page() async -> (NSRunningApplication, Control)? {
            guard let app = front else { return nil }
            let state = await ScreenReader.read(app)
            guard state.bundleID == "com.apple.Notes", let page = state.controls.last(where: { $0.role == "text area" }) else { return nil }
            return (app, page)
        }
        func text(_ page: Control) -> String { AX.string(page.element, kAXValueAttribute).trimmingCharacters(in: .whitespacesAndNewlines) }
        for _ in 0..<20 { if await page() != nil { break }; try Task.checkCancellation(); await Hands.pause(250) }
        guard let app = front else { throw Problem("Notes didn’t open") }
        try await Hands.keys("cmd+n", in: app)
        var fresh: (NSRunningApplication, Control)?
        for _ in 0..<16 {
            try Task.checkCancellation(); await Hands.pause(250)
            if let now = await page(), text(now.1).isEmpty { fresh = now; break }
        }
        // Without an empty page the words would land in an old note.
        guard let (_, empty) = fresh else { throw Problem("Notes didn’t start a new note, so I wrote nothing.") }
        let title = action.string("title"), body = action.string("text"), all = [title, body].filter { !$0.isEmpty }.joined(separator: "\n")
        guard !all.isEmpty else { return Outcome(note: "a new empty note is open", said: "A new note is open.", final: true) }
        guard try await Hands.write(all, into: empty, replacing: false, in: app) else { throw Problem("the new note is open, but the words didn’t get in") }
        await Hands.pause(200)
        guard let now = await page(), Proof.shows(String(all.prefix(40)), among: [text(now.1)]) else { throw Problem("the new note is open, but I can’t see the words in it") }
        return Outcome(note: "the new note holds the text", said: title.isEmpty ? "Your note is written." : "The note “\(title)” is written.", final: true)
    }

    /// Deletes one thing with the app's own command, and checks that it's gone.
    private func delete(_ action: Action, _ state: ScreenState) async throws -> Outcome {
        let app = try need(state), id = action.int("id") ?? 0
        guard let thing = id > 0 ? try control(action, state) : Trash.target(action.string("name"), in: state) else {
            guard let button = Trash.button(in: state) else { throw Problem("I can’t tell which one to delete. Choose it first, or say its name.") }
            guard try await allow(.delete, "Press “\(button.label)”?", "In \(state.appName): \(Trash.short(state.window))") else { return Self.declined }
            try await Hands.press(button, in: app)
            return Outcome(note: "pressed \(button.label)", said: "", settle: 1.5)
        }
        guard try await allow(.delete, "Delete “\(Trash.short(thing.label))”?", "In \(state.appName)") else { return Self.declined }
        // The list may have moved while the question was open.
        let now = await ScreenReader.read(app)
        guard let still = now.controls.first(where: { CFEqual($0.element, thing.element) && $0.label == thing.label }) ?? { let same = now.controls.filter { $0.label == thing.label && $0.role == thing.role }; return same.count == 1 ? same[0] : nil }() else { throw Problem("“\(Trash.short(thing.label))” isn’t there any more, so I deleted nothing.") }
        let before = now.controls.filter { $0.label == thing.label }.count
        // The app's own command works on what is chosen, and only while the list has the cursor.
        var chosen = still
        if still.state == false {
            try await Hands.press(still, in: app); await Hands.pause(500)
            chosen = await ScreenReader.read(app).controls.first { $0.label == thing.label && $0.state == true } ?? still
        }
        var done = false
        if chosen.state == true {
            if let list = AX.element(chosen.element, kAXParentAttribute) { _ = await AX.set(list, kAXFocusedAttribute, kCFBooleanTrue); await Hands.pause(400) }
            let typing = Hands.editableFocus(in: app), all = await Task.detached { Menus.commands(of: app) }.value
            if let item = all.first(where: { Trash.namesThing($0.name) }) ?? (typing ? nil : all.first { Trash.isCommand($0.name) }),
               Trash.target("", in: await ScreenReader.read(app))?.label == thing.label { done = await AX.press(item.item) }
        }
        if !done {
            let offered = await Menus.open(on: AX.elements(chosen.element, kAXChildrenAttribute).first { AX.actions($0).contains("AXShowMenu") } ?? chosen.element, in: app)
            guard let item = offered.first(where: { Trash.isCommand($0.name) }) else {
                if !offered.isEmpty { try? await Hands.keys("escape", in: app) }
                throw Problem("\(state.appName) offers no Delete for this." + (offered.isEmpty ? "" : " Its menu has: \(offered.map(\.name).prefix(10).joined(separator: ", "))"))
            }
            _ = await AX.press(item.item)
        }
        var confirmed = false
        for _ in 0..<16 {
            await Hands.pause(250)
            let after = await ScreenReader.read(app)
            if let question = Trash.question(after) {
                guard !confirmed else { continue }
                guard let yes = question.yes else { return Outcome(note: "the app asks: \(question.says)", said: "\(state.appName) asks: \(question.says.prefix(200)) That one is for you to answer.", final: true) }
                _ = await AX.press(yes.element); confirmed = true; continue
            }
            // Gone means the list is there and the thing isn't in it.
            if after.controls.contains(where: { $0.role == thing.role }), after.controls.filter({ $0.label == thing.label }).count < before { return Outcome(note: "deleted", said: "Deleted “\(Trash.short(thing.label))”.", final: true) }
        }
        throw Problem("I chose Delete, but “\(Trash.short(thing.label))” is still there.")
    }

    private var careful: Risk? { UserDefaults.standard.bool(forKey: "askAlways") ? .every : nil }
    private static let declined = Outcome(note: "The user said no. Choose done and say it wasn’t done.", said: "Okay, I left that alone.", final: true)

    // MARK: Doing

    private func need(_ state: ScreenState) throws -> NSRunningApplication {
                guard let app = state.app else { throw Problem("no app is in front") }
        return app
    }
    private func control(_ action: Action, _ state: ScreenState) throws -> Control {
        guard let id = action.int("id"), let control = state.control(id) else { throw Problem("there is no control with that id in SCREEN") }
        return control
    }

    /// Has the user let Tappy use this app? If not, macOS asks them by name,
    /// and Tappy waits a while for the answer.
    private func permit(_ app: NSRunningApplication?) async throws {
        guard let app, fixture == nil, !Permit.allows(app) else { return }
        let name = app.localizedName ?? "this app"
        mode = .working("Allow \(name) for Tappy, then I’ll go on")
        Permit.ask([app.bundleIdentifier].compactMap { $0 })
        for _ in 0..<90 {
            await Hands.pause(500); try Task.checkCancellation()
            if Permit.allows(app) { await Hands.activate(app); await Hands.pause(400); return }
        }
        throw Denied(message: "Tappy isn’t allowed to use \(name) yet. Open Tappy’s Settings and press Allow next to it, then ask again.")
    }
    /// The app in front shows Tappy nothing: not allowed yet, or built that way.
    private func isBlind(_ state: ScreenState) -> Bool {
        if fixture != nil { return ScreenReader.hidden }
        guard let app = state.app, app.processIdentifier != getpid() else { return false }
        return !Permit.allows(app) || state.controls.isEmpty && app.bundleURL.map(ScreenReader.mustStartOpen) == true
    }
    /// Gets to see inside: asks for permission, or for a restart that shows it.
    private func openEyes(_ state: ScreenState) async throws -> ScreenState {
        if fixture != nil { ScreenReader.hidden = false; return await ScreenReader.read(state.app) }
        let allowedBefore = state.app.map(Permit.allows) ?? true
        try await permit(state.app)
        var now = await ScreenReader.read(state.app)
        if !allowedBefore, let app = state.app {
            // A freshly allowed app fills in bit by bit.
            for _ in 0..<20 where now.controls.count < 9 { await Hands.pause(400); try Task.checkCancellation(); now = await ScreenReader.read(app) }
            now = await ScreenReader.settled({ app }, atMost: 4)
        }
        guard isBlind(now), let app = state.app, let url = app.bundleURL else { return now }
        let name = app.localizedName ?? "this app"
        // Reading it asked it to open up. That takes a while the first time,
        // and only happens with its window in front.
        mode = .working("Looking inside \(name)")
        await Hands.activate(app); let began = Date()
        while Date().timeIntervalSince(began) < 20 {
            await Hands.pause(500); try Task.checkCancellation()
            now = await ScreenReader.read(app)
            if now.controls.count > 8 { trail.append("saw inside \(name) after \(Int(Date().timeIntervalSince(began))) s"); return await ScreenReader.settled({ app }, atMost: 3) }
        }
        guard try await allow(.every, "Restart \(name)?", "\(name) hides what’s inside it from Tappy until it starts again. This takes a few seconds and stops anything playing.") else {
            throw Denied(message: "I can’t see inside \(name) until it restarts, so I left it as it is.")
        }
        mode = .working("Restarting \(name)")
        app.terminate()
        for _ in 0..<60 where !app.isTerminated { await Hands.pause(200); try Task.checkCancellation() }
        guard app.isTerminated else { throw Denied(message: "\(name) didn’t close. Close it yourself, then ask again.") }
        await Hands.pause(500)
        guard let fresh = try await Apps.open(url) else { throw Denied(message: "\(name) didn’t start again.") }
        target = fresh
        for _ in 0..<30 {
            now = await ScreenReader.read(fresh); try Task.checkCancellation()
            if now.controls.count > 8 { return await ScreenReader.settled({ fresh }, atMost: 3) }
            await Hands.pause(500)
        }
        throw Denied(message: "\(name) is open again, but I still can’t see inside it.")
    }

    /// Controls that help to find something, rather than being something else.
    private static func leadsOn(_ control: Control) -> Bool {
        control.role == "disclosure" || Memory.plainName(control.label).range(of: "\\b(search|find|more|all|next|previous|back|expand|collapse|menu|browse|library|sidebar|projects|playlists|folders|files|chats|history|recents?)\\b", options: .regularExpression) != nil
    }
    /// “Open the November folder”, and it's right there: no thinking needed.
    private func inSight(_ words: String, _ state: ScreenState) -> Control? {
        let said = Quick.clean(words)
        guard state.app != nil, let start = said.range(of: "^(?:(?:i )?(?:need|want) (?:you )?to )?(?:open|go to|switch to|show me|select)(?: up)? ", options: [.regularExpression, .caseInsensitive]),
              said.range(of: "\\b(and|then|new|file|website|app|finder|downloads|documents)\\b", options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
        let name = String(said[start.upperBound...])
        guard Apps.find(name) == nil, Apps.site(name) == nil, name.split(separator: " ").count < 9 else { return nil }
        let there = Self.named(name, in: state).filter { control in Memory.plainName(name).split(separator: " ").contains { Memory.plainName(control.label).contains($0) } }
        guard let best = there.first, !["checkbox", "switch"].contains(best.role), Risk.click(best) == nil else { return nil }
        // Two things with that name need a choice.
        return there.dropFirst().contains { Memory.plainName($0.label) == Memory.plainName(best.label) } ? nil : best
    }

    /// Uses the player's own buttons where they can be seen. They say whether
    /// it plays, and work when key presses aren't allowed.
    private func media(_ key: String, _ state: ScreenState) async throws -> Outcome {
        var players = [state]
        if fixture == nil {
            for id in ["com.spotify.client", "com.apple.Music"] where state.bundleID != id {
                if let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first, Permit.allows(app) { players.append(await ScreenReader.read(app)) }
            }
        }
        if fixture == nil, ["play", "pause"].contains(key), let app = state.app, let video = Web.player(key, state) {
            guard let button = video.button else { return Outcome(note: "already", said: key == "pause" ? "It’s already paused." : "It’s already playing.") }
            try await Hands.press(button, in: app)
            return Outcome(note: "pressed \(button.label)", said: key == "pause" ? "Paused." : "Playing.")
        }
        for player in players {
            guard let app = player.app else { continue }
            let name = { (control: Control) in Memory.plainName(control.label) }
            // The player's Play sits in one row with Next and Previous.
            guard let beside = player.controls.first(where: { ["next", "previous", "next track", "previous track", "skip forward", "skip back"].contains(name($0)) }) else { continue }
            let row = player.controls.filter { abs($0.frame.midY - beside.frame.midY) < 14 }
            // Play and pause are one button, and its name can be out of date.
            // Whether there's sound can't.
            if key != "next", key != "previous", fixture == nil, let button = row.first(where: { ["play", "pause"].contains(name($0)) }) {
                let on = key != "pause"
                if Sound.comes(from: app) == on { return Outcome(note: on ? "already playing" : "already paused", said: on ? "It’s already playing." : "It’s already paused.") }
                try await Hands.press(button, in: app)
                guard await Sound.becomes(on, from: app, within: 6) else { throw Problem("\(player.appName) didn’t \(on ? "start playing" : "pause")") }
                return Outcome(note: on ? "playing" : "paused", said: on ? "Playing." : "Paused.")
            }
            let wanted = ["next": ["next", "next track", "skip forward"], "previous": ["previous", "previous track", "skip back"], "pause": ["pause"]][key] ?? ["play"]
            if let button = row.first(where: { wanted.contains(name($0)) }) {
                try await Hands.press(button, in: app)
                return Outcome(note: "pressed \(button.label) in \(player.appName)", said: ["pause": "Paused.", "next": "Next one.", "previous": "Previous one."][key] ?? "Playing.")
            }
        }
        guard Permit.keys || fixture != nil else { throw Problem("I can’t see a player I’m allowed to use. Open Spotify or Music, allow it in Tappy’s Settings, then ask again.") }
        Hands.media(["next": 17, "previous": 18][key] ?? 16)
        return Outcome(note: "done", said: "")
    }

    static func isGivingUp(_ said: String) -> Bool {
        said.range(of: "\\b(can(?:no|['’])t|cannot|can not|could(?: not|n['’]t)|unable|(?:didn|don|doesn)['’]t (?:find|see|exist)|isn['’]t (?:there|here|in|on|visible|available)|not (?:find|found|able|installed|visible|accessible|available|on (?:this|the) screen)|no (?:folder|file|playlist|item)|there(?: is|['’]s| are|re) no|you (?:can|could|may|might|need|will need|should))\\b", options: [.regularExpression, .caseInsensitive]) != nil
    }
    static func isQuestion(_ words: String) -> Bool {
        words.range(of: "^\\W*(?:(?:hey|ok|okay|so|and|now)\\W+(?:tappy\\W+)?)?(what|where|when|who|whose|why|how|which|is|are|am|do|does|did|should|was|were)\\b", options: [.regularExpression, .caseInsensitive]) != nil
    }
    /// Controls whose name is what was said, best first. “November 2026
    /// financial folder” finds “Spring 2027 Forecasts”.
    static func named(_ said: String, in state: ScreenState) -> [Control] {
        let filler: Set<String> = ["the", "a", "an", "my", "me", "folder", "file", "project", "playlist", "chat", "tab", "page", "button", "item", "called", "named", "open", "play", "go", "to", "in", "on", "of", "and", "please", "can", "you", "i", "need", "want", "click", "press", "show", "select", "then", "from", "left", "right", "side", "sidebar", "it", "that", "this", "there", "ok", "okay", "for", "is", "with", "start", "now", "put", "listen", "some", "up", "switch"]
        func stem(_ text: String) -> [String] { Memory.plainName(text).split(separator: " ").map(String.init).filter { !filler.contains($0) }.map { $0.count > 3 && $0.hasSuffix("s") ? String($0.dropLast()) : $0 } }
        let wanted = Set(stem(said)); guard !wanted.isEmpty else { return [] }
        return state.controls.filter { !$0.editable && !$0.secure }.compactMap { control -> (Control, Double)? in
            // A row often goes on after its name: “Liked Songs, Playlist, 412 songs”.
            let words = stem(control.label); guard !words.isEmpty else { return nil }
            let head = Set(words.prefix(wanted.count)), all = Set(words)
            let missing = wanted.subtracting(all).count, extra = all.subtracting(wanted).count
            if missing == 0 { return (control, 2 - Double(extra) / 20 + (head == wanted ? 0.5 : 0)) }
            // The request says more than the name does. Two of its words make a name.
            guard extra == 0, all.count > 1 else { return nil }
            return (control, 1 + Double(all.count) / 20)
        }.sorted { $0.1 > $1.1 }.map(\.0)
    }

    struct Denied: LocalizedError { let message: String; var errorDescription: String? { message } }

    func execute(_ action: Action, _ seen: ScreenState) async throws -> Outcome {
        isWriting = ["type", "fill", "rewrite", "email", "message", "ask_ai"].contains(action.name)
        defer { isWriting = false }
        let action = await pointed(action)
        if let wouldDo, !["look", "done", "ask", "nothing", "wait"].contains(action.name) {
            wouldDo(action, action.int("id").flatMap { seen.control($0) })
            return Outcome(note: "only looking", said: "ONLY LOOKING", final: true)
        }
        let outcome = try await proven(action, seen, carryOut(action, seen))
        if ["type", "fill"].contains(action.name), action.string("text").count > 40 { lastDraft = action.string("text") }
        if action.name == "email", !outcome.final, !action.string("body").isEmpty, lastDraft.isEmpty || !outcome.note.hasPrefix("The reply") { lastDraft = action.string("body") }
        if !["look", "wait", "done", "ask", "nothing", "point", "numbers"].contains(action.name) { acted.append("\(action.summary): \(outcome.note.prefix(120))") }
        return outcome
    }
    /// Pressed without anything changing, and boxes that didn't keep their text.
    private var idle: [String] = [], unkept: [String] = []
    /// The last answer was that something didn't work.
    private var failed = false
    private var looping = false
    private func failure(_ said: String) -> Outcome { failed = true; trail.append("not confirmed"); return Outcome(note: said, said: said, final: true) }

    /// Looks whether an action did what it says before anyone is told so.
    /// Opening, switching and typing are tried once more. Presses never are: a
    /// slow button pressed twice orders twice.
    private func proven(_ action: Action, _ seen: ScreenState, _ outcome: Outcome) async throws -> Outcome {
        switch action.name {
        case "open_app":
            guard let app = Apps.find(action.string("app")), outcome.note.hasSuffix("is in front.") else { return outcome }
            func there(_ tries: Int) async -> Bool {
                for turn in 0..<tries {
                    // Stopped, or something else was asked for: not our business any more.
                    if Task.isCancelled { return true }
                    if turn > 0 { await Hands.pause(200) }
                    if fixture == nil {
                        // Once is enough: the user may have gone elsewhere since.
                        guard let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL?.standardizedFileURL == app.url.standardizedFileURL }) else { continue }
                        if running.isActive || NSWorkspace.shared.frontmostApplication?.processIdentifier == running.processIdentifier || running.isFinishedLaunching && target?.processIdentifier == running.processIdentifier && !running.isHidden { return true }
                    } else if Memory.plainName(await ScreenReader.read(front).appName) == Memory.plainName(app.name) { return true }
                }
                return false
            }
            if await there(6) { try Task.checkCancellation(); return outcome }
            try Task.checkCancellation(); trail.append("once more"); if let running = try await Apps.open(app.url), fixture == nil { target = running }
            return await there(10) ? outcome : failure("\(app.name) didn’t open. I tried twice.")

        case "open_url", "search_web":
            guard !outcome.final else { return outcome }
            var page = await ScreenReader.read(front)
            guard ScreenReader.isBrowser(page.bundleID), Proof.isErrorPage(page) else { return outcome }
            // A page on its way can show the old error for a moment.
            await Hands.pause(1500); page = await ScreenReader.read(front)
            return Proof.isErrorPage(page) ? failure("The page didn’t load. The browser shows an error, so check the address or your connection.") : outcome

        case "turn":
            guard outcome.note == "switched", let control = action.int("id").flatMap({ seen.control($0) }), let app = seen.app else { return outcome }
            let on = action.flag("on")
            func stays() async -> Bool { await Hands.pause(500); return AX.number(AX.value(control.element, kAXValueAttribute)).map { ($0 != 0) == on } ?? true }
            if await stays() { return outcome }
            try Task.checkCancellation(); trail.append("once more"); _ = try? await Hands.write(on ? "on" : "off", into: control, replacing: true, in: app)
            return await stays() ? outcome : failure("“\(control.label)” didn’t stay \(on ? "on" : "off"). It switched back.")

        case "click":
            guard !outcome.final, let control = action.int("id").flatMap({ seen.control($0) }), !control.label.isEmpty, !control.editable, let app = seen.app else { return outcome }
            guard !isBlind(seen), seen.controls.count > 2 else { return outcome }
            if ["checkbox", "switch"].contains(control.role) { return outcome }
            // A page needs longer than an app's own window.
            let end = Date().addingTimeInterval(control.web ? 4 : 2.2)
            let playing = Memory.plainName(control.label).hasPrefix("play")
            while Date() < end {
                try Task.checkCancellation()
                if fixture == nil, NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier { return outcome }
                let now = await ScreenReader.read(front)
                if now.fingerprint != seen.fingerprint || now.controls.count != seen.controls.count { return outcome }
                if playing, fixture == nil, Sound.comes(from: app) { return outcome }
                await Hands.pause(250)
            }
            // Open already, by the look of the window's title or its heading.
            let name = Memory.plainName(control.label)
            if name.count > 3, (Memory.plainName(seen.window) + " ").hasPrefix(name + " ") || seen.lines.contains(where: { !$0.hasPrefix("[") && Memory.plainName($0.replacingOccurrences(of: "^\\w+ ", with: "", options: .regularExpression)) == name }) { return outcome }
            idle.append(control.label)
            // With one thing asked for, going on would only press something else.
            if !looping || !isCompound && (Self.isWhatWasNamed(control.label, in: request) || Self.shares(control.label, request)) { return failure("I pressed “\(control.label.prefix(60))”, but nothing changed on the screen. It may not have worked.") }
            return Outcome(note: "“\(control.label)” was pressed, but nothing changed on the screen. Don’t say it worked, and don’t press something else instead.", settle: 0.5)
        default: return outcome
        }
    }
    /// The answer the model wants to give, held against what really happened.
    private func honest(_ said: String) -> String {
        guard !Self.isQuestion(request) else { return said }
        let lost = unkept.isEmpty ? "" : "\(Proof.list(unkept)) didn’t keep what I put in."
        guard !idle.isEmpty || !lost.isEmpty else { return said }
        failed = true
        let dead = idle.isEmpty ? "" : "I pressed \(Proof.list(idle)), but nothing changed on the screen, so check that part."
        let news = [dead, lost].filter { !$0.isEmpty }.joined(separator: " ")
        // Nothing worked at all, so there's nothing else worth saying.
        let worked = pressed.contains { press in !idle.contains(press.label) } || !written.isEmpty && unkept.isEmpty
        return worked && !Proof.admits(said) ? said + " But " + news : news
    }

    /// “Write that date down” without the date in it: written again with the
    /// answer in front of it.
    private func pointed(_ action: Action) async -> Action {
        guard action.name == "type", !lastAnswer.isEmpty, Self.pointer(request) != "that" || request.range(of: "\\b(that|this|it|those|these|them)\\b", options: [.regularExpression, .caseInsensitive]) != nil else { return action }
        let text = action.string("text"), facts = Self.facts(lastAnswer, besides: request)
        guard !facts.isEmpty, !facts.contains(where: { Memory.plainName(text).contains($0) }), let better = await engine.jot(lastAnswer, request.replacingOccurrences(of: "\\s+in \\p{Lu}[\\w ]*[.]?$", with: "", options: .regularExpression)), facts.contains(where: { Memory.plainName(better).contains($0) }) else { return action }
        var args = action.args; args["text"] = better
        return Action(name: action.name, args: args)
    }
    /// Names, days and numbers in an answer that the user didn't say.
    static func facts(_ answer: String, besides said: String) -> [String] {
        let known = Set(Memory.plainName(said).split(separator: " ").map(String.init))
        return answer.split(whereSeparator: { $0.isWhitespace }).enumerated().filter { place, word in word.contains(where: \.isNumber) || place > 0 && word.first?.isUppercase == true }
            .flatMap { Memory.plainName(String($1)).split(separator: " ").map(String.init) }.filter { !known.contains($0) && ($0.count > 2 || $0.contains(where: \.isNumber)) }
    }
    private func carryOut(_ action: Action, _ seen: ScreenState) async throws -> Outcome {
        var state = seen
        if ["look", "click", "turn", "click_at", "pick", "double_click", "right_click", "delete", "menu", "type", "fill", "press", "scroll", "rewrite", "dictate", "point", "numbers"].contains(action.name), isBlind(state) {
            state = try await openEyes(state)
            if action.name == "look" { return Outcome(note: "SCREEN now shows what’s in \(state.appName). Go on with the request.") }
        }
        if ["click", "turn", "click_at", "pick", "double_click", "right_click", "delete", "menu", "type", "fill", "press", "scroll", "rewrite", "dictate"].contains(action.name), fixture == nil || Hands.testing != nil { try await Hands.waitForUser() }
        switch action.name {
        case "done", "ask":
            let text = action.string(action.name == "done" ? "say" : "question")
            return Outcome(note: text, said: text.isEmpty ? "Done." : text, final: true)
        case "nothing": return Outcome(note: "", said: "", final: true)
        case "wait": return Outcome(note: "waited", settle: 3)

        case "open_app":
            if Apps.find(action.string("app")) == nil, let site = Apps.site(action.string("app")) { return try await open(site, "\(site.host() ?? "The site") is open.") }
            guard let app = Apps.find(action.string("app")) else { throw Problem("no app called “\(action.string("app"))” is installed") }
            // Here already, for one because the request grew while it was opening.
            if !state.windowFrame.isEmpty, Bundle(url: app.url)?.bundleIdentifier == state.bundleID, fixture != nil || NSWorkspace.shared.frontmostApplication?.bundleIdentifier == state.bundleID { return Outcome(note: "\(app.name) is in front.") }
            if let running = try await Apps.open(app.url), fixture == nil { target = running }
            return Outcome(note: "\(app.name) is in front.", settle: 3)
        case "quit":
            guard let app = Apps.find(action.string("app")), let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL?.standardizedFileURL == app.url.standardizedFileURL }) else {
                return Outcome(note: "not running", said: "\(action.string("app")) isn’t open.", final: true)
            }
            // A normal quit, so the app can still ask about unsaved work.
            running.terminate()
            return Outcome(note: "asked it to quit", said: "Closing \(app.name).")
        case "minimize":
            guard let app = Apps.find(action.string("app")), let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL?.standardizedFileURL == app.url.standardizedFileURL }) else {
                return Outcome(note: "not running", said: "\(action.string("app")) isn’t open.", final: true)
            }
            for window in AX.elements(AXUIElementCreateApplication(running.processIdentifier), kAXWindowsAttribute) { await AX.set(window, kAXMinimizedAttribute, kCFBooleanTrue) }
            return Outcome(note: "minimized it", said: "\(app.name) is minimized.", final: true)
        case "open_url":
            guard let url = Apps.address(action.string("url")) else { throw Problem("that isn’t a web address") }
            // A page could try to smuggle details out through an address.
            let parts: [Substring] = (url.host() ?? "").split(separator: ".")
            let site = String(parts.max { $0.count < $1.count } ?? "")
            let known = Memory.plainName(request).replacingOccurrences(of: " ", with: "").contains(site.lowercased())
            let risky = !known && (url.query() != nil || url.path().count > 60)
            guard try await allow(risky ? .every : careful, "Open this address?", url.absoluteString) else { return Self.declined }
            return try await open(url, "The page is open.")
        case "open_item":
            let name = action.string("name")
            // What the user can see comes before anything else with that name.
            if let app = state.app {
                let wanted = Memory.plainName(name)
                let seen = state.controls.filter { !$0.editable && !wanted.isEmpty && (Memory.plainName($0.label) == wanted || Memory.plainName($0.label).hasPrefix(wanted + " ")) }
                if seen.count == 1, state.bundleID == "com.apple.finder", let frame = AX.frame(seen[0].element) {
                    guard try await allow(seen[0].label.range(of: "\\.(app|pkg|dmg|command|sh|workflow|scpt|terminal)$", options: [.regularExpression, .caseInsensitive]) != nil ? .run : careful, "Open \(seen[0].label)?") else { return Self.declined }
                    try await Hands.click(CGPoint(x: frame.midX, y: frame.midY), in: app, times: 2)
                    return Outcome(note: "\(seen[0].label) was opened.", said: "\(seen[0].label) is open.", settle: 2)
                }
            }
            // Something with that name in the app in front is what was meant.
            if state.bundleID != "com.apple.finder", let there = Self.named(name, in: state).first {
                return try await execute(Action(name: "click", args: ["id": there.id]), state)
            }
            guard let file = await Apps.file(name) else {
                if isBlind(state) {
                    state = try await openEyes(state)
                    guard let there = Self.named(name, in: state).first else { return Outcome(note: "no file has that name. SCREEN now shows what’s in \(state.appName), so look for it there and scroll if needed.") }
                    return try await execute(Action(name: "click", args: ["id": there.id]), state)
                }
                sought = name
                throw Problem("no file or folder called “\(name)” is on this Mac. If it could be something in \(state.appName), look for it in SCREEN and click it")
            }
            // Opening a program or script would run it.
            let values = try? file.resourceValues(forKeys: [.contentTypeKey])
            let runs = values?.contentType.map { $0.conforms(to: .executable) || $0.conforms(to: .script) || $0.conforms(to: .application) || $0.conforms(to: .diskImage) } ?? false
            guard try await allow(runs || ["pkg", "dmg", "command", "workflow"].contains(file.pathExtension) ? .run : careful, "Open \(file.lastPathComponent)?", file.path) else { return Self.declined }
            _ = Apps.hand(file)
            await Hands.pause(700)
            return Outcome(note: "\(file.lastPathComponent) is open.", said: "\(file.lastPathComponent) is open.", settle: 2)
        case "search_web":
            var url = URLComponents(string: "https://www.google.com/search")!
            url.queryItems = [URLQueryItem(name: "q", value: action.string("query"))]
            return try await open(url.url!, "Google shows results for “\(action.string("query"))”.", say: "Here’s what Google found.")

        case "volume": return try volume(action)
        case "media":
            return try await media(action.string("key"), state)

        case "click":
            let app = try need(state)
            var control = try control(action, state)
            if Memory.plainName(control.label) == "play" {
                // A bare Play goes on with what was playing before.
                if let right = Self.named(request, in: state).first(where: { Memory.plainName($0.label).hasPrefix("play ") }) { control = right }
            }
            // “November” isn't what someone who said “December” wants.
            if let sought, !control.label.isEmpty, Self.named(sought, in: state).allSatisfy({ $0.id != control.id }), !Self.leadsOn(control) {
                throw Problem("“\(control.label)” is not “\(sought)”, so it wasn’t clicked. Scroll or search once for the right one, or choose done and say it isn’t there")
            }
            if Web.listens(control.label), request.range(of: "\\b(voice|speak|say|talk|microphone|mic|record)\\b", options: [.regularExpression, .caseInsensitive]) == nil { throw Problem("“\(control.label)” turns on the microphone, which wasn’t asked for. Use type in the search box instead") }
            // A page can talk the model into buying. Only the user can ask for that.
            if Proof.buys(control.label), !Proof.buys(request) { throw Problem("the user didn’t ask to buy or pay for anything, so “\(control.label)” wasn’t pressed. If the request is done, choose done") }
            // Opening a menu gets nowhere. Picking from it does.
            if control.role == "pop up button" { throw Problem("[\(control.id)] is a menu. Use fill with id \(control.id) and the option you want as text") }
            // The user sees which one is meant before saying yes.
            if control.label.isEmpty, let frame = AX.frame(control.element) { Marks.point(at: frame, "This one?") }
            // However it was put: what was picked by its looks and is called
            // something else gets a question.
            let guessed = Self.needsEyes(request) && !Self.shares(control.label, request)
            let named = Self.isWhatWasNamed(control.label, in: request) && !guessed || Icons.find(request, in: state.controls)?.id == control.id || Web.isOnlyLink(control, request, state) || Web.isResult(control, request, state)
            guard try await allow(Risk.click(control) ?? (named ? careful : .unknown), "\(control.label.isEmpty ? "Press a button with no name" : "Press “\(control.label)”")?", (Risk.click(control) == .send ? Mail.account(on: state).map { "From \($0)\n" } ?? "" : "") + "In \(state.appName)\(state.window.isEmpty ? "" : " · \(state.window)")") else { return Self.declined }
            // A switch pressed twice is back where it began.
            let flips = ["checkbox", "switch"].contains(control.role)
            if flips, flipped.contains(where: { CFEqual($0, control.element) }) { throw Problem("“\(control.label)” was already switched for this request and is now \(control.state == true ? "on" : "off"). Choose done") }
            // Added to the cart once is what was asked for.
            let again = pressed.contains { CFEqual($0.element, control.element) || !control.label.isEmpty && $0.label == control.label && $0.frame == control.frame }
            if again, !Self.leadsOn(control), request.range(of: "\\b(twice|again|times|more|two|three|four|five|six|\\d+)\\b", options: [.regularExpression, .caseInsensitive]) == nil {
                throw Problem("“\(control.label)” was already pressed for this request, and once is enough. Choose done, or go on with what is left")
            }
            // Pressing the open side panel again would close it.
            if control.role == "radio button" || control.role == "tab", control.state == true { return Outcome(note: "“\(control.label)” is already open. If that was the request, choose done.") }
            try await Hands.press(control, in: app)
            pressed.append(control)
            if flips {
                flipped.append(control.element)
                await Hands.pause(250)
                let now = AX.number(AX.value(control.element, kAXValueAttribute)).map { $0 != 0 ? "on" : "off" } ?? "switched"
                return Outcome(note: "“\(control.label)” is now \(now). Don’t click it again.", settle: 2)
            }
            return Outcome(note: control.label.isEmpty ? "clicked number \(control.id). If that was the point of the request, choose done." : "clicked “\(control.label)”. Check SCREEN for what changed.", settle: 2)
        case "click_at":
            let app = try need(state)
            guard let x = action.int("x"), let y = action.int("y"), !state.windowFrame.isEmpty else { throw Problem("that point isn’t on the screen") }
            let point = CGPoint(x: state.windowFrame.minX + state.windowFrame.width * Double(min(1000, max(0, x))) / 1000,
                                y: state.windowFrame.minY + state.windowFrame.height * Double(min(1000, max(0, y))) / 1000)
            let under = ScreenReader.name(at: point, in: app)
            let editable = ["AXTextField", "AXTextArea", "AXComboBox"].contains(under?.role)
            let risk = editable ? nil : (under?.label ?? "").isEmpty ? Risk.unknown : Risk.named(under!.label)
            guard try await allow(risk ?? careful, (under?.label ?? "").isEmpty ? "Click here?" : "Press “\(under!.label.prefix(60))”?", "In \(state.appName)") else { return Self.declined }
            try await Hands.click(point, in: app)
            return Outcome(note: "clicked. To type where the cursor is, use type with id 0.", settle: 2)
        case "scroll":
            _ = try need(state)
            var way = action.string("direction")
            // “A little more” carries on the last scroll.
            if way == "more" { way = Date().timeIntervalSince(lastScroll.date) < 30 ? lastScroll.way : "down" }
            lastScroll = (Date(), way)
            try await Hands.scroll(down: way != "up", over: state)
            return Outcome(note: "scrolled", said: "", settle: 1)
        case "delete": return try await delete(action, state)
        case "note": return try await note(action)
        case "menu":
            let app = try need(state), wanted = action.string("command"), all = await Task.detached { Menus.commands(of: app) }.value
            guard let found = Menus.named(wanted, in: all) else {
                let words = Set(Memory.plainName(wanted).split(separator: " ")), near = all.map(\.name).filter { !words.isDisjoint(with: Memory.plainName($0).split(separator: " ")) }
                throw Problem("\(state.appName) has no “\(wanted)” in its menus now." + (near.isEmpty ? "" : " It has: \(near.prefix(8).joined(separator: ", "))"))
            }
            guard try await allow(Risk.named(found.name) ?? careful, "Choose “\(found.name)”?", "In \(state.appName)") else { return Self.declined }
            guard await AX.press(found.item) else { throw Problem("“\(found.name)” couldn’t be chosen.") }
            return Outcome(note: "chose \(found.name)", settle: 1.5)
        case "double_click", "right_click":
            let app = try need(state), control = try control(action, state), right = action.name == "right_click"
            guard let frame = AX.frame(control.element) else { throw Problem("that control is gone") }
            guard try await allow(right ? careful : Risk.click(control) ?? careful, "Double-click “\(control.label)”?", "In \(state.appName)") else { return Self.declined }
            try await Hands.click(CGPoint(x: frame.midX, y: frame.midY), in: app, right: right, times: right ? 1 : 2)
            return Outcome(note: "clicked", said: "", settle: 1)
        case "point":
            _ = try need(state)
            let control = try control(action, state)
            guard let frame = AX.frame(control.element) else { throw Problem("that control is gone") }
            await Pointer.go(to: Pointer.spot(in: frame))
            Marks.point(at: frame, control.label)
            let words = action.string("say")
            return Outcome(note: "shown to the user", said: words.isEmpty ? "Here it is." : words, final: true)
        case "turn":
            let app = try need(state), control = try control(action, state), on = action.flag("on"), word = on ? "on" : "off"
            if control.state == on { return Outcome(note: "already \(word)", said: "\(control.label) is already \(word).", final: true) }
            guard try await allow(Risk.click(control) ?? careful, "Turn \(word) “\(control.label)”?", "In \(state.appName)") else { return Self.declined }
            guard try await Hands.write(word, into: control, replacing: true, in: app) else { throw Problem("\(control.label) didn’t switch \(word).") }
            return Outcome(note: "switched", said: "\(control.label) is \(word).", final: true)
        case "numbers":
            _ = try need(state)
            if action.flag("hide") { numbered = []; Marks.clear(); return Outcome(note: "hidden", said: "", final: true) }
            numbered = state.controls
            guard !numbered.isEmpty else { throw Problem("There are no buttons to number here.") }
            Marks.number(numbered)
            return Outcome(note: "numbered", said: "Say “click” and a number.", final: true)
        case "pick":
            let app = try need(state)
            guard let number = action.int("number"), let old = numbered.first(where: { $0.id == number }) else { throw Problem("Say “show numbers” first.") }
            // The same button as when it was numbered, or nothing.
            guard let control = state.controls.first(where: { CFEqual($0.element, old.element) && $0.label == old.label }) else { numbered = []; Marks.clear(); throw Problem("That button changed. Say “show numbers” again.") }
            numbered = []; Marks.clear()
            guard try await allow(Risk.click(control) ?? careful, control.label.isEmpty ? "Press number \(number)?" : "Press “\(control.label)”?", "In \(state.appName)") else { return Self.declined }
            try await Hands.press(control, in: app)
            return Outcome(note: "clicked", said: "", settle: 1)
        case "press":
            let app = try need(state), keys = action.string("keys")
            guard Hands.parse(keys) != nil else { throw Problem("“\(keys)” isn’t a key") }
            if keys.range(of: "^(?:cmd\\+)?(?:return|enter)$", options: [.regularExpression, .caseInsensitive]) != nil, Risk.holdsBack(state, request), Hands.editableFocus(in: app) {
                throw Problem("the user didn’t ask to send anything. The words are in the box, so choose done")
            }
            guard try await allow(Risk.press(keys, in: state, request: request, field: ScreenReader.focused(in: app).flatMap { now in state.controls.first { CFEqual($0.element, now) } }) ?? careful, "Press \(keys)?", "In \(state.appName)") else { return Self.declined }
            try await Hands.keys(keys, in: app)
            return Outcome(note: "pressed \(keys)", said: "", settle: 1.5)

        case "dictate":
            let app = try need(state)
            try await findPage(in: app, state)
            guard try await allow(Risk.typing(in: await ScreenReader.read(app), field: await focus(in: app)) ?? careful, "Type this?", action.string("text")) else { return Self.declined }
            let text = action.string("text"), spot = await focus(in: app), start = spot.map { AX.string($0.element, kAXValueAttribute) } ?? ""
            /// Only an app's own text box can be trusted to tell. nil if it can't.
            var partly = false
            func arrived() async -> Bool? {
                guard let spot, spot.editable, !spot.web, !spot.secure else { return nil }
                await Hands.pause(450)
                let now = AX.string(spot.element, kAXValueAttribute)
                if now == start { return false }
                // Corrected spelling is fine. Most of it missing isn't.
                partly = !Hands.holds(spot, text) && Double(now.count - start.count) < Double(text.count) * 0.6 && ScreenReader.focused(in: app).map { AX.string($0, kAXSelectedTextAttribute).isEmpty } == true && start.count < now.count
                return true
            }
            for attempt in 0..<2 {
                try await Hands.type(text, in: app, softReturn: Risk.isMessenger(state.bundleID))
                let landed = await arrived()
                if landed != false {
                    // In a chat the next step is sending, which stays the user's.
                    let chat = spot.map { ["text area", "text field"].contains($0.role) && $0.label.range(of: "\\b(?:message|prompt|chat|reply|ask|work with)\\b", options: [.regularExpression, .caseInsensitive]) != nil } ?? false
                    return partly ? failure("Only part of that stayed on the page, so check it.") : Outcome(note: "typed", said: chat && spoken ? "Written, not sent." : "")
                }
                if attempt == 0 { try Task.checkCancellation(); trail.append("once more") }
            }
            return failure("The words didn’t stay on the page. I tried twice.")
        case "type": return try await type(action, state)
        case "fill": return try await fill(action, state)

        case "rewrite":
            let app = try need(state), text = action.string("text")
            guard !state.selection.isEmpty else { throw Problem("no text is selected") }
            guard try await allow(Risk.isTerminal(state.bundleID) ? .run : careful, "Replace the selected text?", text) else { return Self.declined }
            try await Hands.replace(state.selection, with: text, in: app, softReturn: Risk.isMessenger(state.bundleID) || ScreenReader.isBrowser(state.bundleID))
            return Outcome(note: "the selected text was replaced.", said: "Done. Say “undo” if you liked it better before.", final: true)

        case "email": return try await email(action)
        case "message": return try await message(action)
        case "ask_ai":
            // The user's words leave this Mac only when they name a chatbot.
            let followUp = request.range(of: "\\b(ask|tell|have|get) it\\b", options: [.regularExpression, .caseInsensitive]) != nil
            guard Self.namesChatbot(request) || followUp && Self.namesChatbot(talk.last?.request ?? "") else { throw Problem("the user didn’t name a chatbot. Answer it yourself with done") }
            return try await askAI(action, state)

        case "look":
            return Outcome(note: Self.about(picture: state), image: try await ScreenReader.picture(of: state))
        case "remember":
            guard request.range(of: "remember|save|note|keep in mind|don['’]?t forget|store", options: [.regularExpression, .caseInsensitive]) != nil else { throw Problem("the user didn’t ask to remember anything") }
            let fact = action.string("fact")
            guard !People.isSecret(fact), !People.isSecret(request) else { return Outcome(note: "not saved: private", said: "I don’t save passwords, codes or card numbers. A password manager is the place for those.", final: true) }
            if let learned = memory.learn(fact) { return Outcome(note: "saved", said: learned, final: true) }
            // Only the user's own words, unless they point at what's on screen.
            guard Self.faithful([fact], to: request) || request.range(of: "\\b(?:this|that|these|those|it)\\b", options: [.regularExpression, .caseInsensitive]) != nil else { throw Problem("only what the user said can be remembered") }
            memory.remember(fact)
            return Outcome(note: "saved", said: "I’ll remember that.")
        default: throw Problem("that isn’t an action")
        }
    }

    private func focus(in app: NSRunningApplication) async -> Control? {
        guard let now = ScreenReader.focused(in: app) else { return nil }
        if let known = await ScreenReader.read(app).controls.first(where: { CFEqual($0.element, now) }) { return known }
        // An empty file's page can be too thin to be listed.
        guard AX.string(now, kAXRoleAttribute) == "AXTextArea" else { return nil }
        let label = [AX.string(now, kAXTitleAttribute), AX.string(now, kAXDescriptionAttribute)].first { !$0.isEmpty } ?? ""
        return Control(id: 0, element: now, role: "text area", label: label, value: "", frame: AX.frame(now) ?? .zero, editable: true, secure: false, web: true, state: nil)
    }

    /// Which of these tabs was meant, asked a moment ago.
    private var tabChoice: (tabs: [Tab], close: Bool, since: Date)?
    /// Tabs, windows, profiles and “which account is this”.
    private func tabs(_ words: String, _ state: ScreenState) async throws -> String? {
        guard fixture == nil else { return nil }
        let inBrowser = ScreenReader.isBrowser(state.bundleID)
        func go(_ tab: Tab, close: Bool = false) async throws -> String {
            let name = Tabs.clean(tab.title).prefix(70)
            trail.append("tab in window \(tab.window + 1)")
            guard await Tabs.show(tab) else { return "I found “\(name)” but couldn’t bring it to the front." }
            if let app = tab.app { target = app }
            guard close else { return "“\(name)” is in front." }
            guard let app = tab.app else { return "" }
            // Only the tab that was named, now that it's seen to be showing.
            try await Hands.keys("cmd+w", in: app)
            return "I closed “\(name)”. Say “reopen the last tab” to get it back."
        }
        if let choice = tabChoice, Date().timeIntervalSince(choice.since) < 90 {
            tabChoice = nil
            let said = Memory.plainName(words), places = ["first": 0, "second": 1, "third": 2, "fourth": 3, "1": 0, "2": 1, "3": 2, "4": 3]
            if said.split(separator: " ").count <= 8 {
                if let n = said.split(separator: " ").compactMap({ places[String($0)] }).first, n < choice.tabs.count { return try await go(choice.tabs[n], close: choice.close) }
                if case .one(let tab) = Tabs.find(words, in: choice.tabs) { return try await go(tab, close: choice.close) }
            }
        }
        if Mail.asksWhich(words), inBrowser {
            return Mail.account(on: state).map { "This is \($0)." } ?? "This page doesn’t show which account it is."
        }
        if let wanted = Tabs.profile(words), let app = inBrowser ? state.app : NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").first, Permit.allows(app) {
            let all = Tabs.profiles(of: app), hits = all.filter { Memory.plainName($0.name).contains(Memory.plainName(wanted)) }
            guard hits.count == 1 else { return all.isEmpty ? "\(app.localizedName ?? "This browser") doesn’t list any profiles." : "Which profile: \(all.map(\.name).joined(separator: ", "))?" }
            await Hands.activate(app)
            guard await AX.press(hits[0].item) else { throw Problem("that profile didn’t open") }
            return "\(app.localizedName ?? "The browser") shows \(hits[0].name)."
        }
        // A site that is open already doesn't need a second tab.
        var wish = Tabs.wish(words, inBrowser: inBrowser), maybe = false
        if wish == nil, let action = Quick.match(words, in: state), action.name == "open_url", let site = URL(string: action.string("url"))?.host() {
            if site == "mail.google.com" { wish = .go("Gmail"); maybe = true }
        }
        guard let wish else { return nil }
        let all = await Tabs.all(front: state.app)
        if maybe {
            // Another page about Gmail isn't the inbox.
            let boxes = all.filter { Mail.account(in: $0.title) != nil }
            return boxes.count == 1 ? try await go(boxes[0]) : nil
        }
        guard !all.isEmpty else { return "I can’t see any browser tabs. The browser has to be open and allowed in Tappy’s Settings." }
        switch wish {
        case .list: return "\(all.count) tab\(all.count == 1 ? " is" : "s are") open:\n" + Tabs.tell(all)
        case .place(let n):
            let here = all.filter { $0.app == state.app && $0.window == 0 }, list = here.isEmpty ? all.filter { $0.window == all[0].window && $0.app == all[0].app } : here
            return n <= list.count ? try await go(list[n - 1]) : "There are only \(list.count) tabs in this window."
        case .go(let name), .isOpen(let name), .close(let name):
            var close = false; if case .close = wish { close = true }
            switch Tabs.find(name, in: all) {
            case .one(let tab): return try await go(tab, close: close)
            case .several(let some):
                tabChoice = (some, close, Date())
                return "\(some.count) tabs fit. Which one?\n" + Tabs.tell(Array(some.prefix(6)))
            case .none: return "No open tab is about “\(name)”."
            }
        }
    }

    /// Links open in the browser that was named or is in front, or else in the
    /// usual one.
    private func handOver(_ url: URL) -> Bool {
        // A draft belongs in the mail app that was named or is in front.
        if fixture == nil, Apps.testing == nil, url.scheme == "mailto" {
            let named = [("zoho(?: mail)?", "com.zoho.mail.desktop"), ("outlook", "com.microsoft.Outlook"), ("apple mail|the mail app", "com.apple.mail")].first { request.range(of: "\\b(?:in|with|using|from|through) (?:my )?(?:\($0.0))\\b", options: [.regularExpression, .caseInsensitive]) != nil }?.1
            if let id = named ?? front?.bundleIdentifier.flatMap({ Risk.isMail($0) ? $0 : nil }), let app = NSWorkspace.shared.urlsForApplications(toOpen: url).first(where: { Bundle(url: $0)?.bundleIdentifier == id }) {
                NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()); return true
            }
        }
        guard fixture == nil, Apps.testing == nil, ["http", "https"].contains(url.scheme ?? "") else { return Apps.hand(url) }
        let named = [("safari", "com.apple.Safari"), ("firefox", "org.mozilla.firefox"), ("chrome", "com.google.Chrome"), ("edge", "com.microsoft.edgemac"), ("brave", "com.brave.Browser"), ("arc", "company.thebrowser.Browser")]
            .first { request.range(of: "\\b(?:in|on|with|using) (?:the |google |mozilla |microsoft )?\($0.0)\\b", options: [.regularExpression, .caseInsensitive]) != nil }?.1
        let id = named ?? front?.bundleIdentifier.flatMap { ScreenReader.isBrowser($0) ? $0 : nil }
        guard let id, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return Apps.hand(url) }
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        return true
    }
    private func open(_ url: URL, _ note: String, say: String? = nil) async throws -> Outcome {
        guard handOver(url) else { throw Problem("the browser didn’t open") }
        await Hands.pause(1200)
        return Outcome(note: note, said: say ?? "It’s open.", settle: 5)
    }

    private func volume(_ action: Action) throws -> Outcome {
        let script: String
        if let level = action.int("level") { script = "set volume output volume \(level)" }
        else {
            switch action.string("change") {
            case "mute": script = "set volume output muted true"
            case "unmute": script = "set volume output muted false"
            case "down": script = "set volume output volume ((output volume of (get volume settings)) - 12)"
            default: script = "set volume output volume ((output volume of (get volume settings)) + 12)"
            }
        }
        var error: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&error)
        if error != nil { throw Problem("The volume didn’t change.") }
        return Outcome(note: "done", said: "")
    }

    /// Small models can go round in circles in a long list. Once three or more
    /// items say nothing new, those are dropped.
    static func unlooped(_ text: String) -> String {
        var seen: [Set<Substring>] = [], kept: [String] = [], dropped = 0
        for line in text.components(separatedBy: "\n") {
            let item = line.trimmingCharacters(in: .whitespaces)
            guard item.hasPrefix("- ") || item.hasPrefix("• ") || item.hasPrefix("* ") else { kept.append(line); continue }
            let plain = Memory.plainName(item), words = Set(plain.split(separator: " "))
            if !words.isEmpty, seen.contains(where: { words.isSubset(of: $0) }) { dropped += 1; continue }
            seen.append(words); kept.append(line)
        }
        return dropped > 2 ? kept.joined(separator: "\n") : text
    }

    /// Whether the words are still there a moment later. Some apps take them back.
    private func kept(_ control: Control, _ text: String) async -> Bool {
        await Hands.pause(450)
        if control.role == "pop up button" { let now = AX.string(control.element, kAXValueAttribute); return now.isEmpty || Memory.plainName(now).contains(Memory.plainName(text)) || Memory.plainName(text).contains(Memory.plainName(now)) }
        guard control.editable else { return true }
        // A page can swap the box for a new one, which says nothing about the words.
        guard AX.value(control.element, kAXRoleAttribute) != nil else { return true }
        return Hands.holds(control, text)
    }
    /// “Here is a poem about rain:” is the model talking, not the poem.
    static func bare(_ text: String) -> String {
        text.replacingOccurrences(of: "^\\s*(?:(?:sure|certainly|of course)[,!.]? ?)?(?:here(?:['’]s| is| are)[^\\n]{0,90}:)?\\s*\\n+(?=\\S)", with: "", options: [.regularExpression, .caseInsensitive])
    }
    private func type(_ action: Action, _ state: ScreenState) async throws -> Outcome {
        let app = try need(state), text = Self.bare(Self.unlooped(action.string("text")))
        let submit = action.flag("submit") && !Risk.holdsBack(state, request) && Risk.mayFinish(action.int("id").flatMap { state.control($0) }, request)
        if action.int("id") == 0 {
            guard try await allow(Risk.isTerminal(state.bundleID) ? .run : careful, "Type this?", text) else { return Self.declined }
            try await Hands.type(text, in: app, softReturn: Risk.isMessenger(state.bundleID))
            return Outcome(note: "typed where the cursor was. Check SCREEN.")
        }
        let control = try control(action, state)
        guard control.editable else { throw Problem("[\(control.id)] is a \(control.role), not a text field. Use click.") }
        guard !Self.isSecret(control) else { throw Problem("that field is for a password or card, which only the user may fill in") }
        // An address bar is only a way to get somewhere, so go there.
        if fixture == nil, ScreenReader.isBrowser(state.bundleID), Web.isAddressBar(control) {
            if !text.contains(" "), let url = Apps.address(text) { return try await execute(Action(name: "open_url", args: ["url": url.absoluteString]), state) }
            return try await execute(Action(name: "search_web", args: ["query": text]), state)
        }
        let typing = Risk.typing(in: state, field: control)
        if typing != nil || careful != nil {
            guard try await allow(careful ?? typing, "Type this?", text) else { return Self.declined }
        }
        // Models like to write the same thing again to be sure. Once is enough.
        if written.contains(where: { CFEqual($0.0, control.element) && $0.1 == text }), Hands.holds(control, text) {
            return Outcome(note: "that text is already there. Do the next part of the request, or choose done.")
        }
        let landed = try await Hands.write(text, into: control, replacing: control.role != "text area", in: app, softReturn: true)
        written.append((control.element, text))
        // Return in a document is only an empty line. Nothing gets sent.
        let page = control.role == "text area" && !control.web && !Risk.isMessenger(state.bundleID) && !Risk.isMail(state.bundleID) && !Risk.isTerminal(state.bundleID)
        if page || !submit, landed, !(await kept(control, text)) {
            try Task.checkCancellation(); trail.append("once more")
            let again = try await Hands.write(text, into: control, replacing: control.role != "text area", in: app, softReturn: true)
            let stayed = again ? await kept(control, text) : false
            if !stayed {
                written.removeAll { CFEqual($0.0, control.element) }
                if !isCompound { return failure("The words didn’t stay in \(control.label.isEmpty ? "the page" : "“\(control.label)”"). I tried twice.") }
                unkept.append(control.label); return Outcome(note: "the text didn’t stay. Don’t say it’s there.")
            }
        }
        if page, landed, !isCompound { return Outcome(note: "written", said: "It’s written.", final: true) }
        // Written in a chat, and sending wasn't asked for: that's all there is to do.
        if landed, !submit, !isCompound, Risk.holdsBack(state, request) { return Outcome(note: "written", said: "Written, not sent.", final: true) }
        guard submit, !page else { return Outcome(note: landed ? "the field now holds the text." : "typed. Check SCREEN to see if it’s there.") }
        guard try await allow(Risk.submit(in: state, field: control, text: text, request: request), "Send this?", text) else {
            return Outcome(note: "The user chose not to send it. The text is still in the box.", said: "I didn’t send it. The text is still in the box.", final: true)
        }
        // Still the same field, and still these words, or nothing is sent.
        guard !landed || Hands.holds(control, text) else { throw Problem("the text changed before sending") }
        if fixture == nil { try await Hands.focus(control, in: app) }
        if fixture != nil && !Permit.silent { try await Hands.keys("return", in: app) }
        else if Permit.keys {
            // A message goes with its Send button. Return is for search boxes
            // and chats without one, never on top of a press: that sends twice.
            let chat = control.role == "text area" || Risk.isMessenger(state.bundleID)
            if chat, let button = await Quiet.sendButton(in: app) { guard await AX.press(button) else { throw Problem("the Send button didn’t respond, so check whether it went") } }
            else { try await Hands.keys("return", in: app) }
        } else {
            do { try await Quiet.send(in: app) }
            catch { if control.role == "text area" { throw error }; try await Hands.keys("return", in: app) }
        }
        return Outcome(note: "typed it and sent it.", settle: 4)
    }

    /// Whether a value really came from the user's details, request or screen.
    static func isKnown(_ value: String, in source: String) -> Bool {
        let digits = { (s: String) in s.filter(\.isNumber) }
        let number = digits(value)
        if number.count > 2, !digits(source).contains(number) { return false }
        let words = Memory.plainName(value).split(separator: " ").filter { $0.contains(where: \.isLetter) }
        guard !words.isEmpty else { return true }
        let known = Set(Memory.plainName(source).split(separator: " "))
        return Double(words.filter(known.contains).count) / Double(words.count) >= 0.5
    }

    /// “Click Export” shouldn't quietly press “Add to basket” when there's no Export.
    static func isWhatWasNamed(_ label: String, in request: String) -> Bool {
        let words = Quick.clean(request)
        guard let start = words.range(of: "^(click|press|tap|hit)( on)?( the)? ", options: [.regularExpression, .caseInsensitive]) else { return true }
        let named = Set(Memory.plainName(String(words[start.upperBound...])).split(separator: " ")).subtracting(["button", "link", "tab", "the", "a", "and", "on", "icon"])
        return named.isEmpty || !named.isDisjoint(with: Memory.plainName(label).split(separator: " "))
    }

    /// Catches a name in an email box, or words in a phone box.
    static func suits(_ value: String, _ label: String) -> Bool {
        let has = { (pattern: String) in label.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
        if has("\\be-?mail\\b"), !has("subject|message|body|name") { return value.contains("@") }
        if has("\\b(phone|mobile|telephone|contact number)\\b"), !has("name|type|model") { return value.filter(\.isNumber).count >= 5 }
        return true
    }

    nonisolated static func namesChatbot(_ words: String) -> Bool {
        words.range(of: "\\b(chat ?gpt|gpt|open ?ai|claude|clod|claud|gemini|perplexity|chat ?bot|a\\.?i\\.?|assistant)\\b", options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func isSecret(_ control: Control) -> Bool {
        control.secure || control.label.range(of: "password|passcode|card number|cvv|cvc|security code|one.?time|\\botp\\b|\\bpin\\b|account number|routing|aadhaar|social security|\\bssn\\b|expiry|expiration", options: [.regularExpression, .caseInsensitive]) != nil
    }

    private func fill(_ action: Action, _ state: ScreenState) async throws -> Outcome {
        let app = try need(state)
        let known = Memory.plainName(memory.about + " " + request)
        var wrote = 0, skipped: [String] = [], failed: [String] = [], put: [(Control, String)] = []
        var fields = action.fields.compactMap { field in state.control(field.id).map { ($0, field.text.trimmingCharacters(in: .whitespacesAndNewlines)) } }
        // “Put my email and phone in” means those two and nothing else.
        let asked = Set(Memory.plainName(request).split(separator: " ").filter { $0.count > 3 })
        let named = fields.filter { !asked.isDisjoint(with: Memory.plainName($0.0.label).split(separator: " ")) }
        let few = !named.isEmpty && request.range(of: "\\b(form|fill (this|it|that|these|them|in|out)|everything|details|rest|all)\\b", options: [.regularExpression, .caseInsensitive]) == nil
        if few { fields = named }
        for (control, text) in fields where !text.isEmpty {
            try Task.checkCancellation()
            if Self.isSecret(control) { skipped.append(control.label); continue }
            let isChoice = ["pop up button", "checkbox", "radio button", "switch"].contains(control.role)
            guard control.editable || isChoice, control.value != text,
                  control.label.range(of: "address and search|address bar|smart search", options: [.regularExpression, .caseInsensitive]) == nil else { continue }
            // Choices are only made from something the user really said.
            if isChoice {
                let ticks = control.role != "pop up button"
                let basis = Memory.plainName(ticks ? control.label : text)
                // “Chrome” is enough for “Google Chrome”.
                let part = !ticks && basis.split(separator: " ").contains { $0.count > 3 && Memory.plainName(request).split(separator: " ").contains($0) }
                if basis.isEmpty { continue }
                if !part, !(ticks ? Memory.plainName(request) : known).contains(basis) {
                    // One menu, and maybe a misheard word: ask. In a whole form, leave it.
                    guard !ticks, fields.count == 1 else { continue }
                    guard try await allow(.unknown, "Set “\(control.label)” to \(text)?", "You said: \(request)") else { return Self.declined }
                }
            }
            // Models can make up a plausible number or name. Only known facts go in.
            if control.role != "text area", !isChoice, !Self.suits(text, control.label) || !Self.isKnown(text, in: memory.about + "\n" + request + "\n" + state.description) {
                skipped.append(control.label); continue
            }
            if careful != nil { guard try await allow(careful, "Fill “\(control.label)”?", text) else { return Self.declined } }
            do {
                let chip = fixture == nil && control.web && Self.isAddressBox(control) && Mail.addresses(in: text).count == 1
                if chip ? try await write(address: Mail.addresses(in: text)[0], into: control, app) : try await Hands.write(text, into: control, replacing: true, in: app, softReturn: true) { wrote += 1; if !chip { put.append((control, text)) } } else { failed.append(control.label) }
            } catch let problem as Problem {
                if problem.message.contains("stopped") { throw problem }
                failed.append(isChoice ? "\(control.label) (\(problem.message))" : control.label)
            }
        }
        // Boxes can be cleared again by the page a moment later.
        if !put.isEmpty { await Hands.pause(250) }
        for (control, text) in put where !(await kept(control, text)) {
            try Task.checkCancellation(); trail.append("once more")
            let again = (try? await Hands.write(text, into: control, replacing: true, in: app, softReturn: true)) == true
            let stayed = again ? await kept(control, text) : false
            if !stayed { wrote -= 1; failed.append(control.label) }
        }
        unkept = failed.map { $0.replacingOccurrences(of: " \\(.*", with: "", options: .regularExpression) }
        if few, !failed.isEmpty, !isCompound { return failure("\(Proof.list(unkept)) didn’t keep what I put in. I tried twice.") }
        let left = skipped.isEmpty ? "" : " Left for you: \(skipped.joined(separator: ", "))."
        if wrote == 0 && failed.isEmpty { return Outcome(note: "nothing left to fill", said: "The form is filled in as far as I can. Check it, then submit it when you’re ready." + left, final: true) }
        if few, failed.isEmpty, wrote == named.count, request.range(of: "\\b(submit|send|save|click|press|open|next|continue|then)\\b", options: [.regularExpression, .caseInsensitive]) == nil {
            return Outcome(note: "filled", said: "Filled in \(named.map(\.0.label).joined(separator: " and ")). Check it before you submit.", final: true)
        }
        var note = "\(wrote) fields now hold the text."
        if !failed.isEmpty { note += " These didn’t take it: \(failed.joined(separator: ", "))." }
        if !skipped.isEmpty { note += " These were left for the user, because they’re private or unknown: \(skipped.joined(separator: ", "))." }
        return Outcome(note: note)
    }

    // MARK: Writing to people

    private func email(_ action: Action) async throws -> Outcome {
        let to = action.string("to")
        // An answer belongs in the conversation that's open, not in a new email.
        if request.range(of: "\\b(reply|respond|write back|answer)\\b", options: [.regularExpression, .caseInsensitive]) != nil {
            if let done = try await reply(request, await ScreenReader.read(front), action.string("body")) { return done }
        }
        var address = pinned ?? "", missing = ""
        if pinned == nil, to.contains("@") {
            // The model may only use an address that's really written somewhere.
            let screen = await ScreenReader.read(front).description
            if (request + memory.about + screen).localizedCaseInsensitiveContains(to) { address = to }
        }
        if pinned?.isEmpty == true { missing = " Add the address at the top." }
        else if address.isEmpty {
            let name = to.contains("@") ? String(to.prefix { $0 != "@" }).replacingOccurrences(of: ".", with: " ") : to
            let people = memory.find(name).filter { !$0.email.isEmpty }
            if people.count > 1 { return Outcome(note: "more than one person", said: "Which one: \(people.map(\.name).joined(separator: ", "))?", final: true) }
            address = people.first?.email ?? ""
            if address.isEmpty { missing = " I don’t have an address for \(name.isEmpty ? "them" : name), so add it at the top." }
        }
        let fields = [("subject", action.string("subject")), ("body", action.string("body"))]
        let encode = { (s: String) in s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n").addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }
        let link: String
        // Naming a Gmail account, or Gmail itself, is reason enough to use it.
        let from = Mail.sender(in: request, among: Mail.accounts, about: memory.about)
        let asked = from != nil || request.range(of: "\\b(?:in|on|with|using|from|through) (?:my )?gmail\\b", options: [.regularExpression, .caseInsensitive]) != nil
        switch asked ? "gmail" : UserDefaults.standard.string(forKey: "mail") ?? "default" {
        case "gmail": link = Mail.gmail(from, [("view", "cm"), ("fs", "1"), ("to", address), ("su", fields[0].1), ("body", fields[1].1)])?.absoluteString ?? ""
        case "outlook": link = "https://outlook.office.com/mail/deeplink/compose?to=\(encode(address))&subject=\(encode(fields[0].1))&body=\(encode(fields[1].1))"
        default: link = "mailto:\(encode(address).replacingOccurrences(of: "%40", with: "@").replacingOccurrences(of: "%2E", with: ".").replacingOccurrences(of: "%2D", with: "-").replacingOccurrences(of: "%5F", with: "_"))?" + fields.map { "\($0.0)=\(encode($0.1))" }.joined(separator: "&")
        }
        guard let url = URL(string: link), handOver(url) else { throw Problem("no email app opened") }
        if fixture == nil, link.hasPrefix("https://mail.google.com") { return try await gmailDraft(to: address, from: from, subject: fields[0].1, body: fields[1].1, missing: missing) }
        await Hands.pause(1500)
        if link.hasPrefix("mailto:") {
            // The draft is up once there's a subject to fill in, or the words are there.
            func isUp(_ page: ScreenState) -> Bool { page.controls.contains { $0.editable && $0.label.range(of: "^subject", options: [.regularExpression, .caseInsensitive]) != nil } || !fields[1].1.isEmpty && Proof.shows(fields[1].1, on: page) }
            var page = await ScreenReader.read(front)
            for _ in 0..<12 where !isUp(page) { await Hands.pause(400); try Task.checkCancellation(); page = await ScreenReader.read(front) }
            // An app Tappy can't look into gets the benefit of the doubt.
            if !isUp(page), !isBlind(page), page.controls.count > 2 || fixture != nil { return failure("I asked for the draft, but it didn’t come up. Nothing was sent.") }
        }
        if fixture == nil, !address.isEmpty, link.hasPrefix("mailto:"), !(await hasRecipient(address)) {
            return Outcome(note: "the address is missing", said: "The draft is open, but the To box didn’t take \(address). Add it before you send. Nothing was sent.", final: true)
        }
        if fixture == nil, link.hasPrefix("mailto:"), Self.hiddenSender(await ScreenReader.read(front)) {
            return Outcome(note: "goes from Hide My Email", said: "The draft is ready, but Mail has it going from Hide My Email, a random address. Pick your own next to From before you send it.\(missing)", final: true)
        }
        return Outcome(note: "The email is open as a draft with everything filled in. It is NOT sent. Only if the request clearly says to send it now, click Send. Otherwise choose done.\(missing)",
                       said: "The draft is ready. Check it, then say “send it”.\(missing)", settle: 4)
    }

    /// Zoho writes only a name and keeps the address as the chip's value.
    static func shows(_ address: String, _ page: ScreenState) -> Bool {
        page.description.localizedCaseInsensitiveContains(address) || page.controls.contains { !$0.editable && ($0.value.localizedCaseInsensitiveContains(address) || AX.string($0.element, kAXValueAttribute).localizedCaseInsensitiveContains(address)) }
            || page.controls.contains { $0.editable && isAddressBox($0) && chips(in: $0).contains { $0.localizedCaseInsensitiveContains(address) } }
    }
    /// Apple Mail turns an address into a chip inside the box, which then reads
    /// as a single odd character.
    static func chips(in box: Control) -> [String] {
        AX.elements(box.element, kAXChildrenAttribute).map { AX.string($0, kAXValueAttribute) }.filter { !$0.isEmpty }
    }
    /// What the draft goes from, when that isn't the user's own address.
    static func hiddenSender(_ page: ScreenState) -> Bool { page.bundleID == "com.apple.mail" && page.controls.contains { $0.value.hasPrefix("Hide My Email") || $0.label.hasPrefix("Hide My Email") } }
    static func isAddressBox(_ control: Control) -> Bool { control.editable && control.label.range(of: "^(to|cc|bcc)\\b", options: [.regularExpression, .caseInsensitive]) != nil }
    /// Mail pages keep an address only once Return has made a chip of it, and
    /// drop it otherwise without a word.
    private func write(address: String, into box: Control, _ app: NSRunningApplication) async throws -> Bool {
        try await Hands.write(address, into: box, replacing: true, in: app)
        await Hands.pause(500)
        try await Hands.keys("return", in: app)
        for _ in 0..<8 { await Hands.pause(300); if Self.shows(address, await ScreenReader.read(app)) { return true } }
        return false
    }
    /// Whether the draft in front is really addressed, and addresses it if not.
    private func hasRecipient(_ address: String) async -> Bool {
        func box(_ state: ScreenState) -> Control? { state.controls.first { $0.editable && $0.label.range(of: "^to\\b", options: [.regularExpression, .caseInsensitive]) != nil } }
        var page = await ScreenReader.read(front), tried = false
        for turn in 0..<14 {
            if Self.shows(address, page) { return true }
            // Someone in Contacts shows by name. Typing it again would add them twice.
            if page.bundleID == "com.apple.mail", let to = box(page), !Self.chips(in: to).isEmpty { return Self.chips(in: to).contains { !$0.contains("@") || $0.localizedCaseInsensitiveContains(address) } }
            // Given a moment to come up by itself first.
            if turn >= 5, !tried, let to = box(page), let app = page.app {
                tried = true; trail.append("the address was missing")
                _ = try? await write(address: address, into: to, app)
            }
            await Hands.pause(400); page = await ScreenReader.read(front)
        }
        // An app without a To box to look at gets the benefit of the doubt.
        return box(page) == nil
    }

    /// Waits for the page, makes sure it's the right account and person, and
    /// sends only when that was asked and the user says yes.
    private func gmailDraft(to address: String, from: String?, subject: String, body: String, missing: String) async throws -> Outcome {
        func sending(_ state: ScreenState) -> Control? { state.controls.first { $0.web && $0.role == "button" && $0.label.range(of: "^Send( \\(|$)", options: .regularExpression) != nil } }
        func ready(_ state: ScreenState) -> Bool { state.window.hasPrefix("Compose") && sending(state) != nil }
        var page = await ScreenReader.read(front)
        for _ in 0..<40 where !ready(page) { await Hands.pause(400); try Task.checkCancellation(); page = await ScreenReader.read(front) }
        guard ready(page), let app = page.app else { return Outcome(note: "not open yet", said: "I asked Gmail for the draft, but it hasn’t come up. It may need you to sign in. Nothing was sent.", final: true) }
        let account = Mail.account(in: page.window)
        if let from, account.map({ Mail.same($0, from) }) != true { return Outcome(note: "another account", said: "Gmail opened as \(account ?? "another account") instead of \(from), which may not be signed in here. The draft is open and nothing was sent.", final: true) }
        let by = account.map { " from \($0)" } ?? ""
        guard Mail.wantsSending(request), !address.isEmpty else { return Outcome(note: "draft open, not sent", said: "The draft\(by) is ready. Check it, then say “send it”.\(missing)", final: true) }
        // The address can come up a moment after the button.
        for _ in 0..<12 where Mail.recipients(on: page).isEmpty { await Hands.pause(400); try Task.checkCancellation(); page = await ScreenReader.read(app) }
        guard Mail.recipients(on: page) == [Mail.plain(address)] else { return Outcome(note: "the address isn’t as asked", said: "The draft is open, but its address doesn’t look right, so I didn’t send it.", final: true) }
        guard try await allow(.send, "Send to \(address)?", "\(account.map { "From \($0)\n" } ?? "")\(subject)\n\n\(body)") else { return Outcome(note: "not sent", said: "I didn’t send it. The draft is still open.", final: true) }
        // Still the same page, person and words.
        page = await ScreenReader.read(app)
        let flat = { (s: String) in s.filter { !$0.isWhitespace } }
        guard ready(page), Mail.account(in: page.window) == account, Mail.recipients(on: page) == [Mail.plain(address)],
              page.controls.contains(where: { $0.role == "text area" && flat(AX.string($0.element, kAXValueAttribute)).contains(flat(body)) }), let button = sending(page) else { throw Problem("the draft changed, so it wasn’t sent") }
        try await Hands.press(button, in: app)
        for _ in 0..<30 { await Hands.pause(300); if !ready(await ScreenReader.read(app)) { return Outcome(note: "sent", said: "Sent to \(address)\(by).", final: true) } }
        return Outcome(note: "unsure", said: "I pressed Send, but the draft is still showing. Check Gmail.", final: true)
    }

    private func message(_ action: Action) async throws -> Outcome {
        let name = action.string("to"), text = action.string("text")
        guard let whatsapp = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "net.whatsapp.WhatsApp") else { throw Problem("WhatsApp isn’t installed") }
        let who = memory.who(name)
        if !who.guessed, who.people.count > 1 { half = Half(to: "", text: text, options: who.people.map(\.chatName)); return Outcome(note: "more than one person", said: Self.which(who.people), final: true) }
        // Someone known only by sound comes after a chat with the very name.
        let person = who.guessed ? nil : who.people.first, guess = who.guessed && who.people.count == 1 ? who.people[0] : nil
        foundName = ""
        let phone = person?.phone ?? (name.filter(\.isNumber).count > 8 && Memory.plainName(request).contains(name.filter(\.isNumber).suffix(5)) ? name : "")
        var shown = person?.chatName ?? name

        guard !text.isEmpty else { half = Half(to: shown, text: "", options: []); return Outcome(note: "no words", said: "What should I say to \(shown)?", final: true) }
        guard let app = try await Apps.open(whatsapp) else { throw Problem("WhatsApp didn’t open") }
        target = app
        try await permit(app)
        // Someone's details, left open, would hide the chats.
        guard await Quiet.closePanels(in: app) else { throw Problem("WhatsApp has a panel open that Tappy couldn’t close") }
        var opened = ""
        if onlyFinding, phone.hasPrefix("+") { return Outcome(note: "found", said: "FOUND by number", final: true) }
        if phone.hasPrefix("+") {
            let before = await WhatsApp.open(app)
            guard let url = URL(string: "whatsapp://send?phone=\(phone.filter(\.isNumber))"), Apps.hand(url) else { throw Problem("WhatsApp didn’t open the chat") }
            // The last chat stays up for a moment. Wait for the right one.
            var there: String?
            for _ in 0..<30 {
                await Hands.pause(200); try Task.checkCancellation()
                guard let now = await WhatsApp.open(app) else { continue }
                if now != before || !WhatsApp.match(shown, [now]).names.isEmpty || now.filter(\.isNumber).hasSuffix(phone.filter(\.isNumber).suffix(8)) { there = now; break }
            }
            guard let there else { throw Problem("the chat with \(shown) didn’t open, so nothing was written") }
            shown = there; opened = there
        } else {
            trail.append("WhatsApp is up")
            for turn in 0..<16 where await WhatsApp.listed(app).isEmpty { if turn == 2 || turn == 8 { await WhatsApp.showChats(app) }; await Hands.pause(250); try Task.checkCancellation() }
            trail.append("list read")
            let open = await WhatsApp.open(app)
            // The chat that's open already, or one in plain sight with just that name.
            let listed = await WhatsApp.listed(app)
            var chats = listed.filter { WhatsApp.same($0.name, shown) }
            if onlyFinding, let open, WhatsApp.same(open, shown) { return Outcome(note: "found", said: "FOUND \(open), already open", final: true) }
            if let open, WhatsApp.same(open, shown) { shown = open; opened = open; chats = [] }
            else {
                if chats.count != 1 {
                    mode = .working("Finding \(shown)")
                    WhatsApp.note(listed)
                    var found = try await WhatsApp.search(WhatsApp.query(shown), in: app), fit = WhatsApp.match(shown, found.map(\.name))
                    trail.append("searched, \(found.count) found")
                    if !fit.exact, let guess {
                        let theirs = try await WhatsApp.search(WhatsApp.query(guess.chatName), in: app), sure = WhatsApp.match(guess.chatName, theirs.map(\.name))
                        if sure.exact, sure.names.count == 1 { found = theirs; fit = sure; trail.append("known by sound") }
                    }
                    if !fit.exact {
                        // Misheard, maybe. First whoever is known by a name like it.
                        fit = WhatsApp.match(shown, found.map(\.name) + WhatsApp.known)
                        for other in WhatsApp.spellings(shown) where fit.names.isEmpty {
                            // The start of a name is usually heard right.
                            found = try await WhatsApp.search(other, in: app, pages: 4)
                            fit = WhatsApp.match(shown, found.map(\.name) + WhatsApp.known)
                            trail.append("then “\(other)”, \(found.count) found")
                        }
                        // Then that person by their real name.
                        if fit.names.count == 1 { found = try await WhatsApp.search(WhatsApp.letters(fit.names[0]), in: app) }
                    }
                    guard !fit.names.isEmpty else {
                        await WhatsApp.endSearch(app)
                        half = Half(to: "", text: text, options: [])
                        return Outcome(note: "no chat", said: "I couldn’t find \(shown) in WhatsApp. Who did you mean?", final: true)
                    }
                    if fit.names.count > 1 {
                        await WhatsApp.endSearch(app)
                        half = Half(to: "", text: text, options: Array(fit.names.prefix(5)))
                        return Outcome(note: "several chats", said: "Which one: \(fit.names.prefix(5).joined(separator: ", "))?", final: true)
                    }
                    chats = found.filter { $0.name == fit.names[0] }
                    if chats.isEmpty {
                        // WhatsApp's search leaves some chats out that are in
                        // plain sight, such as groups with a long name.
                        await WhatsApp.endSearch(app)
                        for _ in 0..<8 where chats.isEmpty { await Hands.pause(200); chats = await WhatsApp.listed(app).filter { $0.name == fit.names[0] } }
                        trail.append("from the list, \(chats.count) found")
                    }
                }
                guard let chat = chats.first else { throw Problem("the chat with \(shown) wasn’t found") }
                foundName = chat.name
                if onlyFinding { await WhatsApp.endSearch(app); return Outcome(note: "found", said: "FOUND \(chat.name)", final: true) }
                await Pointer.go(to: chat.element); try Task.checkCancellation()
                guard await AX.press(chat.element) else { throw Problem("the chat with \(chat.name) didn’t open") }
                shown = chat.name; opened = shown
                // Nothing is written until the right chat is really there.
                var there = false
                for _ in 0..<25 { await Hands.pause(200); try Task.checkCancellation(); if let now = await WhatsApp.open(app), WhatsApp.same(now, shown) { there = true; break } }
                guard there else { throw Problem("the chat with \(shown) didn’t open, so nothing was written") }
                await WhatsApp.endSearch(app)
            }
        }
        var box: AXUIElement?
        for _ in 0..<15 { box = await WhatsApp.composer(app); if box != nil { break }; await Hands.pause(200) }
        guard let box else { throw Problem("the message box for \(shown) wasn’t found") }
        let holds = { let flat = { (s: String) in s.filter { !$0.isWhitespace } }; return flat(AX.string(box, kAXValueAttribute)) == flat(text) }
        if !holds() {
            let draft = AX.string(box, kAXValueAttribute).trimmingCharacters(in: .whitespacesAndNewlines)
            // Something the user was writing is theirs.
            guard draft.isEmpty || draft == leftover else { return Outcome(note: "a draft is in the way", said: "You have an unsent message to \(shown) in the box. Send or clear it, then ask me again.", final: true) }
            await Pointer.go(to: box); try Task.checkCancellation()
            for attempt in 0..<3 where !holds() {
                if !AX.string(box, kAXValueAttribute).isEmpty { await AX.set(box, kAXValueAttribute, "" as CFString); await Hands.pause(200) }
                // Emptying the box can take the cursor out of it.
                await AX.set(box, kAXFocusedAttribute, kCFBooleanTrue)
                if ScreenReader.focused(in: app).map({ CFEqual($0, box) }) != true { _ = await AX.press(box); await Hands.pause(150) }
                // Setting the text is quickest, if WhatsApp then offers to send it.
                if attempt == 0, await AX.set(box, kAXValueAttribute, text as CFString), await WhatsApp.took(box, text), await Quiet.sendButton(in: app) != nil { trail.append("text set"); break }
                if !AX.string(box, kAXValueAttribute).isEmpty { await AX.set(box, kAXValueAttribute, "" as CFString); await Hands.pause(150) }
                // Real keys last. The words are compared below, so a correction
                // made on the way can't be sent.
                let strike = attempt > 0 && Permit.keys && fixture == nil && ScreenReader.focused(in: app).map { CFEqual($0, box) } == true
                do { if strike { try await Hands.strike(text, in: app, softReturn: true) } else { try await Hands.type(text, in: app, softReturn: true) } } catch let problem as Problem { if attempt == 2 { throw problem } }
                for _ in 0..<8 where !holds() { await Hands.pause(120) }
            }
        }
        guard holds() else { return Outcome(note: "couldn’t confirm the text", said: "I opened the chat with \(shown), but the message didn’t go into the box as you said it. Nothing was sent.", final: true) }
        leftover = text; lastPerson = person?.name ?? shown
        guard try await allow(.send, "Send to \(shown)\(phone.hasPrefix("+") ? " (\(phone))" : "")?", text) else {
            return Outcome(note: "The user chose not to send it. The text is still in the chat box.", said: "I didn’t send it. The text is still in the chat box.", final: true)
        }
        if let button = await Quiet.sendButton(in: app) { await Pointer.go(to: button); try Task.checkCancellation() }
        // Still the same words, to the same person, or nothing goes.
        guard holds() else { throw Problem("the message changed, so it wasn’t sent") }
        guard let now = await WhatsApp.open(app), WhatsApp.same(now, opened) else { throw Problem("another chat was opened, so nothing was sent") }
        // The same words may be in the chat from before.
        let before = await WhatsApp.mine(app) ?? [], earlierOnes = before.filter { Proof.shows(text, among: [$0]) }.count
        try await Quiet.send(in: app)
        for _ in 0..<15 where holds() { await Hands.pause(150) }
        let gone = !holds()
        if gone { leftover = "" }
        // An empty box isn't proof. The message has to be in the chat.
        var arrived = false
        for _ in 0..<12 where gone && !arrived {
            if let mine = await WhatsApp.mine(app) {
                // The oldest bubble can scroll away as this one comes in.
                let now = mine.filter { Proof.shows(text, among: [$0]) }.count
                arrived = now > earlierOnes || now > 0 && mine != before && mine.last.map { Proof.shows(text, among: [$0]) } == true
            } else if fixture == nil { arrived = true } else { arrived = Proof.shows(text, on: await ScreenReader.read(app)) }
            if !arrived { await Hands.pause(300) } }
        if gone, !arrived { return failure("WhatsApp took the message for \(person?.name ?? shown), but it isn’t showing in the chat. Check that it went.") }
        return Outcome(note: gone ? "The message was sent." : "Send was pressed but the text is still there.",
                       said: gone ? "Sent to \(person?.name ?? shown)." : "I pressed Send, but the message is still in the box. Check WhatsApp.", final: true)
    }

    private func askAI(_ action: Action, _ state: ScreenState) async throws -> Outcome {
        let prompt = action.string("prompt"), service = action.string("service")
        // The user's own words can go. Anything taken from the screen is shown first.
        guard try await allow(Risk.comesFrom(request, prompt) ? careful : .send, "Give this to \(service.capitalized)?", prompt) else { return Self.declined }
        let words = prompt.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        switch service {
        case "claude":
            _ = try await open(URL(string: "https://claude.ai/new?q=\(words)")!, "")
            return Outcome(note: "Claude is open with the prompt in its box, not sent yet. Click its send button to ask.", said: "Claude is open with your prompt. Press Return there to ask.", settle: 5)
        case "gemini":
            _ = try await open(URL(string: "https://gemini.google.com/app")!, "")
            let page = await ScreenReader.settled({ [weak self] in self?.front }, atMost: 7)
            guard let app = page.app, let box = page.controls.last(where: { $0.editable && $0.label.range(of: "prompt|ask|message", options: [.regularExpression, .caseInsensitive]) != nil && $0.web }) else {
                throw Problem("Gemini is open, but its prompt box wasn’t found. The user may need to sign in.")
            }
            try await Hands.write(prompt, into: box, replacing: true, in: app, softReturn: true)
            if Permit.keys { try await Hands.keys("return", in: app) } else { await Hands.pause(400); try await Quiet.send(in: app) }
            return Outcome(note: "Gemini has the prompt.", said: "Gemini is on it.", settle: 3)
        case "perplexity":
            _ = try await open(URL(string: "https://www.perplexity.ai/search?q=\(words)")!, "")
            return Outcome(note: "Perplexity is answering.", said: "Perplexity is on it.", settle: 3)
        default:
            _ = try await open(URL(string: "https://chatgpt.com/?q=\(words)")!, "")
            return Outcome(note: "ChatGPT has the prompt.", said: "ChatGPT is on it.", settle: 3)
        }
    }
}
