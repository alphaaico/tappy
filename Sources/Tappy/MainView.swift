import AVFoundation
import Contacts
import ServiceManagement
import Speech
import SwiftUI

struct MainView: View {
    enum Page: String, CaseIterable {
        case home = "Home", you = "About you", routines = "Routines", settings = "Settings"
        var icon: String { ["Home": "house", "About you": "person", "Routines": "list.bullet", "Settings": "slider.horizontal.3"][rawValue]! }
    }
    @State var page: Page = .home
    /// Where the first steps begin. Checks open them at any step.
    var step: GuideStep = .welcome
    var worked: Bool? = nil
    /// Whether the first steps were finished or skipped.
    @AppStorage("guided") private var guided = false

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Badge(size: 32)
                    Text("Tappy").font(.system(size: 17, weight: .semibold)).tracking(-0.3)
                    Spacer()
                    MakerLogo().frame(width: 132)
                }.padding(.leading, 104).padding(.trailing, 28).frame(height: 54)
                if !guided { GuideView(step: step, worked: worked) { page = .home; guided = true }.frame(maxWidth: .infinity, maxHeight: .infinity) }
                else { Group {
                    switch page {
                    case .home: HomePage()
                    case .you: YouPage()
                    case .routines: RoutinesPage()
                    case .settings: SettingsPage()
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading) }
            }
            if guided {
            LinearGradient(colors: [Look.page.opacity(0), Look.page], startPoint: .top, endPoint: .bottom).frame(height: 96).allowsHitTesting(false)
            tabs.padding(.bottom, 20)
            }
        }
        .foregroundStyle(Look.ink).tint(Look.blue)
        .background(Look.page)
        .frame(minWidth: 820, minHeight: 600).ignoresSafeArea().environment(\.colorScheme, .light)
    }

    private var tabs: some View {
        HStack(spacing: 5) {
            ForEach(Page.allCases, id: \.self) { item in
                let on = page == item
                Button { withAnimation(.smooth(duration: 0.25)) { page = item } } label: {
                    HStack(spacing: 8) {
                        Image(systemName: item.icon).font(.system(size: 17, weight: .regular)).frame(width: 22)
                        if on { Text(item.rawValue).font(.system(size: 14, weight: .medium)).fixedSize() }
                    }
                    .foregroundStyle(on ? .black : .white).padding(.horizontal, on ? 18 : 13).frame(height: 48)
                    .background(on ? .white : .white.opacity(0.17), in: Capsule()).contentShape(Capsule())
                }.buttonStyle(.plain).help(item.rawValue).accessibilityLabel(item.rawValue).accessibilityAddTraits(on ? .isSelected : [])
            }
        }.padding(6).background(Color.black, in: Capsule()).shadow(color: .black.opacity(0.16), radius: 14, y: 6)
    }
}

struct PageBody<Content: View>: View {
    let title: String, lead: String
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.system(size: 32, weight: .medium)).tracking(-0.8)
                    Text(lead).font(.system(size: 15)).foregroundStyle(Look.text2).fixedSize(horizontal: false, vertical: true)
                }
                content
            }.frame(maxWidth: 820, alignment: .leading).padding(.horizontal, 32).padding(.top, 20).padding(.bottom, 112).frame(maxWidth: .infinity)
        }
    }
}
struct Card<Content: View>: View {
    var title = ""
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if !title.isEmpty { Text(title).font(.system(size: 17, weight: .medium)).padding(.leading, 4) }
            VStack(alignment: .leading, spacing: 0) { content }.padding(.vertical, 5).tile()
        }
    }
}
struct Row<Content: View>: View {
    let title: String
    var detail = ""
    @ViewBuilder var content: Content
    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14, weight: .medium))
                if !detail.isEmpty { Text(detail).font(.system(size: 13)).foregroundStyle(Look.text3).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 8)
            content
        }.padding(.horizontal, 22).padding(.vertical, 11).frame(minHeight: 54)
    }
}
struct Line: View { var body: some View { Rectangle().fill(Look.line).frame(height: 1).padding(.horizontal, 22) } }
/// Rows that can be edited and removed. A plain binding into the list crashes
/// when a row goes while its text box still has the cursor.
struct Each<Item: Identifiable, Row: View>: View {
    @Binding var list: [Item]
    let row: (Binding<Item>) -> Row
    init(_ list: Binding<[Item]>, @ViewBuilder row: @escaping (Binding<Item>) -> Row) { _list = list; self.row = row }
    var body: some View {
        ForEach(list) { item in
            row(Binding(get: { list.first { $0.id == item.id } ?? item }, set: { new in if let place = list.firstIndex(where: { $0.id == item.id }) { list[place] = new } }))
        }
    }
}

