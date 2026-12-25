import Contacts
import Foundation

/// Someone the user knows. Everything but the name may be empty.
struct Person: Codable, Identifiable, Hashable {
    var id = UUID()
    var name = "", email = "", phone = ""
    /// Nicknames, and what the name tends to be heard as.
    var also = ""
    /// “accountant”, “sister”.
    var relation = ""
    var company = ""
    /// The name of their WhatsApp chat, when it's another one.
    var chat = ""
    /// “email” or “whatsapp” for “tell Neha …”. Empty leaves it to Tappy.
    var way = ""

    static func list(_ text: String) -> [String] { text.split(whereSeparator: { ",;".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
    var chatName: String { chat.isEmpty ? name : chat }
    /// One line for the model.
    var line: String {
        [name + (relation.isEmpty ? "" : " (the user’s \(relation))"), also.isEmpty ? "" : "also called \(also)", company.isEmpty ? "" : "works at \(company)", email, phone, way.isEmpty ? "" : "prefers \(way == "email" ? "email" : "WhatsApp")"]
            .filter { !$0.isEmpty }.joined(separator: ", ")
    }
}
extension Person {
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) throws -> String { try box.decodeIfPresent(String.self, forKey: key) ?? "" }
        self.init(id: try box.decodeIfPresent(UUID.self, forKey: .id) ?? UUID(), name: try text(.name), email: try text(.email), phone: try text(.phone), also: try text(.also),
                  relation: try text(.relation), company: try text(.company), chat: try text(.chat), way: try text(.way))
    }
}

/// Works out who is meant, without ever settling for a likely one in silence.
enum People {
    /// Those who fit, and whether only by sound.
    struct Fit { var people: [Person] = [], guessed = false }

    static func plain(_ text: String) -> String {
        Memory.plainName(text).split(separator: " ").map { ["mum": "mom", "mother": "mom", "mummy": "mom", "father": "dad", "boss": "manager", "attorney": "lawyer"][String($0)] ?? String($0) }.joined(separator: " ")
    }
    private static func words(_ text: String) -> [String] { plain(text).split(separator: " ").map(String.init) }

    /// By name, nickname, relation or company. By sound only when asked to.
    static func fit(_ said: String, in all: [Person], bySound: Bool = true) -> Fit {
        let all = all.filter { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty }
        let spoken = plain(said)
        // “Sam from Kestrel”, “the one at Bluepeak”
        if let cut = spoken.range(of: " (?:from|at|of|in|with) (?:the )?(?=\\S)", options: .regularExpression) {
            let who = String(spoken[..<cut.lowerBound]).replacingOccurrences(of: "^(?:the|that) ", with: "", options: .regularExpression), place = Set(spoken[cut.upperBound...].split(separator: " ").map(String.init))
            let there = all.filter { !$0.company.isEmpty && place.isSubset(of: Set(words($0.company))) }
            if !there.isEmpty { return ["one", "person", "guy", "lady"].contains(who) ? Fit(people: there) : fit(who, in: there, bySound: bySound) }
        }
        let wanted = spoken.replacingOccurrences(of: "^(?:my|our|the) (?=\\S)", with: "", options: .regularExpression)
        guard !wanted.isEmpty else { return Fit() }
        let mine = wanted != spoken
        let exact: [(Person) -> Bool] = [
            { plain($0.name) == wanted || !$0.chat.isEmpty && plain($0.chat) == wanted },
            { Person.list($0.also).contains { plain($0) == wanted } },
            { Person.list($0.relation).contains { plain($0) == wanted } },
        ]
        for step in mine ? [exact[2], exact[1], exact[0]] : exact { let found = all.filter(step); if !found.isEmpty { return Fit(people: found) } }
        // “My dentist” isn't Dennis.
        guard !mine else { return Fit() }
        let parts = Set(wanted.split(separator: " ").map(String.init))
        let part = all.filter { parts.isSubset(of: Set(words($0.name))) }
        if !part.isEmpty || !bySound { return Fit(people: part) }
        let heard = Array(wanted.split(separator: " ").map(String.init))
        guard wanted.filter(\.isLetter).count > 3, !Spelling.isOrdinary(wanted) else { return Fit() }
        let scored = all.map { person -> (Person, Double) in
            let best = ([person.name] + Person.list(person.also)).map { name -> Double in
                let name = words(name); guard name.count >= heard.count else { return 0 }
                return zip(heard, name).map { max(WhatsApp.alike($0, $1), $0.count > 3 && $1.count > 3 && hum($0) == hum($1) ? 0.85 : 0) }.min() ?? 0
            }.max() ?? 0
            return (person, best)
        }.filter { $0.1 >= 0.72 }.sorted { $0.1 > $1.1 }
        guard let top = scored.first else { return Fit() }
        return Fit(people: scored.filter { top.1 - $0.1 < 0.06 }.map(\.0), guessed: true)
    }

