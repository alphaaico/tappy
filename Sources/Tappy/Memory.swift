import Foundation

struct Fact: Codable, Identifiable, Hashable {
    var id = UUID()
    var label = "", value = ""
}
/// A name or word to spell one way, and what it tends to be heard as.
struct Term: Codable, Identifiable, Hashable {
    var id = UUID()
    var word = "", heard = ""
}
struct Routine: Codable, Identifiable, Hashable {
    var id = UUID()
    var name = "", steps = ""
    var lines: [String] { steps.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
}
struct Entry: Codable, Identifiable, Hashable {
    var id = UUID()
    var date = Date()
    var request = "", result = ""
    var worked = true
    /// The conversation it was part of. Older entries have none.
    var chat: UUID?
}

/// What Tappy knows about the user. One private file on this Mac.
@MainActor
final class Memory: ObservableObject {
    static let shared = Memory()

    struct Store: Codable {
        var facts = ["Name", "Email", "Phone", "Address", "City", "Company", "Role"].map { Fact(label: $0) }
        var notes: [Fact] = []
        var people: [Person] = []
        var routines = [Routine(name: "Start my day", steps: "open Outlook\nopen WhatsApp")]
        var history: [Entry] = []
        var terms: [Term] = []
    }
    @Published var store: Store { didSet { save() } }
    private static let file = Engine.folder.appendingPathComponent("memory.json")
    private var pending: Task<Void, Never>?

    /// Checks work with made-up people, which must never reach the user's file.
    let checking = CommandLine.arguments.contains("--check")

    init() {
        store = checking ? Store() : (try? JSONDecoder().decode(Store.self, from: Data(contentsOf: Self.file))) ?? Store()
    }

    private func save() {
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { self?.write() }
        }
    }
    func write() {
        guard !checking, let data = try? JSONEncoder().encode(store) else { return }
        try? FileManager.default.createDirectory(at: Engine.folder, withIntermediateDirectories: true)
        try? data.write(to: Self.file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.file.path)
    }

    func remember(_ fact: String) { store.notes.append(Fact(label: "", value: fact)) }
    /// Whether past conversations are saved on this Mac.
    static var keeps: Bool { UserDefaults.standard.object(forKey: "keepHistory") as? Bool ?? true }
    func record(_ request: String, _ result: String, worked: Bool, chat: UUID? = nil) {
        guard Self.keeps else { return }
        store.history.insert(Entry(request: request, result: result, worked: worked, chat: chat), at: 0)
        if store.history.count > 100 { store.history.removeLast(store.history.count - 100) }
    }

    /// A small model gets “next Tuesday” wrong when it has to count.
    static func week(_ today: Date = Date()) -> String {
        "Coming days: " + (1...7).compactMap { Calendar.current.date(byAdding: .day, value: $0, to: today) }.map { $0.formatted(.dateTime.weekday(.wide).day().month(.wide)) }.joined(separator: ", ")
    }
    /// Everything saved, to compare against. The model gets `about(for:)`.
    var about: String {
        var lines = store.facts.filter { !$0.value.isEmpty && !$0.label.isEmpty }.map { "\($0.label): \($0.value)" }
        lines += store.notes.filter { !$0.value.isEmpty }.map { "- \($0.value)" }
        let people = store.people.filter { !$0.name.isEmpty }.map(\.line)
        if !people.isEmpty { lines.append("People: " + people.joined(separator: "; ")) }
        let spelled = store.terms.map(\.word).filter { !$0.isEmpty }.prefix(80)
        if !spelled.isEmpty { lines.append("Spell these exactly like this: " + spelled.joined(separator: ", ")) }
        lines.append("Today: \(Date().formatted(date: .complete, time: .shortened)). \(Self.week())")
        return lines.joined(separator: "\n")
    }

    static func match(_ people: [Person], _ wanted: String) -> [Person] {
        let exact = people.filter { plain($0.name) == wanted }
        if !exact.isEmpty { return exact }
        let words = Set(wanted.split(separator: " "))
        return people.filter { words.isSubset(of: Set(plain($0.name).split(separator: " "))) }
    }
    static func plain(_ name: String) -> String { plainName(name) }
}

extension Memory.Store {
    /// A file from an older version lacks the newer parts. The rest is kept.
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self), new = Memory.Store()
        facts = try box.decodeIfPresent([Fact].self, forKey: .facts) ?? new.facts
        notes = try box.decodeIfPresent([Fact].self, forKey: .notes) ?? []
        people = try box.decodeIfPresent([Person].self, forKey: .people) ?? []
        routines = try box.decodeIfPresent([Routine].self, forKey: .routines) ?? new.routines
        history = try box.decodeIfPresent([Entry].self, forKey: .history) ?? []
        terms = try box.decodeIfPresent([Term].self, forKey: .terms) ?? []
    }
}
