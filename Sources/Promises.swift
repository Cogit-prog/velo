import Foundation

/// Shortcut phrases the user set by voice: a short phrase (trigger) → the sentence to carry out
enum Promises {
    static let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".velo/promises.json")
    static func load() -> [String: String] {
        (try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] } ?? [:]
    }
    static func save(_ d: [String: String]) {
        if let data = try? JSONSerialization.data(withJSONObject: d, options: [.prettyPrinted]) { try? data.write(to: file) }
    }
    static func add(_ trig: String, _ cmd: String) { var d = load(); d[Routes.key(trig)] = cmd; save(d) }
    static func clear() { save([:]) }
    /// Only when it is nearly identical to the trigger phrase (a short phrase buried in a long request is ignored)
    static func match(_ text: String) -> String? {
        let k = Routes.key(text); guard !k.isEmpty, k.count <= 50 else { return nil }
        return load()[k]
    }

    private static func groups(_ pattern: String, _ s: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]), let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" }
    }

    // English: "from now on, when I say X, do Y" / "whenever I say X, Y" / "from now on, do Y when I say X"
    private static let enPrefix = "(?:from now on|from here on out|from here on|going forward|starting now)"
    private static let enWhen = "(?:when|whenever|if|every ?time|each time|any ?time)\\s+i\\s+say\\s+(?:the (?:word|phrase)\\s+)?"
    private static let enLead = "(?:then\\s+)?(?:please\\s+)?(?:i want you to\\s+|you should\\s+)?"
    /// Words a request usually starts with. Used to find where the trigger ends when the sentence was heard without a comma.
    private static let enVerbs: Set<String> = ["open", "launch", "click", "press", "type", "go", "search", "google", "play", "pause", "show", "send", "close", "quit", "start", "stop",
        "turn", "set", "run", "make", "create", "write", "tell", "read", "check", "take", "put", "move", "mute", "unmute", "scroll", "switch", "find", "look", "save", "copy",
        "paste", "delete", "add", "bring", "hide", "do"]

    private static func parseEnglish(_ t: String) -> (String, String)? {
        let quotes = "[«\"'‘“]", unquotes = "[»\"'’”]"
        var trig = "", cmd = ""
        let head = "^(?:" + enPrefix + "[, ]+)?" + enWhen
        if groups("^" + enPrefix + "\\b", t) == nil, groups("^(?:whenever|every ?time|each time|any ?time)\\s+i\\s+say\\b", t) == nil { return nil }
        if let g = groups(head + quotes + "(.+?)" + unquotes + "[, ]*" + enLead + "(.+)$", t) { trig = g[1]; cmd = g[2] }            // trigger in quotes
        else if let g = groups(head + "(.+?)\\s*,\\s*" + enLead + "(.+)$", t) { trig = g[1]; cmd = g[2] }                             // trigger ended by a comma
        else if let g = groups(head + "(.+?)\\s+(?:then\\s+|i want you to\\s+|you should\\s+|please\\s+)(.+)$", t) { trig = g[1]; cmd = g[2] }
        else if let g = groups(head + "(.+)$", t) {                                                                                  // no comma: the trigger ends before the first request word
            let words = g[1].split(separator: " ").map(String.init)
            guard let cut = words.indices.dropFirst().first(where: { enVerbs.contains(words[$0].lowercased()) }) else { return nil }
            trig = words[..<cut].joined(separator: " "); cmd = words[cut...].joined(separator: " ")
            if let g2 = groups("^" + enLead + "(.+)$", cmd) { cmd = g2[1] }
        }
        else if let g = groups("^" + enPrefix + "[, ]+" + enLead + "(.+?)[, ]+" + enWhen + quotes + "?(.+?)" + unquotes + "?$", t) { trig = g[2]; cmd = g[1] }   // "do Y when I say X"
        else { return nil }
        let junk = CharacterSet(charactersIn: " .!,\"'«»‘’“”")
        trig = trig.trimmingCharacters(in: junk); cmd = cmd.trimmingCharacters(in: junk)
        guard trig.count >= 1, trig.count <= 40, cmd.count >= 2 else { return nil }
        return (trig, cmd)
    }

    /// "from now on, when I say X, do Y" → (X, Y). Otherwise nil.
    static func parse(_ text: String) -> (String, String)? {
        parseEnglish(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
