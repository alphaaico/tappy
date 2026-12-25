import Foundation
import Darwin

/// The one model Tappy uses. evals/exam.py is how it was chosen.
struct LocalModel {
    let id: String, repo: String, name: String, revision: String
    let bytes: Int64
    /// “-model bigger” or “-model holo” tries a larger one in checks.
    static let chosen = ["bigger": bigger, "holo": holo][UserDefaults.standard.string(forKey: "model") ?? ""] ?? usual
    /// Made with mlx_vlm.convert, as nobody offers it ready-made.
    static let holo = LocalModel(id: "Holo-3.1-9B-MLX-4bit", repo: "Hcompany/Holo-3.1-9B", name: "Holo 3.1 9B", revision: "bcd6a36af9f100f57cba28e2bf6481ac3feedf33", bytes: 5_970_000_000)
    static let bigger = LocalModel(id: "Qwen3.5-9B-MLX-4bit", repo: "mlx-community/Qwen3.5-9B-MLX-4bit", name: "Qwen3.5 9B", revision: "main", bytes: 5_970_000_000)
    static let usual = LocalModel(id: "Qwen3.5-4B-MLX-4bit", repo: "mlx-community/Qwen3.5-4B-MLX-4bit", name: "Qwen3.5 4B",
                                   revision: "32f3e8ecf65426fc3306969496342d504bfa13f3", bytes: 3_050_000_000)
}

/// Installs, starts and talks to the model that runs on this Mac.
@MainActor
final class Engine: ObservableObject {
    enum Phase: Equatable {
        case missing, installing(String, Double?), asleep, starting, ready, failed(String)
    }
    static let shared = Engine()
    nonisolated static let folder = URL.applicationSupportDirectory.appendingPathComponent("Tappy")

    @Published private(set) var phase: Phase = .asleep
    @Published private(set) var lastSeconds: Double?
    private var process: Process?
    private var lifeline: Pipe?
    private var port = 0
    private let token = UUID().uuidString
    private var starting: Task<Void, Error>?
    private var idle: Task<Void, Never>?
    private var installer: Process?
    private var revived = Date.distantPast

