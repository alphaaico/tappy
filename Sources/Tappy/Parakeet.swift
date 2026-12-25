import AVFoundation
import FluidAudio
import Speech

/// NVIDIA's Parakeet v2, a fast English recognizer that runs on this Mac's
/// Neural Engine. Apple's recognizer takes over for other languages and
/// whenever Parakeet isn't there.
actor Parakeet {
    static let shared = Parakeet()
    static let folder = Engine.folder.appendingPathComponent("models/parakeet-tdt-0.6b-v2")
    static var installed: Bool { AsrModels.modelsExist(at: folder, version: .v2) }
    static let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!

    private var manager: AsrManager?, layers = 2
    private var loading: Task<Void, Error>?
    /// One recording at a time, in order.
    private var queue: Task<Void, Never>?
    private(set) var runs = 0, busy = 0.0

    static var chosen: Bool { UserDefaults.standard.string(forKey: "ears") != "apple" }
    static func suits(_ locale: Locale) -> Bool { locale.language.languageCode?.identifier == "en" }

    /// Ready to use right now. Nobody waits for it: until then Apple listens.
    var ready: Bool { manager != nil }

    func prepare(download: Bool) async throws {
        if manager != nil { return }
        if let loading { return try await loading.value }
        guard download || Self.installed else { return }
        let task = Task {
            // Loading what's on disk never goes online.
            if !Self.installed { try await AsrModels.download(to: Self.folder, version: .v2) }
            let models = try await Task.detached { try AsrModels.loadLocal(from: Self.folder, version: .v2) }.value
            let fresh = AsrManager(config: .default)
            try await fresh.loadModels(models)
            layers = await fresh.decoderLayerCount
            manager = fresh
            // The first run is slow, so it shouldn't be someone's request.
            _ = try? await read([Float](repeating: 0, count: 16000))
        }
        loading = task
        defer { loading = nil }
        try await task.value
    }

    func read(_ samples: [Float]) async throws -> String {
        guard let manager else { throw Problem("Parakeet isn’t loaded") }
        let before = queue, layers = layers
        let job = Task { () -> Result<String, Error> in
            await before?.value
            // Very short pieces are refused, so they get some silence behind them.
            let padded = samples.count < 16000 ? samples + [Float](repeating: 0, count: 16000 - samples.count) : samples
            var state = TdtDecoderState.make(decoderLayers: layers)
            do { return .success(try await manager.transcribe(padded, decoderState: &state).text) } catch { return .failure(error) }
        }
        queue = Task { _ = await job.value }
        let began = Date(), result = await job.value
        runs += 1; busy += Date().timeIntervalSince(began)
        return try result.get()
    }
}

/// Turns Parakeet, which reads whole recordings, into something that follows
/// along: it reads the last few seconds again whenever more was said.
final class Follower: @unchecked Sendable {
    enum Mode { case waiting, request, dictation }
    private let lock = NSLock()
    private var _mode: Mode, _lastVoice = Date.distantPast, _behind = false
    var mode: Mode { get { lock.withLock { _mode } } set { lock.withLock { _mode = newValue } } }
    /// When a voice was last heard, and whether some of it is still unread.
    var lastVoice: Date { lock.withLock { _lastVoice } }
    var behind: Bool { lock.withLock { _behind } }

    private var _drop = false
    /// Forgets the sound so far.
    func drop() { lock.withLock { _drop = true } }

    init(_ mode: Mode) { _mode = mode }

    private static let rate = 16000
    private var _person: Double?
    /// How loud the user is, from when they said the name. Softer voices are
    /// someone else's. nil until it's known.
    var person: Double? { get { lock.withLock { _person } } set { lock.withLock { _person = newValue } } }
    /// Only the closest voice in this.
    private func near(_ samples: [Float]) -> [Float] {
        guard let voice = person ?? Near.voice(Near.levels(samples)) else { return samples }
        return Near.only(samples, voice: voice)
    }
    private func read(_ samples: [Float]) async throws -> String {
        let near = near(samples); return near.isEmpty ? "" : try await Parakeet.shared.read(near)
    }
    private var asked = 0
    /// While waiting for the name with others talking, a pause is when the
    /// closest voice stops, though the room goes on.
    private func paused() -> Bool {
        let levels = Near.levels(samples); guard let voice = Near.voice(levels), let last = levels.lastIndex(where: { $0 > voice - Near.range }) else { return false }
        let still = levels.count - last
        guard still > 10, last > asked + 15 else { return false }
        asked = last; return true
    }
    /// Names for Whisper to expect.
    var hint = ""
    private var tries = 0
    private var _whole: [Float] = []
    /// Everything said since the name, or since listening began.
    var whole: [Float] { lock.withLock { _whole } }
    private var samples: [Float] = [], unread = 0, quiet = 0, voiced = false, unreadVoice = false, room = -50.0

