import AppKit
import AVFoundation
import Speech
import SwiftUI

/// Twenty phrases in the user's own voice, saved on this Mac, to compare
/// recognizers on. Open with `--voice-test`. The microphone is open only while
/// the page says “Speak now”, and nothing that's said is carried out.
struct Phrase: Codable {
    enum Kind: String, Codable { case order, write, names, pause, open, room }
    let id: Int, kind: Kind, text: String
    /// Said the second time, to see if it comes out the same.
    var again: Int? = nil
    var file: String { String(format: "%02d.wav", id) }

    static let all: [Phrase] = {
        let first: [(Kind, String)] = [
            (.order, "Hey Tappy, open Notes"), (.order, "Hey Tappy, play my liked songs"), (.order, "Hey Tappy, what time is it"), (.order, "Hey Tappy, scroll down"), (.order, "Hey Tappy, open YouTube in Chrome"),
            (.write, "Hey Tappy, write here, build the full site"), (.write, "Hey Tappy, write a note about the meeting on Monday"), (.write, "Hey Tappy, type I will be there in ten minutes"), (.write, "Hey Tappy, write here, can you check the last answer again"), (.write, "Hey Tappy, draft a reply saying I agree"),
            (.names, "Hey Tappy, tell Priya on WhatsApp I'm on my way"), (.names, "Hey Tappy, email Sam that the draft is ready"), (.names, "Hey Tappy, ask ChatGPT to plan a weekend in Goa"), (.names, "Hey Tappy, open OneNote and then open Zoho Mail"),
            (.pause, "Hey Tappy … open the calendar"), (.pause, "Hey Tappy, send a message to Priya … saying dinner is at eight"), (.pause, "Hey Tappy, open Notes and write … call the plumber tomorrow"),
            (.open, "Now open the calendar"), (.open, "Make it shorter"), (.room, "Did you feed the cat this morning"),
        ]
        var list = first.enumerated().map { Phrase(id: $0.offset + 1, kind: $0.element.0, text: $0.element.1) }
        for place in [1, 6, 11, 13, 16] { let one = list[place - 1]; list.append(Phrase(id: list.count + 1, kind: one.kind, text: one.text, again: place)) }
        return list
    }()
}

@MainActor
final class VoiceTest: ObservableObject {
    enum Stage: Equatable { case start, speak, reading, heard(String), nothing, done, blocked }
    static let folder = Engine.folder.appendingPathComponent("voice-test"), clips = option("--clips").map { URL(fileURLWithPath: $0) } ?? folder.appendingPathComponent("clips")
    @Published var stage: Stage = .start
    @Published var place = 0
    @Published var level = 0.0
    @Published var saved = 0
    private var audio: AVAudioEngine?, samples: [Float] = [], task: Task<Void, Never>?
    private var voiceAt: Date?, room = -50.0
    var phrase: Phrase { Phrase.all[min(place, Phrase.all.count - 1)] }
    /// Played without a sound in place of the microphone, in checks.
    var pretend: ((Phrase) -> AVAudioFile?)?
    private var tapped: AVAudioNode?

    init() { count(); if saved > 0, saved < Phrase.all.count, let next = Phrase.all.firstIndex(where: { !FileManager.default.fileExists(atPath: Self.clips.appendingPathComponent($0.file).path) }) { place = next } }
    private func count() { saved = Phrase.all.filter { FileManager.default.fileExists(atPath: Self.clips.appendingPathComponent($0.file).path) }.count }

    func go() {
        task?.cancel()
        task = Task {
            guard pretend != nil || AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { stage = .blocked; return }
            try? await Parakeet.shared.prepare(download: false)
            while place < Phrase.all.count, !Task.isCancelled {
                guard await record() else { return }
                place += 1
            }
            if !Task.isCancelled { stage = .done }
        }
    }
    func pause() { task?.cancel(); task = nil; close(); stage = .start }
    /// Goes back to the one before and takes it again.
    func redo() { task?.cancel(); close(); if case .heard = stage {} else if stage != .done, place > 0, stage != .nothing { place -= 1 } else if stage == .done { place = Phrase.all.count - 1 }; go() }