struct Field: View {
    let label: String
    @Binding var text: String
    var body: some View {
        TextField("", text: $text, prompt: Text(label).foregroundStyle(Look.text3)).textFieldStyle(.plain).font(.system(size: 14)).accessibilityLabel(label)
    }
}

/// What macOS has to allow, checked while a window shows it.
@MainActor
final class Access: ObservableObject {
    static let shared = Access()
    @Published var control = false
    @Published var microphone = false
    @Published var picture = false
    @Published var contacts = false
    /// Which apps Tappy may use: all of them, or these.
    @Published var everything = false
    @Published var allowed: Set<String> = []
    /// Set for the design pictures, which show made-up answers.
    var frozen = false
    func check() {
        if frozen { return }
        let now = (AXIsProcessTrusted(), AVCaptureDevice.authorizationStatus(for: .audio) == .authorized, CGPreflightScreenCaptureAccess(), CNContactStore.authorizationStatus(for: .contacts) == .authorized)
        if now.0 != control { control = now.0; Log.write("macOS says Tappy \(control ? "may" : "may not") use other apps") }
        if now.1 != microphone { microphone = now.1 }
        if now.2 != picture { picture = now.2 }
        if now.3 != contacts { contacts = now.3 }
        let all = now.0 && Permit.everything, some = now.0 && !all ? Set(Self.common.map(\.id).filter(Permit.allows)) : []
        if all != everything { everything = all }
        if some != allowed { allowed = some }
    }
    static func pane(_ name: String) { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(name)")!) }
    /// Asking is also what puts Tappy in the list in System Settings.
    func register() { Permit.ask([]) }
    func askControl() {
        register()
        // macOS may stay silent, so the page with the list always opens too.
        Self.pane("Accessibility")
        AccessHelper.show()
    }

    /// Installed apps people are most likely to want Tappy in.
    static let common: [(name: String, id: String)] = {
        let wanted = ["WhatsApp", "Notes", "TextEdit", "Mail", "Microsoft Outlook", "Safari", "Google Chrome", "Messages", "Calendar", "Reminders", "Finder", "Microsoft Word", "Pages", "Slack", "ChatGPT", "Claude"]
        return wanted.compactMap { name in Apps.all.first { $0.name == name }.flatMap { app in Bundle(url: app.url)?.bundleIdentifier.map { (name, $0) } } }
    }()
    func askMicrophone() {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined { AVCaptureDevice.requestAccess(for: .audio) { _ in Task { @MainActor in self.check() } } } else { Self.pane("Microphone") }
    }
    func askPicture() { if !CGRequestScreenCaptureAccess() { Self.pane("ScreenCapture") } }
    func askContacts() {
        if CNContactStore.authorizationStatus(for: .contacts) == .notDetermined { CNContactStore().requestAccess(for: .contacts) { _, _ in Task { @MainActor in self.check() } } } else { Self.pane("Contacts") }
    }
}

struct AccessRows: View {
    @ObservedObject var access = Access.shared
    var optional = true
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    var body: some View {
        VStack(spacing: 0) {
            row("Click and type", "Opens the macOS page. Press + there and pick Tappy. Already there? Restart Tappy.", access.control, access.askControl)
            Line()
            row("Hear you", "Speech becomes text on this Mac.", access.microphone, access.askMicrophone)
            if optional {
                Line()
                row("See pictures of the screen", "Optional. For apps that don’t name their buttons.", access.picture, access.askPicture)
                Line()
                row("Find people in Contacts", "Optional. You can also add people under About you.", access.contacts, access.askContacts)
            }
        }.onAppear(perform: access.check).onReceive(timer) { _ in access.check() }
    }
    private func row(_ title: String, _ detail: String, _ on: Bool, _ ask: @escaping () -> Void) -> some View {
        Row(title: title, detail: detail) {
            if on { Label("On", systemImage: "checkmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(Look.ok) }
            else { Button("Turn on", action: ask).buttonStyle(MainButton()) }
        }
    }
}

/// Which apps Tappy may use, one by one.
struct AppsCard: View {
    @State private var allowed: Set<String> = []
    private let timer = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()
    var body: some View {
        Card(title: "Apps Tappy may use") {
            ForEach(Array(Access.common.enumerated()), id: \.element.id) { i, app in
                if i > 0 { Line() }
                HStack(spacing: 13) {
                    Image(nsImage: Self.icon(app.id)).resizable().frame(width: 34, height: 34).accessibilityHidden(true)
                    Text(app.name).font(.system(size: 14, weight: .medium))
                    Spacer()
                    if allowed.contains(app.id) { Label("Allowed", systemImage: "checkmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(Look.ok) }
                    else { Button("Allow") { Permit.ask([app.id]); Access.pane("Accessibility"); AccessHelper.show() }.buttonStyle(MainButton(quiet: true)).accessibilityLabel("Allow \(app.name)") }
                }.padding(.horizontal, 18).frame(minHeight: 54)
            }
        }.onAppear(perform: check).onReceive(timer) { _ in check() }
    }
    static func icon(_ id: String) -> NSImage { NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSImage() }
    private func check() { let now = Set(Access.common.map(\.id).filter(Permit.allows)); if now != allowed { allowed = now } }
}

struct EngineRow: View {
    @ObservedObject var engine = Engine.shared
    var body: some View {
        Row(title: "Model · \(engine.model.name)", detail: detail) {
            switch engine.phase {
            case .missing, .failed: Button(engine.installed(engine.model) ? "Start" : "Set up") { if engine.installed(engine.model) { Task { try? await engine.wake() } } else { engine.install() } }.buttonStyle(MainButton())
            case .installing(_, let part): if let part { ProgressView(value: part).frame(width: 110) } else { ProgressView().controlSize(.small) }
            case .starting: ProgressView().controlSize(.small)
            case .ready: Label("Ready", systemImage: "checkmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(Look.ok)
            case .asleep: Text("Resting").font(.system(size: 13)).foregroundStyle(Look.text3)
            }
        }
    }
    private var detail: String {
        switch engine.phase {
        case .missing: "One download of about \(ByteCountFormatter.string(fromByteCount: engine.model.bytes, countStyle: .file)). After that it works offline."
        case .installing(let what, let part): part.map { "\(what) · \(Int($0 * 100))%" } ?? "\(what)…"
        case .failed(let why): why
        case .asleep: "Wakes in a few seconds when you ask for something."
        case .starting: "Waking up…"
        case .ready: engine.lastSeconds.map { "Running on this Mac. Last answer took \(String(format: "%.1f", $0)) seconds." } ?? "Running on this Mac."
        }
    }
}

/// The one thing to know: what to say, and what Tappy is doing about it.
struct Hero: View {
    @ObservedObject var tappy = Operator.shared
    @ObservedObject var talk = Operator.shared.talk
    @ObservedObject var voice = Operator.shared.voice
    @ObservedObject var engine = Engine.shared
    @ObservedObject var startup = Startup.shared
    @ObservedObject var memory = Memory.shared
    @AppStorage("hotkey") private var hotkey = 0
    @AppStorage("wake") private var wake = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(wake ? "Say “Hey Tappy”" : "Press \(HotKey.choices[hotkey].name) and talk").font(.system(size: 26, weight: .medium)).tracking(-0.5)
                    Text(status).font(.system(size: 14)).opacity(0.92)
                }
                Spacer()
                Button { tappy.listen() } label: { Dot(icon: "mic", size: 48, ink: .black) }.buttonStyle(.plain).help("Speak").accessibilityLabel("Speak")
            }
            Spacer(minLength: 22)
            TimelineView(.periodic(from: .now, by: 20)) { _ in
                HStack(alignment: .bottom, spacing: 0) {
                    stat("\(memory.store.history.filter { Calendar.current.isDateInToday($0.date) }.count)", "", "Requests today")
                    stat(engine.lastSeconds.map { String(format: "%.1f", $0) } ?? "–", engine.lastSeconds == nil ? "" : "sec", "Last answer")
                    if talk.turns.isEmpty { stat("New", "", "Conversation") }
                    else if let ends = talk.ends { stat("\(max(1, Int((ends.timeIntervalSinceNow / 60).rounded(.up))))", "min", "Until a new conversation") }
                    else { stat("\(talk.turns.count)", "", "In this conversation") }
                }
            }
        }
        .foregroundStyle(.white).padding(24).frame(maxWidth: .infinity, minHeight: 190, alignment: .leading).tile(Look.blue, 30)
        .shadow(color: Look.blue.opacity(0.18), radius: 18, y: 8)
    }
    private func stat(_ value: String, _ unit: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(value).font(.system(size: 34, weight: .semibold)).tracking(-0.8).monospacedDigit()
                if !unit.isEmpty { Text(unit).font(.system(size: 17, weight: .semibold)) }
            }
            Text(label).font(.system(size: 13)).opacity(0.92)
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }
    private var status: String {
        if engine.phase == .asleep { return "Resting to save memory. It wakes when you talk to it." }
        if startup.active { return "Starting. This takes a few seconds." }
        if engine.phase != .ready { return "Waking the model" }
        if tappy.followingUp { return "Listening. Just keep talking." }
        return voice.listening ? "Listening to you" : voice.standby ? "Listening for its name. Or hold \(HotKey.choices[hotkey].name) in any app." : "Hold \(HotKey.choices[hotkey].name) in any app and talk."
    }
}

struct HomePage: View {
    @ObservedObject var access = Access.shared
    @ObservedObject var engine = Engine.shared
    private let examples: [(name: String, icon: String, say: String, color: Color, ink: Color)] = [
        ("Forms", "doc.text", "Fill this form for me", Look.tile, Look.ink), ("Messages", "bubble.left", "Tell Priya on WhatsApp I’m on my way", Look.black, .white),
        ("Email", "envelope", "Email Sam that I’ll be 10 minutes late", Look.blue, .white), ("Chatbots", "sparkles", "Ask ChatGPT to plan a weekend in Goa", Look.pale, Look.ink)]
    private var ready: Bool { access.control && access.microphone && engine.installed(engine.model) }

