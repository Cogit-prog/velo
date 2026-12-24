import AppKit

/// Journal: everything Velo does is recorded on this Mac only. It answers "what did you just do?" and lets the user check later.
enum Journal {
    static let dir = Config.dir.appendingPathComponent("journal")
    private static var day: String { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: Date()) }
    private static var clock: String { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f.string(from: Date()) }
    static var last: [String] = []          // what was done for the most recent request (human-readable lines)

    static func begin(_ utterance: String) { last = []; write(["event": "request", "text": utterance]) }

    static func action(_ a: [String: Any], app: String, target: String, result: String) {
        let line = describe(a, target: target) + (result.isEmpty ? "" : "  → \(result)")
        last.append(line); if !mute { Resume.step(line) }
        write(["event": "action", "app": app, "action": a, "target": target, "result": result])
    }

    static func shot(_ jpeg: Data, step: Int) {
        let d = dir.appendingPathComponent(day)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try? jpeg.write(to: d.appendingPathComponent("\(clock.replacingOccurrences(of: ":", with: ""))_\(step).jpg"))
    }

    static var mute = false                 // development runs (--pad) leave no trace in the journal
    static func write(_ obj: [String: Any]) {
        if mute { return }
        var o = obj; o["time"] = clock
        let d = dir.appendingPathComponent(day)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        guard var data = try? JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes]) else { return }
        data.append(0x0A)
        let f = d.appendingPathComponent("log.jsonl")
        if let h = try? FileHandle(forWritingTo: f) { h.seekToEndOfFile(); h.write(data); try? h.close() } else { try? data.write(to: f) }
    }

    /// Delete records older than seven days
    static func prune(days: Int = 7) {
        guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.creationDateKey]) else { return }
        let limit = Date().addingTimeInterval(-Double(days) * 86400)
        for i in items { if let c = try? i.resourceValues(forKeys: [.creationDateKey]).creationDate, c < limit { try? FileManager.default.removeItem(at: i) } }
    }

    /// One human-readable line for an action
    static func describe(_ a: [String: Any], target: String = "") -> String {
        let t = target.isEmpty ? "" : " '\(target)'"
        switch a["type"] as? String ?? "" {
        case "click": return ((a["button"] as? String) == "right" ? "Right-click" : ((a["count"] as? Int) ?? 1) > 1 ? "Double-click" : "Click") + t
        case "move": return "Move pointer" + t
        case "drag": return "Drag"
        case "scroll": return ((a["dy"] as? Int) ?? -1) < 0 ? "Scroll down" : "Scroll up"
        case "type": let s = a["text"] as? String ?? ""; return "Type \"\(s.count > 24 ? String(s.prefix(24)) + "…" : s)\""
        case "key": return "Key \(a["keys"] as? String ?? "")"
        case "open": return "Open \(a["app"] as? String ?? "")"
        case "url": return "Open URL \(URL(string: a["url"] as? String ?? "")?.host ?? "")"
        case "wait": return "Wait"
        case "guide": return "Guide, \((a["steps"] as? [[String: Any]])?.count ?? 0) steps"
        case "waitclick": return "Wait for the user to click"
        case "show": return "Show example window '\(a["title"] as? String ?? "")'"
        case "tile": return "Move window to \(["left": "the left half", "right": "the right half", "full": "full screen"][a["side"] as? String ?? ""] ?? "the side")"
        case "race": return "Crew Race, 3 designs \"\((a["task"] as? String ?? "").prefix(30))\""
        case "lookup": return "Look it up on the web \"\((a["q"] as? String ?? "").prefix(30))\""
        case "job": let s = a["task"] as? String ?? ""; return "Hand to the Crew \"\(s.count > 30 ? String(s.prefix(30)) + "…" : s)\""
        case "code": let s = a["task"] as? String ?? ""; return "Hand off coding \"\(s.count > 30 ? String(s.prefix(30)) + "…" : s)\""
        case "volume": return (a["mute"] as? Bool).map { $0 ? "Mute" : "Unmute" } ?? (((a["delta"] as? NSNumber)?.intValue ?? 0) < 0 ? "Volume down" : "Volume up")
        case "point", "arrow", "highlight", "label": return "Point on screen"
        case "warn": return "⚠︎ Show warning"
        case "note": return "Note"
        case "clear": return "Clear marks"
        case "todo": return "To-do list, \((a["items"] as? [Any])?.count ?? 0) items"
        case "check": return "Check off to-do"
        case "style": return "Change text style"
        case "ref": return "Show reference image"
        case "sketch": return "Start live sketch"
        default: return a["type"] as? String ?? "?"
        }
    }
}