    private func record() async -> Bool {
        let phrase = phrase
        samples = []; voiceAt = nil; room = -50; level = 0
        do {
            do { try open() } catch { close(); stage = .blocked; return false }
            stage = .speak
            let began = Date(), rest = phrase.kind == .pause ? 4.5 : 2.2
            while !Task.isCancelled {
                await Hands.pause(60)
                if let voiceAt { if Date().timeIntervalSince(voiceAt) > rest || Date().timeIntervalSince(began) > 25 { break } }
                else if Date().timeIntervalSince(began) > 12 { close(); stage = .nothing; return false }
            }
            close()
            if Task.isCancelled { return false }
        }
        stage = .reading
        do { try save(samples, phrase) } catch { stage = .blocked; return false }
        count()
        let heard = (try? await Parakeet.shared.read(samples)) ?? ""
        if Task.isCancelled { return false }
        stage = .heard(heard)
        await Hands.pause(1700)
        return !Task.isCancelled
    }

    private func open() throws {
        let engine = AVAudioEngine(); var node: AVAudioNode, player: AVAudioPlayerNode?
        if let pretend {
            let file = pretend(phrase), one = AVAudioPlayerNode(); engine.attach(one); player = one; node = one
            engine.connect(one, to: engine.mainMixerNode, format: file?.processingFormat ?? AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)); engine.mainMixerNode.outputVolume = 0
            if let file { one.scheduleFile(file, at: nil) }
        } else { node = engine.inputNode }
        let source = node.outputFormat(forBus: 0)
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
        guard source.sampleRate > 0, let one = AVAudioFormat(standardFormatWithSampleRate: source.sampleRate, channels: 1), let converter = AVAudioConverter(from: source.channelCount > 1 ? one : source, to: format) else { throw Problem("No microphone") }
        node.installTap(onBus: 0, bufferSize: 2048, format: source) { [weak self] buffer, _ in
            guard let piece = buffer.format.channelCount > 1 ? Voice.first(buffer) : buffer, let out = Voice.convert(piece, converter, format), let data = out.floatChannelData?[0] else { return }
            let fresh = Array(UnsafeBufferPointer(start: data, count: Int(out.frameLength))), loud = Voice.decibels(out)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.take(fresh, loud) } }
        }
        engine.prepare(); try engine.start(); audio = engine; tapped = node; player?.play()
    }
    private func take(_ fresh: [Float], _ loud: Double) {
        guard audio != nil else { return }
        samples += fresh
        let seconds = Double(fresh.count) / 16000
        room = loud < room ? room * 0.7 + max(loud, -75) * 0.3 : min(room + 1.5 * seconds, -30)
        if loud > max(room + 9, -58) { voiceAt = Date() }
        level = level * 0.55 + min(1, max(0, (loud + 52) / 40)) * 0.45
    }
    private func close() { tapped?.removeTap(onBus: 0); tapped = nil; audio?.stop(); audio = nil; level = 0 }

    private func save(_ samples: [Float], _ phrase: Phrase) throws {
        try FileManager.default.createDirectory(at: Self.clips, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = Self.clips.appendingPathComponent(phrase.file)
        try? FileManager.default.removeItem(at: url)
        guard !samples.isEmpty, let buffer = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!, frameCapacity: AVAudioFrameCount(samples.count)) else { throw Problem("Nothing was recorded") }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false])
        try file.write(from: buffer)
    }
    func deleteAll() { pause(); try? FileManager.default.removeItem(at: Self.clips); place = 0; count() }

    // MARK: The window

    private static var window: NSWindow?, closer: Any?
    static func open(_ app: NSApplication) {
        app.setActivationPolicy(.regular); NSApp.appearance = NSAppearance(named: .aqua)
        // The usual Tappy would answer to the phrases, so it rests meanwhile.
        for other in NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "") where other.processIdentifier != getpid() { other.terminate() }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 560), styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titleVisibility = .hidden; window.titlebarAppearsTransparent = true; window.backgroundColor = .white
        window.title = "Tappy voice test"; window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: VoiceTestView()); window.center(); window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true); self.window = window
        closer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            let back = Process(); back.executableURL = URL(fileURLWithPath: "/bin/sh"); back.arguments = ["-c", "sleep 1.5; /usr/bin/open -g /Applications/Tappy.app"]
            try? back.run(); exit(0)
        }
    }
}