    var body: some View {
        PageBody(title: ready ? "Your Mac, by voice" : "Almost ready", lead: ready ? "Everything you say and show stays on this Mac." : "Turn these on once and Tappy can work in your apps. Everything you say and show stays on this Mac.") {
            if ready { Hero() } else { Card { AccessRows(optional: false); Line(); EngineRow() } }
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Try one").font(.system(size: 17, weight: .medium))
                    Text("Press a card to put it in the bar. Change the words, then press Return.").font(.system(size: 13)).foregroundStyle(Look.text3)
                }.padding(.leading, 4)
                HStack(spacing: 12) {
                    ForEach(examples, id: \.name) { item in
                        Button { (NSApp.delegate as? AppDelegate)?.tryOut(item.say) } label: { Example(name: item.name, icon: item.icon, say: item.say, color: item.color, ink: item.ink) }
                            .buttonStyle(.plain).accessibilityLabel("Try: \(item.say)")
                    }
                }
            }
            TalkList()
        }.onAppear(perform: access.check)
    }
}

struct Example: View {
    let name: String, icon: String, say: String, color: Color, ink: Color
    @State private var over = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) { Text(name).font(.system(size: 16, weight: .medium)).padding(.top, 9); Spacer(); Dot(icon: over ? "arrow.up.right" : icon) }
            Spacer(minLength: 14)
            Text("“\(say)”").font(.system(size: 13.5)).lineSpacing(1.5).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(ink).padding(.leading, 18).padding(.trailing, 11).padding(.top, 11).padding(.bottom, 17)
        .frame(maxWidth: .infinity, minHeight: 146, maxHeight: 146, alignment: .topLeading).tile(color, 28)
        .contentShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .scaleEffect(over ? 1.015 : 1).animation(.smooth(duration: 0.18), value: over).onHover { over = $0 }
    }
}