/// Known routes: once a task finishes cleanly its steps are memorized, and the same request is replayed without thinking.
/// Each click first checks that a button with the same name is still there; if not, the route is dropped and Velo thinks again.
enum Routes {
    static let file = Config.dir.appendingPathComponent("routes.json")
    private static var cache: [String: [[String: Any]]]? = nil

    static func key(_ s: String) -> String {
        s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }
    /// Lowercased words of an utterance, apostrophes dropped ("What's up?" → ["whats", "up"]). For whole-word English keyword checks.
    static func words(_ s: String) -> [String] {
        s.lowercased().replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "’", with: "")
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }
    /// Length gate for short spoken commands
    static func short(_ s: String, _ max: Int) -> Bool { s.count <= max }
    /// Case-insensitive regex match; returns the capture groups ("" for a group that did not take part), or nil when there is no match
    static func match(_ pattern: String, _ text: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<m.numberOfRanges).map { Range(m.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
    }
    private static func load() -> [String: [[String: Any]]] {
        if let c = cache { return c }
        let d = (try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: [[String: Any]]] } ?? [:]
        cache = d; return d
    }
    private static func save(_ d: [String: [[String: Any]]]) {
        cache = d
        if let data = try? JSONSerialization.data(withJSONObject: d, options: [.prettyPrinted, .withoutEscapingSlashes]) { try? data.write(to: file) }
    }
    static func find(_ utterance: String) -> [[String: Any]]? {
        let k = key(utterance), d = load()
        if let r = d[k] { return r }
        // A similar request takes the same route: character-pair overlap of 0.75 or more, and only when no opposite word (on/off etc.) differs
        var best: (Double, String)? = nil
        for other in d.keys {
            let sc = similar(k, other)
            if sc >= 0.75, sameIntent(k, other), sc > (best?.0 ?? 0) { best = (sc, other) }
        }
        return best.flatMap { d[$0.1] }
    }
    private static func grams(_ s: String) -> Set<String> {
        let c = Array(s); guard c.count > 1 else { return [s] }
        return Set((0..<(c.count - 1)).map { String(c[$0...$0 + 1]) })
    }
    static func similar(_ a: String, _ b: String) -> Double {
        let x = grams(a), y = grams(b); let u = x.union(y).count
        return u == 0 ? 0 : Double(x.intersection(y).count) / Double(u)
    }
    /// If a word with an opposite meaning appears on one side only, treat it as a different task
    private static let opposites = ["on", "off", "open", "close", "up", "down", "left", "right", "add", "remove", "delete", "dark", "light", "enable", "disable", "show", "hide", "start", "stop", "mute", "unmute", "increase", "decrease", "raise", "lower", "louder", "quieter", "bigger", "smaller", "more", "less", "next", "previous", "play", "pause", "connect", "disconnect", "lock", "unlock"]
    static func sameIntent(_ a: String, _ b: String) -> Bool {
        let digits: (String) -> String = { $0.filter(\.isNumber) }
        if digits(a) != digits(b) { return false }
        return opposites.allSatisfy { a.contains($0) == b.contains($0) }
    }
    static func learn(_ utterance: String, steps: [[String: Any]]) {
        guard !steps.isEmpty, steps.count <= 30 else { return }
        var d = load(); d[key(utterance)] = steps; save(d)
    }
    static func forget(_ utterance: String) { var d = load(); d[key(utterance)] = nil; save(d) }
    static func forgetAll() { save([:]) }
    static var count: Int { load().count }

    /// Whether an action may be memorized: on-screen drawing, coordinate-free actions, and clicks whose target name was confirmed
    static func learnable(_ a: [String: Any]) -> Bool {
        if a["_asked"] != nil { return false }
        switch a["type"] as? String ?? "" {
        case "open", "url", "key", "wait", "type", "volume", "tile", "guide", "note", "show", "todo", "check": return true
        case "click": return !((a["_label"] as? String) ?? "").isEmpty
        default: return false
        }
    }
}
