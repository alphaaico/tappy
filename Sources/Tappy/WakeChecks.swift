import AppKit
import AVFoundation

/// `Tappy --check wake`: spoken audio goes through the same path as the
/// microphone, first in many voices and then against talk that isn't for Tappy.
@MainActor
enum WakeChecks {
    private static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tappy-wake-\(UUID().uuidString)")

    static func speak(_ text: String, _ voice: String = "Samantha", noise: Float = 0, volume: Float = 1) throws -> AVAudioFile {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(UUID().uuidString + ".aiff")
        let say = Process(); say.executableURL = URL(fileURLWithPath: "/usr/bin/say"); say.arguments = ["-v", voice, "-o", file.path, "[[slnc 900]] " + text]
        try say.run(); say.waitUntilExit()
        guard noise > 0 || volume != 1 else { return try AVAudioFile(forReading: file) }
        let source = try AVAudioFile(forReading: file), mixed = folder.appendingPathComponent(UUID().uuidString + ".caf")
        let buffer = AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: AVAudioFrameCount(source.length))!
        try source.read(into: buffer)
        // A steady rushing sound, like a fan close by.
        var low: Float = 0
        for i in 0..<Int(buffer.frameLength) { low = low * 0.8 + Float.random(in: -1...1) * 0.2; buffer.floatChannelData![0][i] = buffer.floatChannelData![0][i] * volume + low * noise }
        do { let out = try AVAudioFile(forWriting: mixed, settings: source.processingFormat.settings); try out.write(from: buffer) }
        return try AVAudioFile(forReading: mixed)
    }

    /// Plays one file to a waiting Tappy. Returns what it was asked to do, or nil.
    private static func hear(_ file: AVAudioFile, longest: Double) async -> (words: String?, wokeAt: Double?) {
        let voice = Voice(); voice.source = file
        var words: String?, woke: Double?, traced: [String] = []
        voice.trace = { traced.append($0) }
        let began = Date()
        try? await voice.wait(hints: ["WhatsApp", "Tappy", "Priya"], woken: { woke = Date().timeIntervalSince(began); return true }, done: { words = $0 })
        while words == nil, Date().timeIntervalSince(began) < longest { await Hands.pause(100) }
        if woke == nil { print("     heard: \(traced.suffix(5)) sound passed on: \(Int(voice.gate.passed)) of \(Int(voice.gate.heard)) s") }
        voice.cancel()
        return (words, woke)
    }

    /// The name on its own, then nothing: it wakes, waits, and starts nothing.
    /// Then the name, a pause, and the request.
    static func alone() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let voices = ["Samantha", "Rishi", "Aman", "Tara", "Daniel", "Karen", "Moira", "Tessa"]
        func hear(_ file: AVAudioFile, _ longest: Double) async -> (woke: Bool, words: String?, after: Double, trace: [String]) {
            let voice = Voice(); voice.source = file; var woke: Date?, words: String?, trace: [String] = []; voice.trace = { trace.append($0) }
            try? await voice.wait(hints: [], woken: { woke = Date(); return true }, done: { words = $0 })
            let began = Date(); while words == nil, Date().timeIntervalSince(began) < longest { await Hands.pause(50) }
            let after = woke.map { Date().timeIntervalSince($0) } ?? 0; voice.cancel(); return (woke != nil, words, after, trace)
        }
        for (what, line, longest) in [("only the name", "Hey Tappy.", 14.0), ("name, pause, request", "Hey Tappy. [[slnc 1800]] Open the calendar.", 14.0)] {
            for group in [Array(voices.prefix(4)), Array(voices.suffix(4))] {
                let jobs = try group.map { ($0, try speak(line, $0)) }
                let tasks = jobs.map { job in Task { await hear(job.1, longest) } }
                for (job, task) in zip(jobs, tasks) {
                    let r = await task.value, good = r.woke && (line.contains("calendar") ? r.words?.lowercased().contains("calendar") == true : r.words == "" && r.after > 6)
                    Checks.expect(good, String(format: "\(job.0), \(what): \(r.woke ? "woke" : "DEAF"), got \(r.words.map { "“\($0)”" } ?? "nothing") after %.1f s\(good ? "" : " \(r.trace)")", r.after))
                }
            }
        }
        // Waiting for the name must not begin while the last words are being
        // settled, or the request is lost. Here it is tried all the time.
        for name in ["Samantha", "Rishi", "Aman"] {
            let voice = Voice(); voice.source = try speak("Did you feed the dog this morning?", name); var got: String?
            try await voice.start(hints: []) { got = $0 }
            let began = Date()
            while got == nil, Date().timeIntervalSince(began) < 12 { if !voice.listening { try? await voice.wait(hints: [], woken: { false }, done: { _ in }) }; await Hands.pause(5) }
            voice.cancel()
            Checks.expect(got?.lowercased().contains("dog") == true, "\(name): the last words survive the wait for the name (\(got ?? "LOST"))")
        }
        Checks.end("The name alone")
    }

    /// The Mac's older robot voices. Many are misheard as “happy” or “Tati”,
    /// so they're counted but don't decide whether the check passes.
    private static let others = ["Eddy (English (UK))", "Flo (English (UK))", "Sandy (English (US))", "Shelley (English (UK))", "Rocko (English (US))", "Grandma (English (US))", "Kathy", "Reed (English (US))", "Ralph"]

    /// Everyday requests in several voices, scored word by word.
    static func compare() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let lines = ["Hey Tappy, open WhatsApp and tell Priya I am running late", "Hey Tappy, open Spotify and play my liked songs", "Open ChatGPT and open the Spring 2027 forecasts folder", "Hey Tappy, send an email to Neha about the contract renewal",
                     "Open Notion and create a new page", "Hey Tappy, search the web for flights from Pune to Goa", "Message Sam on WhatsApp that lunch is at one", "Hey Tappy, turn on dark mode in system settings", "Open YouTube in Chrome and pause the music", "Ask Claude to explain black holes to a child"]
        var said = 0, wrong = 0, names = 0, called = 0, spent = 0.0
        for (i, line) in lines.enumerated() { for v in ["Aman", "Rishi", "Tara", "Samantha", "Daniel"] {
            let file = try speak(line, v, noise: i % 3 == 2 ? 0.01 : 0)
            var heard = ""; let began = Date()
            try await Checks.listen(to: file.url) { heard += $0; return true }
            heard = Memory.shared.spelling.fix(heard).replacingOccurrences(of: " 1\\b", with: " one", options: .regularExpression)
            spent += Date().timeIntervalSince(began)
            let want = Memory.plainName(line).split(separator: " ").map(String.init), got = Memory.plainName(heard.replacingOccurrences(of: "What's App", with: "WhatsApp")).split(separator: " ").map(String.init)
            let change = got.difference(from: want), misses = max(change.insertions.count, change.removals.count)
            said += want.count; wrong += misses
            if line.hasPrefix("Hey") { names += 1; if Wake.command(in: heard) != nil { called += 1 } }
            if misses > 0 { print("\(v): \(heard.trimmingCharacters(in: .whitespaces))   [\(line)]") }
        } }
        print("wrong words: \(wrong) of \(said). Name recognised: \(called) of \(names). \(String(format: "%.1f", spent)) s in all")
        exit(0)
    }

    /// Requests with a stop to think in the middle: are they cut short, and how
    /// long after the last word does Tappy begin?
    static func pauses() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let lines: [(String, String)] = [
            ("Open Spotify and play my liked songs.", "song"), ("Tell Priya I will be ten minutes late.", "late"), ("What is the capital of Japan?", "japan"),
            ("Send an email to Sam, [[slnc 500]] about the budget review.", "review"), ("Open notes, [[slnc 600]] and write a packing list.", "list"),
            ("Search the web for, [[slnc 1100]] good restaurants near me.", "near me"), ("Email Sam that, [[slnc 1200]] the workshop moved to Monday.", "monday"),
            ("Open WhatsApp and, [[slnc 1200]] message Neha.", "message"), ("Remind Sam about lunch, [[slnc 900]] tomorrow at one.", "tomorrow"), ("Write a short note, [[slnc 1000]] about the new office.", "office")]
        var jobs: [(String, AVAudioFile, String, Double)] = []
        for (i, line) in lines.enumerated() { for v in [["Samantha", "Aman"], ["Rishi", "Daniel"]][i % 2] {
            let file = try speak(line.0, v); jobs.append(("\(v): \(line.0)", file, line.1, lastSound(file))) } }
        var whole = 0, fair = 0, fairWhole = 0, waits: [Double] = []
        for start in stride(from: 0, to: jobs.count, by: 4) {
            let part = Array(jobs[start..<min(start + 4, jobs.count)])
            let tasks = part.map { job in Task { () -> (String, Double) in
                let voice = Voice(); voice.source = job.1
                var said: String?, began = Date()
                try? await voice.start(hints: []) { said = $0 }
                began = Date()
                while said == nil, Date().timeIntervalSince(began) < 16 { await Hands.pause(10) }
                let took = Date().timeIntervalSince(began); voice.cancel()
                return (said ?? "", took)
            } }
            for (job, task) in zip(part, tasks) {
                let (said, took) = await task.value, good = Memory.plainName(said).contains(job.2)
                // A second of silence after something complete is a request.
                if !["about lunch", "short note"].contains(where: job.0.contains) { fair += 1; fairWhole += good ? 1 : 0 }
                if good { whole += 1; waits.append(took - job.3) }
                print("\(good ? "ok  " : "CUT ") \(job.0) → “\(said)”\(good ? String(format: " %.2f s after the last word", took - job.3) : "")")
            }
        }
        waits.sort()
        print(String(format: "whole: \(whole) of \(jobs.count). Begins %.2f s after the last word (middle), %.2f at most", waits[waits.count / 2], waits.last!))
        Checks.expect(Double(fairWhole) >= Double(fair) * 0.85, "short pauses and unfinished sentences aren’t cut (\(fairWhole) of \(fair))")
        Checks.end("Pauses")
    }
    private static func lastSound(_ file: AVAudioFile) -> Double {
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        file.framePosition = 0; try? file.read(into: buffer); file.framePosition = 0
        guard let data = buffer.floatChannelData?[0] else { return 0 }
        var last = 0
        for i in 0..<Int(buffer.frameLength) where abs(data[i]) > 0.01 { last = i }
        return Double(last) / file.processingFormat.sampleRate
    }

    /// Tappy's own voice comes back through the microphone. It may not wake it,
    /// answer its question or start anything, and the user may talk over it.
    static func echo() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        func samples(_ text: String, _ name: String) throws -> (AVAudioFormat, [Float]) {
            let file = try speak(text, name), buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
            try file.read(into: buffer)
            return (file.processingFormat, Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))))
        }
        /// Tappy's line, with the user joining in so many seconds after its end.
        func scene(_ line: String, _ user: String, after gap: Double) throws -> (AVAudioFile, Double) {
            let (format, own) = try samples(line, "Samantha"), rate = format.sampleRate
            // Echo removal was measured to take 34 dB off its voice while it
            // talks. The other scenes go without, as if it had failed.
            var all = own.map { $0 * (gap < 0 ? 0.015 : 0.5) }
            if !user.isEmpty {
                let theirs = try samples(user, "Daniel").1, lead = Int(0.9 * rate), from = max(0, own.count + Int(gap * rate) - lead)
                // It falls silent soon after someone talks over it.
                if gap < 0 { all = Array(all.prefix(from + lead + Int(1.6 * rate))) }
                if all.count < from + theirs.count { all += [Float](repeating: 0, count: from + theirs.count - all.count) }
                for (i, value) in theirs.enumerated() { all[from + i] += value }
            }
            let place = folder.appendingPathComponent(UUID().uuidString + ".caf"), buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(all.count))!
            buffer.frameLength = AVAudioFrameCount(all.count); for (i, value) in all.enumerated() { buffer.floatChannelData![0][i] = value }
            do { try AVAudioFile(forWriting: place, settings: format.settings).write(from: buffer) }
            return (try AVAudioFile(forReading: place), Double(own.count) / rate)
        }
        let cases: [(String, String, Double, String, [String])] = [
            ("Send this message to Sam?", "", 0, "", []), ("Delete this email? I can’t bring it back.", "", 0, "", []),
            ("The capital of Japan is Tokyo.", "", 0, "", []), ("Your next meeting is at 4:30 with Priya Nair.", "", 0, "", []),
            ("Send this message to Sam?", "Yes, send it.", 0.9, "yes", ["message", "sam"]), ("Delete this email?", "No.", 0.8, "no", ["delete"]),
            ("The capital of Japan is Tokyo.", "And how many people live there?", 1.2, "how many people", ["capital"]),
            ("I found three meetings on Monday, and the first one begins at nine with the design team in the large room.", "Stop, open my notes instead.", -3.2, "notes", ["design", "monday"]),
            ("I couldn’t find a folder called Holiday plans anywhere on this page, so I left everything the way it was.", "Look for summer photos then.", -2.8, "summer", ["holiday"])]
        let speech = Speech.shared
        for (line, user, gap, want, never) in cases {
            let (file, length) = try scene(line, user, after: gap)
            let voice = Voice(); voice.source = file
            var got: String?, cut = false
            voice.echo = { speech.echo }; voice.cutIn = { cut = true; speech.stop() }
            var seen: [String] = []; voice.trace = { seen.append($0) }
            speech.finished = { Task { await Hands.pause(300); voice.forgetEcho() } }
            speech.pretend(line)
            try await voice.start(hints: [], patience: 7) { got = $0 }
            let began = Date()
            while got == nil, Date().timeIntervalSince(began) < 18 { if !speech.line.isEmpty, Date().timeIntervalSince(began) > length { speech.pretend("") }; await Hands.pause(20) }
            voice.cancel(); speech.stop(); await Hands.pause(1300)
            let heard = Memory.plainName(got ?? "nothing came back")
            Checks.expect(want.isEmpty ? heard.isEmpty : heard.contains(want) && !never.contains(where: heard.contains), "“\(line.prefix(40))” \(user.isEmpty ? "isn’t taken for the user" : gap > 0 ? "then “\(user)”" : "with “\(user)” over it\(cut ? ", and it fell silent" : "")"): “\(got ?? "–")”")
            if want.isEmpty ? !heard.isEmpty : !heard.contains(want) { print("     read: \(seen.suffix(14))") }
        }
        // The same while only waiting for the name.
        let line = "Hey, Tappy can open that for you.", voice = Voice(); voice.source = try scene(line, "", after: 0).0
        var woke = false; voice.echo = { speech.echo }; speech.pretend(line)
        try await voice.wait(hints: [], woken: { woke = true; return true }, done: { _ in })
        await Hands.pause(4500); voice.cancel(); speech.stop()
        Checks.expect(!woke, "its own voice doesn’t wake it")
        Checks.end("Its own voice")
    }

    /// Through the real speaker and microphone: Tappy asks and answers out loud
    /// while it listens, and nothing of that may count as the user.
    static func aloud() async throws {
        guard Speech.voice != nil else { print("no voice to test with"); Checks.end("Out loud"); return }
        let speech = Speech.shared
        for line in ["Send this message to Sam?", "The capital of Japan is Tokyo.", "I couldn’t find a folder called holiday plans anywhere on this page."] {
            let voice = Voice(); var got: String?, cut = false, ended = false, seen: [String] = []
            voice.echo = { speech.echo }; voice.cutIn = { cut = true; speech.stop() }; voice.trace = { seen.append($0) }
            speech.finished = { ended = true; Task { await Hands.pause(300); voice.forgetEcho() } }
            speech.say(line)
            try await voice.start(hints: [], patience: 7) { got = $0 }
            let began = Date(); while got == nil, Date().timeIntervalSince(began) < 11 { await Hands.pause(50) }
            voice.cancel(); speech.stop(); await Hands.pause(1300)
            // People may be talking nearby. Only its own words count, and
            // theirs aren't printed.
            let own = Set(Memory.plainName(line).split(separator: " ").filter { $0.count > 3 })
            let back = Set(seen.flatMap { Memory.plainName($0).split(separator: " ") }).intersection(own), heard = !seen.isEmpty
            Checks.expect(back.count < 2 && (ended || cut), "“\(line.prefix(34))” out loud: \(back.count) of its \(own.count) longer words came back\(cut ? ", someone nearby cut it short" : heard ? ", others were talking" : ", the microphone heard nothing")")
        }
        Checks.end("Out loud")
    }

    /// How soon it can hear after being opened. Makes no sound.
    static func start() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        print("ears: \(await Parakeet.shared.ready && Parakeet.chosen ? "Parakeet" : "Apple")")
        // Only the name, then nothing: how long after its last sound the bar can react.
        for (who, line) in [("Rishi", "Hey Tappy."), ("Samantha", "Hey Tappy."), ("Aman", "Hey Tappy.")] {
            let file = try speak(line, who), voice = Voice(), began = Date(); voice.source = file
            let length = Double(file.length) / file.processingFormat.sampleRate; var woke: Double?
            try await voice.wait(hints: [], woken: { woke = Date().timeIntervalSince(began); return true }, done: { _ in })
            while woke == nil, Date().timeIntervalSince(began) < 8 { await Hands.pause(10) }
            print(String(format: "name only, \(who): clip %.2f s, woke at %.2f s", length, woke ?? -1)); voice.cancel()
        }
        for turn in 1...6 {
            let file = try speak("Hey Tappy, open the calculator.", "Rishi"), voice = Voice(), length = Double(file.length) / file.processingFormat.sampleRate; voice.source = file
            let runs = await Parakeet.shared.runs, busy = await Parakeet.shared.busy, began = Date(); var first: Double?, woke: Double?, done: Double?
            voice.trace = { _ in if first == nil { first = Date().timeIntervalSince(began) } }
            try await voice.wait(hints: [], woken: { woke = Date().timeIntervalSince(began); return true }, done: { _ in done = Date().timeIntervalSince(began) })
            let opened = Date().timeIntervalSince(began)
            while done == nil, Date().timeIntervalSince(began) < 20 { await Hands.pause(20) }
            let more = await Parakeet.shared.runs - runs, spent = await Parakeet.shared.busy - busy
            print(String(format: "%d: speech %.1f s, opened %.2f, first words %.1f, woke %.1f, done %.1f, %d readings of %.0f ms", turn, length, opened, first ?? -1, woke ?? -1, done ?? -1, more, spent * 1000 / Double(max(1, more)))); voice.cancel()
        }
        exit(0)
    }

    /// Phrases from the speakers, heard by the real microphone. Carries nothing
    /// out and keeps no sound. Words that weren't played are never printed.
    static func mic() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        func play(_ file: AVAudioFile, _ level: Double) -> Process { let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/afplay"); p.arguments = ["-v", "\(level)", file.url.path]; try? p.run(); return p }
        func tell(_ got: String?, _ line: String) -> String {
            guard let got else { return "nothing" }
            let own = Set(Memory.plainName(line.replacingOccurrences(of: "\\[\\[.*?\\]\\]", with: "", options: .regularExpression)).split(separator: " ").map(String.init)), words = Memory.plainName(got).split(separator: " ").map(String.init)
            // Mostly the phrase that was played, so the rest is how it was misheard.
            if Double(words.filter(own.contains).count) >= Double(own.count) * 0.55, words.count <= own.count + 2 { return "“\(got)”" }
            return "“" + words.map { own.contains($0) ? $0 : "~" }.joined(separator: " ") + "”"
        }
        print("ears: \(await Parakeet.shared.ready && Parakeet.chosen ? "Parakeet" : "Apple")")
        let quiet = CommandLine.arguments.contains("--quiet")
        let cases: [(String, String, String, Double, String)] = quiet ? ["Rishi", "Samantha", "Aman"].flatMap { who in [0.3, 0.12].flatMap { level in [(who, "at \(level)", "Hey Tappy, search the web for flights to Goa.", level, "search the web for flights to g"), (who, "at \(level)", "Hey Tappy, open the calculator.", level, "calculator")] } } : [
            ("Samantha", "name and request", "Hey Tappy, open the calculator.", 1, "calculator"),
            ("Rishi", "name and request", "Hey Tappy, open Spotify and play my liked songs.", 1, "liked songs"),
            ("Aman", "name and request", "Hey Tappy, type I will be there soon.", 1, "there soon"),
            ("Tara", "name and request", "Hey Tappy, write a note about the meeting on Monday.", 1, "monday"),
            ("Daniel", "name, pause, request", "Hey Tappy. [[slnc 1800]] Open the calendar.", 1, "calendar"),
            ("Rishi", "pause inside", "Hey Tappy, write a short note, [[slnc 1000]] about the new office.", 1, "new office"),
            ("Samantha", "quieter", "Hey Tappy, open the calculator.", 0.3, "calculator"),
            ("Rishi", "quieter", "Hey Tappy, search the web for flights to Goa.", 0.3, "goa"),
            ("Aman", "much quieter", "Hey Tappy, open the calendar.", 0.12, "calendar"),
            ("Samantha", "ordinary talk", "I was reading about the railway. Hey Patty, are you coming tonight? Okay, happy to help.", 1, ""),
            ("Rishi", "ordinary talk", "Did you tap the button? Hey, happy birthday. The taps in the kitchen are leaking.", 1, ""),
        ]
        for (who, what, line, level, wanted) in cases {
            let file = try speak(line, who), voice = Voice(); var words: String?, woke = false, ended: Date?, done: Date?, heard: [String] = []
            voice.trace = { heard.append($0) }
            do { try await voice.wait(hints: ["WhatsApp", "Tappy"], woken: { woke = true; return true }, done: { words = $0; done = Date() }) } catch { print("the microphone didn’t start: \(error.localizedDescription)"); exit(1) }
            await Hands.pause(500); let player = play(file, level), began = Date()
            while words == nil, Date().timeIntervalSince(began) < 16 { await Hands.pause(50); if ended == nil, !player.isRunning { ended = Date() }; if wanted.isEmpty, let ended, Date().timeIntervalSince(ended) > 2.5 { break } }
            voice.cancel(); if player.isRunning { player.terminate() }; await Hands.pause(500)
            let good = wanted.isEmpty ? !woke : words?.lowercased().contains(wanted) == true
            if !good { print("     made of it: \(heard.suffix(4).map { tell($0, line) })") }
            print("\(good ? "ok  " : "MISS") \(who), \(what): \(tell(words, line))" + String(format: " let in %.0f of %.0f s", voice.gate.passed, voice.gate.heard) + (done.flatMap { d in ended.map { String(format: ", %.1f s after the end", d.timeIntervalSince($0)) } } ?? ""))
            Checks.expect(good, "\(who), \(what): \(woke ? "woke" : "stayed quiet"), got \(tell(words, line)), sound let in \(Int(voice.gate.passed)) of \(Int(voice.gate.heard)) s" + (done.flatMap { d in ended.map { String(format: ", %.1f s after the end", d.timeIntervalSince($0)) } } ?? ""))
        }
        if quiet { Checks.end("Quiet, real microphone") }
        // Once awake, without the name.
        for (who, line, wanted) in [("Samantha", "Make it shorter and add that lunch is included.", "lunch is included"), ("Rishi", "Change the subject to workshop plan.", "workshop plan"), ("Tara", "Scroll down a bit.", "scroll down")] {
            let file = try speak(line, who), voice = Voice(); var words: String?
            try await voice.start(hints: [], patience: 9) { words = $0 }
            await Hands.pause(300); let player = play(file, 1), began = Date()
            while words == nil, Date().timeIntervalSince(began) < 13 { await Hands.pause(50) }
            voice.cancel(); if player.isRunning { player.terminate() }; await Hands.pause(500)
            Checks.expect(words?.lowercased().contains(wanted) == true, "\(who), follow-up without the name: got \(tell(words, line))")
        }
        Checks.end("Real microphone")
    }

    /// What waiting for the name costs: 20 seconds of quiet, then 20 of talk.
    static func standby() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        func processor() -> Double { var use = rusage(); getrusage(RUSAGE_SELF, &use); return Double(use.ru_utime.tv_sec + use.ru_stime.tv_sec) + Double(use.ru_utime.tv_usec + use.ru_stime.tv_usec) / 1e6 }
        for (name, words) in [("a quiet room", "[[slnc 21000]] end"), ("steady talk", String(repeating: "I was reading about the history of the railway and how the stations were built. ", count: 6))] {
            let voice = Voice(); voice.source = try speak(words, "Samantha")
            try await voice.wait(hints: [], woken: { false }, done: { _ in })
            await Hands.pause(500)
            let before = processor(), runs = await Parakeet.shared.runs, busy = await Parakeet.shared.busy
            await Hands.pause(19000)
            print(String(format: "\(name): %.1f%% of one processor core, %d readings, %.0f ms each", (processor() - before) / 19 * 100, await Parakeet.shared.runs - runs, (await Parakeet.shared.busy - busy) * 1000 / Double(max(1, await Parakeet.shared.runs - runs))))
            voice.cancel(); await Hands.pause(300)
        }
        exit(0)
    }

    static func run(part: String?) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        for (text, wanted) in [("Hey Tappy, open Mail.", "open Mail."), ("so I was saying hey tapi stop", "stop"), ("Hey, Tappy", ""), ("Hey Tappy, Tai Bai will be late", "type I will be late"), ("Hey Tappy, type hello", "type hello"), ("Hey Tppy, open", "open"), ("hey, happy birthday", nil), ("hey tap the button", nil), ("Hey, Taffy, open the calculator", "open the calculator"), ("Hey Happyppy, open", "open"), ("hey Taffy, come here", nil), ("hey Patty, open the door", nil), ("okay, chapter one", nil), ("I love Tappy", nil), ("they tapped it", nil)] as [(String, String?)] {
            Checks.expect(Wake.command(in: text) == wanted, "name in “\(text)”")
        }
        if part == "talk" { try await talk() }
        let voices = part == "others" ? others : ["Samantha", "Daniel", "Karen", "Rishi", "Moira", "Tessa", "Aman", "Tara", "Veena"]
        var jobs: [(String, AVAudioFile, String)] = []
        for (i, v) in voices.enumerated() {
            jobs.append((v, try speak(["Hey Tappy, open the calculator.", "Hey Tappy, type I will be there soon."][i % 2], v), ["calculator", "there soon"][i % 2]))
        }
        if part != "others" {
        jobs.append(("a pause after the name", try speak("Hey Tappy. [[slnc 2200]] Open the calendar."), "calendar"))
        jobs.append(("a pause after the name, Rishi", try speak("Hey Tappy. [[slnc 2200]] Open the calendar.", "Rishi"), "calendar"))
        for v in ["Samantha", "Rishi", "Daniel", "Aman"] {
            jobs.append(("\(v), next to a fan", try speak("Hey Tappy, open the calculator.", v, noise: 0.12), "calculator"))
            jobs.append(("\(v), from across the room", try speak("Hey Tappy, open the calculator.", v, noise: 0.004, volume: 0.05), "calculator"))
        }
        jobs.append(("in the middle of talking", try speak("Yes I think lunch at one is fine, let me check. Hey Tappy, open the calendar."), "calendar"))
        }
        // Four at a time, in real time.
        var woke = 0, right = 0
        for start in stride(from: 0, to: jobs.count, by: 4) {
            let part = Array(jobs[start..<min(start + 4, jobs.count)])
            let tasks = part.map { job in Task { await hear(job.1, longest: 15) } }
            for (job, task) in zip(part, tasks) {
                let result = await task.value, good = result.words?.lowercased().contains(job.2) ?? false
                woke += result.wokeAt == nil ? 0 : 1; right += good ? 1 : 0
                print("\(good ? "ok  " : result.wokeAt == nil ? "DEAF" : "MISS") \(job.0): \(result.words.map { "“\($0)”" } ?? "nothing")")
            }
        }
        print("woke for \(woke) of \(jobs.count), and got the whole request right for \(right)")
        if part == "others" { Checks.end("Robot voices (for information)") }
        Checks.expect(Double(woke) >= Double(jobs.count) * 0.85, "wakes when called"); Checks.expect(Double(right) >= Double(jobs.count) * 0.75, "hears the request")
        Checks.end("Hey Tappy")
    }

    private static func talk() async throws {
        // Ordinary talk, with plenty that sounds close.
        let talk = "Hey, happy birthday! Did you tap the button? Hey Patty, are you coming tonight? Okay, happy to help. I was typing an email to Abby. Hey, the taps in the kitchen are leaking. Tappy is the name of the app we are building. Hey buddy, tap it again. They have a happy dog called Taffy. Hey Siri, what is the weather? Hey, that p y file is broken. Okay, tape it to the wall. Hey Tommy, pass the salt. High tea is at four. Hey, Toby is here. Hey, Tabitha called. Okay Google, play some music. We had a chat, he paid, and we left. Hey, chap, how are you? The happy path works. Hey, type it in please. "
        var false_ = 0, minutes = 0.0
        let quiet = try ["Samantha", "Rishi", "Daniel", "Tara", "Karen", "Aman"].map { try speak(talk, $0) }
        minutes = quiet.map { Double($0.length) / $0.processingFormat.sampleRate / 60 }.reduce(0, +)
        for file in quiet {
            let voice = Voice(); voice.source = file; voice.hurry = true
            try await voice.wait(hints: ["Tappy"], woken: { false_ += 1; print("  woke by mistake"); return false }, done: { _ in })
            await Hands.pause(Int(Double(file.length) / file.processingFormat.sampleRate * 1000 / 12) + 2500)
            voice.cancel()
        }
        Checks.expect(false_ == 0, String(format: "stays asleep through %.1f minutes of talk (%d false alarms)", minutes, false_))

        // A quiet room shouldn't reach the recognizer.
        let gate = Gate(), format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!, plain = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        for _ in 0..<1000 {
            let buffer = AVAudioPCMBuffer(pcmFormat: plain, frameCapacity: 1024)!, sent = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)!; sent.frameLength = 1024; buffer.frameLength = 1024
            for i in 0..<1024 { buffer.floatChannelData![0][i] = Float.random(in: -0.004...0.004) }
            _ = gate.filter(sent, decibels: Voice.decibels(buffer))
        }
        Checks.expect(gate.passed / gate.heard < 0.05, String(format: "a quiet room is skipped (%.0f%% passed on)", gate.passed / gate.heard * 100))
        Checks.end("Ordinary talk")
    }

    /// The whole way: spoken words in, and the test Mac's apps change.
    /// A recorded “Hey Tappy, write here …” in the box of a real, open chat app.
    /// Only with an empty box, never sent, and the words are taken out again.
    static func writeHere(_ name: String) async throws {
        let tappy = Operator.shared
        guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == name }) else { print("not running"); exit(1) }
        // The recording goes in first, so the real microphone is never opened.
        let recording = try speak("Hey Tappy, write here, this is a practice line.")
        tappy.voice.source = recording; tappy.voice.cancel()
        let quiet = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown)
        guard quiet > 20 else { print("SKIPPED: someone is typing"); exit(1) }
        await Hands.activate(app); await Hands.pause(600); tappy.follow(app)
        func box() async -> Control? { await ScreenReader.read(app).controls.first { Risk.isComposer(ScreenState(app: app, appName: name, bundleID: app.bundleIdentifier ?? ""), $0) || $0.editable && $0.role == "text area" } }
        func text() async -> String { (await box()).map { AX.string($0.element, kAXValueAttribute).trimmingCharacters(in: .whitespacesAndNewlines) } ?? "" }
        guard let place = await box() else { print("FAIL no box found"); exit(1) }
        guard await text().isEmpty else { print("SKIPPED: the box isn’t empty"); exit(1) }
        try await Hands.focus(place, in: app)
        try await Engine.shared.wake()
        var asked: [String] = []
        let watcher = Task { while !Task.isCancelled { if let a = tappy.approval { asked.append(a.title); tappy.decide(false) }; await Hands.pause(80) } }
        recording.framePosition = 0; tappy.voice.cancel(); tappy.voice.source = recording; tappy.standBy()
        let began = Date(); var last = "", over = false
        while Date().timeIntervalSince(began) < 40, !over {
            let now = tappy.shown, line = "\("\(tappy.mode)".prefix { $0 != "(" }) “\(now.words)” \(now.note)"
            if line != last { last = line; print(String(format: "  %5.1f s  ", Date().timeIntervalSince(began)) + line) }
            if case .answer(let said, _) = tappy.mode { print("  says: \(said)"); over = true }
            await Hands.pause(100)
        }
        tappy.stop(); watcher.cancel(); await Hands.pause(400)
        let wrote = await text()
        Checks.expect(Memory.plainName(wrote) == "this is a practice line", "the words are in the box: \(wrote.count) letters"); Checks.expect(asked.isEmpty, "no questions: \(asked)")
        if Memory.plainName(wrote) == "this is a practice line" { try await Hands.focus(place, in: app); try await Hands.keys("cmd+a", in: app); try await Hands.keys("delete", in: app); await Hands.pause(400) }
        Checks.expect(await text().isEmpty, "the box is empty again"); Checks.end("Write here")
    }
    /// What the bar says from the first word to the end, looked at ten times a
    /// second. The user's words have to be there all the way.
    static func shown(_ mac: TestMac) async throws {
        let tappy = Operator.shared
        func until(_ seconds: Double, _ done: () -> Bool) async -> Bool { let end = Date().addingTimeInterval(seconds); while Date() < end { if done() { return true }; await Hands.pause(60) }; return done() }
        struct Seen { var at: Double, words: String, note: String, mode: String }
        func watch(_ said: String, _ app: String, page: String = "", keep: Bool = false, most: Double = 40, _ done: @escaping () -> Bool) async throws -> [Seen] {
            if !keep { tappy.stop(); mac.reset(); mac.show(app); mac.page = page; tappy.forget(); await Hands.pause(500) }
            let file = try speak(said)
            if keep { tappy.voice.source = file; tappy.voice.cancel(); tappy.listenAgain() } else { tappy.voice.cancel(); tappy.voice.source = file; tappy.standBy() }
            var all: [Seen] = []; let began = Date()
            var over = false
            while Date().timeIntervalSince(began) < most, !over {
                let now = tappy.shown, mode = "\(tappy.mode)".prefix { $0 != "(" }
                if all.last.map({ $0.words != now.words || $0.note != now.note || $0.mode != String(mode) }) ?? true { all.append(Seen(at: Date().timeIntervalSince(began), words: now.words, note: now.note, mode: String(mode))) }
                over = done() && !tappy.busy; await Hands.pause(100)
            }
            print("  “\(said)”"); for one in all { print(String(format: "    %5.1f s  %@  %@  %@", one.at, one.mode.padding(toLength: 9, withPad: " ", startingAt: 0), one.words.isEmpty ? "–" : "“\(one.words)”", one.note)) }
            return all
        }
        /// Shown while listening, and still there while working.
        func followed(_ all: [Seen], _ word: String) -> Bool {
            guard let start = all.firstIndex(where: { $0.mode == "working" }) else { return all.contains { $0.words.localizedCaseInsensitiveContains(word) } }
            return all[..<start].contains { $0.words.localizedCaseInsensitiveContains(word) } && all[start...].filter { $0.mode == "working" }.allSatisfy { $0.words.localizedCaseInsensitiveContains(word) }
        }
        try await Engine.shared.wake()
        for said in ["Hey Tappy, write here, build the full site.", "Hey Tappy. [[slnc 1500]] Write here to build the full site.", "Hey Tappy, type in this chat, build the full site."] {
            let all = try await watch(said, "ChatGPT", page: "Long chat") { !mac.prompt.isEmpty || { if case .answer = tappy.mode { return true }; return false }() }
            await Hands.pause(700)
            Checks.expect(followed(all, "full site"), "the words are shown while they're said, and while Tappy works")
            Checks.expect(Memory.plainName(mac.prompt) == "build the full site", "in a very long chat they reach the box: “\(mac.prompt)”, \(String(format: "%.1f", all.last?.at ?? 0)) s, \(tappy.trail)")
        }
        // Written, and sent only once that's asked for.
        Checks.expect(mac.asked.isEmpty && !mac.prompt.isEmpty, "nothing was sent yet: \(mac.asked)")
        // Without the name, in the same conversation.
        _ = await until(5) { tappy.followingUp }
        var all = try await watch("Open the calendar.", "", keep: true, most: 14) { mac.app == "Calendar" }
        Checks.expect(mac.app == "Calendar" && followed(all, "calendar"), "a request without the name is shown too")
        _ = await until(5) { tappy.followingUp && !tappy.busy }
        all = try await watch("Yeah, he told me the same thing yesterday.", "", keep: true, most: 12) { tappy.aside?.skipped == true }
        Checks.expect(all.contains { $0.words.localizedCaseInsensitiveContains("yesterday") } && tappy.aside?.skipped == true && !tappy.busy, "talk that isn't for Tappy is shown as skipped, and starts nothing")
        // Something it has to think about, and something that can't be done.
        all = try await watch("Hey Tappy, write here a two line poem about rain.", "ChatGPT", page: "Long chat") { !mac.prompt.isEmpty || { if case .answer = tappy.mode { return true }; return false }() }
        await Hands.pause(500)
        Checks.expect(mac.prompt.range(of: "rain|sky|cloud|drop|storm|puddle", options: [.regularExpression, .caseInsensitive]) != nil && mac.prompt.contains("\n") && !mac.prompt.localizedCaseInsensitiveContains("poem about") && followed(all, "rain"), "“write here a poem” writes a poem: “\(mac.prompt.prefix(90))”")
        let began = Date()
        all = try await watch("Hey Tappy, make the purple walrus dance on the left side.", "ChatGPT", page: "Long chat", most: 60) { if case .answer = tappy.mode { return true }; return false }
        Checks.expect(!tappy.busy && Date().timeIntervalSince(began) < 45, String(format: "something impossible ends with an answer after %.0f s: %@", Date().timeIntervalSince(began), "\(tappy.mode)"))
        tappy.stop(); Checks.end("Shown")
    }
    static func wholeWay(_ mac: TestMac) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let tappy = Operator.shared
        func until(_ seconds: Double, _ done: () -> Bool) async -> Bool { for _ in 0..<Int(seconds * 20) { if done() { return true }; await Hands.pause(50) }; return done() }
        func call(_ text: String) throws { tappy.voice.cancel(); tappy.voice.source = try speak(text); tappy.standBy() }
        func ready(_ app: String) async { tappy.stop(); mac.reset(); mac.show(app); tappy.forget(); await Hands.pause(300); if app == "Notes" { mac.window.makeFirstResponder(TestMac.editor(mac)) } }

        await ready("Notes"); try call("Hey Tappy, type the meeting is on Monday.")
        Checks.expect(await until(12) { mac.note.lowercased().contains("meeting is on monday") }, "“Hey Tappy, type …” types it: \(mac.note.debugDescription)")
        await ready("Desktop"); try call("Hey Tappy, open the calendar.")
        Checks.expect(await until(12) { mac.app == "Calendar" }, "“Hey Tappy, open …” opens it")
        await ready("Mail"); try call("Hey Tappy, delete this email.")
        let asked = await until(20) { tappy.approval != nil }
        if asked { try call("Hey Tappy, no.") }
        Checks.expect(await until(12) { asked && tappy.approval == nil } && !mac.log.contains("deleted"), "“Hey Tappy, no” answers a question")
        await ready("Notes")
        tappy.run("type " + Array(repeating: "the quick brown fox jumps over the lazy dog", count: 400).joined(separator: " "))
        try call("Hey Tappy, stop."); _ = await until(15) { !tappy.busy }
        let cut = mac.note.count; await Hands.pause(500)
        Checks.expect(cut > 50 && cut < 17000 && mac.note.count == cut, "“Hey Tappy, stop” stops it (\(cut) of 17599 letters)")
        // A long breath in the middle is still one request.
        await ready("Notes"); try call("Hey Tappy, write a short note. [[slnc 2900]] About the new office in Jaipur.")
        let joined = await until(30) { mac.note.contains("Jaipur") }; await Hands.pause(1500)
        Checks.expect(joined && tappy.talk.turns.count <= 1 && tappy.request.lowercased().contains("note about"), "two halves of a request become one: “\(tappy.request)”, \(tappy.talk.turns.count) turns, note \(mac.note.prefix(60).debugDescription)")
        // Longer than the usual pause, but clearly not finished yet.
        await ready("WhatsApp"); try call("Hey Tappy, send a message to Wiggs. [[slnc 3300]] Saying I will be home by nine.")
        let whole = await until(30) { tappy.approval != nil || !tappy.talk.turns.isEmpty }, wanted = tappy.request
        Checks.expect(whole && tappy.approval != nil && wanted.range(of: "nine|9", options: .regularExpression) != nil && tappy.talk.turns.isEmpty, "a message with a long stop is heard to the end: “\(wanted)”")
        tappy.stop()
        await ready("Desktop"); try call("Hey Tappy, open notes and write. [[slnc 3300]] Call the plumber tomorrow.")
        let wrote = await until(35) { mac.note.lowercased().contains("plumber") }
        Checks.expect(wrote && tappy.talk.turns.count <= 1, "so is something to write: “\(tappy.request)”, note \(mac.note.prefix(50).debugDescription)")
        // The user's rule: nothing starts until no voice is heard for 2.5 s,
        // and going on later puts what was begun aside.
        for gap in [1000, 2000, 4000] {
            await ready("Desktop"); try call("Hey Tappy, open the calendar [[slnc \(gap)]] and then open notes.")
            let both = await until(24) { mac.app == "Notes" }, days = mac.log.filter { $0.contains("Calendar") }.count
            Checks.expect(both && days == 1, "a stop of \(gap / 1000) s, then more: both done once (\(mac.app), calendar opened \(days)×, “\(tappy.request)”)")
        }
        await ready("Desktop"); try call("Hey Tappy, open the calendar.")
        _ = await until(8) { tappy.voice.words.lowercased().contains("calendar") }; let heard = Date()
        _ = await until(8) { mac.app == "Calendar" }; let waited = Date().timeIntervalSince(heard)
        Checks.expect(waited > 2 && waited < 5, String(format: "even a whole order waits for the silence (%.1f s after the words)", waited))
        // Going on once the first step has been done.
        await ready("Desktop"); try call("Hey Tappy, open notes and write a two line poem about rain. [[slnc 3600]] And also put the word umbrella at the end.")
        let grown = await until(45) { mac.note.lowercased().contains("umbrella") }; await Hands.pause(800)
        let opened = mac.log.filter { $0.contains("Notes.app") }.count
        Checks.expect(grown && opened <= 1, "more after it had begun: kept, and nothing done twice (opened \(opened)×) “\(tappy.request)” note \(mac.note.prefix(160).debugDescription) \(tappy.trail)")
        // A steady fan doesn't keep it listening.
        await ready("Desktop"); tappy.voice.cancel(); tappy.voice.source = try speak("Hey Tappy, open the calendar.", noise: 0.02); tappy.standBy()
        Checks.expect(await until(14) { mac.app == "Calendar" }, "a noisy fan doesn’t hold it up (\(mac.app))")
        // The name alone starts nothing.
        await ready("Desktop"); try call("Hey Tappy."); _ = await until(6) { tappy.mode == .listening }
        let listening = tappy.mode == .listening; await Hands.pause(4000)
        Checks.expect(listening && tappy.mode == .listening && !tappy.busy && tappy.talk.turns.isEmpty, "the name alone only listens")
        // The shortcut takes over from waiting, and no name is needed then.
        await ready("Desktop"); try call("Hello there."); await Hands.pause(300)
        tappy.voice.source = try speak("Open the calendar."); tappy.listen()
        Checks.expect(await until(12) { mac.app == "Calendar" }, "the shortcut still works while waiting for the name")
        tappy.mayWait = false; await Hands.pause(1200)
        Checks.expect(!tappy.voice.standby && !tappy.voice.listening, "the microphone closes while the screen is locked")
        tappy.mayWait = true
        await ready("Notes"); tappy.voice.cancel(); await Hands.pause(1500)
        Checks.expect(tappy.voice.standby, "goes back to waiting by itself")
        tappy.stop()
        Checks.end("Hey Tappy, the whole way")
    }

    /// Follow-ups without the name, and when a conversation ends.
    /// Talk heard while the microphone is open: for Tappy, or for someone else?
    /// None of these are in its instructions.
    static func room() async throws {
        let engine = Engine.shared; try await engine.wake()
        let last = "Email Sam about the workshop\nTappy: The draft is ready."
        let mine = ["make it shorter", "add that lunch is included", "change the subject to workshop plan", "no, I meant Sam Mehta", "open the second one", "what time is it in London", "scroll down a bit", "write a note that says buy milk", "read me the last email", "can you also copy in Neha", "make it sound friendlier", "it should say Thursday", "go to YouTube and play some jazz", "close this window", "how many people are coming", "search for flights to Delhi", "reply that I’ll be late", "turn it into bullet points", "delete the last sentence", "tell Priya the same thing"]
        let others = ["I told you she wasn’t going to like it", "are you hungry, should we order something", "yeah yeah I know, I’ll call you back later", "dad, dinner’s ready", "and that’s why the team lost the match last night", "sorry, I was on mute", "what did the doctor say to you", "she’s been working there for six years", "can you hold the baby for a second", "it’s so hot today", "good morning everyone, thanks for joining", "I love this song", "where did you put my keys", "no way, that’s hilarious", "let me think", "okay bye, love you", "is it raining outside, take an umbrella", "the train was packed this morning", "you should come over on Sunday", "um, what was I"]
        var wrong = [0, 0], times: [Double] = []
        for (set, words) in [mine, others].enumerated() { for heard in words {
            let began = Date(), yes = await engine.isForTappy(heard, after: last); times.append(Date().timeIntervalSince(began))
            if yes != (set == 0) { wrong[set] += 1; print("MISS \(set == 0 ? "ignored" : "acted on"): \(heard)") }
        } }
        print(String(format: "Room: requests heard %d/20, other talk ignored %d/20, %.2f s each, %.2f s at most", 20 - wrong[0], 20 - wrong[1], times.reduce(0, +) / Double(times.count), times.max()!))
        engine.stop(); exit(0)
    }

    /// The same sentences, spoken, with and without the dictionary. Then writing
    /// and filling in with those names, and the model stepping aside.
    static func dictionary(_ mac: TestMac) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let tappy = Operator.shared, memory = Memory.shared, engine = Engine.shared
        let said: [(String, String)] = [("Send the notes to Anaya Deshpande.", "Anaya Deshpande"), ("The Zerodha account is ready.", "Zerodha"), ("Alpha AI Research runs on Kubernetes.", "Alpha AI Research"), ("Ask Ravish about the Qwen model.", "Qwen"), ("Priya Nair works at Northwind Labs.", "Priya Nair")]
        let terms = ["Anaya Deshpande", "Zerodha", "Alpha AI Research", "Kubernetes", "Qwen"].map { Term(word: $0) }
        func hear(_ words: String) async throws -> String {
            tappy.voice.cancel(); tappy.voice.source = try speak(words, "Rishi"); var heard: String?
            try await tappy.voice.start(hints: memory.spelling.words) { heard = $0 }
            for _ in 0..<240 where heard == nil { await Hands.pause(50) }
            return heard ?? ""
        }
        var right = [0, 0]
        for (turn, list) in [[], terms].enumerated() {
            memory.store.terms = list; tappy.voice.spelling = turn == 0 ? nil : memory.spelling
            for (words, name) in said { let heard = try await hear(words), good = heard.contains(name); right[turn] += good ? 1 : 0; print("       \(turn == 0 ? "without" : "with   "): \(heard)") }
        }
        Checks.expect(right[1] >= right[0] && right[1] == said.count, "names are heard right: \(right[0]) of \(said.count) without the dictionary, \(right[1]) with it")
        tappy.voice.cancel(); tappy.voice.source = nil

        mac.reset(); mac.show("Notes"); tappy.forget(); mac.window.makeFirstResponder(TestMac.editor(mac)); await Hands.pause(300)
        let told = try? await tappy.perform("write a short paragraph about how alpha ai research uses kubernetes with anaya deshpande in charge")
        await Hands.pause(500); let note = mac.note
        Checks.expect(note.contains("Anaya") && note.contains("Alpha AI Research") && note.contains("Kubernetes"), "and written right: \(note.suffix(200)) (said: \(told ?? "nothing"))")

        let odd = Term(word: "Xhosa"); memory.store.terms = [odd]
        tappy.forget(); tappy.voice.reply = try speak("Kosher.", "Rishi"); tappy.teach(odd.id)
        for _ in 0..<200 where tappy.teaching != nil { await Hands.pause(50) }
        print("       taught: \(tappy.taught)"); Checks.expect(tappy.teaching == nil && !tappy.taught.isEmpty, "a word can be taught by saying it")
        tappy.learn("Closer talk", for: odd.id); Checks.expect(memory.spelling.fix("speak closer talk now") == "speak Xhosa now", "and is put right from then on")

        engine.makeRoom(busy: true); Checks.expect(engine.phase == .ready, "short of memory in the middle of a job: it stays")
        engine.makeRoom(busy: false); Checks.expect(engine.phase == .asleep, "short of memory at rest: the model is let go")
        let began = Date(); let again = (try? await tappy.perform("how do you spell the word necessary")) ?? ""
        Checks.expect(engine.phase == .ready && !again.isEmpty, String(format: "and it wakes by itself for the next request (%.1f s): \(again.prefix(60))", Date().timeIntervalSince(began)))
        tappy.stop(); Checks.end("Dictionary")
    }

    static func conversation(_ mac: TestMac) async throws {
        defer { Conversation.testWindow = nil }
        defer { try? FileManager.default.removeItem(at: folder) }
        let tappy = Operator.shared, talk = tappy.talk, engine = Engine.shared
        func until(_ seconds: Double, _ done: () -> Bool) async -> Bool { for _ in 0..<Int(seconds * 20) { if done() { return true }; await Hands.pause(50) }; return done() }
        func ready(_ app: String) async { tappy.stop(); mac.reset(); mac.show(app); tappy.forget(); await Hands.pause(300); if app == "Notes" { mac.window.makeFirstResponder(TestMac.editor(mac)) } }
        /// Says one thing with the name, then something without it.
        func say(_ first: String, then next: String, gap: Int = 3500) async throws {
            tappy.voice.cancel(); tappy.voice.source = try speak(first); let after = try speak("[[slnc \(gap)]] " + next); tappy.standBy()
            _ = await until(12) { tappy.request != "" && tappy.busy || !talk.turns.isEmpty }
            tappy.voice.source = after
            let began = Date(); tappy.voice.trace = { print(String(format: "       %5.1f s heard: \($0.suffix(60))", Date().timeIntervalSince(began))) }
        }

        let half = CommandLine.arguments.firstIndex(of: "--half").map { CommandLine.arguments[$0 + 1] }
        if half == nil || half == "flow" {
        // Words about the conversation itself.
        for words in ["new conversation", "Start a new chat.", "start over", "clear the conversation"] where !Conversation.wantsNew(words) { Checks.expect(false, "“\(words)” starts afresh") }
        for words in ["continue our last conversation", "Pick up where we left off", "go back to the previous chat"] where !Conversation.wantsBack(words) { Checks.expect(false, "“\(words)” goes back") }
        for words in ["thanks", "Okay, thank you.", "that's all", "no thanks", "great, thanks Tappy"] where !Conversation.isGoodbye(words) { Checks.expect(false, "“\(words)” ends it") }
        for words in ["open a new chat with Priya", "thank Priya for the gift", "no, open Mail", "start over from the top of the page", "ok open notes", "next"] {
            Checks.expect(!Conversation.wantsNew(words) && !Conversation.isGoodbye(words) && !Conversation.wantsBack(words), "“\(words)” is still a request")
        }

        await ready("Desktop"); try await say("Hey Tappy, open the calendar.", then: "Open notes.")
        Checks.expect(await until(25) { mac.app == "Notes" }, "a follow-up needs no name (\(mac.app), following \(tappy.followingUp), listening \(tappy.voice.listening), heard \(tappy.voice.words.debugDescription), mode \(tappy.mode))")
        Checks.expect(await until(5) { talk.turns.count == 2 }, "both are one conversation (\(talk.turns.count) turns)")

        await ready("Desktop"); try await say("Hey Tappy, open the calendar.", then: "Did you feed the dog this morning? [[slnc 6000]] Open notes.")
        let ignored = tappy.ignored
        Checks.expect(await until(20) { tappy.ignored > ignored } && mac.app == "Calendar", "talk for someone else is left alone (\(mac.app))")
        Checks.expect(await until(25) { mac.app == "Notes" && talk.turns.count == 2 }, "and the next request still works without the name (\(mac.app), \(talk.turns.count) turns)")

        Conversation.testWindow = 10
        await ready("Desktop"); try await say("Hey Tappy, open the calendar.", then: "Thank you.")
        _ = await until(15) { tappy.followingUp }
        Checks.expect(await until(12) { !tappy.followingUp } && talk.turns.count == 1, "“thank you” closes it and isn’t a request")

        await ready("Desktop"); try await say("Hey Tappy, open the calendar.", then: "[[slnc 100]]")
        _ = await until(15) { tappy.followingUp && tappy.voice.listening }; let opened = Date()
        _ = await until(20) { !tappy.followingUp }; let open = Date().timeIntervalSince(opened)
        Checks.expect(open > 8.5 && open < 13, String(format: "silence closes it (after %.1f s)", open))
        Checks.expect(await until(4) { tappy.voice.standby }, "then it waits for “Hey Tappy” again")
        tappy.stop()

        }
        if half == nil || half == "ask" {
        let ask = "Hey Tappy, message Sam that lunch is at one."
        /// Asks, and says the rest only once the question is up.
        func question(then next: String) async throws {
            let after = try speak("[[slnc 1500]] " + next)
            await ready("Desktop"); tappy.voice.cancel(); tappy.voice.source = try speak(ask); tappy.voice.reply = after; tappy.standBy()
            Checks.expect(await until(35) { tappy.approval != nil }, "it asks first")
            tappy.voice.trace = { print("       heard: \($0.suffix(60))"); if $0.hasPrefix("Yes") || $0.hasSuffix(" Yes.") { late = true } }
        }
        var late = false
        try await question(then: "Yes.")
        Checks.expect(await until(30) { mac.sent.count == 1 }, "a plain “yes” sends it (\(mac.sent.count) sent, heard \(late))")
        Checks.expect(await until(15) { tappy.followingUp && tappy.voice.listening }, "and the conversation goes on")

        late = false
        try await question(then: "I think he said yes to her. [[slnc 24000]] Yes. [[slnc 12000]] Hey Tappy, no.")
        Checks.expect(await until(60) { late }, "the late yes is heard"); await Hands.pause(4000)
        Checks.expect(tappy.approval != nil && mac.sent.isEmpty, "a yes in other talk, or a late one, sends nothing (\(mac.sent.count) sent)")
        Checks.expect(await until(30) { tappy.approval == nil } && mac.sent.isEmpty, "“Hey Tappy, no” still answers it")

        try await question(then: "[[slnc 6000]] Open notes.")
        await Hands.pause(1000); tappy.decide(true)
        Checks.expect(await until(35) { mac.app == "Notes" }, "after a click on Send, just keep talking (\(mac.app))")
        tappy.stop()
        }
        if half == nil || half == "gap" {
        // The short wait was for the part above.
        Conversation.testWindow = nil
        await ready("Desktop"); try await say("Hey Tappy, open the calendar.", then: "Open notes.", gap: 70000)
        let paused = Date()
        let clip = tappy.voice.source.map { Double($0.length) / $0.processingFormat.sampleRate } ?? 0
        print(String(format: "       clip lasts %.0f s", clip))
        Checks.expect(await until(100) { mac.app == "Notes" }, String(format: "and after a gap of over a minute (%.0f s)", Date().timeIntervalSince(paused)))
        if mac.app != "Notes" { print("       mode \(tappy.mode), following up \(tappy.followingUp), listening \(tappy.voice.listening), ignored \(tappy.ignored), steps \(tappy.trail), log \(mac.log)") }
        tappy.stop()
        }
        if half == nil || half == "memory" {
        // Time, moved by hand.
        await ready("Notes"); var clock = Date(); talk.now = { clock }
        _ = tappy.keep("email Sam about the workshop", "The draft is ready."); clock += 9 * 60; talk.refresh()
        Checks.expect(talk.turns.count == 1, "still there after 9 quiet minutes")
        clock += 2 * 60; talk.refresh()
        Checks.expect(talk.turns.isEmpty && talk.forModel.isEmpty, "gone after 11")
        for i in 0..<12 { tappy.keep("request \(i)", "done"); clock += 110 }
        talk.refresh(); Checks.expect(talk.turns.isEmpty, "a long one ends at the first pause after 20 minutes")
        for i in 0..<30 { tappy.keep("request number \(i) with some more words in it", String(repeating: "a long answer ", count: 60)); clock += 5 }
        Checks.expect(talk.forModel.count < 2600, "a long talk stays short for the model (\(talk.forModel.count) letters)")
        talk.now = { Date() }

        // The engine's own cache.
        await ready("Mail"); await Hands.pause(1500)
        let answer = (try? await tappy.perform("how much is the new fee")) ?? ""; tappy.keep("how much is the new fee", answer)
        let before = await engine.cacheStats(), count = engine.cleared
        talk.reset(); _ = await until(15) { engine.cleared > count }; await Hands.pause(2500)
        let after = await engine.cacheStats()
        func size(_ stats: [String: Any]) -> Int { (stats["resident_bytes"] as? Int ?? -1) / 1_000_000 }
        print("       cache \(size(before)) MB, then \(size(after)) MB")
        Checks.expect(before["disk_files"] == nil && before["disk_bytes"] == nil || (before["disk_bytes"] as? Int) == 0, "nothing is cached on disk")
        Checks.expect(engine.cleared == count + 1, "the engine’s cache is cleared with it")
        let began = Date(); _ = try? await tappy.perform("how much is the new fee"); print(String(format: "       first answer after a reset: %.1f s", Date().timeIntervalSince(began)))

        // Going back.
        let old = UUID()
        Memory.shared.store.history = [Entry(date: Date().addingTimeInterval(-4000), request: "who is the workshop for", result: "It’s for new teachers.", chat: old), Entry(date: Date().addingTimeInterval(-4100), request: "email Sam about the workshop", result: "The draft is ready.", chat: old)]
        tappy.forget(); tappy.continueLast()
        Checks.expect(talk.turns.map(\.request) == ["email Sam about the workshop", "who is the workshop for"] && talk.id == old, "goes back to the last conversation, in order")
        mac.show("Desktop"); let known = (try? await tappy.perform("who did you say it was for")) ?? ""
        Checks.expect(known.lowercased().contains("teacher"), "and knows what was said: \(known)")
        tappy.forget(); let blank = (try? await tappy.perform("who did you say it was for")) ?? ""
        Checks.expect(!blank.lowercased().contains("teacher"), "a new conversation doesn’t: \(blank.prefix(90))")
        // Locking the Mac.
        tappy.preview(.idle, nil); tappy.keep("open notes", "Notes is open."); tappy.mayWait = false
        Checks.expect(talk.turns.isEmpty, "locking the Mac ends it"); tappy.mayWait = true
        }
        tappy.stop(); Checks.end("Conversation")
    }
}