/// Goes through the recordings: what Tappy's own way of listening makes of them,
/// what Parakeet reads in the whole clip, and what Tappy would do. Does nothing.
extension Checks {
    static func voiceTest(_ folder: URL, out: URL) async throws {
        let tappy = Operator.shared
        // Only the recordings are heard, never the room.
        tappy.mayWait = false
        try await Parakeet.shared.prepare(download: false); try await Engine.shared.wake(); await Whisper.shared.prepare()
        var rows: [[String: Any]] = []
        for phrase in Phrase.all {
            let url = folder.appendingPathComponent(phrase.file)
            guard let file = try? AVAudioFile(forReading: url), let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { continue }
            try file.read(into: buffer); file.framePosition = 0
            let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
            var row: [String: Any] = ["id": phrase.id, "kind": phrase.kind.rawValue, "said": phrase.text, "again": phrase.again ?? 0, "file": url.path, "seconds": Double(samples.count) / 16000]
            // The last moment with a voice in it.
            let step = 800, levels = stride(from: 0, to: max(1, samples.count - step), by: step).map { at in 20 * log10(max(3e-5, sqrt(samples[at..<min(samples.count, at + step)].reduce(Float(0)) { $0 + $1 * $1 } / Float(step)))) }
            let floor = levels.sorted()[levels.count / 5], voiced = levels.lastIndex { $0 > max(floor + 9, -58) } ?? 0, lastVoice = Double((voiced + 1) * step) / 16000
            let firstVoice = Double((levels.firstIndex { $0 > max(floor + 12, -52) } ?? 0) * step) / 16000
            row["room"] = Double(floor); row["voice"] = Double(levels.max() ?? -90)
            var began = Date(); row["parakeet"] = try await Parakeet.shared.read(samples); row["parakeetTook"] = Date().timeIntervalSince(began)
            // The same way the microphone goes.
            var woke = false, got: String?
            tappy.voice.source = file; tappy.voice.cancel(); tappy.voice.spelling = Memory.shared.spelling
            began = Date()
            if [.open, .room].contains(phrase.kind) { try await tappy.voice.start(hints: [], patience: 12) { got = $0 } }
            else { try await tappy.voice.wait(hints: [], woken: { woke = true; row["wokeAfter"] = Date().timeIntervalSince(began) - firstVoice; return true }, done: { got = $0 }) }
            while got == nil, Date().timeIntervalSince(began) < Double(samples.count) / 16000 + 9 { await Hands.pause(40) }
            row["woke"] = woke; row["heard"] = got ?? ""; row["wait"] = got == nil ? -1 : Date().timeIntervalSince(began) - lastVoice
            tappy.voice.cancel()
            row["does"] = await tappy.wouldDo(got ?? "", named: woke)
            rows.append(row); print("\(phrase.id) of \(Phrase.all.count)")
        }
        try JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys]).write(to: out)
        Engine.shared.stop(); exit(0)
    }
}

