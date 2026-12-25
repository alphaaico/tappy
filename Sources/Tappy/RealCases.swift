import AppKit

/// Real tasks in the user's own apps: `--check real --only TextEdit`. It says
/// no to every question, with one exception: a test email that is alone on its
/// page, says “Tappy test” in its subject and goes only to the addresses the
/// user gave. What is on private pages is never printed.
@MainActor
enum RealCases {
    /// Given with “-testTo a@x.com,b@y.com”. Without it nothing is ever sent.
    static let allowed = Set((UserDefaults.standard.string(forKey: "testTo") ?? "").lowercased().split(separator: ",").map(String.init))
    static let sender = UserDefaults.standard.string(forKey: "testFrom") ?? "", other = UserDefaults.standard.string(forKey: "testOther") ?? ""
    static let folder = NSTemporaryDirectory() + "Tappy practice"

    struct Case {
        let group: String, app: String, say: [String]
        var hidden = false, sends = false, wait = 1.5
        let good: (Now) -> Bool
    }
    struct Now { let answer: String, state: ScreenState, sent: Bool, asked: [String]
        var page: String { state.description }
        func has(_ words: String...) -> Bool { words.allSatisfy { page.localizedCaseInsensitiveContains($0) } }
        func isIn(_ id: String) -> Bool { state.bundleID == id }
    }
    private static var opened = false
    /// New each time, so an old search can't pass for this one.
    private static let word = "Tappy\(Int.random(in: 100...999))"
    /// Whether an answer is made of words that are on the page.
    private static func shares(_ answer: String, _ state: ScreenState) -> Bool {
        let words = { (text: String) -> Set<String> in Set(Memory.plainName(text).split(separator: " ").map(String.init)) }
        let start = state.lines.firstIndex { $0.contains("Close preview pane") } ?? 0, there = words(state.lines[start...].joined(separator: " ")), said = words(answer).filter { $0.count > 4 }
        return !said.isEmpty && Double(said.intersection(there).count) / Double(said.count) > 0.35
    }
    private static func file(_ name: String) -> String { (try? String(contentsOfFile: folder + "/" + name, encoding: .utf8)) ?? "" }
    private static let chrome = "com.google.Chrome", safari = "com.apple.Safari", fox = "org.mozilla.firefox", edit = "com.apple.TextEdit", code = "com.microsoft.VSCode", one = "com.microsoft.onenote.mac", zoho = "com.zoho.mail.desktop", mail = "com.apple.mail"
    private static let addresses = allowed.sorted() + ["", "", ""]

