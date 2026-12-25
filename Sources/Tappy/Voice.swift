import AVFoundation
import Speech

/// Turns speech into text on this Mac, with Parakeet for English and Apple's
/// built-in recognizer otherwise.
@MainActor
final class Voice: ObservableObject {
    @Published private(set) var level: Double = 0
    @Published private(set) var words = ""
    @Published private(set) var listening = false
    /// The microphone is open, but only for “Hey Tappy”.
    @Published private(set) var standby = false
    /// Called whenever the microphone closes, so waiting can start again.
    var freed: () -> Void = {}
    /// Checks play a sound file here instead of opening the microphone.
    var source: AVAudioFile?, hurry = false
    /// And this one from when Tappy next listens for more than its name.
    var reply: AVAudioFile?
    var trace: ((String) -> Void)?
    /// Puts known names right in what was heard.
    var spelling: Spelling?
    private(set) var gate = Gate()
    private var playing: Task<Void, Never>?
    private var session = 0
    private var woken: (() -> Bool)?
    private var awake = false, skipped = 0
    /// Whether words heard now belong to the request just made: someone took a
    /// breath and went on.
    var carry: ((String) -> Bool)?
    /// Asked during a pause: is the request whole? nil means it can't be told.
    var isWhole: ((String) async -> Bool?)?
    /// “Stop” and a plain yes or no don't wait for a long silence.
    var isUrgent: ((String) -> Bool)?
    /// Called once the words so far are known to be whole, while the silence
    /// is still being waited for. Only thinking may start here.
    var prepare: ((String) -> Void)?
    /// What Tappy is saying out loud, which the microphone hears too.
    var echo: (() -> String)?
    /// The user talks over it.
    var cutIn: (() -> Void)?
    private var ownFrom: Int?, ownLine = "", odd = 0, pending = 0
    private var judged: (words: String, answer: Task<Bool?, Never>)?
    /// Someone stopped in the middle, so Tappy waits for the rest.
    @Published private(set) var expectsMore = false
    /// How long Tappy waits for the rest of something clearly unfinished.
    static let patienceForMore = 4.5
    /// When sound last came in, so a microphone that has gone dead is noticed.
    private(set) var lastSound = Date()
    /// True once the microphone is really open.
    @Published private(set) var open = false
    /// Seconds to wait for the first word.
    private var patience = 8.0

    private let audio = AVAudioEngine()
    private var analyzer: SpeechAnalyzer?
    private var follower: Follower?
    /// How long a pause ends a request.
    static let usualPause = 2.5
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var reader: Task<Void, Never>?
    private var silence: Task<Void, Never>?
    private var settled = "", guess = ""
    private var finish: ((String) -> Void)?
    /// Gets each finished sentence during dictation, which pauses don't end.
    private var sentence: ((String) -> Void)?
    /// Set while the shortcut is held, when letting go ends the sentence.
    var held = false

    static func locale() async -> Locale {
        if let chosen = UserDefaults.standard.string(forKey: "language"), !chosen.isEmpty { return Locale(identifier: chosen) }
        return await SpeechTranscriber.supportedLocale(equivalentTo: .current) ?? Locale(identifier: "en-US")
    }

    static func makeTranscriber() async throws -> SpeechTranscriber {
        let transcriber = SpeechTranscriber(locale: await locale(), transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
        // Apple downloads the language once, the first time it's used.
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) { try await request.downloadAndInstall() }
        return transcriber
    }