extension Checks {
    /// The page itself, with recordings played silently. Never the microphone.
    static func voicePage(_ from: URL) async throws {
        // Never near the real recordings: this check deletes what it saves.
        guard option("--clips") != nil, VoiceTest.clips.path != VoiceTest.folder.appendingPathComponent("clips").path else { throw Problem("Give a scratch folder with --clips") }
        let test = VoiceTest(); test.deleteAll()
        test.pretend = { $0.id == 16 ? nil : try? AVAudioFile(forReading: from.appendingPathComponent(String(format: "%02d.wav", $0.id))) }
        for (place, words) in [(0, "notes"), (14, "calendar")] {
            test.place = place; test.go(); var got: String?; let began = Date()
            while got == nil, Date().timeIntervalSince(began) < 20 { await Hands.pause(40); if case .heard(let text) = test.stage { got = text } }
            expect(got?.lowercased().contains(words) == true, "phrase \(place + 1) is heard to its end: “\(got ?? "nothing")”")
            let file = try AVAudioFile(forReading: VoiceTest.clips.appendingPathComponent(Phrase.all[place].file))
            expect(file.fileFormat.sampleRate == 16000 && file.length > 24000, "it’s saved, \(Double(file.length) / 16000) s"); test.pause()
        }
        expect(test.saved == 2, "two are saved")
        test.place = 15; test.go(); let began = Date()
        while test.stage != .nothing, Date().timeIntervalSince(began) < 16 { await Hands.pause(60) }
        expect(test.stage == .nothing && test.saved == 2, "silence saves nothing and offers another try")
        test.deleteAll(); expect(test.saved == 0 && !FileManager.default.fileExists(atPath: VoiceTest.clips.path), "deleting removes them all")
        if let pictures = option("--pictures") {
            for (name, stage, place) in [("start", VoiceTest.Stage.start, 0), ("speak", .speak, 15), ("heard", .heard("Hey Tappy, right here, build the full site."), 5), ("done", .done, 24)] {
                test.stage = stage; test.place = place; test.saved = place; test.level = 0.6
                try await shoot(VoiceTestView(test: test), CGSize(width: 760, height: 560), pictures + "/voice-\(name).png")
            }
        }
        end("Voice page")
    }
}

struct VoiceTestView: View {
    @StateObject var test = VoiceTest()
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) { Badge(size: 28); Text("Voice test").font(.system(size: 15, weight: .semibold)); Spacer(); Text("\(test.saved) of \(Phrase.all.count) saved").font(.system(size: 13)).foregroundStyle(Look.text2) }
            Spacer(minLength: 20)
            Text(title).font(.system(size: 15, weight: .medium)).foregroundStyle(test.stage == .speak ? Look.blue : Look.text2)
            Text(middle).font(.system(size: 32, weight: .semibold)).tracking(-0.6).fixedSize(horizontal: false, vertical: true).padding(.top, 8)
            Text(under).font(.system(size: 14)).foregroundStyle(Look.text2).fixedSize(horizontal: false, vertical: true).padding(.top, 10)
            Spacer(minLength: 20)
            HStack {
                if test.stage == .speak { Wave(level: test.level).frame(width: 150, height: 44).padding(.horizontal, 22).padding(.vertical, 12).tile(Look.blue, 34).accessibilityLabel("Listening") }
                Spacer()
            }.frame(height: 70)
            Spacer(minLength: 16)
            HStack(spacing: 10) {
                switch test.stage {
                case .start: Button(test.saved == 0 ? "Start" : "Go on") { test.go() }.buttonStyle(MainButton()).keyboardShortcut(.defaultAction)
                case .nothing: Button("Try again") { test.go() }.buttonStyle(MainButton()).keyboardShortcut(.defaultAction)
                case .done: Button("Close") { NSApp.keyWindow?.close() }.buttonStyle(MainButton()).keyboardShortcut(.defaultAction)
                case .blocked: Button("Try again") { test.go() }.buttonStyle(MainButton())
                default: Button("Pause") { test.pause() }.buttonStyle(MainButton()).keyboardShortcut(.cancelAction)
                }
                if test.saved > 0 { Button(redoTitle) { test.redo() }.buttonStyle(.plain).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Look.blue).padding(.horizontal, 12) }
                Spacer()
                if test.saved > 0, [.start, .done].contains(test.stage) { Button("Delete my recordings") { test.deleteAll() }.buttonStyle(.plain).font(.system(size: 13)).foregroundStyle(Look.text2) }
            }
        }
        .foregroundStyle(Look.ink).padding(.horizontal, 44).padding(.top, 40).padding(.bottom, 32).frame(width: 760, height: 560).background(Look.page)
    }
    private var redoTitle: String { if case .heard = test.stage { return "Say this one again" }; return "Say the last one again" }
    private var title: String {
        switch test.stage {
        case .start: "About 4 minutes"
        case .speak: "Speak now  ·  \(test.place + 1) of \(Phrase.all.count)"
        case .reading: "Saving"
        case .heard: "Heard"
        case .nothing: "Nothing was heard"
        case .done: "All done"
        case .blocked: "The microphone is off"
        }
    }
    private var middle: String {
        switch test.stage {
        case .start: test.saved == 0 ? "Say each phrase the way you normally would." : "Ready to go on."
        case .done: "Thank you. You can close this."
        case .blocked: "Turn on Tappy under Microphone in System Settings."
        case .heard(let words): "“\(words.isEmpty ? "nothing" : words)”"
        default: "“\(test.phrase.text)”"
        }
    }
    private var under: String {
        switch test.stage {
        case .start: "Nothing you say here is carried out. The microphone is on only while you see “Speak now”. The recordings stay on this Mac."
        case .speak where test.phrase.kind == .pause: "Stop for about two seconds at the dots, then go on."
        case .speak where test.phrase.kind == .room: "Say this as if to someone else in the room."
        case .speak where test.phrase.again != nil: "Once more, to see if it comes out the same."
        case .speak: "It moves on by itself when you stop."
        case .heard: "You said: “\(test.phrase.text)”"
        case .done: "Tell Claude you’re done, and it compares both on these recordings."
        default: " "
        }
    }
}