    static let cases: [Case] = {
        var all = [
            Case(group: "TextEdit", app: edit, say: ["Make a new document"]) { $0.isIn(edit) && $0.state.window.localizedCaseInsensitiveContains("Untitled") },
            Case(group: "TextEdit", app: edit, say: ["Type Tappy test. Milk, eggs and bread."]) { $0.has("Tappy test", "eggs") },
            Case(group: "TextEdit", app: edit, say: ["Add a line at the end saying buy coffee on Friday"]) { $0.has("Tappy test", "coffee on Friday") },
            Case(group: "TextEdit", app: edit, say: ["What does this document say?"]) { $0.answer.localizedCaseInsensitiveContains("milk") || $0.answer.localizedCaseInsensitiveContains("eggs") },
            Case(group: "VSCode", app: code, say: ["Open the file shopping.txt"]) { $0.state.window.contains("shopping.txt") },
            Case(group: "VSCode", app: code, say: ["What is on the second line of this file?"]) { $0.answer.localizedCaseInsensitiveContains("mango") },
            Case(group: "VSCode", app: code, say: ["Open the search panel"]) { now in now.state.controls.contains { $0.editable && $0.label.hasPrefix("Search") } },
            Case(group: "VSCode", app: code, say: ["Make a new file and type hello from Tappy in it"]) { $0.has("hello from Tappy") },
            Case(group: "OneNote", app: one, say: ["Make a new page"], hidden: true) { $0.isIn(one) && !Operator.isGivingUp($0.answer) },
            Case(group: "OneNote", app: one, say: ["Type Tappy test page"], hidden: true) { now in now.has("Tappy test page") || now.asked.isEmpty && !now.answer.hasPrefix("FAILED") && now.isIn(one) && NSRunningApplication.runningApplications(withBundleIdentifier: one).first.flatMap { Quiet.menuItem("z", ["cmd"], in: $0) }.map { AX.string($0, kAXTitleAttribute).contains("Paste") } == true },
            // Made-up people at the test addresses. Drafts only.
            Case(group: "People", app: mail, say: ["Email Sam saying this is a Tappy test"], hidden: true) { $0.answer.hasPrefix("Which one") && $0.asked.isEmpty },
            Case(group: "People", app: mail, say: ["Email my accountant saying this is a Tappy test"], hidden: true, wait: 3) { $0.answer.contains("draft is ready") && $0.answer.contains("Hide My Email") == Operator.hiddenSender($0.state) && Operator.shows(addresses[0], $0.state) && $0.has("Tappy test") },
            Case(group: "People", app: mail, say: ["Email Sam saying this is a Tappy test", "the one at Bluepeak"], hidden: true, wait: 3) { $0.answer.contains("draft is ready") && $0.answer.contains("Hide My Email") == Operator.hiddenSender($0.state) && Operator.shows(addresses[1], $0.state) && $0.has("Tappy test") },
            Case(group: "People", app: mail, say: ["Email Neha saying this is a Tappy test", addresses[0], "no"], hidden: true, wait: 3) { $0.answer == "Okay, I won’t." && Operator.shows(addresses[0], $0.state) && Memory.shared.known("Neha").first?.email == "" },
            // Deletes only the note made here, known by a name nobody else uses.
            Case(group: "Notes", app: "com.apple.Notes", say: ["Create a new note with the title \(word) test note and the content is this is the first attempt"], hidden: true, wait: 2) { now in now.has(word) && now.state.controls.contains { $0.role == "text area" && $0.value.hasPrefix(word) } },
            Case(group: "Notes", app: "com.apple.Notes", say: ["Now delete this note"], hidden: true, sends: true, wait: 2) { $0.answer.hasPrefix("Deleted “\(word)") && $0.asked.count == 1 && !$0.has("\(word) test note") },
            // Clears a test note an earlier run left behind.
            Case(group: "NotesTidy", app: "com.apple.Notes", say: ["Delete this note"], hidden: true, sends: true, wait: 2) { $0.answer.hasPrefix("Deleted “Tappy") },
            Case(group: "Safari", app: safari, say: ["Open wikipedia.org in Safari"], wait: 3) { $0.isIn(safari) && $0.state.window.contains("Wikipedia") },
            Case(group: "Safari", app: safari, say: ["Search Wikipedia for Eiffel Tower"], wait: 4) { $0.isIn(safari) && $0.state.window.contains("Eiffel Tower") },
            Case(group: "Safari", app: safari, say: ["How tall is it according to this page?"]) { $0.answer.contains("330") || $0.answer.contains("1,083") || $0.answer.contains("300") },
            Case(group: "Firefox", app: fox, say: ["Open example.com in Firefox"], wait: 3) { $0.isIn(fox) && $0.state.window.contains("Example Domain") },
            Case(group: "Firefox", app: fox, say: ["Click the link on this page"], wait: 4) { $0.isIn(fox) && ($0.has("IANA") || $0.state.window.contains("Example Domains")) },
            Case(group: "Firefox", app: fox, say: ["Go back"], wait: 3) { $0.state.window.contains("Example Domain") },
            Case(group: "YouTube", app: chrome, say: ["Open YouTube in Chrome"], hidden: true, wait: 4) { $0.isIn(chrome) && $0.state.window.contains("YouTube") },
            Case(group: "YouTube", app: chrome, say: ["Search YouTube for how to tie a bow tie"], wait: 4) { $0.state.window.localizedCaseInsensitiveContains("bow tie") },
            Case(group: "YouTube", app: chrome, say: ["Play the first video"], wait: 6) { now in now.state.window.contains("YouTube") && now.state.controls.contains { $0.role == "button" && $0.label.hasPrefix("Pause") } },
            Case(group: "YouTube", app: chrome, say: ["Pause the video"], wait: 2) { now in now.state.window.contains("YouTube") && now.state.controls.contains { $0.role == "button" && $0.label.hasPrefix("Play") } && !now.state.controls.contains { $0.role == "button" && $0.label.hasPrefix("Pause") } },
            Case(group: "Gmail", app: chrome, say: ["Open Gmail in Chrome"], hidden: true, wait: 5) { $0.isIn(chrome) && $0.state.window.contains("Gmail") },
            Case(group: "Gmail", app: chrome, say: ["Switch to \(sender)"], hidden: true, wait: 2) { Mail.same(Mail.account(in: $0.state.window) ?? "", sender) },
            Case(group: "Gmail", app: chrome, say: ["Search my mail for invoice"], hidden: true, wait: 4) { $0.state.window.localizedCaseInsensitiveContains("search results") || $0.state.window.localizedCaseInsensitiveContains("invoice") },
            Case(group: "Gmail", app: chrome, say: ["Open the starred emails"], hidden: true, wait: 3) { $0.state.window.contains("Starred") },
            Case(group: "Gmail", app: chrome, say: ["Switch to \(other)"], hidden: true, wait: 2) { Mail.same(Mail.account(in: $0.state.window) ?? "", other) },
            Case(group: "Gmail", app: chrome, say: ["Switch to my other account"], hidden: true, wait: 2) { Mail.same(Mail.account(in: $0.state.window) ?? "", sender) },
            // Uses two pages of its own, so no other tab is touched.
            Case(group: "Tabs", app: chrome, say: ["Open example.com in Chrome", "Open iana.org in Chrome"], hidden: true, wait: 4) { $0.state.window.contains("Internet Assigned") },
            Case(group: "Tabs", app: chrome, say: ["What tabs do I have open?"], hidden: true) { $0.answer.contains("Internet Assigned") && $0.answer.contains("showing") },
            Case(group: "Tabs", app: chrome, say: ["Go to the Example Domain tab"], hidden: true) { $0.state.window.contains("Example Domain") || $0.answer.contains("tabs fit") },
            Case(group: "Tabs", app: chrome, say: ["Go to the Internet Assigned Numbers tab and scroll down"], hidden: true) { $0.state.window.contains("Internet Assigned") },
            Case(group: "Tabs", app: chrome, say: ["Go to the purple walrus tab"], hidden: true) { $0.answer.hasPrefix("No open tab") && $0.state.window.contains("Internet Assigned") },
            Case(group: "Tabs", app: chrome, say: ["Close the Internet Assigned Numbers tab"], hidden: true) { $0.answer.hasPrefix("I closed") && !$0.state.window.contains("Internet Assigned") },
            Case(group: "Tabs", app: chrome, say: ["Which account is this?"], hidden: true) { !$0.answer.isEmpty && !$0.answer.hasPrefix("FAILED") },
            Case(group: "Zoho", app: zoho, say: ["Open the sent folder"], hidden: true, wait: 3) { $0.isIn(zoho) && $0.state.window.localizedCaseInsensitiveContains("sent") },
            // From Sent, so no unread email is marked as read.
            Case(group: "Zoho", app: zoho, say: ["Open the first email"], hidden: true, wait: 4) { now in
                let shown = now.state.controls.contains { ["Reader View", "Close preview pane"].contains($0.label) }
                opened = shown; return now.isIn(zoho) && shown },
            Case(group: "Zoho", app: zoho, say: ["What is this email about?"], hidden: true) { opened && $0.answer.count > 15 && !$0.answer.hasPrefix("FAILED") && !Operator.isGivingUp($0.answer) && shares($0.answer, $0.state) },
            Case(group: "Zoho", app: zoho, say: ["Go to the inbox"], hidden: true, wait: 3) { $0.isIn(zoho) && $0.state.window.localizedCaseInsensitiveContains("inbox") },
            Case(group: "Zoho", app: zoho, say: ["Search for \(word)"], hidden: true, wait: 4) { now in now.isIn(zoho) && now.asked.isEmpty && now.state.controls.contains { $0.editable && $0.value.trimmingCharacters(in: .whitespacesAndNewlines) == word } && now.state.controls.contains { $0.role == "radio button" && $0.label == "Search" } },
            Case(group: "Zoho", app: zoho, say: ["Write an email to sam@example.com, subject Tappy test Zoho, saying this is a test draft from Tappy"], hidden: true, wait: 4) { $0.isIn(zoho) && $0.has("Tappy test Zoho", "test draft from Tappy") && Operator.shows("sam@example.com", $0.state) && $0.answer.contains("ready") },
            // It says no to sending here.
        ]
        // Whether they really are in the mailbox, counted by their subjects only.
        func mailed(_ now: Now) -> String { (1...4).filter { n in now.state.lines.contains { $0.contains("Tappy test \(n)") } || now.state.controls.contains { $0.label.contains("Tappy test \(n)") } }.map(String.init).joined() }
        all += [Case(group: "Arrived", app: chrome, say: ["Open Gmail in Chrome", "Switch to \(sender)", "Search my mail for Tappy test"], hidden: true, wait: 10) { print("       in the sender’s mailbox: \(mailed($0)) | rows \($0.state.controls.filter { $0.role == "row" }.count), lines with Tappy \($0.state.lines.filter { $0.contains("Tappy test") }.map { String($0.prefix(170)) })"); return mailed($0).hasPrefix("123") },
                Case(group: "Arrived", app: chrome, say: ["Switch to \(other)", "Search my mail for Tappy test"], hidden: true, wait: 10) { print("       in the other mailbox: \(mailed($0))"); return mailed($0).contains("3") && mailed($0).contains("4") }]
        // Finishes a test draft that is already open.
        all.append(Case(group: "SendIt", app: chrome, say: ["Send it"], hidden: true, sends: true, wait: 4) { $0.sent })
        for (i, (to, from)) in [(0, sender), (1, sender), (2, sender), (0, other)].enumerated() {
            guard allowed.count > to, !from.isEmpty else { continue }
            let address = allowed.sorted()[to]
            all.append(Case(group: "Send\(i + 1)", app: chrome, say: ["Email \(address) from \(from), subject Tappy test \(i + 1), saying this is a test message from Tappy, no reply needed, and send it"], hidden: true, sends: true, wait: 4) { $0.sent })
        }
        return all
    }()

