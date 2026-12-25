import SwiftUI

/// The small bar that floats over other apps.
struct BarView: View {
    @ObservedObject var tappy = Operator.shared
    @ObservedObject var voice = Operator.shared.voice
    @ObservedObject var engine = Engine.shared
    @ObservedObject var startup = Startup.shared
    var openMain: () -> Void = {}
    var hide: () -> Void = {}
    var resized: (CGSize) -> Void = { _ in }
    /// Inside a page: no wider than its place, and nothing to type in.
    var inPage = false
    /// What it looks like while it hears this, before there's a microphone.
    var demo: String? = nil
    @State private var text = ""
    @FocusState private var typing: Bool
    /// Clear room around the bar for its shadow.
    static let margin: CGFloat = 22
    /// Small while it rests, wider only when there's something to show.
    private var width: CGFloat { inPage ? min(336, demo == nil ? usual : 460) : usual }
    private var usual: CGFloat {
        if tappy.approval != nil || !text.isEmpty { return 460 }
        if hearing { return 460 }
        switch tappy.mode {
        case .idle where tappy.aside != nil: return 460
        case .idle: return tappy.followingUp ? 330 : 270
        case .working: return tappy.request.isEmpty ? 340 : 460
        case .answer(let said, let worked) where Self.isShort(said, worked): return 340
        default: return 460
        }
    }
    /// “Calendar is open.” needs no room of its own.
    static func isShort(_ said: String, _ worked: Bool) -> Bool { worked && said.count <= 30 && !said.contains("\n") }
    /// Someone has started to say the next thing.
    /// Whatever is heard is shown, so nobody has to guess what Tappy made of it.
    private var hearing: Bool { voice.transcribing || voice.listening && (!tappy.followingUp || voice.held || tappy.mode == .asking || !voice.words.isEmpty) }