    func start(hints: [String], patience: Double = 8, sentence: ((String) -> Void)? = nil, done: @escaping (String) -> Void) async throws {
        guard !listening else { return }
        // Set straight away, so waiting for the name can't start in between.
        listening = true
        self.patience = patience
        if standby { shut() }
        guard source != nil || AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            guard await AVCaptureDevice.requestAccess(for: .audio) else { listening = false; freed(); throw Problem("Tappy can’t hear you yet. Turn on the microphone in Settings.") }
            guard listening else { return }
            return try await begin(hints, sentence, done)
        }
        try await begin(hints, sentence, done)
    }
    private func begin(_ hints: [String], _ sentence: ((String) -> Void)?, _ done: @escaping (String) -> Void) async throws {
        finish = done; self.sentence = sentence
        try await connect(hints)
        if listening { waitForSilence(first: true) }
    }

    /// Waits for “Hey Tappy”. Nothing heard before it is kept. `woken` can
    /// refuse, and `done` gets the request that came with the name or after it.
    func wait(hints: [String], woken: @escaping () -> Bool, done: @escaping (String) -> Void) async throws {
        guard !listening, !standby, !settling else { return }
        standby = true; lastSound = Date()
        self.woken = woken; finish = done
        try await connect(["Hey Tappy", "Hey Tappy, type", "Hey Tappy, open"] + hints)
    }

    private func connect(_ hints: [String]) async throws {
        session += 1
        let mine = session
        settled = ""; guess = ""; words = ""; awake = false; ownFrom = nil; odd = 0; gate = Gate()
        if listening { gate.hold(); if let next = reply { source = next; reply = nil } }
        do {
            if Parakeet.chosen, Parakeet.suits(await Self.locale()), await Parakeet.shared.ready {
                guard session == mine else { return }
                let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
                let follower = Follower(standby ? .waiting : sentence != nil ? .dictation : .request)
                follower.hint = Whisper.hint(spelling?.words ?? [])
                self.follower = follower; input = continuation
                reader = Task.detached { [weak self] in
                    do {
                        try await follower.run(stream) { text, final in
                            await self?.followed(text, final, mine)
                        }
                    } catch { await self?.lost(error, mine) }
                }
                if let source { play(source, Parakeet.format, continuation) } else { try open(Parakeet.format, continuation) }
                return
            }
            guard session == mine else { return }
            let transcriber = try await Self.makeTranscriber()
            guard session == mine else { return }
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { throw Problem("This Mac can’t turn speech into text in that language.") }
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            let context = AnalysisContext()
            context.contextualStrings[.general] = Array(hints.prefix(100))
            try? await analyzer.setContext(context)
            guard session == mine else { return }
            let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
            self.analyzer = analyzer; input = continuation
            reader = Task { [weak self] in
                do {
                    for try await result in transcriber.results {
                        guard let self, self.session == mine else { return }
                        self.heard(String(result.text.characters), final: result.isFinal)
                    }
                } catch { self?.lost(error, mine) }
            }
            try await analyzer.start(inputSequence: stream)
            guard session == mine else { return }
            if let source { play(source, format, continuation) } else { try open(format, continuation) }
        } catch {
            if session == mine { cancel() }
            throw error
        }
    }

    private func open(_ format: AVAudioFormat, _ continuation: AsyncStream<AnalyzerInput>.Continuation) throws {
        let node = audio.inputNode
        // While Tappy talks, macOS takes its voice out of what the microphone
        // hears, so someone can talk over it. Otherwise it stays off: it also
        // changes how other sound plays.
        let clean = echo?().isEmpty == false
        if node.isVoiceProcessingEnabled != clean {
            do {
                try node.setVoiceProcessingEnabled(clean)
                if clean { node.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min) }
            } catch { Log.write("echo removal: \(error.localizedDescription)") }
        }
        let source = node.outputFormat(forBus: 0)
        // With echo removal on, the voice is in the first of several channels.
        guard source.sampleRate > 0, let single = AVAudioFormat(standardFormatWithSampleRate: source.sampleRate, channels: 1), let converter = AVAudioConverter(from: source.channelCount > 2 ? single : source, to: format) else { throw Problem("No microphone was found.") }
        node.removeTap(onBus: 0)
        let take = taker(converter, format, continuation)
        node.installTap(onBus: 0, bufferSize: 2048, format: source) { buffer, _ in take(buffer.format.channelCount > 2 ? Self.first(buffer) ?? buffer : buffer) }
        audio.prepare()
        try audio.start()
        lastSound = Date(); open = true
        Log.trace("microphone open, \(standby ? "waiting for the name" : "listening"), \(follower == nil ? "Apple" : "Parakeet")\(clean ? ", without its own voice" : "")")
    }
    /// What happens to each piece of sound.
    private func taker(_ converter: AVAudioConverter, _ format: AVAudioFormat, _ continuation: AsyncStream<AnalyzerInput>.Continuation) -> @Sendable (AVAudioPCMBuffer) -> Void {
        let gate = gate
        return { [weak self] buffer in
            let decibels = Self.decibels(buffer)
            if let converted = Self.convert(buffer, converter, format) { for input in gate.filter(converted, decibels: decibels) { continuation.yield(input) } }
            let loud = min(1, max(0, (decibels + 52) / 40)), stale = gate.stale
            DispatchQueue.main.async {
                guard let self, self.gate === gate else { return }
                // A live microphone always has some noise. Pure nothing is a dead one.
                if decibels > -89 { self.lastSound = Date() }
                if self.listening { self.level = self.level * 0.55 + loud * 0.45 } else if stale, self.standby { self.cancel() }
            }
        }
    }
    private func play(_ file: AVAudioFile, _ format: AVAudioFormat, _ continuation: AsyncStream<AnalyzerInput>.Continuation) {
        guard let converter = AVAudioConverter(from: file.processingFormat, to: format) else { return }
        let take = taker(converter, format, continuation), hurry = hurry
        let pace = Int(2048 / file.processingFormat.sampleRate * 1_000_000)
        playing = Task {
            let clock = ContinuousClock(); var next = clock.now
            while !Task.isCancelled, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 2048) {
                if file.framePosition < file.length { try? file.read(into: buffer, frameCount: 2048) }
                else { if hurry { return }; buffer.frameLength = 2048 }   // silence, like an open microphone
                take(buffer)
                next += .microseconds(hurry ? pace / 12 : pace)
                try? await clock.sleep(until: next)
            }
        }
    }

    nonisolated static func first(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: buffer.format.sampleRate, channels: 1), let from = buffer.floatChannelData?[0],
              let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength), let to = out.floatChannelData?[0] else { return nil }
        out.frameLength = buffer.frameLength
        for i in 0..<Int(buffer.frameLength) { to[i] = from[i * buffer.stride] }
        return out
    }
    nonisolated static func convert(_ buffer: AVAudioPCMBuffer, _ converter: AVAudioConverter, _ format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var used = false
        converter.convert(to: out, error: nil) { _, status in
            status.pointee = used ? .noDataNow : .haveData
            defer { used = true }
            return used ? nil : buffer
        }
        return out.frameLength > 0 ? out : nil
    }
    nonisolated static func decibels(_ buffer: AVAudioPCMBuffer) -> Double {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return -90 }
        var sum: Float = 0
        for i in 0..<Int(buffer.frameLength) { sum += samples[i] * samples[i] }
        return Double(20 * log10(max(3e-5, sqrt(sum / Float(buffer.frameLength)))))
    }

    private func followed(_ text: String, _ final: Bool, _ mine: Int) {
        guard session == mine else { return }
        heard(settled.isEmpty || text.isEmpty ? text : " " + text, final: final)
    }
    private func lost(_ error: Error, _ mine: Int) {
        guard session == mine, !Task.isCancelled else { return }
        Log.write("speech: \(error.localizedDescription)")
        if standby { cancel() }
    }

    private func heard(_ text: String, final: Bool) {
        let joins = !standby && sentence == nil
        if final { settled = joins ? Self.glue(settled, text) : settled + text; guess = ""; if standby || awake {} else { sentence?(spelling?.fix(text) ?? text) } } else { guess = text }
        let all = joins ? Self.glue(settled, guess) : settled + guess
        // A click or a breath can come back as a lone full stop.
        guard all.contains(where: \.isLetter) || all.contains(where: \.isNumber) else { return }
        trace?(all)
        if ownFrom == nil, let said = echo?(), !said.isEmpty, !(Wake.command(in: all) != nil && !said.lowercased().contains("tappy")) {
            let begin = standby ? nil : Echo.start(of: all, over: said)
            // Half a word is easily misread, so it has to be there twice.
            odd = begin == nil ? 0 : odd + 1; pending = begin ?? 0; ownLine = said
            guard let begin, odd > 1 || final else {
                // Only Tappy's own voice: not a request, an answer or a sign of life.
                if final { settled = "" }
                guess = ""; return
            }
            Log.trace("talked over it: \(all.split(separator: " ").dropFirst(begin).joined(separator: " "))")
            ownFrom = begin; cutIn?()
        }
        if standby {
            let more = carry?(all) ?? false
            if !more, final || Wake.command(in: all) != nil { Log.trace("heard while waiting: \(all.suffix(60))") }
            guard let command = Wake.command(in: all) ?? (more ? all : final && Wake.isAlone(all) ? "" : nil), more || woken?() ?? false else {
                // Only a few letters stay, in case the name is split in two.
                if final { settled = String(settled.suffix(16)) }
                return
            }
            Log.trace(more ? "went on talking" : "woke")
            standby = false; awake = true; listening = true; patience = 8
            gate.hold(); follower?.mode = .request
            skipped = all.split(separator: " ").count - command.split(separator: " ").count
            words = Operator.asOrder(spelling?.fix(command) ?? command)
            waitForSilence(first: command.isEmpty)
            return
        }
        // The name may be spelled another way by the end, so its place counts too.
        let raw = awake ? Wake.command(in: all) ?? all.split(separator: " ").dropFirst(skipped).joined(separator: " ") : ownFrom.map { all.split(separator: " ").dropFirst($0).joined(separator: " ") } ?? all.trimmingCharacters(in: .whitespaces)
        // On a second reading it was only Tappy after all.
        let fixed = spelling?.fix(raw) ?? raw
        let next = ownFrom != nil && Echo.isOnly(all, ownLine) ? "" : sentence == nil ? Operator.asOrder(fixed) : fixed
        let changed = next != words
        words = next
        if listening, changed || !awake { waitForSilence(first: awake && next.isEmpty) }
        // Finishing hands over the last sentence, which carries the stop words.
        if sentence != nil, listening, !final, Dictation.wantsStop(words) { Task { await end() } }
    }

    /// Tappy is done talking. What the microphone took in of it goes, so it
    /// can't end up in front of the user's answer.
    func forgetEcho() {
        guard ownFrom == nil, words.isEmpty, listening || standby else { return }
        // Someone had just begun to talk over it. Their words stay.
        if odd > 0 { ownFrom = pending; if listening { waitForSilence(first: false) }; return }
        settled = ""; guess = ""
        if let follower { follower.drop() }
    }

    /// A pause ends the request, unless the shortcut is held down.
    private func waitForSilence(first: Bool) {
        silence?.cancel()
        // “Email Sam that …” isn't over yet.
        let usual = max(2, UserDefaults.standard.object(forKey: "pause") as? Double ?? Self.usualPause)
        var pause = isUrgent?(words) == true ? 0.8 : Self.isUnfinished(words) ? max(usual, Self.patienceForMore) : usual
        let follower = follower, longest = Date().addingTimeInterval(9), began = Date(), heard = words
        silence = Task { [weak self] in
            if !first, self?.sentence == nil {
                // Counts from when the voice stopped, not from the last new word.
                // The model reads what was said during the pause, so a request
                // that's whole starts no later than it would have.
                var asked = false, known = false
                repeat {
                    try? await Task.sleep(for: .milliseconds(40))
                    let quiet = Date().timeIntervalSince(follower?.lastVoice ?? began)
                    if !asked, !Task.isCancelled, quiet > 0.45, follower?.behind != true {
                        asked = true
                        guard let answer = self?.judge(heard) else { known = true; continue }
                        Task { [weak self] in
                            let whole = await answer.value
                            guard let self, self.words == heard || Memory.plainName(self.words) == Memory.plainName(heard) else { known = true; return }
                            if whole == false { pause = max(pause, Self.patienceForMore); self.expectsMore = true }
                            else if whole == true, !Task.isCancelled { self.prepare?(heard) }
                            known = true
                        }
                    }
                } while !Task.isCancelled && Date() < longest && (follower?.behind == true || Date().timeIntervalSince(follower?.lastVoice ?? began) < pause || asked && !known)
            } else {
                try? await Task.sleep(for: .seconds(self?.sentence != nil ? 60 : first ? self?.patience ?? 8 : pause))
                // Someone just began to speak.
                if let follower, first { let late = Date().addingTimeInterval(3); while !Task.isCancelled, Date() < late, follower.behind || Date().timeIntervalSince(follower.lastVoice) < 0.8 { try? await Task.sleep(for: .milliseconds(40)) } }
            }
            guard !Task.isCancelled, let self else { return }
            while self.held { try? await Task.sleep(for: .milliseconds(60)); if Task.isCancelled { return } }
            await self.end()
        }
    }

    /// The same words are only judged once, however often they're read again.
    private func judge(_ heard: String) -> Task<Bool?, Never>? {
        guard let isWhole, !heard.isEmpty else { return nil }
        let plain = Memory.plainName(heard)
        if let judged, judged.words == plain { return judged.answer }
        expectsMore = false
        let answer = Task { await isWhole(heard) }
        judged = (plain, answer)
        return answer
    }

    /// Someone is talking right now, as Tappy goes from waiting for its name to
    /// listening for more. Goes on with the same sound, so no word is lost.
    func goOnListening(patience: Double, done: @escaping (String) -> Void) -> Bool {
        guard standby, !listening, reply == nil, let follower, follower.behind || Date().timeIntervalSince(follower.lastVoice) < 1.5 else { return false }
        Log.trace("goes on listening without a break")
        standby = false; awake = false; listening = true; self.patience = patience
        settled = ""; words = guess.trimmingCharacters(in: .whitespaces); finish = done; sentence = nil; judged = nil
        gate.hold(); follower.mode = .request
        waitForSilence(first: words.isEmpty)
        return true
    }

    /// Puts what came after a pause behind what came before. The recognizer ends
    /// every piece with a full stop, also in the middle of a sentence.
    static func glue(_ first: String, _ rest: String) -> String {
        let next = rest.trimmingCharacters(in: .whitespaces)
        guard !first.isEmpty, !next.isEmpty else { return first + rest }
        if isUnfinished(first) || Operator.continues(next) || next.first?.isLowercase == true { return (first.hasPrefix(" ") ? " " : "") + Operator.join(first.trimmingCharacters(in: .whitespaces), next) }
        return first + " " + next
    }

    static func isUnfinished(_ words: String) -> Bool {
        words.range(of: "\\b(and|or|but|then|to|the|a|an|my|with|for|from|that|saying|about|of|in|on|at|by|is|are|because|if|so|open|type|write|tell|ask|send|search|um|uh|saying that i|that i|show me|called|named|asking (?:him|her|them)?)[,.…\\s]*$", options: [.regularExpression, .caseInsensitive]) != nil
            // The recognizer ends “what is the capital of” with a question mark.
            || words.range(of: "\\b(and|or|but|to|the|a|an|my|of|is|are|that)[?!\\s]+$", options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// When the last words began to be settled. Waiting for the name must not
    /// start meanwhile, or they'd be lost. Not for ever, in case that hangs.
    private var settlingSince: Date?
    private var settling: Bool { settlingSince.map { Date().timeIntervalSince($0) < 6 } ?? false }

    func end() async {
        guard listening else { return }
        listening = false; level = 0
        settlingSince = Date()
        let mine = session
        closeMicrophone()
        input?.finish()
        try? await analyzer?.finalizeAndFinishThroughEndOfInput()
        _ = await reader?.value
        // Something else took over while the last words were being settled.
        guard session == mine else { return }
        settlingSince = nil
        let text = words, done = finish
        Log.trace("stopped listening, heard “\(text)”")
        clear()
        done?(text)
        freed()
    }

    func cancel() {
        if listening { Log.trace("listening was cancelled") }
        listening = false; level = 0
        shut()
        freed()
    }
    /// Closes everything without telling anyone.
    private func shut() {
        session += 1
        standby = false; settlingSince = nil
        closeMicrophone()
        input?.finish(); reader?.cancel()
        let analyzer = analyzer
        Task { await analyzer?.cancelAndFinishNow() }
        clear()
    }
    /// A microphone was plugged in or taken away.
    func microphoneChanged() { if source == nil, standby || listening, !audio.isRunning { cancel() } }
    var engine: AVAudioEngine { audio }

    /// Reopens a microphone that went quiet or never opened, as after sleep, a
    /// restart, or when another app took it. True when it had to.
    func revive() -> Bool {
        guard source == nil, standby, !listening, Date().timeIntervalSince(lastSound) > 6 else { return false }
        lastSound = Date()
        Log.write("the microphone had gone quiet, so it was opened again")
        cancel(); return true
    }
    private func closeMicrophone() {
        open = false
        playing?.cancel(); playing = nil
        if source == nil { audio.stop(); audio.inputNode.removeTap(onBus: 0) }
    }
    private func clear() {
        silence?.cancel(); silence = nil; judged = nil; expectsMore = false
        analyzer = nil; follower = nil; input = nil; reader = nil; finish = nil; sentence = nil; woken = nil
        words = ""; settled = ""; guess = ""; held = false; awake = false; ownFrom = nil
    }
}
