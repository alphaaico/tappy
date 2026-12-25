import AppKit

/// Whether the right chat is found for a name, in the user's own WhatsApp.
/// Opens no chat, writes and sends nothing, and never prints a name.
@MainActor
enum ContactChecks {
    private static func key(_ name: String) -> String { Memory.plainName(name) }
    /// How a recognizer might write a name it doesn't know.
    private static func misheard(_ word: String) -> String {
        let w = word.lowercased()
        for (a, b) in [("ee", "i"), ("aa", "a"), ("sh", "s"), ("v", "w"), ("ph", "f"), ("k", "c"), ("th", "t"), ("oo", "u"), ("j", "g"), ("i", "ee"), ("a", "u")] where w.dropFirst().contains(a) {
            let head = String(w.prefix(1)), rest = String(w.dropFirst())
            if let r = rest.range(of: a) { return (head + rest.replacingCharacters(in: r, with: b)).capitalized }
        }
        return w.capitalized + "e"
    }
    static func run() async throws {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: WhatsApp.id).first else { print("WhatsApp isn’t running"); exit(1) }
        let tappy = Operator.shared; tappy.onlyFinding = true
        await Hands.activate(app); await Hands.pause(700); tappy.follow(app)
        let watcher = Task { while !Task.isCancelled { if tappy.approval != nil { print("  asked something → no"); tappy.decide(false) }; try? await Task.sleep(for: .milliseconds(50)) } }
        let openBefore = await WhatsApp.open(app)
        var seen: [String] = await WhatsApp.listed(app).map(\.name); let near = Set(seen.map(key))
        for letter in ["a", "s", "m", "r"] { seen += (try? await WhatsApp.search(letter, in: app, pages: 2).map(\.name)) ?? [] }
        await WhatsApp.endSearch(app)
        var once = Set<String>()
        let all = seen.filter { once.insert(key($0)).inserted && key($0).filter(\.isLetter).count > 2 && key($0).filter(\.isNumber).count < 5 && !$0.contains("(You)") }
        let far = all.filter { !near.contains(key($0)) }, picks = Array(far.shuffled().prefix(CommandLine.arguments.contains("--more") ? 14 : 8)) + all.filter { near.contains(key($0)) }.sorted { $0.count > $1.count }.prefix(CommandLine.arguments.contains("--more") ? 7 : 4)
        print("chats seen: \(all.count), of which \(far.count) not in the list on the left. Trying \(picks.count)")
        let deaf = all.filter { let said = WhatsApp.letters($0); return Errand.read("Send a WhatsApp message to \(said) saying hello", here: true).map { key($0.to) != key(said) || $0.text != "Hello" } ?? true }
        print("names not understood as a contact: \(deaf.count) of \(all.count)")
        let common: Set<String> = ["and", "the", "of", "about", "to", "for", "in", "on", "saying", "asking", "that", "open", "play", "ai", "slack", "teams", "telegram", "signal", "messenger", "claude", "chatgpt", "gemini", "me", "us", "my", "email", "gmail", "group", "message", "on", "whatsapp"]
        deaf.forEach { print("  shape: \(WhatsApp.letters($0).split(separator: " ").map { common.contains($0.lowercased()) ? $0.lowercased() : String($0.map { $0.isLetter ? "x" : $0.isNumber ? "9" : $0 }) }.joined(separator: " "))") }
        var tally: [String: Int] = [:], slow = 0.0, times: [Double] = []
        for (index, name) in picks.enumerated() {
            let clean = WhatsApp.letters(name), first = String(clean.split(separator: " ").first { $0.filter(\.isLetter).count > 2 } ?? Substring(clean))
            for (kind, said) in [("full name", clean), ("first name", first), ("misheard", misheard(first))] {
                if kind == "first name", key(first) == key(clean) { continue }
                tappy.forget(); let began = Date(); var answer = ""
                do { answer = try await tappy.perform("Send a WhatsApp message to \(said) saying hello") } catch { answer = "FAILED \(error.localizedDescription)" }
                let took = Date().timeIntervalSince(began); times.append(took); slow = max(slow, took)
                let found = answer.hasPrefix("FOUND ") ? String(answer.dropFirst(6)).replacingOccurrences(of: ", already open", with: "") : nil
                let result: String
                if let found { result = key(found) == key(name) ? "right" : key(found).split(separator: " ").contains(Substring(key(said))) ? "another with that very name" : "WRONG PERSON" }
                else if answer.hasPrefix("Which one") { result = key(answer).contains(key(name)) ? "asks, right one offered" : "asks, right one missing" }
                else if answer.contains("couldn’t find") { result = "not found, asks who" }
                else if answer == Operator.notAMessage { result = "not understood" }
                else { result = answer.hasPrefix("FAILED") ? "FAILED" : "other answer" }
                tally["\(kind): \(result)", default: 0] += 1
                if !["right", "asks, right one offered"].contains(result) {
                    let n = key(name), f = found.map(key) ?? "", s = key(said)
                    print("#\(index + 1) \(near.contains(n) ? "listed" : "searched"), \(kind): \(result). name \(n.split(separator: " ").count) words \(n.count) letters, plain \(name.allSatisfy { $0.isASCII }), said \(s.count) letters, alike \(String(format: "%.2f", WhatsApp.alike(s, String(n.split(separator: " ").first ?? ""))))" + (f.isEmpty ? "" : ", found alike \(String(format: "%.2f", WhatsApp.alike(s, String(f.split(separator: " ").first ?? ""))))") + ", steps \(tappy.trail.map { $0.replacingOccurrences(of: "“[^”]*”", with: "…", options: .regularExpression).replacingOccurrences(of: "message to .*", with: "message", options: .regularExpression) })" + (result == "FAILED" ? " \(answer.replacingOccurrences(of: said, with: "…").replacingOccurrences(of: name, with: "…"))" : ""))
                }
            }
        }
        tappy.forget()
        let nobody = (try? await tappy.perform("Send a WhatsApp message to Zorblat Quimby saying hello")) ?? "FAILED"
        print("somebody who isn’t there: \(nobody.contains("couldn’t find") ? "not found, right" : nobody.hasPrefix("FOUND") ? "WRONG PERSON" : nobody.hasPrefix("Which one") ? "asks" : "other")")
        watcher.cancel(); await WhatsApp.endSearch(app)
        tally.sorted { $0.key < $1.key }.forEach { print("  \($0.value) × \($0.key)") }
        print(String(format: "%.1f s in the middle, %.1f at most", times.sorted()[times.count / 2], slow))
        print("the same chat is open as before: \(await WhatsApp.open(app) == openBefore), message box empty: \((await WhatsApp.composer(app)).map { AX.string($0, kAXValueAttribute).isEmpty } ?? true)")
        exit(0)
    }

    /// Real chats under made-up nicknames and roles, kept only in this run.
    /// Finds them and stops there. Never prints a name.
    static func folk() async throws {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: WhatsApp.id).first else { print("WhatsApp isn’t running"); exit(1) }
        let tappy = Operator.shared, memory = Memory.shared; tappy.onlyFinding = true
        await Hands.activate(app); await Hands.pause(700); tappy.follow(app)
        let watcher = Task { while !Task.isCancelled { if tappy.approval != nil { print("  asked something → no"); tappy.decide(false) }; try? await Task.sleep(for: .milliseconds(50)) } }
        let before = await WhatsApp.open(app)
        var seen = await WhatsApp.listed(app).map(\.name)
        for letter in ["a", "s"] { seen += (try? await WhatsApp.search(letter, in: app, pages: 2).map(\.name)) ?? [] }
        await WhatsApp.endSearch(app)
        var once = Set<String>()
        // One chat per name: two of the same are rightly asked about.
        let all = seen.filter { once.insert(key($0)).inserted && key($0).filter(\.isLetter).count > 3 && key($0).filter(\.isNumber).count < 4 && !$0.contains("(You)") }
        let made = [("Rohan Testwell", "Zuzu", "accountant"), ("Ines Testwell", "Bibbo", "lawyer"), ("Farid Quillon", "Teeko", "sister"), ("Omar Vantley", "Moxie", "dentist"), ("Leela Harrowby", "Pippin", "landlord")]
        let picks = Array(all.shuffled().prefix(made.count))
        memory.store = Memory.Store(people: zip(made, picks).map { Person(name: $0.0, also: $0.1, relation: $0.2, chat: $1) } + [Person(name: "Sam Okafor"), Person(name: "Sam Mehta")], history: [])
        print("chats seen: \(all.count), trying \(picks.count)")
        func ask(_ words: String, _ want: String?, _ label: String) async {
            tappy.forget(); let began = Date(); var said = ""
            do { said = try await tappy.perform(words) } catch { said = "FAILED \(error.localizedDescription)" }
            let found = said.hasPrefix("FOUND ") ? String(said.dropFirst(6)).replacingOccurrences(of: ", already open", with: "") : nil
            let good = want.map { found.map(key) == key($0) } ?? (found == nil && said.hasSuffix("?"))
            let kind = found != nil ? "another chat" : said == Operator.notAMessage ? "not understood" : said.hasPrefix("Which one") ? "asked which" : said.contains("couldn’t find") ? "not found" : said.hasPrefix("FAILED") ? "failed" : "other"
            print(good ? "ok  " : "MISS", label, String(format: "%.1f s", Date().timeIntervalSince(began)), good ? "" : "→ \(kind), chat name \(want.map { key($0).split(separator: " ").count } ?? 0) words")
            good ? (Checks.passes += 1) : (Checks.failures += 1)
        }
        let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
        for (who, chat) in zip(made, picks) {
            await ask("message my \(who.2) on WhatsApp that I'll be late", chat, "by role")
            await ask("send \(who.1) a message saying I'll be late", chat, "by nickname")
            if let finder { tappy.follow(finder) }
            await ask("tell my \(who.2) I'll be late", chat, "“tell my …” from another app")
        }
        await ask("tell Rohan I'll be late", picks.first, "by saved first name")
        await ask("message Sam that I'll be late", nil, "two Sams")
        await ask("message my astrologer that I'll be late", nil, "a role nobody has")
        watcher.cancel(); await WhatsApp.endSearch(app)
        print("the same chat is open as before: \(await WhatsApp.open(app) == before), message box empty: \((await WhatsApp.composer(app)).map { AX.string($0, kAXValueAttribute).isEmpty } ?? true)")
        Checks.end("Your chats, made-up people")
    }
}
