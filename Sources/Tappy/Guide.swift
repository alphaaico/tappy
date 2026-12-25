import SwiftUI

/// The first few minutes with Tappy: what it is, then one permission at a
/// time with the reason for it, then one harmless request. Every step can be
/// left for later, and all of it can be seen again from Settings.
enum GuideStep: Int, CaseIterable {
    case welcome, hear, apps, screen, people, ready

    var title: String {
        switch self {
        case .welcome: "Say it, and it’s done."
        case .hear: "Let Tappy hear you"
        case .apps: "Let Tappy use your apps"
        case .screen: "Let Tappy see the screen"
        case .people: "Help Tappy know people"
        case .ready: "Try it once"
        }
    }
    var lead: String {
        switch self {
        case .welcome: "Tappy opens apps, writes, fills in forms and sends messages for you. It listens and thinks on this Mac."
        case .hear: "The microphone turns your voice into text. That happens on this Mac, and the sound is never saved."
        case .apps: "Tappy presses buttons and types in your apps, the way you would. macOS asks you to allow that."
        case .screen: "Some buttons are only a picture, with no name Tappy can read. It then looks at the window on this Mac."
        case .people: "With Contacts, “message Priya” finds the right number."
        case .ready: "This only tells you the time. Nothing in your apps changes."
        }
    }
    var optional: Bool { self == .screen || self == .people }
    /// Behind the small question mark.
    var help: String {
        switch self {
        case .welcome: "Emails, messages and chatbot prompts go only to the service you name. Tappy asks before it sends, pays or deletes anything."
        case .hear: "While Tappy waits for “Hey Tappy”, macOS shows an orange dot. You can turn that off in Settings and use the shortcut instead."
        case .apps: "Without this, Tappy can still listen and answer, but it can’t do anything in other apps. You can change it in System Settings at any time."
        case .screen: "macOS calls this Screen & System Audio Recording. Tappy looks only when a step is unclear, and keeps no pictures. macOS may ask you to reopen Tappy."
        case .people: "Tappy looks someone up only when you name them. You can also add people yourself under About you."
        case .ready: "If nothing happens, check that the microphone is on, or press the shortcut and talk."
        }
    }
    @MainActor func isOn(_ access: Access) -> Bool {
        switch self {
        case .hear: access.microphone
        case .apps: access.control
        case .screen: access.picture
        case .people: access.contacts
        default: true
        }
    }
}