    /// Changes when the bar opens, closes or shows something else.
    private var stage: String { "\(width) \(tappy.approval?.id.uuidString ?? "") \({ if case .answer(let said, _) = tappy.mode { return said }; return "" }()) \(drawer ?? "")" }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                Button(action: openMain) { Glyph(color: .white).frame(width: 22, height: 22).frame(width: 38, height: 38).background(.black, in: Circle()) }.buttonStyle(.plain).help("Open Tappy").accessibilityLabel("Open Tappy")
                middle.frame(maxWidth: .infinity, alignment: .leading)
                trailing
            }
            .padding(.horizontal, 7).frame(height: 52)
            if let drawer { said(drawer).transition(.opacity) }
            if let approval = tappy.approval { ask(approval).transition(.opacity) }
            else if case .answer(let said, let worked) = tappy.mode, !hearing, !Self.isShort(said, worked) { reply(said, worked).transition(.opacity) }
        }
        .frame(width: width)
        .foregroundStyle(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .blueGlass(26)
        .padding(Self.margin)
        .fixedSize()
        .animation(.smooth(duration: 0.26), value: stage)
        .onGeometryChange(for: CGSize.self, of: \.size) { resized($0) }
        .onChange(of: tappy.draft) { if !tappy.draft.isEmpty { text = tappy.draft; tappy.draft = ""; typing = true } }
        .onExitCommand { if tappy.busy || voice.listening || tappy.followingUp { tappy.stop() } else { tappy.dismiss(); hide() } }
    }

    @ViewBuilder private var middle: some View {
        if demo != nil {
            Text("Listening").font(.system(size: 14.5)).lineLimit(1)
        } else if tappy.mode == .asking {
            Text(asking).font(.system(size: 14.5)).foregroundStyle(.white.opacity(0.92))
        } else if hearing {
            Text(voice.transcribing ? "Transcribing" : tappy.dictating ? "Dictating. Say “stop dictation” to finish" : voice.expectsMore ? "Go on, I’m listening" : "Listening").font(.system(size: 14.5)).lineLimit(1)
        } else if case .working(let note) = tappy.mode {
            Text(note).font(.system(size: 14.5)).lineLimit(1)
        } else if tappy.mode == .idle, let aside = tappy.aside {
            Text(tappy.shown.note).font(.system(size: aside.skipped ? 12.5 : 14.5)).lineLimit(2)
        } else if case .answer(let said, let worked) = tappy.mode, Self.isShort(said, worked) {
            Label(said, systemImage: "checkmark").font(.system(size: 14.5)).lineLimit(1)
        } else if starting {
            Text("Starting…").font(.system(size: 14.5)).lineLimit(1)
        } else if inPage {
            Text(voice.standby && voice.open ? "Say “Hey Tappy”" : prompt).font(.system(size: 14.5)).lineLimit(1)
        } else {
            TextField("", text: $text)
                .textFieldStyle(.plain).font(.system(size: 14.5)).focused($typing)
                .onSubmit { let words = text; text = ""; tappy.run(words) }
                .background(alignment: .leading) { if text.isEmpty { Text(prompt).font(.system(size: 14.5)).foregroundStyle(.white.opacity(0.92)).lineLimit(1).padding(.leading, 2).allowsHitTesting(false).accessibilityHidden(true) } }
                .accessibilityLabel("Ask Tappy")
        }
    }
    /// Still loading, and nothing else going on. What is said now is heard all the same.
    private var starting: Bool { startup.active && tappy.mode == .idle && !voice.listening && text.isEmpty && !typing }
    /// The user's words, in full. It opens like a drawer as they speak.
    private var drawer: String? {
        if demo != nil { return demo }
        if hearing, tappy.mode != .asking { return voice.words.isEmpty ? nil : voice.words + (voice.expectsMore ? " …" : "") }
        if case .working = tappy.mode { return tappy.request.isEmpty ? nil : tappy.request }
        if tappy.mode == .idle, let aside = tappy.aside { return aside.words }
        return nil
    }
    private func said(_ words: String) -> some View {
        Text(words).font(.system(size: 15)).lineSpacing(3).lineLimit(hearing || demo != nil ? 8 : 4).truncationMode(hearing ? .head : .tail)
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 18).padding(.trailing, 18).padding(.top, 1).padding(.bottom, 15)
    }
    private var asking: String {
        if tappy.approval?.risk.needsHand == true { return "Waiting for you" }
        return voice.listening ? "Say yes or no" : voice.standby ? "Say “Hey Tappy, yes” or “no”" : "Waiting for you"
    }
    private var prompt: String {
        if tappy.followingUp { return "Just keep talking" }
        if Wake.on, voice.standby, !voice.open { return "Getting ready to listen…" }
        return voice.standby ? "Say “Hey Tappy” or type" : "Say it or type it"
    }

    @ViewBuilder private var trailing: some View {
        if demo != nil { Wave(level: 0.6).frame(width: 84, height: 32).padding(.trailing, 10) }
        else if voice.listening { Wave(level: voice.level).frame(width: hearing && tappy.mode != .asking ? 84 : 44, height: hearing ? 32 : 22) }
        else if voice.transcribing { Spinner() }
        else if case .working = tappy.mode { Spinner() }
        else if starting { Spinner().padding(.trailing, 14) }
        if demo != nil || starting {}
        else if voice.listening || voice.transcribing || tappy.busy || tappy.followingUp {
            Button { tappy.stop() } label: {
                RoundedRectangle(cornerRadius: 2.5).fill(Color.white).frame(width: 12, height: 12).frame(width: 38, height: 38).background(.white.opacity(0.18), in: Circle())
            }.buttonStyle(.plain).help(tappy.followingUp ? "End the conversation (Esc)" : "Stop (Esc)").accessibilityLabel(tappy.followingUp ? "End the conversation" : "Stop")
        } else {
            Button { tappy.listen() } label: {
                Image(systemName: "mic").font(.system(size: 16, weight: .medium)).foregroundStyle(Color(hex: 0x0A0A0C)).frame(width: 38, height: 38).background(.white, in: Circle())
            }.buttonStyle(.plain).help("Speak").accessibilityLabel("Speak")
        }
    }

    private func reply(_ said: String, _ worked: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if !worked { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.white).padding(.top, 2) }
            ScrollView { Text(LocalizedStringKey(said)).font(.system(size: 14.5)).lineSpacing(3).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                .frame(maxHeight: 220).fixedSize(horizontal: false, vertical: true).scrollIndicators(.hidden)
            Button { tappy.followingUp ? tappy.settle() : tappy.dismiss() } label: { Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.88)).frame(width: 24, height: 24) }
                .buttonStyle(.plain).accessibilityLabel("Dismiss")
        }
        .padding(.leading, 18).padding(.trailing, 12).padding(.top, 2).padding(.bottom, 16)
    }

    private func ask(_ approval: Approval) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(approval.title).font(.system(size: 16, weight: .medium)).fixedSize(horizontal: false, vertical: true)
            if !approval.detail.isEmpty {
                ScrollView { Text(approval.detail).font(.system(size: 14)).foregroundStyle(.white.opacity(0.92)).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 130).fixedSize(horizontal: false, vertical: true)
                    .padding(11).background(.white.opacity(0.13), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            HStack(spacing: 9) {
                Spacer()
                Button("Don’t \(approval.risk.verb.lowercased())") { tappy.decide(false) }.buttonStyle(BarButton(quiet: true))
                Button(approval.risk.verb) { tappy.decide(true) }.buttonStyle(BarButton())
            }
        }
        .padding(.horizontal, 18).padding(.top, 4).padding(.bottom, 16)
    }
}

/// Buttons inside the blue bar: white for yes, clear for no.
struct BarButton: ButtonStyle {
    var quiet = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13.5, weight: .medium)).padding(.horizontal, 18).frame(minHeight: 36)
            .foregroundStyle(quiet ? .white : Look.blue)
            .background(quiet ? .white.opacity(0.18) : .white.opacity(0.95), in: Capsule()).opacity(configuration.isPressed ? 0.75 : 1).contentShape(Capsule())
    }
}