    /// Calls `heard` with the words so far, and whether they are final.
    func run(_ stream: AsyncStream<AnalyzerInput>, heard: @escaping (String, Bool) async -> Void) async throws {
        for await input in stream {
            guard !Task.isCancelled else { return }
            if lock.withLock({ defer { _drop = false }; if _drop { _whole = [] }; return _drop }) { restart(keeping: 0) }
            take(input.buffer)
            let mode = mode, seconds = Double(samples.count) / Double(Self.rate), still = Double(quiet) / Double(Self.rate)
            let ends = mode == .request ? 1.8 : 0.7, longest = mode == .waiting ? 6.0 : 14.0
            if !voiced {
                // Nothing said yet: only a moment is kept.
                if samples.count > Self.rate * 6 / 10 { samples.removeFirst(samples.count - Self.rate * 6 / 10) }
                unread = 0
            } else if still >= ends {
                await heard(await named(try await read(samples)), true); restart(keeping: 0)
            } else if seconds > longest {
                // Someone keeps talking. Cut where it's quietest.
                let cut = quietest(), tail = Array(samples[cut...])
                await heard(await named(try await read(Array(samples[..<cut]))), true)
                restart(keeping: 0); samples = tail; voiced = true; if self.mode == .waiting { lock.withLock { _whole = tail } }; unreadVoice = true; unread = tail.count
            } else if unreadVoice, unread > Self.rate * (mode == .waiting ? 50 : 35) / 100 || still > 0.16 {
                unread = 0; unreadVoice = false
                let text = try await read(samples)
                await heard(tries < 4 && (still > 0.16 || mode == .waiting && paused()) ? await named(text) : text, false)
                lock.withLock { _behind = unreadVoice }
            }
        }
        if voiced, !Task.isCancelled { await heard(try await read(samples), true) }
    }

    /// Parakeet writes the name in many ways, depending on the voice. When it
    /// may have been said, Whisper decides.
    private func named(_ text: String) async -> String {
        guard mode == .waiting, Wake.command(in: text) == nil else { return text }
        let near = near(samples)
        // With others talking, Parakeet may have written down only them.
        guard Wake.mayBe(text) || near.filter({ $0 == 0 }).count > near.count / 8 || near.count < samples.count * 6 / 10 && room > -60 else { return text }
        tries += 1
        guard let second = await Whisper.shared.read(near, hint: hint), Wake.command(in: second) != nil || Wake.isAlone(second) && Wake.saysName(second) else { return text }
        Log.trace("Whisper heard the name: \(second.prefix(60))")
        return second
    }

    private func take(_ buffer: AVAudioPCMBuffer) {
        guard let data = buffer.int16ChannelData?[0], buffer.frameLength > 0 else { return }
        let count = Int(buffer.frameLength), fresh = UnsafeBufferPointer(start: data, count: count).map { Float($0) / 32768 }
        let level = Double(20 * log10(max(3e-5, sqrt(fresh.reduce(Float(0)) { $0 + $1 * $1 } / Float(count)))))
        samples += fresh; unread += count
        room = level < room ? room * 0.7 + max(level, -75) * 0.3 : min(room + 1.5 * Double(count) / Double(Self.rate), -30)
        if level > max(room + 9, -58, (person ?? -200) - Near.range) {
            quiet = 0; voiced = true; unreadVoice = true
            lock.withLock { _lastVoice = Date(); _behind = true; _whole = _whole.isEmpty ? samples : _whole + fresh }
        } else { quiet += count; lock.withLock { if !_whole.isEmpty { _whole += fresh } } }
    }
    private func restart(keeping: Int) { samples = Array(samples.suffix(keeping)); unread = 0; quiet = 0; voiced = false; unreadVoice = false; tries = 0; asked = 0; lock.withLock { _behind = false; if _mode != .request { _whole = [] } } }
    private func quietest() -> Int {
        let step = Self.rate / 10, from = max(step, samples.count - Self.rate * 4)
        var best = samples.count - step, least = Float.infinity
        for start in stride(from: from, to: samples.count - step, by: step / 2) {
            let sum = samples[start..<start + step].reduce(Float(0)) { $0 + $1 * $1 }
            if sum < least { least = sum; best = start + step / 2 }
        }
        return best
    }
}
