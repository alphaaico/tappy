import Foundation

/// OpenAI's Whisper, as a second pair of ears for “Hey Tappy”. Parakeet writes
/// the name in many ways, depending on the voice. When it may have been said,
/// Whisper decides. The request itself stays with Parakeet: in a test with a
/// real voice, reading it again with Whisper made as many mistakes as it fixed.
actor Whisper {
    static let shared = Whisper()
    static let repo = "mlx-community/whisper-large-v3-turbo-asr-fp16", bytes: Int64 = 1_620_000_000
    static let folder = Engine.folder.appendingPathComponent("models/whisper-large-v3-turbo")
    static var installed: Bool {
        let size = (try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent("model.safetensors").path))?[.size] as? Int64 ?? 0
        return size > 1_500_000_000 && FileManager.default.fileExists(atPath: folder.appendingPathComponent("tokenizer.json").path)
    }
    static var on: Bool { UserDefaults.standard.object(forKey: "secondEars") as? Bool ?? true }

    /// Names to expect. Never “Hey Tappy” itself: given that, it hears it
    /// where nobody said it.
    static func hint(_ names: [String]) -> String {
        let usual = ["Tappy", "WhatsApp", "ChatGPT", "OneNote", "Zoho Mail"]
        return (usual + names.filter { !usual.contains($0) }.prefix(20)).joined(separator: ", ") + "."
    }

    private var process: Process?, input: FileHandle?, output: FileHandle?
    private var loading: Task<Bool, Never>?, queue: Task<Void, Never>?
    private let line = DispatchQueue(label: "whisper", qos: .userInitiated)
    private(set) var runs = 0, busy = 0.0
    var ready: Bool { input != nil && process?.isRunning == true }

    @discardableResult
    func prepare() async -> Bool {
        if ready { return true }
        if let loading { return await loading.value }
        let python = Engine.folder.appendingPathComponent("engine/bin/python")
        guard Self.on, Self.installed, FileManager.default.isExecutableFile(atPath: python.path) else { return false }
        let task = Task { () -> Bool in
            stop()
            let process = Process(), into = Pipe(), out = Pipe()
            process.executableURL = python
            process.arguments = [Resources.url("listen.py").path, Self.folder.path]
            process.environment = ProcessInfo.processInfo.environment.merging(["HF_HUB_OFFLINE": "1", "PYTHONDONTWRITEBYTECODE": "1"]) { $1 }
            process.standardInput = into; process.standardOutput = out; process.standardError = FileHandle.nullDevice
            // Writing to a helper that has died must not take Tappy with it.
            _ = fcntl(into.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            do { try process.run() } catch { Log.write("Whisper: \(error.localizedDescription)"); return false }
            self.process = process
            guard let answer = await next(out.fileHandleForReading), answer["ready"] as? Bool == true, self.process === process else { process.terminate(); Log.write("Whisper didn’t start"); return false }
            input = into.fileHandleForWriting; output = out.fileHandleForReading
            return true
        }
        loading = task
        defer { loading = nil }
        return await task.value
    }
    func stop() { process?.terminate(); process = nil; input = nil; output = nil }

    /// One reply, or nil when the helper is gone.
    private func next(_ from: FileHandle) async -> [String: Any]? {
        await withCheckedContinuation { (done: CheckedContinuation<Data, Never>) in
            line.async {
                var got = Data()
                while got.last != 10 { let more = from.availableData; if more.isEmpty { break }; got += more }
                done.resume(returning: got)
            }
        }.isolatedJSON
    }

    /// nil when it isn't there or takes too long. Then Parakeet's words stand.
    func read(_ samples: [Float], hint: String, within limit: Double = 2.5) async -> String? {
        guard ready, samples.count > 3200, samples.count < 16000 * 29 else { return nil }
        let before = queue
        let job = Task { () -> String? in
            await before?.value
            guard let input, let output, let head = try? JSONSerialization.data(withJSONObject: ["samples": samples.count, "hint": hint]) else { return nil }
            let began = Date(), body = samples.withUnsafeBufferPointer { Data(buffer: $0) }
            let sent = await withCheckedContinuation { done in line.async { done.resume(returning: (try? input.write(contentsOf: head + Data([10]) + body)) != nil) } }
            guard sent, let answer = await next(output) else { stop(); return nil }
            runs += 1; busy += Date().timeIntervalSince(began)
            return answer["text"] as? String
        }
        queue = Task { _ = await job.value }
        return await withCheckedContinuation { done in
            let once = Once()
            Task { let text = await job.value; if once.take() { done.resume(returning: text) } }
            Task { try? await Task.sleep(for: .seconds(limit)); if once.take() { done.resume(returning: nil) } }
        }
    }

}
private final class Once: @unchecked Sendable {
    private let lock = NSLock(); private var taken = false
    func take() -> Bool { lock.withLock { defer { taken = true }; return !taken } }
}
private extension Data { var isolatedJSON: [String: Any]? { try? JSONSerialization.jsonObject(with: self) as? [String: Any] } }

/// What still has to load after Tappy is opened. Until then the bar says so.
@MainActor
final class Startup: ObservableObject {
    enum Part: String, CaseIterable { case ears, whisper, model }
    static let shared = Startup()
    @Published private(set) var active = false
    private var left = Set<Part>(), took: [String] = [], began = Date()

    func begin(_ parts: Set<Part>) {
        guard !parts.isEmpty else { return }
        began = Date(); left = parts; took = []; active = true
        // Something that hangs must not leave the bar saying so for ever.
        Task { try? await Task.sleep(for: .seconds(60)); if active { Log.write("still not loaded after a minute: \(left.map(\.rawValue).sorted())"); active = false } }
    }
    func finish(_ part: Part) {
        guard left.remove(part) != nil else { return }
        took.append(String(format: "\(part.rawValue) %.1f", Date().timeIntervalSince(began)))
        if left.isEmpty { active = false; Log.write("ready, in seconds: " + took.joined(separator: ", ")) }
    }
    /// For pictures.
    func pretend(_ on: Bool) { active = on }
}