    let model = LocalModel.chosen
    private var python: URL { Self.folder.appendingPathComponent("engine/bin/python") }
    private func path(_ model: LocalModel) -> URL { Self.folder.appendingPathComponent("models/\(model.id)") }
    func installed(_ model: LocalModel) -> Bool {
        let folder = path(model)
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent("config.json").path),
              let index = try? JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("model.safetensors.index.json"))) as? [String: Any],
              let map = index["weight_map"] as? [String: String] else { return false }
        return Set(map.values).allSatisfy { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) }
    }
    private var hasPython: Bool { FileManager.default.isExecutableFile(atPath: python.path) }

    func refresh() {
        guard process == nil, installer == nil, starting == nil else { return }
        phase = hasPython && installed(model) ? .asleep : .missing
    }

    // MARK: Setup

    func install() {
        guard installer == nil else { return }
        let model = model
        Task {
            do {
                try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
                if !hasPython {
                    phase = .installing("Getting the engine ready", nil)
                    let uv = Resources.url("uv").path
                    try await run(uv, ["venv", "--python", "3.12", Self.folder.appendingPathComponent("engine").path])
                    try await run(uv, ["pip", "install", "--python", python.path, "-r", Resources.url("requirements.txt").path])
                }
                if !installed(model) {
                    phase = .installing("Downloading \(model.name)", 0)
                    let folder = path(model)
                    let progress = Task { [weak self] in
                        while !Task.isCancelled {
                            let done = await Task.detached { Self.size(folder) }.value
                            guard !Task.isCancelled else { return }
                            self?.phase = .installing("Downloading \(model.name)", min(0.99, Double(done) / Double(model.bytes)))
                            try? await Task.sleep(for: .seconds(1))
                        }
                    }
                    defer { progress.cancel() }
                    try await run(Self.folder.appendingPathComponent("engine/bin/hf").path,
                                  ["download", model.repo, "--revision", model.revision, "--local-dir", folder.path])
                }
                if Whisper.on, !Whisper.installed {
                    // Tappy works without it, so a failed download here ends nothing.
                    phase = .installing("Downloading Whisper", 0)
                    let progress = Task { [weak self] in
                        while !Task.isCancelled {
                            let done = await Task.detached { Self.size(Whisper.folder) }.value
                            guard !Task.isCancelled else { return }
                            self?.phase = .installing("Downloading Whisper", min(0.99, Double(done) / Double(Whisper.bytes)))
                            try? await Task.sleep(for: .seconds(1))
                        }
                    }
                    do { try await run(Self.folder.appendingPathComponent("engine/bin/hf").path, ["download", Whisper.repo, "--local-dir", Whisper.folder.path]) } catch { Log.write("Whisper: \(error.localizedDescription)") }
                    progress.cancel()
                }
                phase = .asleep
                Task { await Whisper.shared.prepare() }
                try await wake()
            } catch {
                phase = .failed("Setup didn’t finish. Check your connection and try again.")
                Log.write("setup: \(error.localizedDescription)")
            }
        }
    }

    private func run(_ tool: String, _ arguments: [String]) async throws {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(["HF_HUB_DISABLE_TELEMETRY": "1"]) { $1 }
        process.standardOutput = output; process.standardError = output
        installer = process
        defer { installer = nil }
        try process.run()
        let tail = await Task.detached { String(decoding: (try? output.fileHandleForReading.readToEnd()) ?? Data(), as: UTF8.self).suffix(600) }.value
        process.waitUntilExit()
        if process.terminationStatus != 0 { throw Problem(String(tail)) }
    }

    nonisolated private static func size(_ folder: URL) -> Int64 {
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.totalFileAllocatedSizeKey])
        var total: Int64 = 0
        while let file = files?.nextObject() as? URL {
            total += Int64((try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    // MARK: Running

    func wake() async throws {
        rest()
        if phase == .ready, process?.isRunning == true { return }
        if let starting { return try await starting.value }
        let task = Task { try await start() }
        starting = task
        defer { starting = nil }
        do { try await task.value } catch {
            stop()
            phase = .failed("The local model couldn’t start."); Startup.shared.finish(.model)
            throw error
        }
    }

    private func start() async throws {
        guard hasPython, installed(model) else { phase = .missing; throw Problem("The model isn’t set up yet. Open Tappy to finish.") }
        stop()
        phase = .starting
        port = Self.freePort()
        let process = Process(), pipe = Pipe()
        process.executableURL = python
        // Only this Mac can reach the server, and only with this launch's token.
        process.arguments = [Resources.url("serve.py").path, "--host", "127.0.0.1", "--port", "\(port)", "--model", path(model).path, "--log-level", "WARNING"]
        // Prompts hold what was on the screen, so the cache stays in memory only.
        process.environment = ProcessInfo.processInfo.environment.merging([
            "APC_ENABLED": "1", "APC_DISK_ENABLED": "0", "HF_HUB_OFFLINE": "1", "MLX_VLM_SERVER_API_KEY": token, "PYTHONDONTWRITEBYTECODE": "1",
        ]) { $1 }
        process.standardInput = pipe
        process.standardOutput = FileHandle.nullDevice
        let log = Self.folder.appendingPathComponent("engine.log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        process.standardError = try? FileHandle(forWritingTo: log)
        // If the engine stops by itself it comes back, but not in a loop.
        process.terminationHandler = { [weak self] ended in
            Task { @MainActor in
                guard let self, self.process === ended, self.phase == .ready else { return }
                self.stop()
                guard Date().timeIntervalSince(self.revived) > 60 else { return }
                self.revived = Date(); try? await self.wake()
            }
        }
        try process.run()
        self.process = process; lifeline = pipe
        let end = Date().addingTimeInterval(90)
        while Date() < end {
            guard process.isRunning else { throw Problem("the engine stopped") }
            if let (data, _) = try? await URLSession.shared.data(for: request("/health", timeout: 3)),
               let health = try? JSONSerialization.jsonObject(with: data) as? [String: Any], health["model_ready"] as? Bool == true {
                phase = .ready
                // Reads the instructions once now, so the first request is quick.
                Task { await warm(); Startup.shared.finish(.model) }
                return
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw Problem("the engine took too long")
    }

    func stop() {
        idle?.cancel()
        try? lifeline?.fileHandleForWriting.close()
        process?.terminate()
        process = nil; lifeline = nil
        if case .missing = phase {} else { phase = .asleep }
    }

    /// When the Mac runs short of memory, the model steps aside until it's needed.
    private var pressure: DispatchSourceMemoryPressure?
    func watchMemory(busy: @escaping () -> Bool) {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.makeRoom(busy: busy()) } }
        source.resume(); pressure = source
    }
    func makeRoom(busy: Bool) {
        guard phase == .ready, !busy else { return }
        Log.write("the Mac is short of memory, so the model was unloaded")
        stop(); Task { await Whisper.shared.stop() }
    }

    /// Stays loaded unless the user chose to give the memory back after a while.
    private func rest() {
        idle?.cancel()
        let minutes = UserDefaults.standard.object(forKey: "restMinutes") as? Int ?? 0
        guard minutes > 0 else { return }
        idle = Task { [weak self] in
            try? await Task.sleep(for: .seconds(minutes * 60))
            if !Task.isCancelled { self?.stop(); await Whisper.shared.stop() }
        }
    }

    private func request(_ route: String, timeout: Double) -> URLRequest {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(route)")!, timeoutInterval: timeout)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return request
    }

    /// Drops everything the engine kept from earlier prompts, screens included,
    /// then reads the instructions again so the next request is still quick.
    func clearCache() async {
        guard phase == .ready else { return }
        var request = request("/v1/cache/reset", timeout: 10)
        request.httpMethod = "POST"
        guard let (_, response) = try? await URLSession.shared.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200 else { Log.write("the cache wasn’t cleared"); return }
        cleared += 1
        await warm()
    }
    private(set) var cleared = 0
    func cacheStats() async -> [String: Any] {
        guard let (data, _) = try? await URLSession.shared.data(for: request("/v1/cache/stats", timeout: 10)) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
    private func warm() async { let kept = lastSeconds; defer { lastSeconds = kept }; _ = try? await decide(user: "REQUEST\nhello\n\nDONE SO FAR\nNothing yet.\n\nChoose the next action for this request.", image: nil, maxTokens: 24) }

    /// Whether something overheard was said to Tappy or to someone else.
    func isForTappy(_ heard: String, after last: String) async -> Bool {
        // When in doubt, stay out of it. Saying the name always works.
        guard phase == .ready else { return Conversation.looksLikeRequest(heard) }
        var request = request("/v1/chat/completions", timeout: 8)
        request.httpMethod = "POST"
        let body: [String: Any] = ["model": path(model).path, "temperature": 0, "max_tokens": 3, "enable_thinking": false, "stream": false,
                                   "messages": [["role": "system", "content": Resources.text("overheard.md")], ["role": "user", "content": "LAST REQUEST\n\(last.isEmpty ? "none" : last)\n\nHEARD\n\(heard.prefix(400))"]]]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, _) = try? await URLSession.shared.data(for: request), let reply = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = ((reply["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])?["content"] as? String else { return Conversation.looksLikeRequest(heard) }
        return text.lowercased().contains("yes")
    }

    /// Whether someone who paused has said all they wanted to. nil if the model
    /// can't say right now.
    func isFinished(_ heard: String, after last: String) async -> Bool? {
        guard phase == .ready, let text = await short("finished.md", "LAST\n\(last.isEmpty ? "none" : last)\n\nHEARD\n\(heard.suffix(700))", tokens: 3, timeout: 4) else { return nil }
        return !text.lowercased().contains("no")
    }
    /// The separate jobs in one request, in order.
    func jobs(in request: String, after last: String, done: String = "", ahead: Bool = false) async -> [String] {
        let format: [String: Any] = ["type": "json_schema", "json_schema": ["name": "jobs", "schema": ["type": "object", "properties": ["jobs": ["type": "array", "minItems": 1, "maxItems": 8, "items": ["type": "string", "maxLength": 600]]], "required": ["jobs"], "additionalProperties": false]]]
        let user = (last.isEmpty ? "" : "EARLIER\n\(last)\n\n") + (done.isEmpty ? "" : "ALREADY DONE\n\(done)\n\n") + "REQUEST\n\(request)"
        let ask = { [weak self] in await self?.short("plan.md", user, tokens: 700, timeout: 20, format: format) }
        let question = "plan" + Memory.plainName(user)
        if ahead { think(ahead: question, ask); return [] }
        var text = await thought(question)
        if text == nil { text = await ask() }
        guard let text, let reply = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return [request] }
        let jobs = (reply["jobs"] as? [String] ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return jobs.isEmpty ? [request] : jobs
    }
    func write(_ question: String) async -> String? {
        await short("write.md", question, tokens: 900, timeout: 45).map(Reply.tidy)
    }
    func change(_ text: String, _ words: String) async -> String? {
        await short("edit.md", "TEXT\n\(text)\n\nCHANGE\n\(words)\n\nWrite the changed text.", tokens: min(2400, 300 + text.count / 2), timeout: 45).map(Reply.tidy)
    }
    /// Looks at one button up close. nil when it can't tell.
    func shows(_ button: String, _ thing: String) async -> (is: Bool, what: String)? {
        rest()
        let schema: [String: Any] = ["type": "object", "properties": ["shows": ["type": "string", "maxLength": 60], "match": ["type": "string", "enum": ["yes", "no"]]], "required": ["shows", "match"], "additionalProperties": false]
        var request = request("/v1/chat/completions", timeout: 15)
        let body: [String: Any] = ["model": path(model).path, "temperature": 0, "max_tokens": 60, "enable_thinking": false, "stream": false,
            "messages": [["role": "user", "content": [["type": "image_url", "image_url": ["url": button]], ["type": "text", "text": "This is one button from an app, enlarged. In \"shows\", say in a few words what its picture is. In \"match\", say whether someone would call it a “\(thing)” icon."]] as [Any]]],
            "response_format": ["type": "json_schema", "json_schema": ["name": "button", "schema": schema]]]
        request.httpMethod = "POST"; request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, _) = try? await URLSession.shared.data(for: request), let reply = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = ((reply["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])?["content"] as? String,
              let answer = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return nil }
        return (answer["match"] as? String == "yes", answer["shows"] as? String ?? "")
    }
    func jot(_ found: String, _ asked: String) async -> String? {
        await short("jot.md", "FOUND\n\(found.prefix(800))\n\nASKED\n\(asked)\n\nWrite the text.", tokens: 300, timeout: 20).map(Reply.tidy)
    }
    func decideAhead(user: String, hasControls: Bool) {
        think(ahead: user) { [weak self] in try? await self?.decide(user: user, image: nil, hasControls: hasControls, known: false) }
    }
    /// Thinking done while waiting for the silence to end, kept by its question.
    private var ahead: (question: String, answer: Task<String?, Never>)?
    func think(ahead question: String, _ work: @escaping () async -> String?) {
        guard ahead?.question != question else { return }
        ahead?.answer.cancel(); ahead = (question, Task { await work() })
    }
    func forgetAhead() { ahead?.answer.cancel(); ahead = nil }
    private func thought(_ question: String) async -> String? {
        guard let known = ahead, known.question == question else { return nil }
        ahead = nil
        return await known.answer.value
    }

    private func short(_ instructions: String, _ user: String, tokens: Int, timeout: Double, format: [String: Any]? = nil) async -> String? {
        rest()
        var request = request("/v1/chat/completions", timeout: timeout), body: [String: Any] = ["model": path(model).path, "temperature": 0, "max_tokens": tokens, "enable_thinking": false, "stream": false,
            "messages": [["role": "system", "content": Resources.text(instructions)], ["role": "user", "content": user]]]
        if let format { body["response_format"] = format }
        request.httpMethod = "POST"; request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, _) = try? await URLSession.shared.data(for: request), let reply = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return ((reply["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])?["content"] as? String
    }

    /// Asks for the next action. The reply can only be a valid one.
    func decide(user: String, image: String?, hasControls: Bool = true, maxTokens: Int = 1400, only: String? = nil, known: Bool = true) async throws -> String {
        rest()
        if known, image == nil, only == nil, let known = await thought(user) { return known }
        var content: [[String: Any]] = [["type": "text", "text": user]]
        if let image { content.insert(["type": "image_url", "image_url": ["url": image]], at: 0) }
        let slot = "__FORMAT__"
        let body: [String: Any] = [
            "model": path(model).path, "temperature": 0, "max_tokens": maxTokens, "enable_thinking": false, "stream": false,
            "messages": [["role": "system", "content": Resources.text("operator.md")],
                         ["role": "user", "content": image == nil ? user : content as Any]],
            "response_format": slot,
        ]
        let encoded = String(decoding: try JSONSerialization.data(withJSONObject: body, options: [.withoutEscapingSlashes]), as: UTF8.self)
            .replacingOccurrences(of: "\"response_format\":\"\(slot)\"", with: "\"response_format\":" + ActionSchema.responseFormat(allowPoint: image != nil, hasControls: hasControls, only: only))
        var request = request("/v1/chat/completions", timeout: 120)
        request.httpMethod = "POST"
        request.httpBody = Data(encoded.utf8)
        let began = Date()
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let reply = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = (reply["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any],
              let text = message["content"] as? String else {
            Log.write("model: \(String(decoding: data.prefix(300), as: UTF8.self))")
            throw Problem("The local model didn’t answer. Try again.")
        }
        lastSeconds = Date().timeIntervalSince(began)
        return text
    }

    private static func freePort() -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        return withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0
            }
        } ? Int(UInt16(bigEndian: address.sin_port)) : 8479
    }
}

/// Problems only. Requests, screen text and replies are never written here.
enum Log {
    /// Only for tracking down a problem: start Tappy with “-trace YES”.
    static let tracing = UserDefaults.standard.bool(forKey: "trace")
    static func trace(_ line: String) { if tracing { print(String(format: "%.2f", Date().timeIntervalSince1970), line) } }
    static func write(_ line: String) {
        let url = Engine.folder.appendingPathComponent("tappy.log")
        let data = Data("\(Date().formatted(.iso8601)) \(line)\n".utf8)
        if let handle = try? FileHandle(forWritingTo: url) { _ = try? handle.seekToEnd(); try? handle.write(contentsOf: data) }
        else { try? data.write(to: url) }
    }
}