/// Past conversations. Any of them can be picked up again.
struct TalkList: View {
    @ObservedObject var memory = Memory.shared
    @ObservedObject var talk = Operator.shared.talk
    private struct Past: Identifiable { let id: UUID, chat: UUID?, entries: [Entry] }
    private var past: [Past] {
        var order: [UUID] = [], groups: [UUID: Past] = [:]
        for entry in memory.store.history {
            let key = entry.chat ?? entry.id
            if groups[key] == nil { order.append(key) }
            groups[key] = Past(id: key, chat: entry.chat, entries: (groups[key]?.entries ?? []) + [entry])
        }
        return order.prefix(12).compactMap { groups[$0] }
    }
    var body: some View {
        if !memory.store.history.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Conversations").font(.system(size: 17, weight: .medium)); Spacer()
                    Button("Clear all") { memory.store.history = [] }.buttonStyle(.plain).font(.system(size: 13)).foregroundStyle(Look.text3)
                }.padding(.horizontal, 4)
                ForEach(past) { item in
                    let first = item.entries.last!, last = item.entries.first!
                    HStack(spacing: 14) {
                        Dot(icon: item.entries.count > 1 ? "bubble.left.and.bubble.right" : "bubble.left", size: 44, fill: Look.tile)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(first.request).font(.system(size: 15, weight: .medium)).lineLimit(1)
                            Text("\(item.entries.count == 1 ? "1 request" : "\(item.entries.count) requests"), \(last.date.formatted(.relative(presentation: .named)))").font(.system(size: 13)).foregroundStyle(Look.text3)
                        }
                        Spacer(minLength: 8)
                        if let chat = item.chat {
                            if chat == talk.id, !talk.turns.isEmpty { Text("Current").font(.system(size: 13, weight: .medium)).foregroundStyle(Look.text2).padding(.horizontal, 16).frame(height: 32).background(Look.tile, in: Capsule()) }
                            else { Button { Operator.shared.resume(chat); (NSApp.delegate as? AppDelegate)?.showBar(focus: true) } label: { Text("Continue").font(.system(size: 13, weight: .medium)).foregroundStyle(Look.accent).padding(.horizontal, 16).frame(height: 32).background(Look.pale, in: Capsule()) }.buttonStyle(.plain) }
                        }
                    }.padding(.vertical, 9).padding(.horizontal, 4)
                    if item.id != past.last?.id { Rectangle().fill(Look.line).frame(height: 1).padding(.leading, 62) }
                }
            }
        }
    }
}