struct GuideView: View {
    @State var step: GuideStep = .welcome
    /// Set for pictures and checks.
    var worked: Bool? = nil
    var finish: () -> Void = {}
    @ObservedObject private var access = Access.shared
    @ObservedObject private var engine = Engine.shared
    @ObservedObject private var tappy = Operator.shared
    @AppStorage("hotkey") private var hotkey = 0
    @AppStorage("wake") private var wake = true
    @State private var helping = false
    @State private var answer = ""
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 44) {
                words.frame(maxWidth: .infinity, alignment: .leading)
                picture.frame(width: 380, height: 470)
            }.frame(maxWidth: 900, maxHeight: .infinity).padding(.horizontal, 40)
            footer.padding(.horizontal, 40).padding(.bottom, 30)
        }
        .onAppear(perform: access.check).onReceive(timer) { _ in access.check() }
        .onChange(of: tappy.mode) { _, mode in if step == .ready, case .answer(let said, _) = mode { answer = said } }
        .onChange(of: access.control) { _, on in if on, step == .apps { NSApp.activate() } }
    }

    // MARK: The left side

    private var words: some View {
        VStack(alignment: .leading, spacing: 0) {
            if step.optional { Text("Optional").font(.system(size: 13, weight: .medium)).foregroundStyle(Look.blue).padding(.horizontal, 12).frame(height: 28).background(Look.pale, in: Capsule()).padding(.bottom, 14) }
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(step.title).font(.system(size: 38, weight: .medium)).tracking(-1).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                Button { helping.toggle() } label: { Image(systemName: "questionmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(Look.text2).frame(width: 26, height: 26).background(Look.tile, in: Circle()) }
                    .buttonStyle(.plain).help("More about this").accessibilityLabel("More about this")
                    .popover(isPresented: $helping, arrowEdge: .bottom) { Text(step.help).font(.system(size: 13)).foregroundStyle(Look.ink).lineSpacing(2).fixedSize(horizontal: false, vertical: true).frame(width: 270, alignment: .leading).padding(16) }
            }
            Text(step.lead).font(.system(size: 16)).foregroundStyle(Look.text2).lineSpacing(3).fixedSize(horizontal: false, vertical: true).padding(.top, 12)
            detail.padding(.top, 24)
        }
    }

    @ViewBuilder private var detail: some View {
        switch step {
        case .welcome:
            if engine.installed(engine.model), engine.phase != .missing { fact("lock", "Works without the internet, once it’s set up") }
            else { VStack(spacing: 0) { EngineRow() }.padding(.vertical, 5).tile() }
        case .hear: allow("Turn on the microphone", access.askMicrophone)
        case .apps:
            VStack(alignment: .leading, spacing: 16) {
                if access.control { on(access.everything ? "On for every app" : "On for the apps you chose"); if !access.everything { Button("Add more apps", action: access.askControl).buttonStyle(MainButton(quiet: true, onPage: true)) } }
                else {
                    if #available(macOS 27.3, *) {
                        Text("In System Settings, press + and pick Tappy. Then you choose:").font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
                        way("square.grid.2x2", "Choose Apps", "Only the apps you add. Set each to Always, or macOS asks again every day.")
                        way("macwindow.on.rectangle", "Override System Protections", "Every app, with no more questions. That includes banking and passwords.")
                    } else { way("switch.2", "Find Tappy in the list and switch it on", "If it isn’t there, press + and pick it in Applications.") }
                    Button("Open System Settings", action: access.askControl).buttonStyle(MainButton())
                }
            }
        case .screen: allow("Turn on screen pictures", access.askPicture)
        case .people: allow("Turn on Contacts", access.askContacts)
        case .ready: practice
        }
    }
    @ViewBuilder private func allow(_ title: String, _ ask: @escaping () -> Void) -> some View {
        if step.isOn(access) { on("On") } else { Button(title, action: ask).buttonStyle(MainButton()) }
    }
    private func on(_ words: String) -> some View {
        Label(words, systemImage: "checkmark.circle.fill").font(.system(size: 15, weight: .medium)).foregroundStyle(Look.ok)
    }
    private func fact(_ icon: String, _ words: String) -> some View {
        HStack(spacing: 11) { Dot(icon: icon, size: 36, fill: Look.tile); Text(words).font(.system(size: 14, weight: .medium)) }
    }
    private func way(_ icon: String, _ title: String, _ why: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Dot(icon: icon, size: 38, fill: Look.tile)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 14.5, weight: .medium))
                Text(why).font(.system(size: 13)).foregroundStyle(Look.text2).fixedSize(horizontal: false, vertical: true)
            }.padding(.top, 1)
        }.accessibilityElement(children: .combine)
    }
    private var done: Bool { worked ?? !answer.isEmpty }
    @ViewBuilder private var practice: some View {
        VStack(alignment: .leading, spacing: 16) {
            if done { on("It works. That’s all there is to it.") }
            else if access.microphone {
                Text(wake ? "Say it out loud, or hold \(HotKey.choices[hotkey].name) and ask." : "Hold \(HotKey.choices[hotkey].name) and ask.").font(.system(size: 14, weight: .medium))
            } else { Text("The microphone is off, so type it this time.").font(.system(size: 14, weight: .medium)) }
            if !done { Button("Type it instead") { (NSApp.delegate as? AppDelegate)?.tryOut("What time is it?") }.buttonStyle(MainButton(quiet: true, onPage: true)) }
        }
    }

    // MARK: The right side

    @ViewBuilder private var picture: some View {
        switch step {
        case .welcome:
            VStack(alignment: .leading, spacing: 12) {
                Glyph(color: .white).frame(width: 92, height: 92)
                Spacer()
                ForEach(["Play my liked songs", "Tell Priya I’m running late", "Open Notes and write a shopping list"], id: \.self) { said("“\($0)”") }
            }.padding(28).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).tile(Look.blue, 34).accessibilityElement(children: .combine)
        case .hear:
            // The bar itself, not a drawing of it. With the microphone on it's
            // live, so it can be tried right here.
            VStack(spacing: 14) {
                if access.microphone { BarView(inPage: true) }
                else { BarView(inPage: true, demo: "Open Notes").allowsHitTesting(false).accessibilityHidden(true) }
                VStack(spacing: 5) {
                    Text("This is Tappy’s bar").font(.system(size: 17, weight: .medium))
                    Text(access.microphone ? (wake ? "It’s on. Say “Hey Tappy” and watch it." : "It’s on. Press its microphone and talk.") : "The waves move while it hears you.").font(.system(size: 14)).foregroundStyle(Look.text2).multilineTextAlignment(.center)
                }.padding(.horizontal, 28)
            }.frame(maxWidth: .infinity, maxHeight: .infinity).tile(Look.pale, 34)
        case .apps:
            VStack(alignment: .leading, spacing: 18) {
                Text("Apps on this Mac").font(.system(size: 15, weight: .medium))
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 18) {
                    ForEach(Access.common.prefix(9), id: \.id) { app in
                        let may = access.everything || access.allowed.contains(app.id)
                        VStack(spacing: 7) {
                            Image(nsImage: AppsCard.icon(app.id)).resizable().frame(width: 54, height: 54).opacity(may ? 1 : 0.45)
                                .overlay(alignment: .bottomTrailing) { if may { Image(systemName: "checkmark.circle.fill").font(.system(size: 19)).foregroundStyle(.white, Look.ok).offset(x: 5, y: 4) } }
                            Text(app.name.replacingOccurrences(of: "Microsoft ", with: "").replacingOccurrences(of: "Google ", with: "")).font(.system(size: 12)).foregroundStyle(Look.text2).lineLimit(1)
                        }.accessibilityElement(children: .ignore).accessibilityLabel("\(app.name), \(may ? "allowed" : "not allowed yet")")
                    }
                }
            }.padding(28).frame(maxWidth: .infinity, maxHeight: .infinity).tile(Look.tile, 34)
        case .screen:
            VStack(spacing: 16) {
                ForEach([("heart", "“Press the heart”"), ("paperclip", "“Attach a file”"), ("ellipsis", "“Click the three dots”")], id: \.0) { icon, words in
                    HStack(spacing: 14) { Dot(icon: icon, size: 50); Text(words).font(.system(size: 16, weight: .medium)); Spacer() }
                }
            }.padding(34).frame(maxWidth: .infinity, maxHeight: .infinity).tile(Look.pale, 34).accessibilityElement(children: .combine)
        case .people:
            VStack(alignment: .leading, spacing: 16) {
                said("“Message Priya that I’m on my way”")
                HStack(spacing: 13) {
                    Dot(icon: "person", size: 46, fill: Look.pale)
                    VStack(alignment: .leading, spacing: 2) { Text("Priya").font(.system(size: 15, weight: .medium)); Text("Found in Contacts").font(.system(size: 13)).foregroundStyle(Look.text2) }
                    Spacer()
                }.padding(14).tile(.white, 22)
            }.padding(28).frame(maxWidth: .infinity, maxHeight: .infinity).tile(Look.tile, 34).accessibilityElement(children: .combine)
        case .ready:
            VStack(alignment: .leading, spacing: 16) {
                Glyph(color: .white).frame(width: 64, height: 64)
                Spacer()
                Text(access.microphone && wake ? "“Hey Tappy, what time is it?”" : "“What time is it?”").font(.system(size: 28, weight: .medium)).tracking(-0.5).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
                if done { said(answer.isEmpty ? "It’s 9:41 AM." : answer) }
            }.padding(28).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).tile(Look.blue, 34).accessibilityElement(children: .combine)
        }
    }
    private func said(_ words: String) -> some View {
        Text(words).font(.system(size: 14.5, weight: .medium)).foregroundStyle(Look.ink).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 17).padding(.vertical, 12).background(.white, in: RoundedRectangle(cornerRadius: 21, style: .continuous))
    }

    // MARK: Moving on

    private var footer: some View {
        ZStack {
            HStack(spacing: 7) {
                ForEach(GuideStep.allCases, id: \.self) { one in Capsule().fill(one == step ? Look.ink : Look.ink.opacity(0.16)).frame(width: one == step ? 24 : 7, height: 7) }
            }.accessibilityElement(children: .ignore).accessibilityAddTraits(.isStaticText).accessibilityLabel("Step \(step.rawValue + 1) of \(GuideStep.allCases.count)")
            HStack {
                if step == .welcome { Button("Skip all", action: finish).buttonStyle(MainButton(quiet: true, onPage: true)) }
                else { Button("Back") { move(-1) }.buttonStyle(MainButton(quiet: true, onPage: true)) }
                Spacer()
                if step == .ready { Button("Start using Tappy", action: finish).buttonStyle(MainButton(quiet: !done, onPage: true)) }
                else if step.isOn(access) { Button("Continue") { move(1) }.buttonStyle(MainButton()).keyboardShortcut(.defaultAction) }
                else { Button("Not now") { move(1) }.buttonStyle(MainButton(quiet: true, onPage: true)) }
            }
        }.frame(maxWidth: 980)
    }
    private func move(_ by: Int) {
        helping = false
        guard let next = GuideStep(rawValue: step.rawValue + by) else { return }
        if step == .apps { AccessHelper.hide() }
        withAnimation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .smooth(duration: 0.3)) { step = next }
    }
}
