import AVFoundation
import AppKit

setlinebuf(stdout)
AX.limitWaiting()
let arguments = CommandLine.arguments
func option(_ name: String) -> String? {
    arguments.firstIndex(of: name).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    if arguments.contains("--no-keys") { Permit.silent = true }
    if let kind = option("--check") {
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                // “-ears apple” checks Apple's recognizer instead.
                if ["speech", "dictation", "wake", "pauses", "alone", "echo", "aloud", "mic", "start", "finished", "standby", "compare", "do", "writehere"].contains(kind), Parakeet.chosen { try await Parakeet.shared.prepare(download: false); await Whisper.shared.prepare() }
                switch kind {
                case "access": Checks.access()
                case "rules": Checks.rules()
                case "speech": try await Checks.speech()
                case "dictation": try await Checks.dictation()
                case "compare": try await WakeChecks.compare()
                case "pauses": try await WakeChecks.pauses()
                case "alone": try await WakeChecks.alone()
                case "echo": try await WakeChecks.echo()
                case "start": try await WakeChecks.start()
                case "mic": try await WakeChecks.mic()
                case "aloud": try await WakeChecks.aloud()
                case "voices":
                    let all = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("en") }
                    print("American Siri voice: \(Speech.voice == nil ? "macOS doesn’t offer it to this app" : "available"). English voices offered: \(all.count), better ones: \(all.filter { $0.quality != .default }.map(\.name))"); exit(0)
                case "finished": try await ListenChecks.run()
                case "standby": try await WakeChecks.standby()
                case "apps": try await Checks.apps()
                case "ask": Permit.ask(option("--app").map { [$0] } ?? []); try await Task.sleep(for: .seconds(8)); exit(0)
                case "drafts": await Checks.drafts()
                case "see": await Checks.see(option("--app") ?? "")
                case "looks": await Checks.looks(option("--app") ?? "", option("--say") ?? "", option("--icons"))
                case "do": await Checks.real(option("--app") ?? "", option("--say") ?? "", restart: CommandLine.arguments.contains("--restart"))
                case "restart": _ = NSApplication.shared; AccessHelper.restart(); exit(1)
                case "outline":
                    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: option("--app") ?? "").first else { exit(1) }
                    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/open"); p.arguments = ["-b", option("--app")!]; try? p.run(); p.waitUntilExit(); await Hands.pause(900)
                    let state = await ScreenReader.read(app)
                    for c in state.controls { print(c.id, c.role, c.role.contains("button") ? c.label : "\(c.label.count) letters", c.state.map { $0 ? "on" : "off" } ?? "", "x \(Int(c.frame.minX - state.windowFrame.minX)) w \(Int(c.frame.width))") }
                    // A small question from the app itself: its words, and nothing else.
                    if state.windowFrame.width < 420 {
                        for line in state.lines where line.hasPrefix("text ") { print(line.prefix(300)) }
                        var up = state.controls.first.map(\.element); while let e = up { print("in", AX.string(e, kAXRoleAttribute), AX.string(e, kAXSubroleAttribute)); up = AX.element(e, kAXParentAttribute) }
                    }
                    if CommandLine.arguments.contains("--cancel"), let no = Trash.question(state).flatMap({ _ in state.controls.first { $0.label == "Cancel" } }) { print("cancelled:", await AX.press(no.element)) }
                    // Only for notes these tests made themselves.
                    if let row = Trash.target("", in: state), let page = state.controls.first(where: { $0.role == "text area" }) {
                        let mine = page.value.hasPrefix("Tappy"), first = page.value.split(separator: "\n").first.map(String.init) ?? ""
                        print("chosen row \(row.id), test note open: \(mine), row begins with its first line: \(row.label.hasPrefix(first))", mine ? "| \(row.label.replacingOccurrences(of: first, with: "TITLE"))" : "")
                        let full = AX.string(page.element, kAXValueAttribute), hit = full.range(of: "Tappy\\d+ test note", options: .regularExpression)
                        print("before the test text: “\(hit.map { String(full[..<$0.lowerBound]) } ?? "")”", full.range(of: "^(?:make a new note|new note|note)[.]?\\s+Tappy\\d+ test note$", options: [.regularExpression, .caseInsensitive]) != nil)
                        print("page: \(full.count) letters, \(full.split(separator: "\n").count) lines, test text at letter \(hit.map { full.distance(from: full.startIndex, to: $0.lowerBound) } ?? -1), rows naming it: \(state.controls.filter { $0.role == "row" && $0.label.contains(" test note") }.map(\.id))")
                        // Empties a note only when it holds exactly what the tests put there.
                        if let exact = option("--empty-if"), full == exact {
                            _ = await AX.set(page.element, kAXFocusedAttribute, kCFBooleanTrue)
                            try? await Hands.keys("cmd+a", in: app); await Hands.pause(300); try? await Hands.keys("delete", in: app); await Hands.pause(600)
                            print("emptied:", AX.string(page.element, kAXValueAttribute).isEmpty)
                        }
                        if mine, CommandLine.arguments.contains("--menu") {
                            func tree(_ e: AXUIElement, _ d: Int) { print(String(repeating: " ", count: d), AX.string(e, kAXRoleAttribute), AX.actions(e)); if d < 4 { AX.elements(e, kAXChildrenAttribute).forEach { tree($0, d + 1) } } }
                            tree(row.element, 0); var up = AX.element(row.element, kAXParentAttribute)
                            for _ in 0..<3 { if let e = up { print("up", AX.string(e, kAXRoleAttribute), AX.actions(e)); up = AX.element(e, kAXParentAttribute) } }
                            func bar() { for m in AX.elements(AX.element(AXUIElementCreateApplication(app.processIdentifier), kAXMenuBarAttribute)!, kAXChildrenAttribute).dropFirst(2).prefix(2) { for i in AX.elements(m, kAXChildrenAttribute).flatMap({ AX.elements($0, kAXChildrenAttribute) }) { print(AX.string(m, kAXTitleAttribute), ">", Menus.title(i), AX.number(AX.value(i, kAXEnabledAttribute)) ?? -1) } } }
                            bar(); if let list = AX.element(row.element, kAXParentAttribute) { print("focus list:", await AX.set(list, kAXFocusedAttribute, kCFBooleanTrue)); await Hands.pause(500); bar() }
                            print("keys allowed", Permit.keys)
                            let items = await Menus.open(on: row.element, in: app); print("right click offers:", items.map(\.name)); try? await Hands.keys("escape", in: app) }
                    }
                    print("window \(Int(state.windowFrame.width)) wide; commands:", Menus.commands(of: app).map(\.name).filter { $0.localizedCaseInsensitiveContains("delete") || $0.localizedCaseInsensitiveContains("trash") })
                    exit(0)
                case "whole": try await Checks.whole((option("--clips") ?? "").split(separator: ",").map { URL(fileURLWithPath: String($0)) }, out: URL(fileURLWithPath: option("--out") ?? "/dev/stdout"))
                case "voicepage": try await Parakeet.shared.prepare(download: false); try await Checks.voicePage(URL(fileURLWithPath: option("--from") ?? "")) // needs --clips, a scratch folder
                case "voicetest": try await Checks.voiceTest(option("--clips").map { URL(fileURLWithPath: $0) } ?? VoiceTest.clips, out: URL(fileURLWithPath: option("--out") ?? "/dev/stdout"))
                case "room": try await WakeChecks.room()
                case "writehere": try await WakeChecks.writeHere(option("--app") ?? "")
                case "notes": try await Checks.notes()
                case "bar": try await Checks.bar(option("--pictures"))
                case "wake": try await WakeChecks.run(part: option("--part"))
                case "mac": try await MacCases.run(part: option("--part"), only: option("--only"), new: CommandLine.arguments.contains("--fresh"))
                case "links":
                    let app = NSWorkspace.shared.runningApplications.first { $0.localizedName == option("--app") }, state = await ScreenReader.read(app)
                    let web = state.controls.filter(\.web); print("youtube \(state.window.contains("YouTube")), \(state.controls.count) controls, \(web.count) on the page, videos \(Web.results(state, video: true).count)")
                    if state.window.contains("YouTube") { for c in state.controls where c.web && ["link", "item"].contains(c.role) { let u = Web.address(c); print("  \(c.role) “\(c.label.prefix(28))” \(Int(c.frame.minY)) \(Int(c.frame.width))×\(Int(c.frame.height)) \(u?.host() ?? "-") \(u?.path().prefix(14) ?? "-") kind \(AX.value(c.element, "AXURL").map { "\(CFGetTypeID($0))" } ?? "none")") } }
                    for (kind, some) in Dictionary(grouping: web, by: \.role) { print("  \(kind): \(some.count), with an address \(some.filter { Web.address($0) != nil }.count), kinds \(Set(some.compactMap { Web.address($0)?.path() }.filter { $0.count < 10 }).sorted().prefix(8))") }
                    exit(0)
                // Goes to a YouTube tab and tells only the names of its player's buttons.
                case "player":
                    let tabs = await Tabs.all(front: nil).filter { $0.title.contains("YouTube") }; print("\(tabs.count) YouTube tabs, playing: \(tabs.filter { $0.title.contains("playing") }.count)")
                    if let tab = tabs.first(where: { $0.title.contains("playing") }) ?? tabs.last { print("shown \(await Tabs.show(tab))"); await Hands.pause(1500)
                        let state = await ScreenReader.read(tab.app); state.controls.filter { $0.web && $0.role != "link" && $0.label.range(of: "play|pause|mute|skip|watch|sponsor", options: [.regularExpression, .caseInsensitive]) != nil }.forEach { print("  \($0.role) \($0.label.prefix(50)) \($0.frame) \($0.state.map(String.init) ?? "")") }
                        state.off.filter { $0.label.range(of: "play|pause", options: [.regularExpression, .caseInsensitive]) != nil }.forEach { print("  off: \($0.label)") } }
                    exit(0)
                // How a mail app takes a draft, a press on a message and a search. Tells no names.
                case "mail":
                    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: option("--app") ?? "").first else { exit(1) }
                    await Hands.activate(app); await Hands.pause(700)
                    var state = await ScreenReader.read(app)
                    for want in ["Tappy test Zoho", "sam@example.com", "test draft from Tappy"] { print("“\(want)”: \(state.description.contains(want)), raw \(state.controls.filter { AX.string($0.element, kAXValueAttribute).contains(want) || $0.label.contains(want) }.map { "\($0.role) \($0.id)" })") }
                    if let subject = state.controls.first(where: { $0.editable && $0.label.hasPrefix("Subject") }) { print("ROWS \(Int(subject.frame.minX - 90)),\(Int(subject.frame.minY - 120)),900,\(Int(subject.frame.height + 125))"); state.controls.filter { $0.frame.minY < subject.frame.minY && $0.frame.minY > subject.frame.minY - 130 && $0.frame.minX > subject.frame.minX - 90 }.forEach { print("  above: \($0.role) “\($0.label)” value \(AX.string($0.element, kAXValueAttribute).count)") } }
                    if CommandLine.arguments.contains("--open") {
                        if let sent = state.controls.first(where: { $0.role == "row" && $0.label == "Sent" }) { try await Hands.press(sent, in: app); await Hands.pause(2500); state = await ScreenReader.read(app) }
                        let mails = Mail.list(state); print("\(mails.count) messages, \(mails.first.map { "\($0.role) \($0.frame) actions \(AX.actions($0.element))" } ?? "")")
                        if let one = mails.first {
                            _ = await AX.press(one.element); await Hands.pause(2500); var after = await ScreenReader.read(app); print("after pressing: changed \(after.fingerprint != state.fingerprint), \(after.controls.count) controls, \(after.lines.count) lines")
                            try await Hands.click(CGPoint(x: one.frame.midX, y: one.frame.midY), in: app); await Hands.pause(2500); after = await ScreenReader.read(app); print("after a click: changed \(after.fingerprint != state.fingerprint), \(after.controls.count) controls, \(after.lines.count) lines, reply \(after.controls.filter { $0.label.range(of: "reply|forward", options: [.regularExpression, .caseInsensitive]) != nil }.map { "\($0.role) \($0.label.prefix(20))" })")
                        }
                        let after = await ScreenReader.read(app), old = Set(state.controls.map(\.label)); print("list still there: \(Mail.list(after).count)")
                        after.controls.filter { !old.contains($0.label) && ["button", "pop up button", "radio button"].contains($0.role) }.forEach { print("  new \($0.role) \($0.label.count < 26 && !$0.label.contains("@") && $0.role != "radio button" ? $0.label : "~\($0.label.count)") \(Int($0.frame.minX)),\(Int($0.frame.minY))") }
                        if let tab = after.controls.first(where: { $0.role == "radio button" && $0.label.contains("Tappy test") }) { try await Hands.press(tab, in: app); await Hands.pause(1500); let draft = await ScreenReader.read(app)
                            if let subject = draft.controls.first(where: { $0.editable && $0.label.hasPrefix("Subject") }) { print("ROWS \(Int(subject.frame.minX - 90)),\(Int(subject.frame.minY - 120)),900,\(Int(subject.frame.height + 125))") } }
                        for box in state.controls where box.editable { print("box \(box.role) label \(box.label.count) letters, y \(Int(box.frame.minY - state.windowFrame.minY)), placeholder \(AX.string(box.element, kAXPlaceholderValueAttribute)), id \(AX.string(box.element, "AXDOMIdentifier")), search \(box.label.lowercased().contains("search"))") }
                    }
                    exit(0)
                // One message to the user's own notes chat. Without --send-one it only
                // rehearses. Says yes once, to that chat and those words alone.
                case "wsearch":
                    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: WhatsApp.id).first else { exit(1) }
                    await Hands.activate(app); await Hands.pause(800)
                    print("front \(NSWorkspace.shared.frontmostApplication == app), listed \(await WhatsApp.listed(app).count), chat open \(await WhatsApp.open(app) != nil)")
                    func ids(_ e: AXUIElement, _ d: Int) -> [AXUIElement] { d > 26 ? [] : (AX.string(e, "AXIdentifier").contains("Search") || AX.string(e, kAXSubroleAttribute) == "AXSearchField" ? [e] : []) + AX.elements(e, kAXChildrenAttribute).flatMap { ids($0, d + 1) } }
                    func tell(_ e: AXUIElement?) -> String { e.map { "\(AX.string($0, kAXRoleAttribute))/\(AX.string($0, kAXSubroleAttribute)) id \(AX.string($0, "AXIdentifier")) value \(AX.string($0, kAXValueAttribute).count) letters, set value \(AX.settable($0, kAXValueAttribute)) selected \(AX.settable($0, kAXSelectedTextAttribute)) focused \(AX.settable($0, kAXFocusedAttribute)) actions \(AX.actions($0))" } ?? "none" }
                    let root = AXUIElementCreateApplication(app.processIdentifier)
                    ids(root, 0).prefix(8).forEach { print("  \(tell($0))") }
                    print("focus before: \(tell(ScreenReader.focused(in: app)))")
                    guard let bar = ids(root, 0).first(where: { AX.string($0, "AXIdentifier") == "TokenizedSearchBar_TextView" }) else { print("no bar"); exit(0) }
                    print("press \(await AX.press(bar))"); await Hands.pause(900); let field = ScreenReader.focused(in: app); print("focus after: \(tell(field))")
                    guard let field else { exit(0) }
                    for (way, act) in [("set value", { await AX.set(field, kAXValueAttribute, "notes" as CFString); return }), ("set selected", { await AX.set(field, kAXSelectedTextAttribute, "notes" as CFString); return })] as [(String, () async -> Void)] {
                        await act(); await Hands.pause(500); print("\(way): field \(AX.string(field, kAXValueAttribute).count), focus now \(tell(ScreenReader.focused(in: app)))")
                    }
                    if let item = Quiet.menuItem("v", ["cmd"], in: app) { print("paste item enabled \(AX.value(item, kAXEnabledAttribute).map { "\($0)" } ?? "?")") } else { print("no paste item") }
                    func found() -> String { let rows = ids(root, 0).filter { AX.string($0, "AXIdentifier").hasSuffix("Result") }; return "\(rows.count) results, own chat \(rows.contains { "\(AX.string($0, kAXDescriptionAttribute)) \(AX.string($0, kAXTitleAttribute))".contains("(You)") })" }
                    for way in ["paste", "keys"] {
                        await WhatsApp.endSearch(app); await Hands.pause(600)
                        guard let bar = ids(root, 0).first(where: { AX.string($0, "AXIdentifier") == "TokenizedSearchBar_TextView" }) else { print("no bar"); break }
                        _ = await AX.press(bar); await Hands.pause(700); print("\(way) before: \(found())")
                        do { if way == "paste" { try await Hands.type("notes", in: app) } else { try await Hands.strike("notes", in: app) } } catch { print("  \(error.localizedDescription)") }
                        await Hands.pause(1500); print("\(way) after: \(found()), box \(ScreenReader.focused(in: app).map { AX.string($0, kAXValueAttribute).count } ?? -1) letters")
                    }
                    await WhatsApp.endSearch(app); exit(0)
                case "contacts": try await ContactChecks.run()
                case "folk": try await ContactChecks.folk()
                // Reads only: was a message left or sent? Prints no names or messages.
                // Reads only: can a sent message be recognised in the open chat?
                case "wproof":
                    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: WhatsApp.id).first else { print("WhatsApp isn’t running"); exit(1) }
                    let began = Date(), mine = await WhatsApp.mine(app), took = Date().timeIntervalSince(began)
                    // The words end where the time begins.
                    let words = (mine ?? []).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " ,:")).components(separatedBy: ", ")[0] }.filter { $0.count > 2 }
                    print("bubbles readable \(mine != nil), the user’s own \(mine?.count ?? 0), recognised by their words \(words.filter { Proof.shows($0, among: mine ?? []) }.count) of \(words.count), a made-up one recognised \(Proof.shows("Zorblat quimby at half past nine", among: mine ?? []))", String(format: "%.2f s", took))
                    exit(0)
                case "wleft":
                    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: WhatsApp.id).first else { exit(1) }
                    let rows = await WhatsApp.listed(app), whole = { (e: AXUIElement) in [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].map { AX.string(e, $0) }.joined(separator: " ") }
                    func under(_ e: AXUIElement, _ d: Int) -> String { d > 6 ? "" : whole(e) + " " + AX.elements(e, kAXChildrenAttribute).map { under($0, d + 1) }.joined(separator: " ") }
                    let texts = rows.map { under($0.element, 0) }
                    print("\(rows.count) chats in the list. Letters in each row \(texts.map(\.count)). With a draft: \(texts.filter { $0.range(of: "\\bdraft\\b", options: [.regularExpression, .caseInsensitive]) != nil }.count). Last message is hello: \(texts.filter { $0.range(of: "(?:your message|you)[,:]? *\\W*hello\\b", options: [.regularExpression, .caseInsensitive]) != nil }.count). Hello anywhere: \(texts.filter { $0.range(of: "\\bhello\\b", options: [.regularExpression, .caseInsensitive]) != nil }.count)")
                    let page = await ScreenReader.read(app), sent = page.lines.filter { $0.range(of: "your message, *\\W*hello\\W", options: [.regularExpression, .caseInsensitive]) != nil }
                    print("open chat: box \((await WhatsApp.composer(app)).map { AX.string($0, kAXValueAttribute).count } ?? -1) letters, my “hello” in it \(sent.count), own notes \(await WhatsApp.open(app)?.contains("(You)") == true), text boxes holding hello \(page.controls.filter { $0.editable && $0.value.lowercased().contains("hello") }.count)")
                    exit(0)
                case "mynotes":
                    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: WhatsApp.id).first else { print("WhatsApp isn’t running"); exit(1) }
                    // WhatsApp adds “(You)” to the chat people have with themselves.
                    let chat = option("--chat") ?? "Notes (You)", text = "Tappy test \(Int.random(in: 1000...9999))", tappy = Operator.shared, send = CommandLine.arguments.contains("--send-one")
                    var yes = 0
                    await Hands.activate(app); await Hands.pause(700); tappy.follow(app)
                    let watcher = Task { while !Task.isCancelled {
                        if let a = tappy.approval {
                            let open = await WhatsApp.open(app) ?? ""
                            let box = AX.string((await WhatsApp.composer(app)) ?? AXUIElementCreateApplication(app.processIdentifier), kAXValueAttribute).trimmingCharacters(in: .whitespacesAndNewlines)
                            let right = a.title == "Send to \(chat)?" && a.detail == text && open == chat && box == text
                            let go = send && right && yes == 0
                            if go { yes += 1 }
                            print("asked: right chat and words \(right) → \(go ? "yes" : "no")"); tappy.decide(go)
                        }
                        try? await Task.sleep(for: .milliseconds(100)) } }
                    try? await Engine.shared.wake()
                    var said = ""
                    do { said = try await tappy.perform("Send a WhatsApp message to \(chat) saying \(text)") } catch { said = "FAILED \(error.localizedDescription)" }
                    watcher.cancel(); await Hands.pause(2500)
                    let own = await WhatsApp.open(app) == chat, page = await ScreenReader.read(app), box = await WhatsApp.composer(app)
                    let left = box.map { AX.string($0, kAXValueAttribute).contains(text) } ?? false
                    let shown = own ? page.lines.filter { $0.contains(text) } : []
                    print("text: \(text)\nown chat open: \(own)\nsaid yes: \(yes)\nstill in the box: \(left)")
                    shown.forEach { print("  on screen: \($0.prefix(130))") }
                    print("steps: \(tappy.trail.map { $0.replacingOccurrences(of: "“[^”]*”", with: "…", options: .regularExpression) }), names not found: \(said.contains("couldn’t find")), several: \(said.hasPrefix("Which one"))")
                    let around = await WhatsApp.listed(app).map(\.name) + WhatsApp.known
                    print("own chats: \(Array(Set(around.filter { $0.contains("(You)") })))")
                    print(own || yes > 0 ? "answer: \(said)" : said.hasPrefix("FAILED") ? "problem: \(said)" : "answer: \(said.count) letters, another chat")
                    if own, left, let box { await AX.set(box, kAXValueAttribute, "" as CFString); print("box cleared") }
                    Engine.shared.stop(); exit(0)
                case "real": try await RealCases.run(option("--only") ?? "")
                case "pointer": try await Checks.pointer(option("--pictures"))
                case "form": try await Checks.form()
                case "guide": try await Checks.guide(option("--pictures") ?? NSTemporaryDirectory())
                case "people": await Checks.people()
                default: try await Checks.pictures(kind)
                }
            } catch { print("FAIL \(error)"); Engine.shared.stop(); exit(1) }
        }
        app.run()
    }
    if arguments.contains("--voice-test") { VoiceTest.open(app); app.run() }
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