/// One person: a line to read, and the details behind it.
struct PersonRow: View {
    @Binding var person: Person
    let open: Bool, toggle: () -> Void, remove: () -> Void
    private var summary: String { [person.relation, person.company, person.email, person.phone].filter { !$0.isEmpty }.joined(separator: "  ·  ") }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: 12) {
                    Text(person.name.isEmpty ? "New person" : person.name).font(.system(size: 14, weight: .medium)).lineLimit(1)
                    Text(summary).font(.system(size: 13)).foregroundStyle(Look.text3).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(Look.text3).rotationEffect(.degrees(open ? 180 : 0))
                }.padding(.horizontal, 22).frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("\(person.name.isEmpty ? "New person" : person.name), \(open ? "hide" : "show") details")
            if open {
                VStack(alignment: .leading, spacing: 0) {
                    row("Name", "Full name", $person.name)
                    row("Also called", "Nicknames, or how it’s heard. Use commas", $person.also)
                    row("Your", "accountant, sister, manager", $person.relation)
                    row("Works at", "Company", $person.company)
                    row("Email", "name@example.com", $person.email)
                    row("WhatsApp number", "+91 and the number", $person.phone)
                    row("WhatsApp name", "Only if their chat has another name", $person.chat)
                    HStack(spacing: 12) {
                        Text("“Tell them …” uses").font(.system(size: 13)).foregroundStyle(Look.text2).frame(width: 130, alignment: .leading)
                        Picker("“Tell them …” uses", selection: $person.way) { Text("Automatic").tag(""); Text("WhatsApp").tag("whatsapp"); Text("Email").tag("email") }.labelsHidden().pickerStyle(.segmented).fixedSize()
                        Spacer()
                        Button("Delete", action: remove).buttonStyle(.plain).font(.system(size: 13)).foregroundStyle(Look.text2).accessibilityLabel("Delete \(person.name)")
                    }.frame(minHeight: 44)
                }.padding(.horizontal, 22).padding(.bottom, 6)
            }
        }
    }
    private func row(_ title: String, _ hint: String, _ text: Binding<String>) -> some View {
        HStack(spacing: 12) {
            Text(title).font(.system(size: 13)).foregroundStyle(Look.text2).frame(width: 130, alignment: .leading)
            TextField("", text: text, prompt: Text(hint).foregroundStyle(Look.text3)).textFieldStyle(.plain).font(.system(size: 14)).accessibilityLabel(title)
        }.frame(minHeight: 36)
    }
}

