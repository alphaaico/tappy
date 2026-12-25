import Foundation

/// One step the model can choose. The list of actions lives in
/// Resources/actions.json, which also builds the format the model is held to.
struct Action {
    let name: String
    let args: [String: Any]

    func string(_ key: String) -> String { (args[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    func int(_ key: String) -> Int? { (args[key] as? NSNumber)?.intValue }
    func flag(_ key: String) -> Bool { args[key] as? Bool ?? false }
    var fields: [(id: Int, text: String)] {
        (args["fields"] as? [[String: Any]] ?? []).compactMap {
            guard let id = ($0["id"] as? NSNumber)?.intValue, let text = $0["text"] as? String else { return nil }
            return (id, text)
        }
    }

    init(name: String, args: [String: Any] = [:]) {
        self.name = name; self.args = args
    }

    init?(json: String) {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let name = object["action"] as? String else { return nil }
        var rest = object
        rest["action"] = nil
        self.init(name: name, args: rest)
    }

    /// The same action on the same thing gives the same signature.
    var signature: String {
        let data = try? JSONSerialization.data(withJSONObject: args, options: [.sortedKeys])
        return name + (data.flatMap { String(data: $0, encoding: .utf8) } ?? "")
    }

    /// What the bar says while this runs.
    func note(in state: ScreenState) -> String {
        let target = int("id").flatMap { state.control($0)?.label } ?? ""
        switch name {
        case "open_app": return "Opening \(string("app"))"
        case "open_url": return "Opening \(URL(string: string("url"))?.host() ?? string("url"))"
        case "open_item": return "Finding \(string("name"))"
        case "search_web": return "Searching for \(string("query"))"
        case "click": return target.isEmpty ? "Clicking" : "Clicking \(target)"
        case "type": return target.isEmpty ? "Typing" : "Typing in \(target)"
        case "fill": return "Filling \(fields.count) fields"
        case "press": return "Pressing \(string("keys"))"
        case "scroll": return "Scrolling \(string("direction"))"
        case "point": return "Showing you"
        case "rewrite": return "Rewriting"
        case "email": return "Writing the email"
        case "message": return "Writing to \(string("to"))"
        case "ask_ai": return "Asking \(string("service").capitalized)"
        case "look": return "Looking at the screen"
        case "remember": return "Remembering that"
        case "delete": return "Deleting"
        case "note": return "Writing the note"
        case "menu": return "Choosing \(string("command"))"
        default: return "Working"
        }
    }

    /// How the action is described to the model on the next step.
    var summary: String {
        switch name {
        case "open_app": "open_app \(string("app"))"
        case "open_url": "open_url \(string("url"))"
        case "open_item": "open_item \(string("name"))"
        case "search_web": "search_web \(string("query"))"
        case "click": "click [\(int("id") ?? 0)]"
        case "click_at": "click_at \(int("x") ?? 0), \(int("y") ?? 0)"
        case "type": "type \"\(string("text").prefix(80))\" into [\(int("id") ?? 0)]"
        case "fill": "fill \(fields.count) fields"
        case "press": "press \(string("keys"))"
        case "scroll": "scroll \(string("direction"))"
        case "email": "email to \(string("to")), subject \"\(string("subject"))\""
        case "message": "message to \(string("to"))"
        case "point": "point at [\(int("id") ?? 0)]"
        case "ask_ai": "ask_ai \(string("service"))"
        case "note": "new note \"\(string("title"))\""
        case "delete": "delete [\(int("id") ?? 0)]"
        case "menu": "menu \(string("command"))"
        case "right_click": "right_click [\(int("id") ?? 0)]"
        default: name
        }
    }
}

/// The reply format as JSON text. It's built by hand because the order matters:
/// the model must choose the action before it writes anything else.
enum ActionSchema {
    private static let limits = ["body": 2500, "text": 2500, "prompt": 1500, "say": 1200, "query": 120]

    /// Only what's possible right now is on offer: no picture, no points in it,
    /// and no numbered controls, no numbers.
    static func responseFormat(allowPoint: Bool, hasControls: Bool = true, only: String? = nil) -> String {
        let list = Resources.json("actions") as? [[Any]] ?? []
        let options: [String] = list.compactMap { item in
            guard let name = item.first as? String, let args = item.last as? [[Any]], only == nil || name == only, allowPoint || name != "click_at", hasControls || !["click", "fill", "point", "right_click"].contains(name) else { return nil }
            var properties = ["\"action\":{\"const\":\"\(name)\"}"], required = ["\"action\""]
            for arg in args {
                guard let key = arg.first as? String else { continue }
                properties.append("\"\(key)\":\(schema(key, arg[1]))")
                required.append("\"\(key)\"")
            }
            return object(properties, required)
        }
        return "{\"type\":\"json_schema\",\"json_schema\":{\"name\":\"action\",\"schema\":{\"anyOf\":[\(options.joined(separator: ","))]}}}"
    }

    private static func object(_ properties: [String], _ required: [String]) -> String {
        "{\"type\":\"object\",\"properties\":{\(properties.joined(separator: ","))},\"required\":[\(required.joined(separator: ","))],\"additionalProperties\":false}"
    }
    private static func schema(_ key: String, _ kind: Any) -> String {
        if let choices = kind as? [String] { return "{\"type\":\"string\",\"enum\":[\(choices.map { "\"\($0)\"" }.joined(separator: ","))]}" }
        switch kind as? String {
        case "fields":
            let field = object(["\"id\":{\"type\":\"integer\"}", "\"text\":{\"type\":\"string\",\"maxLength\":300}"], ["\"id\"", "\"text\""])
            return "{\"type\":\"array\",\"minItems\":1,\"maxItems\":30,\"items\":\(field)}"
        case "string": return "{\"type\":\"string\",\"maxLength\":\(limits[key] ?? 200)}"
        case let other: return "{\"type\":\"\(other ?? "string")\"}"
        }
    }
}

enum Resources {
    static func url(_ name: String) -> URL {
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent(name), FileManager.default.fileExists(atPath: bundled.path) { return bundled }
        // `swift run` from the project folder.
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources/\(name)")
    }
    static func text(_ name: String) -> String {
        if let text = try? String(contentsOf: url(name), encoding: .utf8), !text.isEmpty { return text }
        Log.write("\(name) is missing from the app"); return ""
    }
    static func json(_ name: String) -> Any? {
        (try? Data(contentsOf: url(name + ".json"))).flatMap { try? JSONSerialization.jsonObject(with: $0) }
    }
}

struct Problem: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
