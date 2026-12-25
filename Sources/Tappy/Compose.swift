import AppKit
import ScreenCaptureKit
import Vision

/// What was on screen when the user began to talk. It stays in memory, on this
/// Mac, and is dropped once the request is over.
struct Glimpse: @unchecked Sendable {
    var bundle = "", app = "", window = "", text = "", selection = ""
    var frame = CGRect.zero
    /// Where pictures are, in screen coordinates.
    var pictures: [CGRect] = []
    var shot: CGImage?
    let date = Date()

    /// Text inside the pictures: codes, tickets, scanned letters. Read only
    /// when it's needed.
    func pictureText() async -> String {
        guard let shot, !frame.isEmpty, !pictures.isEmpty || text.count < 60 else { return "" }
        let everything = text.count < 60, known = Self.flat(text), frame = frame, pictures = pictures
        return await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            // Correcting the spelling would change codes.
            request.usesLanguageCorrection = false
            guard (try? VNImageRequestHandler(cgImage: shot).perform([request])) != nil else { return "" }
            let lines = (request.results ?? []).compactMap { found -> String? in
                guard let best = found.topCandidates(1).first, best.confidence > 0.3 else { return nil }
                let box = found.boundingBox, middle = CGPoint(x: frame.minX + box.midX * frame.width, y: frame.minY + (1 - box.midY) * frame.height)
                guard everything || pictures.contains(where: { $0.contains(middle) }), !known.contains(Self.flat(best.string)) else { return nil }
                return best.string
            }
            return String(lines.joined(separator: "\n").prefix(3000))
        }.value
    }
    static func flat(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }

    static func take(_ app: NSRunningApplication?, picture: Bool = true) async -> Glimpse? {
        guard let app, Permit.allows(app), !ScreenReader.hidden else { return nil }
        var glimpse = await Task.detached(priority: .userInitiated) { Reader(app).read() }.value
        guard picture, CGPreflightScreenCaptureAccess() else { return glimpse }
        let frame = glimpse.frame, pid = app.processIdentifier
        glimpse.shot = try? await ScreenReader.within(4, "no picture") { try await shoot(pid, frame) }
        return glimpse
    }
    private static func shoot(_ pid: pid_t, _ frame: CGRect) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let windows = content.windows.filter { $0.owningApplication?.processID == pid && $0.windowLayer == 0 && $0.frame.width > 80 }
        guard let window = windows.first(where: { abs($0.frame.minX - frame.minX) < 3 && abs($0.frame.minY - frame.minY) < 3 }) else { throw Problem("no window") }
        let config = SCStreamConfiguration()
        // Small print needs every pixel there is.
        config.width = Int(window.frame.width * 2); config.height = Int(window.frame.height * 2); config.showsCursor = false
        return try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: config)
    }

    /// Reads the whole page or email, also what is scrolled out of sight. The
    /// usual reader stops at what fits on screen.
    private final class Reader {
        private static let attributes = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute]
        private let app: NSRunningApplication
        private var glimpse = Glimpse(), text = "", nodes = 0, line: CGFloat = -1, deadline = Date()
        init(_ app: NSRunningApplication) { self.app = app }

        func read() -> Glimpse {
            glimpse.bundle = ScreenReader.testing.flatMap { app.processIdentifier == getpid() ? $0.id : nil } ?? app.bundleIdentifier ?? ""
            glimpse.app = ScreenReader.testing.flatMap { app.processIdentifier == getpid() ? $0.name : nil } ?? app.localizedName ?? ""
            let root = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(root, 1)
            if let focused = AX.element(root, kAXFocusedUIElementAttribute), AX.string(focused, kAXSubroleAttribute) != "AXSecureTextField" { glimpse.selection = String(AX.string(focused, kAXSelectedTextAttribute).prefix(4000)) }
            guard let window = AX.element(root, kAXFocusedWindowAttribute) ?? AX.element(root, kAXMainWindowAttribute) ?? AX.elements(root, kAXWindowsAttribute).first else { return glimpse }
            glimpse.window = AX.string(window, kAXTitleAttribute); glimpse.frame = AX.frame(window) ?? .zero
            deadline = Date().addingTimeInterval(3)
            // A web page says which part is the page itself.
            let main = ScreenReader.isBrowser(glimpse.bundle) ? landmark(window, 0) : nil
            walk(main ?? window, 0, web: main != nil)
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            glimpse.text = text.count > 14000 ? text.prefix(10000) + "\n[…]\n" + text.suffix(4000) : text
            return glimpse
        }
        private func landmark(_ element: AXUIElement, _ depth: Int) -> AXUIElement? {
            nodes += 1
            guard depth < 30, nodes < 1500, Date() < deadline else { return nil }
            if AX.string(element, kAXSubroleAttribute) == "AXLandmarkMain" { return element }
            for child in AX.elements(element, kAXChildrenAttribute) { if let found = landmark(child, depth + 1) { return found } }
            return nil
        }
        private func walk(_ element: AXUIElement, _ depth: Int, web: Bool) {
            nodes += 1
            guard depth < 70, nodes < 12000, text.count < 60000, Date() < deadline else { return }
            var out: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, Self.attributes as CFArray, [], &out) == .success, let raw = out as? [CFTypeRef], raw.count == Self.attributes.count else { return }
            let role = AX.text(raw[0]), web = web || role == "AXWebArea"
            guard AX.text(raw[1]) != "AXSecureTextField", !["AXScrollBar", "AXMenuBar", "AXToolbar", "AXSplitter"].contains(role) else { return }
            // Lists beside an email are other emails. On a page they are the page.
            if !web, ["AXTable", "AXOutline", "AXList"].contains(role) { return }
            let frame = AX.point(raw[5]).flatMap { p in AX.size(raw[6]).map { CGRect(origin: p, size: $0) } } ?? .zero
            if role == "AXImage", frame.width >= 60, frame.height >= 24 { glimpse.pictures.append(frame) }
            let value = AX.text(raw[4]), children = raw[7] as? [AXUIElement] ?? []
            if role == "AXStaticText" || ["AXTextArea", "AXTextField"].contains(role) && !value.isEmpty {
                add(value.isEmpty ? AX.text(raw[3]) : value, frame); return
            }
            if children.isEmpty, role == "AXLink" || role == "AXImage" { add(AX.text(raw[2]).isEmpty ? AX.text(raw[3]) : AX.text(raw[2]), frame); return }
            for child in children { walk(child, depth + 1, web: web) }
        }
        private func add(_ words: String, _ frame: CGRect) {
            let words = words.filter { !"\u{200B}\u{200E}\u{200F}\u{FFFC}".contains($0) }
            guard !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            text += (text.isEmpty ? "" : abs(frame.minY - line) > 4 ? "\n" : " ") + words
            line = frame.minY
        }
    }
}