/// Whole recordings through each recognizer, as they are and with only the near
/// voice kept. Several folders at once.
extension Checks {
    static func whole(_ folders: [URL], out: URL) async throws {
        try await Parakeet.shared.prepare(download: false); await Whisper.shared.prepare()
        var rows: [[String: Any]] = []
        for folder in folders { for name in ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter({ $0.hasSuffix(".wav") }).sorted() {
            let file = try AVAudioFile(forReading: folder.appendingPathComponent(name)), buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
            try file.read(into: buffer); let raw = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
            let voice = Near.voice(Near.levels(Array(raw.prefix(16000 * 5)))) ?? -35, near = Near.only(raw, voice: voice)
            var row: [String: Any] = ["set": folder.lastPathComponent, "id": Int(name.dropLast(4)) ?? 0, "voice": voice]
            for (key, samples) in [("raw", raw), ("near", near)] where !samples.isEmpty {
                row["parakeet-\(key)"] = try await Parakeet.shared.read(samples)
                row["whisper-\(key)"] = await Whisper.shared.read(samples, hint: Whisper.hint(["Claude"]), within: 6) ?? ""
                row["apple-\(key)"] = (try? await apple(samples)) ?? ""
            }
            rows.append(row)
        } }
        try JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys]).write(to: out); exit(0)
    }
    static func apple(_ samples: [Float]) async throws -> String {
        let transcriber = try await Voice.makeTranscriber()
        let analyzer = SpeechAnalyzer(modules: [transcriber]), context = AnalysisContext()
        context.contextualStrings[.general] = ["Hey Tappy", "Tappy", "WhatsApp", "ChatGPT", "OneNote", "Zoho Mail", "Claude"]
        try? await analyzer.setContext(context)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { return "" }
        let from = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
        let buffer = AVAudioPCMBuffer(pcmFormat: from, frameCapacity: AVAudioFrameCount(samples.count))!; buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        guard let converter = AVAudioConverter(from: from, to: format), let ready = Voice.convert(buffer, converter, format) else { return "" }
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        let reading = Task { var all = ""; for try await result in transcriber.results where result.isFinal { all += String(result.text.characters) }; return all }
        try await analyzer.start(inputSequence: stream); continuation.yield(AnalyzerInput(buffer: ready)); continuation.finish()
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        return try await reading.value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