struct YouPage: View {
    @State var shown: UUID?
    @ObservedObject var memory = Memory.shared
    @ObservedObject var tappy = Operator.shared
    var body: some View {
        PageBody(title: "About you", lead: "Tappy uses this to fill forms and sign emails. It’s saved in one file on this Mac. Leave out passwords and card numbers.") {
            Card(title: "Details") {
                Each($memory.store.facts) { $fact in
                    HStack(spacing: 12) {
                        Field(label: "Label", text: $fact.label).foregroundStyle(Look.text2).frame(width: 130)
                        Field(label: "Not set", text: $fact.value)
                        remove { memory.store.facts.removeAll { $0.id == fact.id } }
                    }.padding(.horizontal, 22).frame(minHeight: 40)
                    Line()
                }
                add("Add a detail") { memory.store.facts.append(Fact()) }
            }
            Card(title: "People") {
                Text("Say “tell my accountant I’ll be late” or “email Sam from Kestrel”. Tappy asks when two people fit or something is missing.").font(.system(size: 13)).foregroundStyle(Look.text3)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 22).padding(.vertical, 10)
                Line()
                Each($memory.store.people) { $person in
                    PersonRow(person: $person, open: shown == person.id, toggle: { shown = shown == person.id ? nil : person.id }) { memory.store.people.removeAll { $0.id == person.id } }
                    Line()
                }
                add("Add a person") { let new = Person(); memory.store.people.append(new); shown = new.id }
            }
            Card(title: "Dictionary") {
                Text("Names and words Tappy should write your way. Press the microphone and say one once, so Tappy learns how it sounds from you. The names above are already included.").font(.system(size: 13)).foregroundStyle(Look.text3)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 22).padding(.vertical, 10)
                Line()
                Each($memory.store.terms) { $term in
                    HStack(spacing: 12) {
                        Field(label: "Right spelling", text: $term.word).frame(width: 210)
                        Field(label: "Heard as (optional)", text: $term.heard)
                        Button { tappy.teach(term.id) } label: { Image(systemName: tappy.teaching == term.id ? "waveform" : "mic").font(.system(size: 14)).foregroundStyle(tappy.teaching == term.id ? .white : Look.accent).frame(width: 30, height: 30).background(tappy.teaching == term.id ? Look.blue : Look.raised, in: Circle()) }
                            .buttonStyle(.plain).disabled(term.word.isEmpty).help("Say it once, so Tappy learns how you say it").accessibilityLabel("Say “\(term.word)” so Tappy learns it")
                        remove { memory.store.terms.removeAll { $0.id == term.id } }
                    }.padding(.horizontal, 22).frame(minHeight: 40)
                    Line()
                }
                if !tappy.taught.isEmpty { Text(tappy.taught).font(.system(size: 13)).foregroundStyle(Look.text2).padding(.horizontal, 22).padding(.vertical, 10); Line() }
                add("Add a word") { memory.store.terms.append(Term()) }
            }
            if !memory.store.notes.isEmpty {
                Card(title: "Things you asked me to remember") {
                    Each($memory.store.notes) { $note in
                        HStack { Field(label: "Note", text: $note.value); remove { memory.store.notes.removeAll { $0.id == note.id } } }.padding(.horizontal, 22).frame(minHeight: 40)
                    }
                }
            }
        }
    }
    private func add(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: "plus").font(.system(size: 14)).foregroundStyle(Look.accent).frame(maxWidth: .infinity, minHeight: 40, alignment: .leading).padding(.horizontal, 22).contentShape(Rectangle()) }.buttonStyle(.plain)
    }
    private func remove(_ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: "minus.circle").foregroundStyle(Look.text3) }.buttonStyle(.plain).accessibilityLabel("Remove")
    }
}