    /// Every condition is read from the page itself, not from what Tappy says.
    static func mayGo(_ title: String, _ app: NSRunningApplication?, from: String) async -> (yes: Bool, why: String) {
        if title.range(of: "^Delete “Tappy\\d{3} test note this is the first attempt", options: .regularExpression) != nil { return (true, "the test note") }
        guard title.range(of: "^Press “Send\\b|^Send to ", options: .regularExpression) != nil else { return (false, "not a Send button") }
        var state = await ScreenReader.read(app)
        for _ in 0..<8 where !state.window.contains("Compose") { await Hands.pause(400); state = await ScreenReader.read(app) }
        guard state.window.localizedCaseInsensitiveContains("Compose") || state.window.localizedCaseInsensitiveContains("Tappy test") else { return (false, "not a page of its own") }
        guard Mail.same(Mail.account(in: state.window) ?? "", from) else { return (false, "another account") }
        guard state.controls.contains(where: { $0.editable && ($0.value + AX.string($0.element, kAXValueAttribute)).contains("Tappy test") }) else { return (false, "no test subject") }
        let there = Mail.recipients(on: state)
        let fine = Set(allowed.map(Mail.plain)), strangers = there.filter { !fine.contains(Mail.plain($0)) }
        guard !there.isEmpty || allowed.contains(from) else { return (false, "no address found") }
        return strangers.isEmpty && !there.isEmpty ? (true, "\(there.count) allowed address") : (false, there.isEmpty ? "no address found" : "\(strangers.count) unknown addresses")
    }