    /// “Nayha” and “Neha” differ only in how a vowel is written.
    private static func hum(_ word: String) -> String {
        word.replacingOccurrences(of: "[aeiouy]+", with: "a", options: .regularExpression)
    }

    /// Who an email is for: the part of the request that names them.
    static func addressee(_ request: String) -> Range<String.Index>? {
        let lead = "^\\W*(?:(?:ok|okay|so|now|then|and|also|please|just|hey|tappy|can you|could you|i (?:need|want) (?:you )?to|i['’]?d like (?:you )?to)[,\\s]+)*"
        let verbs = ["(?:send|write|draft|compose|start|prepare)(?: out| up)? (?:an? |the )?(?:new |quick |short |polite )*e-?mail (?:to|for) ", "(?:e-?mail|mail) (?:to )?"]
        for verb in verbs {
            guard let start = request.range(of: lead + verb, options: [.regularExpression, .caseInsensitive]) else { continue }
            let rest = request[start.upperBound...]
            guard rest.range(of: "^(?:him|her|them|me|it|this|that|these|those|everyone|app|page|address|settings|in|on|about|and)\\b", options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
            let end = rest.range(of: "[,:;.?!]?(?:\\s+(?:saying|say|says|that|about|asking|ask|telling|tell|and|to|with|regarding|on|using|through|via|for|in|letting|if|whether|subject|thanking|inviting)\\b|\\s+from (?:my|the|\\S+@)|[,:;.?!](?:\\s|$))|$", options: [.regularExpression, .caseInsensitive])?.lowerBound ?? rest.endIndex
            let who = rest[..<end]
            guard !who.isEmpty, who.split(separator: " ").count < 6, !who.contains("@") else { return nil }
            return start.upperBound..<end
        }
        return nil
    }

    /// “Tell my accountant I'll be late”: known people only, so “tell” can
    /// still mean anything else.
    static func told(_ request: String, _ find: (String) -> [Person]) -> (people: [Person], said: String, how: String, text: String)? {
        let clean = Quick.clean(request).replacingOccurrences(of: "^(?:(?:ok|okay|so|now|then|and|also|please|just|can you|could you)[,\\s]+)+", with: "", options: [.regularExpression, .caseInsensitive])
        guard let verb = clean.range(of: "^(?:tell|let|inform) (?=\\S)", options: [.regularExpression, .caseInsensitive]),
              clean.range(of: "\\b(?:and|then)(?: then)? (?:open|play|close|search|pause|launch|scroll|email|message|tell|send)\\b", options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
        let words = clean[verb.upperBound...].split(separator: " ").map(String.init)
        for count in stride(from: min(5, words.count - 1), through: 1, by: -1) {
            let name = words.prefix(count).joined(separator: " ")
            guard !["me", "us", "him", "her", "them"].contains(name.lowercased()) else { return nil }
            let people = find(name.trimmingCharacters(in: .punctuationCharacters)); guard !people.isEmpty else { continue }
            var rest = words.dropFirst(count).joined(separator: " "), how = "that"
            rest = rest.replacingOccurrences(of: "^know\\s+", with: "", options: [.regularExpression, .caseInsensitive])
            if let link = rest.range(of: "^(?:that|about|to)\\s+", options: [.regularExpression, .caseInsensitive]) { how = rest[link].trimmingCharacters(in: .whitespaces).lowercased(); rest.removeSubrange(link) }
            guard !rest.isEmpty else { return nil }
            return (people, name, how, rest)
        }
        return nil
    }

    /// Never kept, whoever asks: passwords, codes and card numbers.
    static func isSecret(_ text: String) -> Bool {
        if text.range(of: "\\b(?:pass ?words?|pass ?codes?|pass ?phrases?|pin(?: (?:code|number))?|cvv|cvc|otp|one[- ]time code|security code|(?:credit|debit|bank) card|card number|account number|api key|secret key|private key|recovery (?:key|phrase|code))\\b.{0,60}?(?:\\bis\\b|\\bare\\b|:|=|\\d{3})", options: [.regularExpression, .caseInsensitive]) != nil { return true }
        guard let find = try? NSRegularExpression(pattern: "(?<![\\d+])\\d(?:[ -]?\\d){12,18}(?!\\d)") else { return false }
        return find.matches(in: text, range: NSRange(text.startIndex..., in: text)).contains { hit in
            let digits = Range(hit.range, in: text)!, numbers = text[digits].compactMap(\.wholeNumberValue).reversed().enumerated()
            return numbers.reduce(0) { sum, next in sum + (next.offset % 2 == 0 ? next.element : next.element * 2 > 9 ? next.element * 2 - 9 : next.element * 2) } % 10 == 0
        }
    }
}

extension Memory {
    /// Who a spoken name means: people saved here, then Contacts, then by sound.
    func who(_ said: String) -> People.Fit {
        let saved = People.fit(said, in: store.people, bySound: false)
        if !saved.people.isEmpty { return saved }
        let contacts = inContacts(said)
        if !contacts.isEmpty { return People.Fit(people: contacts) }
        return People.fit(said, in: store.people)
    }
    func find(_ name: String) -> [Person] { who(name).people }
    /// Saved people only, and only if really named.
    func known(_ name: String) -> [Person] { People.fit(name, in: store.people, bySound: false).people }

    private func inContacts(_ name: String) -> [Person] {
        let wanted = Self.plain(name)
        guard !wanted.isEmpty, !checking, CNContactStore.authorizationStatus(for: .contacts) == .authorized else { return [] }
        let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey, CNContactEmailAddressesKey, CNContactPhoneNumbersKey] as [CNKeyDescriptor]
        let found = (try? CNContactStore().unifiedContacts(matching: CNContact.predicateForContacts(matchingName: name), keysToFetch: keys)) ?? []
        return Self.match(found.map {
            Person(name: "\($0.givenName) \($0.familyName)".trimmingCharacters(in: .whitespaces),
                   email: $0.emailAddresses.first.map { $0.value as String } ?? "", phone: $0.phoneNumbers.first?.value.stringValue ?? "")
        }, wanted)
    }

    /// What the model gets for one request: the user's own details, and only
    /// the people, notes and spellings that request is about.
    func about(for request: String) -> String {
        let asked = Set(People.plain(request).split(separator: " ").map(String.init))
        func touches(_ text: String) -> Bool { People.plain(text).split(separator: " ").contains { $0.count > 1 && asked.contains(String($0)) && !Self.common.contains(String($0)) } }
        var lines = store.facts.filter { !$0.value.isEmpty && !$0.label.isEmpty }.map { "\($0.label): \($0.value)" }
        // A handful of notes always goes along: “I'm vegetarian” matters to
        // requests that don't say so.
        let notes = store.notes.filter { !$0.value.isEmpty }, near = notes.count <= 8 ? notes : notes.filter { touches($0.value) } + notes.filter { !touches($0.value) }.suffix(4)
        lines += near.prefix(12).map { "- \($0.value)" }
        let people = store.people.filter { !$0.name.isEmpty && touches([$0.name, $0.also, $0.relation, $0.company, $0.chat].joined(separator: " ")) }.prefix(8).map(\.line)
        if !people.isEmpty { lines.append("People: " + people.joined(separator: "; ")) }
        let spelled = store.terms.map(\.word).filter { !$0.isEmpty && touches($0) }.prefix(20)
        if !spelled.isEmpty { lines.append("Spell these exactly like this: " + spelled.joined(separator: ", ")) }
        lines.append("Today: \(Date().formatted(date: .complete, time: .shortened)). \(Self.week())")
        return lines.joined(separator: "\n")
    }
    private static let common: Set<String> = ["the", "my", "is", "a", "an", "to", "of", "on", "in", "at", "and", "for", "it", "he", "she", "his", "her", "i", "me", "you", "that", "this", "with", "from", "send", "email", "message", "whatsapp", "work", "works"]

    private static let roles = "accountant|lawyer|manager|boss|assistant|doctor|dentist|landlord|landlady|tenant|sister|brother|wife|husband|partner|girlfriend|boyfriend|fianc[eé]e?|mom|mum|mother|dad|father|son|daughter|aunt|uncle|cousin|niece|nephew|grandmother|grandfather|(?:best )?friend|neighbou?r|teacher|tutor|coach|trainer|driver|cook|nanny|client|customer|supplier|colleague|co-?worker|teammate|designer|developer|architect|contractor|plumber|electrician|broker|agent|banker|investor|co-?founder|professor|supervisor|student|vet|therapist|barber|hairdresser|mechanic|flatmate|roommate|(?:mother|father|sister|brother)-in-law"

    /// “Remember that Malini is my accountant”: goes with the person, not in a
    /// loose note. nil when it's about something else.
    func learn(_ fact: String) -> String? {
        let fact = fact.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".!")))
        func full(_ pattern: String) -> [String]? {
            guard let regex = try? NSRegularExpression(pattern: "^(?:\(pattern))$", options: .caseInsensitive), let m = regex.firstMatch(in: fact, range: NSRange(fact.startIndex..., in: fact)) else { return nil }
            return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: fact).map { String(fact[$0]).trimmingCharacters(in: .whitespaces) } ?? "" }
        }
        /// Changes the one person meant, or adds them. nil if it's unclear who.
        func change(_ name: String, adding: Bool, _ edit: (inout Person) -> Void) -> Person? {
            let found = known(name)
            if found.count == 1, let place = store.people.firstIndex(where: { $0.id == found[0].id }) { edit(&store.people[place]); return store.people[place] }
            let words = name.split(separator: " ")
            guard found.isEmpty, adding, (1...4).contains(words.count), words.allSatisfy({ $0.first?.isUppercase == true }) else { return nil }
            var person = inContacts(name).count == 1 ? inContacts(name)[0] : Person(name: name); edit(&person); store.people.append(person); return person
        }
        func several(_ name: String) -> String? { let found = known(name); return found.count > 1 ? "Which one: \(found.map(\.name).joined(separator: ", "))? Say it again with the full name." : nil }
        if let m = full("(.+?) is my (\(Self.roles))") ?? full("my (\(Self.roles)) is (?:called |named )?(.+)").map({ [$0[0], $0[2], $0[1]] }) {
            if let which = several(m[1]) { return which }
            if let one = change(m[1], adding: true, { $0.relation = m[2].lowercased() }) { return "I’ll remember that \(one.name) is your \(one.relation)." }
        }
        if let m = full("(.+?)['’]s (?:e-?mail(?: address)?|mail) (?:is|address is) (\\S+@\\S+)") {
            if let which = several(m[1]) { return which }
            if let one = change(m[1], adding: true, { $0.email = m[2].lowercased() }) { return "I saved \(one.email) for \(one.name)." }
        }
        if let m = full("(.+?)['’]s (?:phone |whatsapp |mobile |cell )?number is (\\+?[\\d ()-]{7,20})") {
            if let which = several(m[1]) { return which }
            if let one = change(m[1], adding: true, { $0.phone = m[2] }) { return "I saved \(one.phone) for \(one.name)." + (one.phone.hasPrefix("+") ? "" : " Add the country code in About you, so WhatsApp can use it.") }
        }
        if let m = full("(.+?) works (?:at|for) (.+)") {
            if let which = several(m[1]) { return which }
            if let one = change(m[1], adding: true, { $0.company = m[2] }) { return "I’ll remember that \(one.name) works at \(one.company)." }
        }
        if let m = full("(.+?) (?:prefers|likes|wants) (?:to get )?(e-?mails?|whatsapp)(?: messages)?") {
            if let which = several(m[1]) { return which }
            if let one = change(m[1], adding: false, { $0.way = m[2].lowercased().hasPrefix("w") ? "whatsapp" : "email" }) { return "I’ll use \(one.way == "email" ? "email" : "WhatsApp") when you say “tell \(one.name.split(separator: " ")[0])”." }
        }
        if let m = full("(.+?) is (?:also (?:called|known as)|called) (.+)") ?? full("i call (.+?) (\\S+)") {
            if let which = several(m[1]) { return which }
            if let one = change(m[1], adding: false, { $0.also = Self.adding(m[2], to: $0.also) }) { return "I’ll remember that \(m[2]) is \(one.name)." }
        }
        return nil
    }
    static func adding(_ name: String, to list: String) -> String {
        let have = Person.list(list); return have.contains { plain($0) == plain(name) } ? list : (have + [name.replacingOccurrences(of: ",", with: "")]).joined(separator: ", ")
    }
    /// Only after the user said yes to it.
    func alias(_ heard: String, for chosen: String) {
        if let place = store.people.firstIndex(where: { Self.plain($0.name) == Self.plain(chosen) || !$0.chat.isEmpty && Self.plain($0.chat) == Self.plain(chosen) }) { store.people[place].also = Self.adding(heard, to: store.people[place].also) }
        else { store.people.append(Person(name: WhatsApp.letters(chosen), also: heard, chat: chosen)) }
    }
}