struct RoutinesPage: View {
    @ObservedObject var memory = Memory.shared
    var body: some View {
        PageBody(title: "Routines", lead: "Give several requests one name, one request per line. Say the name to run them in order.") {
            Each($memory.store.routines) { $routine in
                Card {
                    HStack(spacing: 10) {
                        TextField("", text: $routine.name, prompt: Text("Name").foregroundStyle(Look.text3)).textFieldStyle(.plain).font(.system(size: 15, weight: .semibold)).accessibilityLabel("Routine name")
                        Button("Run") { let name = routine.name; Operator.shared.run(name) }.buttonStyle(MainButton(quiet: true)).disabled(routine.lines.isEmpty || routine.name.isEmpty)
                        Button { memory.store.routines.removeAll { $0.id == routine.id } } label: { Image(systemName: "trash").foregroundStyle(Look.text3) }.buttonStyle(.plain).accessibilityLabel("Delete routine")
                    }.padding(.horizontal, 22).padding(.top, 11)
                    TextField("", text: $routine.steps, prompt: Text("open Outlook\nopen WhatsApp").foregroundStyle(Look.text3), axis: .vertical)
                        .textFieldStyle(.plain).font(.system(size: 14)).lineSpacing(4).lineLimit(2...10).padding(.horizontal, 22).padding(.vertical, 11).accessibilityLabel("Steps")
                }
            }
            Button("Add a routine") { memory.store.routines.append(Routine()) }.buttonStyle(MainButton(quiet: true, onPage: true))
        }
    }
}

struct SettingsPage: View {
    @ObservedObject var engine = Engine.shared
    @AppStorage("hotkey") private var hotkey = 0
    @AppStorage("followUp") private var followUp = 90.0
    @AppStorage("chatMinutes") private var chatMinutes = 10
    @AppStorage("keepHistory") private var keepHistory = true
    @AppStorage("barEdge") private var barEdge = "top"
    @AppStorage("hideBar") private var hideBar = true
    @AppStorage("askAlways") private var askAlways = false
    @AppStorage("mail") private var mail = "default"
    @AppStorage("language") private var language = ""
    @AppStorage("pointer") private var pointer = true
    @AppStorage("speaks") private var speaks = true
    @AppStorage("pause") private var pause = Voice.usualPause
    @AppStorage("ears") private var ears = "parakeet"
    @AppStorage("secondEars") private var secondEars = true
    @AppStorage("restMinutes") private var restMinutes = 0
    @AppStorage("wake") private var wake = true
    @AppStorage("guided") private var guided = true
    @State private var login = SMAppService.mainApp.status == .enabled
    @State private var languages: [Locale] = []