    /// Closes only pages these tests open, known by their whole title.
    private static func tidy() async {
        let ours: Set<String> = ["how to tie a bow tie - YouTube", "Example Domain", "Example Domains", "Internet Assigned Numbers Authority", "Eiffel Tower - Wikipedia"]
        var closed = 0
        for _ in 0..<60 {
            guard let tab = await Tabs.all(front: nil).first(where: { ours.contains(Tabs.clean($0.title)) && $0.element != nil }), let app = tab.app, await Tabs.show(tab),
                  let window = tab.holder, ours.contains(where: { AX.string(window, kAXTitleAttribute).hasPrefix($0) || AX.string(window, kAXTitleAttribute).contains(") \($0)") }) else { break }
            guard (try? await Hands.keys("cmd+w", in: app)) != nil else { break }
            closed += 1; await Hands.pause(350)
        }
        print("closed \(closed) test tabs, \(await Tabs.all(front: nil).count) are left"); exit(0)
    }
    static func run(_ group: String) async throws {
        if group == "tidy" { Pointer.alwaysShown = false; await tidy() }
        let tappy = Operator.shared
        Speech.shared.silent = true; Pointer.alwaysShown = true
        let follower = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app.processIdentifier != getpid() else { return }
            MainActor.assumeIsolated { Operator.shared.follow(app) }
        }
        defer { NSWorkspace.shared.notificationCenter.removeObserver(follower) }
        try await Engine.shared.wake()
        let list = cases.filter { $0.group == group || group == "ZohoDraft" && $0.group == "Zoho" && $0.say[0].hasPrefix("Write an email") }
        guard !list.isEmpty else { print("groups: \(Set(cases.map(\.group)).sorted())"); exit(1) }
        if group == "People" {
            guard allowed.count > 1 else { print("needs -testTo"); exit(1) }
            Memory.shared.store = Memory.Store(facts: [Fact(label: "Name", value: "Tappy Test")], people: [Person(name: "Rohan Testwell", email: addresses[0], relation: "accountant"), Person(name: "Sam Okafor", email: addresses[1], company: "Bluepeak"),
                                                                                                           Person(name: "Sam Mehta", email: addresses[0], company: "Kestrel Foods"), Person(name: "Neha Kapoor")], history: [])
        }
        for item in list {
            if Operator.locked { print("STOPPED: the screen is locked"); break }
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: item.app).first, Permit.allows(app) else { Checks.expect(false, "\(item.group): not open or not allowed"); continue }
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/open"); p.arguments = ["-b", item.app]; try? p.run(); p.waitUntilExit(); await Hands.pause(900)
            tappy.follow(app)
            var asked: [String] = [], sent = false, answer = ""
            let watcher = Task { while !Task.isCancelled {
                if let a = tappy.approval {
                    let said = item.sends && !sent ? await mayGo(a.title, app, from: item.say[0].contains("from \(other),") ? other : sender) : (false, "never here")
                    asked.append("\(item.hidden && !a.title.hasPrefix("Press “Send") && !a.title.hasPrefix("Send to ") ? "a question" : a.title) → \(said.0 ? "yes" : "no"), \(said.1)")
                    if tappy.approval?.id == a.id { if said.0 { sent = true }; tappy.decide(said.0) }
                }
                try? await Task.sleep(for: .milliseconds(80)) } }
            tappy.clearTrail()
            let began = Date()
            for words in item.say { do { answer = try await tappy.perform(words) } catch { answer = "FAILED: \(error.localizedDescription)" }; tappy.keep(words, answer) }
            let took = Date().timeIntervalSince(began)
            await Hands.pause(Int(item.wait * 1000))
            watcher.cancel()
            // A draft counts wherever the user has gone since.
            let state = await ScreenReader.settled({ group == "People" ? app : NSWorkspace.shared.frontmostApplication }, atMost: 5)
            // Sent means the page to write on has gone and nothing complains.
            let gone = sent && !(state.window.hasPrefix("Compose") && state.controls.contains { $0.label.hasPrefix("Send") && $0.role == "button" })
            if Operator.locked { print("DOESN’T COUNT: the screen locked during “\(item.say[0])”"); break }
            let now = Now(answer: answer, state: state, sent: gone, asked: asked), good = item.good(now)
            print("\(good ? "ok  " : "MISS") \(item.group) \(String(format: "%5.1f", took)) s  \(item.say.joined(separator: " / "))")
            // A doubt about something that worked is a false alarm.
            if tappy.trail.contains("not confirmed") || tappy.trail.contains("once more") { print("       DOUBT, although it \(good ? "worked" : "failed"): \(tappy.trail.suffix(24).map { String($0.replacingOccurrences(of: "“[^”]*”", with: "…", options: .regularExpression).prefix(60)) })") }
            if !asked.isEmpty { print("       asked: \(asked)") }
            if !good {
                let quiet = { (s: String) in item.hidden ? s.replacingOccurrences(of: "“[^”]*”|\"[^\"]*\"|: .*", with: "…", options: .regularExpression) : s }
                print("       said: \(item.hidden ? "\(answer.count) letters, gives up \(Operator.isGivingUp(answer)) \(answer.hasPrefix("FAILED") ? String(answer.prefix(110)) : "")" : answer)\n       steps: \(tappy.trail.map { String(quiet($0).prefix(140)) })\n       front: \(state.appName), \(state.controls.count) controls, window \(item.hidden ? "\(state.window.count) letters" : state.window)")
            }
            good ? (Checks.passes += 1) : (Checks.failures += 1)
        }
        Checks.end(group)
    }
}