/// “Draft a reply to this email saying …”
enum Reply {
    /// Who the reply is for when a name was said, "" when it's whoever wrote.
    /// Nil when it's not one plain reply.
    static func read(_ words: String) -> String? {
        let said = Quick.clean(words)
        let start = "^(?:(?:ok|okay|so|now|then|and|also|yeah|please|just|can you|could you|i (?:need|want) (?:you )?to|help me)[,\\s]+)*"
        let verb = "(?:(?:draft|write|compose|make|prepare|create)\\s+(?:me\\s+|up\\s+)?(?:an?|the|my)?\\s*(?:(?!about|note|for|on|of|to)[\\w-]+,?\\s+){0,3}?(?:reply|response|answer)\\b|(?:reply|respond|write back)\\b|answer (?:this|that|the|her|his|their)\\s+(?:e-?mail|mail|message)\\b)"
        let options: String.CompareOptions = [.regularExpression, .caseInsensitive]
        guard let hit = said.range(of: start + verb, options: options) else { return nil }
        guard said.range(of: "\\b(whatsapp|slack|telegram|signal|imessage|teams|discord|messenger|instagram|linkedin|reply all|everyone|chat ?gpt|claude|gemini)\\b", options: options) == nil else { return nil }
        // A second job, or sending it too, is for the model.
        guard said.range(of: "\\b(?:and|then)(?: then)? (?:send (?:it|that|this|the)|open|play|close|search|pause|launch|scroll|delete|archive|forward|go to|message)\\b|\\bsend it\\b", options: options) == nil else { return nil }
        let rest = said[hit.upperBound...]
        guard let to = rest.range(of: "^\\s+(?:back\\s+)?to\\s+[\\p{L}'’.-]+", options: [.regularExpression]) else { return "" }
        let name = String(rest[to].split(separator: " ").last ?? "")
        return name.first?.isUppercase == true && !["I", "It", "This", "That", "The", "Email"].contains(name) ? name.replacingOccurrences(of: "['’]s$", with: "", options: .regularExpression) : ""
    }

    static func question(_ glimpse: Glimpse, _ pictures: String, _ words: String, _ facts: String, _ fix: String = "") -> String {
        (facts.isEmpty ? "" : "ABOUT THE USER\n\(facts)\n\n") + "THE EMAIL\n\(glimpse.text)\n\n" + (pictures.isEmpty ? "" : "TEXT IN ITS PICTURES\n\(pictures)\n\n") + (glimpse.selection.isEmpty ? "" : "THE PART THE USER MARKED\n\(glimpse.selection)\n\n") + "WHAT THE USER SAID\n\(words)" + (fix.isEmpty ? "" : "\n\n\(fix)") + "\n\nWrite the reply. It says what the user said and nothing more: no summary of the email, no promise they didn’t make."
    }

    /// “Make it shorter”, “add that I'm away”: a change to what was just written.
    static func isChange(_ words: String) -> Bool {
        let said = Quick.clean(words), options: String.CompareOptions = [.regularExpression, .caseInsensitive]
        guard said.range(of: "\\b(send|open|play|close|search|delete the|click|cart|calendar|reminder|notes?|file|folder)\\b", options: options) == nil else { return false }
        return said.range(of: "^(?:(?:ok|okay|and|also|now|then|please|just|actually|no|can you|could you)[,\\s]+)*(?:make (?:it|this|that|the (?:reply|email|text|tone|message|draft))|shorten|rephrase|reword|rewrite (?:it|this|that)|translate (?:it|this|that)|change (?!to\\b)|replace |remove |take out |leave out |add |mention |include |also say |say (?:that|it)|fix (?:it|the|this)|(?:shorter|longer|more \\w+|less \\w+|friendlier|warmer|politer)\\b)", options: options) != nil
    }

    static func tidy(_ text: String) -> String {
        var lines = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
        while let first = lines.first, first.range(of: "^\\s*(```.*|subject:.*|re:.*|)$", options: [.regularExpression, .caseInsensitive]) != nil { lines.removeFirst() }
        lines.removeAll { $0.hasPrefix("```") || $0.range(of: "^\\s*\\[[^\\]]+\\]\\s*$", options: .regularExpression) != nil }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// Numbers and codes in the reply that nobody gave.
    static func invented(_ text: String, from known: String) -> [String] {
        let known = Glimpse.flat(known)
        return text.split { !($0.isLetter || $0.isNumber || "-.,:/".contains($0)) }.map { $0.trimmingCharacters(in: .punctuationCharacters) }
            .filter { $0.filter(\.isNumber).count >= 3 && !known.contains(Glimpse.flat($0)) }
    }
}