    var body: some View {
        PageBody(title: "Settings", lead: "Tappy runs on this Mac. Emails, messages and chatbot prompts go only to the service you name.") {
            Card(title: "Voice") {
                Row(title: "Listen for “Hey Tappy”", detail: "Keeps the microphone on, so macOS shows its orange dot. Sound is checked on this Mac and never saved.") { Toggle("Listen for “Hey Tappy”", isOn: $wake).labelsHidden().toggleStyle(.switch).onChange(of: wake) { Operator.shared.wakeChanged() } }
                Line()
                Row(title: "Shortcut", detail: "Hold to talk, or tap and pause.") {
                    Choice(title: "Shortcut", value: $hotkey, options: HotKey.choices.enumerated().map { ($1.name, $0) }).onChange(of: hotkey) { HotKey.shared.register() }
                }
                Line()
                Row(title: "Language") {
                    Choice(title: "Language", value: $language, options: [("Same as this Mac", "")] + languages.map { (Locale.current.localizedString(forIdentifier: $0.identifier) ?? $0.identifier, $0.identifier) })
                }
                Line()
                Row(title: "Speech to text", detail: "Parakeet is fast and understands English. Apple’s is used for other languages. Both run on this Mac.") {
                    Choice(title: "Speech to text", value: $ears, options: [("Parakeet", "parakeet"), ("Apple", "apple")]).onChange(of: ears) { Task { try? await Parakeet.shared.prepare(download: true) }; Operator.shared.voice.cancel() }
                }
                Line()
                Row(title: "Check its name with Whisper", detail: "Helps Tappy hear “Hey Tappy” in more voices. Uses about 1.6 GB of memory on this Mac.") { Toggle("Check its name with Whisper", isOn: $secondEars).labelsHidden().toggleStyle(.switch).disabled(!Whisper.installed).onChange(of: secondEars) { Task { if Whisper.on { await Whisper.shared.prepare() } else { await Whisper.shared.stop() } } } }
                Line()
                Row(title: "Speak short replies", detail: Speech.voice == nil ? "macOS doesn’t let Tappy use the American Siri voice, so replies are only written for now." : "Answers, questions and problems, in the American Siri voice. Say “stop” or press Esc to cut it short.") { Toggle("Speak short replies", isOn: Speech.voice == nil ? .constant(false) : $speaks).labelsHidden().toggleStyle(.switch).disabled(Speech.voice == nil).onChange(of: speaks) { Speech.shared.stop() } }
                Line()
                Row(title: "Silence before it starts", detail: "Tappy waits until no voice is heard for this long. If you go on, it stops and listens again.") {
                    Choice(title: "Pause", value: $pause, options: [("2 seconds", 2.0), ("2.5 seconds", Voice.usualPause), ("3 seconds", 3.0)])
                }
                Line()
                Row(title: "Keep the conversation open", detail: "Say “Hey Tappy” once, then just keep talking. It’s needed again after this much silence.") {
                    Choice(title: "Keep the conversation open", value: $followUp, options: [("Off", 0), ("30 seconds", 30), ("1 minute", 60), ("90 seconds", 90), ("2 minutes", 120)])
                }
            }
            Card(title: "Conversations") {
                Row(title: "Start a new one after", detail: "Quiet time before Tappy lets go of what was said and clears the model’s working memory. You can also say “new conversation”.") {
                    Choice(title: "Start a new one after", value: $chatMinutes, options: [("5 minutes", 5), ("10 minutes", 10), ("20 minutes", 20), ("Only when I ask", 0)]).onChange(of: chatMinutes) { Operator.shared.talk.plan() }
                }
                Line()
                Row(title: "Save past conversations", detail: "Your requests and Tappy’s answers, on this Mac only, so you can continue one later.") { Toggle("Save past conversations", isOn: $keepHistory).labelsHidden().toggleStyle(.switch) }
            }
            Card(title: "The bar") {
                Row(title: "Place", detail: "Drag the bar to put it anywhere else.") {
                    Choice(title: "Place", value: $barEdge, options: [("Top", "top"), ("Bottom", "bottom")]).onChange(of: barEdge) { (NSApp.delegate as? AppDelegate)?.resetPlace() }
                }
                Line()
                Row(title: "Hide it when it’s done", detail: "The shortcut brings it back.") { Toggle("Hide it when it’s done", isOn: $hideBar).labelsHidden().toggleStyle(.switch) }
            }
            Card(title: "Acting for you") {
                Row(title: "Show where Tappy is working", detail: "A blue cursor glides to each button and box before Tappy uses it.") { Toggle("Show where Tappy is working", isOn: $pointer).labelsHidden().toggleStyle(.switch) }
                Line()
                Row(title: "Ask before every action", detail: "Tappy always asks before it sends, pays, deletes or agrees to something.") { Toggle("Ask before every action", isOn: $askAlways).labelsHidden().toggleStyle(.switch) }
                Line()
                Row(title: "Write emails in") { Choice(title: "Write emails in", value: $mail, options: [("Default mail app", "default"), ("Gmail in the browser", "gmail"), ("Outlook on the web", "outlook")]) }
            }
            Card(title: "Model") {
                EngineRow()
                Line()
                Row(title: "Free its memory after", detail: "The model uses about 4 GB while it’s loaded. If this Mac runs short, Tappy always lets go of it.") { Choice(title: "Free its memory after", value: $restMinutes, options: [("10 minutes", 10), ("30 minutes", 30), ("2 hours", 120), ("Never", 0)]) }
            }
            AppsCard()
            Card(title: "What macOS allows") { AccessRows() }
            Card { Row(title: "First steps", detail: "The welcome, and what each permission is for. Nothing you’ve set changes.") { Button("Show again") { guided = false }.buttonStyle(MainButton(quiet: true)) } }
            Card { Row(title: "Open at login") { Toggle("Open at login", isOn: $login).labelsHidden().toggleStyle(.switch).onChange(of: login) { _, on in
                do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch { login = SMAppService.mainApp.status == .enabled }
            } } }
        }.task { languages = await SpeechTranscriber.supportedLocales.sorted { $0.identifier < $1.identifier } }
    }
}
