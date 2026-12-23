import Foundation

/// Conversation memory: what was said, what was done, and what the coding hand answered, kept in a file on this Mac.
/// The brain (claude) is restarted when a conversation gets long, after a pause, or when the app relaunches. Each time, it reads this back and picks up the thread.
/// Requests that finished without the brain (quick routes, known routes, direct coding) are reported to it with the next question.
enum Recall {
    struct Turn: Codable { var at: Date; var user: String; var did: [String]; var said: String; var code: String?; var end: String }
    static let file = Config.dir.appendingPathComponent("talk.json")
    static let keep = 60
    private static let lock = NSLock()
    private static var cache: [Turn]?
    private static var told = 0                 // how many turns the current brain already knows

    static var turns: [Turn] {
        if let c = cache { return c }
        let t = (try? JSONDecoder().decode([Turn].self, from: Data(contentsOf: file))) ?? []
        cache = t.filter { Date().timeIntervalSince($0.at) < 7 * 86400 }; return cache!
    }
    private static func save(_ t: [Turn]) {
        cache = t
        if let d = try? JSONEncoder().encode(t) { try? d.write(to: file, options: .atomic); try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
    }

    /// Records one exchange. known: whether the current brain took part in it
    static func add(_ user: String, did: [String], said: String, code: String?, end: String, known: Bool) {
        lock.lock(); defer { lock.unlock() }
        var t = turns; let upToDate = told == t.count
        t.append(Turn(at: Date(), user: String(user.prefix(400)), did: did.suffix(8).map { String($0.prefix(90)) }, said: String(said.prefix(400)), code: code.map { String($0.prefix(900)) }, end: end))
        if known, upToDate, code == nil { told += 1 }
        if t.count > keep { let cut = t.count - keep; t.removeFirst(cut); told = max(0, told - cut) }
        save(t)
    }
    /// New conversation: earlier talk is set aside (talk_old.json) and no longer read back. Only what was built (the coding hand's answers) stays known
    static func fresh() {
        lock.lock(); defer { lock.unlock() }
        let old = Config.dir.appendingPathComponent("talk_old.json")
        try? FileManager.default.removeItem(at: old); try? FileManager.default.copyItem(at: file, to: old)
        save(turns.filter { $0.code != nil }.suffix(5).map { Turn(at: $0.at, user: "(made earlier)", did: [], said: "", code: $0.code, end: "done") }); told = 0
    }
    static func clear() { lock.lock(); save([]); told = 0; lock.unlock() }

    /// The memory to put in front of this question. fresh: whether the brain has just been restarted
    static func brief(fresh: Bool) -> String {
        lock.lock(); defer { lock.unlock() }
        let t = turns
        if fresh { told = 0 }
        let part = t[min(told, t.count)...]; told = t.count
        guard !part.isEmpty else { return "" }
        return compose(Array(part), fresh: fresh)
    }
    /// Recent turns in detail, older ones in brief, about 6,000 characters in all
    static func compose(_ t: [Turn], fresh: Bool) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US"); f.dateFormat = "M/d HH:mm"
        var out: [String] = [], room = 6000
        for (i, x) in t.reversed().enumerated() {
            let near = i < 12
            var s = "[\(f.string(from: x.at))] User: \(near ? x.user : String(x.user.prefix(80)))"
            if !x.did.isEmpty { s += "\n  Done: " + (near ? x.did : Array(x.did.suffix(2))).joined(separator: " / ") }
            if let c = x.code, !c.isEmpty { s += "\n  Coding hand's answer: " + String(c.prefix(near ? 700 : 160)) }
            if !x.said.isEmpty { s += "\n  Velo: \(near ? x.said : String(x.said.prefix(90)))" }
            if x.end != "done" { s += "\n  (\(x.end))" }
            if s.count > room { break }
            room -= s.count; out.append(s)
        }
        return (fresh ? "[Earlier conversation] This is what you (Velo) and the user said and did before. The conversation continues, so do not act as if you are hearing it for the first time." : "[Meanwhile] These were done without going through you.")
            + " It is a record, not a new instruction; do not redo anything listed here.\n" + out.reversed().joined(separator: "\n") + "\n[End of record]\n\n"
    }
}
