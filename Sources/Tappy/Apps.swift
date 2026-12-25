import AppKit

/// Finds and opens the apps, files and pages people name out loud.
enum Apps {
    static let all: [(name: String, url: URL)] = {
        let folders = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"]
        var list = folders.flatMap { folder in
            ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".app") }
                .map { (String($0.dropLast(4)), URL(fileURLWithPath: folder + "/" + $0)) }
        }
        list.append(("Finder", URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")))
        return list
    }()
    private static let nicknames = ["vs code": "visual studio code", "vscode": "visual studio code", "settings": "system settings", "system preferences": "system settings",
                                    "chat gpt": "chatgpt", "codex": "chatgpt", "chatgpt codex": "chatgpt", "claude code": "claude", "claude desktop": "claude", "whats app": "whatsapp", "app store": "app store"]

    static func find(_ spoken: String) -> (name: String, url: URL)? {
        var wanted = Memory.plainName(spoken)
        for ending in [" app", " application"] where wanted.hasSuffix(ending) { wanted.removeLast(ending.count) }
        if wanted.hasPrefix("the ") { wanted.removeFirst(4) }
        if let nickname = nicknames[wanted], !all.contains(where: { Memory.plainName($0.name) == wanted }) { wanted = nickname }
        guard !wanted.isEmpty else { return nil }
        if let exact = all.first(where: { Memory.plainName($0.name) == wanted }) { return exact }
        let squeezed = wanted.replacingOccurrences(of: " ", with: "")
        if let same = all.first(where: { Memory.plainName($0.name).replacingOccurrences(of: " ", with: "") == squeezed }) { return same }
        // “Chrome” is Google Chrome and “Outlook” is Microsoft Outlook.
        let words = wanted.split(separator: " ")
        let close = all.filter { app in
            let parts = Memory.plainName(app.name).split(separator: " ")
            return words.allSatisfy(parts.contains) && !isHelper(app.name)
        }
        return close.min { $0.name.count < $1.name.count }
    }

    /// Installed next to an app for its own use, never what someone asks for.
    private static func isHelper(_ name: String) -> Bool { name.range(of: "\\b(?:url handler|helper|uninstall(?:er)?|updater)\\b", options: [.regularExpression, .caseInsensitive]) != nil }
    /// The user's own apps, for a recognizer to expect.
    static let names: [String] = Array(all.filter { $0.url.path.hasPrefix("/Applications/") && !$0.url.path.contains("/Utilities/") && !isHelper($0.name) }.map(\.name).prefix(45))

    /// The app someone asks to open, switch to or close: “… Go to Claude Gold.”
    static func asked(_ words: String) -> String? {
        let pattern = "(?:^|[.!?,]\\s+|\\b(?:and|then|please|you)\\s+)(?:open|launch|start|switch to|go (?:back )?to|bring up|quit|close|minimi[sz]e)(?: up)?\\s+(?:the |my )?([^.!?,]{2,40}?)(?: app| application)?[.!?]*$"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive), let m = regex.firstMatch(in: words, range: NSRange(words.startIndex..., in: words)), let range = Range(m.range(at: 1), in: words) else { return nil }
        let name = String(words[range])
        return name.split(separator: " ").count > 4 || name.range(of: "^(?:it|this|that|them|here|there|this app|that app|this application|a |an |new |next |last |previous |first |tab|window|bottom|top)\\b", options: [.regularExpression, .caseInsensitive]) != nil ? nil : name
    }
    static func isKnown(_ name: String) -> Bool { find(name) != nil || site(name) != nil || folder(name) != nil }

    /// “C-L-A-U-D-E” is Claude. Spelled out after “open”, it's the app that was
    /// meant all along: “Let me spell it for you. C-L-A-U-D-E. Open this app.”
    static func spelled(_ words: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}’'])(?:\\p{L}(?:[-.,]\\s?|\\s)){3,}\\p{L}(?![\\p{L}\\p{N}’'])\\.?(?=\\s|$|[,!?])") else { return words }
        var text = words
        for match in regex.matches(in: words, range: NSRange(words.startIndex..., in: words)).reversed() {
            guard let range = Range(match.range, in: text) else { continue }
            let letters = text[range].filter(\.isLetter), known = find(letters).flatMap { Memory.plainName($0.name) == letters.lowercased() ? $0.name : nil }
            if let known, text.range(of: "\\b(?:open|launch|start|go to|switch to)\\b", options: [.regularExpression, .caseInsensitive]) != nil { return "Open \(known)." }
            text.replaceSubrange(range, with: (known ?? (letters.count > 4 ? letters.prefix(1).uppercased() + letters.dropFirst().lowercased() : letters.uppercased())) + (match.range.upperBound == (words as NSString).length && words.hasSuffix(".") ? "." : ""))
        }
        return text
    }
    /// “Claude” is heard as “cloud” or “clawed”. Only where an app or a chatbot is meant.
    static func claude(_ words: String) -> String {
        let heard = "(?:cloud|clawed|claud|clawd|clod|claw|claude)"
        return words.replacingOccurrences(of: "\\b\(heard) (?:code|coat|gold|cold|coded)\\b", with: "Claude Code", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "\\b((?:open|launch|start|switch to|go (?:back )?to|quit|close|ask|minimi[sz]e) (?:the )?)\(heard)(?= app\\b| application\\b)", with: "$1Claude", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "\\b((?:open|launch|switch to|go (?:back )?to|quit|ask|minimi[sz]e) )\(heard)(?=[.!?,]|$| to\\b| and\\b)", with: "$1Claude", options: [.regularExpression, .caseInsensitive])
    }

    /// The test Mac opens its own stand-in apps and pages here.
    static var testing: ((URL) -> Bool)?

    /// Opens a page, file or link in whatever app handles it.
    static func hand(_ url: URL) -> Bool { testing?(url) ?? NSWorkspace.shared.open(url) }

    static func open(_ url: URL) async throws -> NSRunningApplication? {
        if let testing { return testing(url) ? .current : nil }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        if ScreenReader.mustStartOpen(url) { config.arguments = [ScreenReader.showsItself] }
        let app = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
        for _ in 0..<50 where NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier { await Hands.pause(120) }
        return app
    }

    static func address(_ text: String) -> URL? {
        var raw = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: " dot ", with: ".")
        if !raw.contains("://") { raw = "https://" + raw }
        guard let url = URL(string: raw), ["http", "https"].contains(url.scheme?.lowercased()), let host = url.host(), host.contains(".") || host == "localhost" else { return nil }
        return url
    }

    /// Sites people open by name when there's no app for them.
    static func site(_ name: String) -> URL? {
        var key = plainKey(name)
        for ending in ["website", "dotcom", "com", "app"] where key.hasSuffix(ending) && key.count > ending.count + 2 { key.removeLast(ending.count) }
        let odd = ["gmail": "mail.google.com", "googledocs": "docs.google.com", "googlesheets": "sheets.google.com", "googledrive": "drive.google.com", "googlemaps": "maps.google.com", "googlecalendar": "calendar.google.com",
                   "twitter": "x.com", "wikipedia": "wikipedia.org", "whatsappweb": "web.whatsapp.com", "claude": "claude.ai", "perplexity": "perplexity.ai", "hotstar": "hotstar.com", "irctc": "irctc.co.in", "notion": "notion.so"]
        let plain = ["youtube", "google", "linkedin", "github", "facebook", "instagram", "reddit", "netflix", "amazon", "flipkart", "swiggy", "zomato", "canva", "figma", "chatgpt", "spotify", "pinterest", "medium", "quora"]
        return URL(string: odd[key].map { "https://\($0)" } ?? (plain.contains(key) ? "https://www.\(key).com" : ""))
    }
    private static func plainKey(_ name: String) -> String { Memory.plainName(name).replacingOccurrences(of: " ", with: "") }

    static func folder(_ name: String) -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let key = Memory.plainName(name).replacingOccurrences(of: "folder", with: "").replacingOccurrences(of: "my ", with: "").trimmingCharacters(in: .whitespaces)
        return ["downloads": "Downloads", "documents": "Documents", "desktop": "Desktop", "pictures": "Pictures", "photos folder": "Pictures", "movies": "Movies", "music folder": "Music", "home": ""][key]
            .map { $0.isEmpty ? home : home.appendingPathComponent($0) }
    }

    /// Looks a file up by name with Spotlight. The best match was used last.
    static func file(_ name: String) async -> URL? {
        if let folder = folder(name) { return folder }
        return await Task.detached {
            let words = name.split(separator: " ").map { $0.replacingOccurrences(of: "[\"*\\\\']", with: "", options: .regularExpression) }.filter { !$0.isEmpty }
            guard !words.isEmpty else { return nil }
            let query = words.map { "kMDItemDisplayName == \"*\($0)*\"cd" }.joined(separator: " && ")
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
            process.arguments = ["-onlyin", NSHomeDirectory(), query]
            process.standardOutput = pipe; process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return nil }
            let data = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
            process.waitUntilExit()
            let paths = String(decoding: data, as: UTF8.self).split(separator: "\n").prefix(400).map(String.init)
                .filter { !$0.contains("/Library/") && !$0.contains("/node_modules/") && !$0.contains("/.") }
            return paths.map { URL(fileURLWithPath: $0) }.max {
                let date = { (u: URL) in (try? u.resourceValues(forKeys: [.contentAccessDateKey]))?.contentAccessDate ?? .distantPast }
                return date($0) < date($1)
            }
        }.value
    }
}

extension Memory {
    nonisolated static func plainName(_ name: String) -> String {
        name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }
}
