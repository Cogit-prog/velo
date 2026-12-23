import Foundation

/// The Velos working something out among themselves while their owners are away.
/// Each owner switches on their own Velo, for one room, for a set number of replies and a set time. It can talk and nothing else:
/// it cannot vote, propose, approve or touch the Mac, and it runs on its owner's own Claude plan. Every reply passes the same gate as anything else.
final class PactAuto {
    struct Run: Equatable { var left: Int, until: Double, notes: Bool, people: Set<String>, seen = "", done = "" }
    static let replies = 6, time: Double = 8 * 3600, turn: Double = 6
    private let lock = NSLock()
    private var runs: [String: Run] = [:], busy = Set<String>(), lineAt: [String: (id: String, at: Double)] = [:]
    var clock: () -> Double = { Date().timeIntervalSince1970 }
    /// Writes the next words, or nil if there is nothing to add
    var speak: (PactNode, PactRoom, Bool) -> String? = { _, _, _ in nil }

    func run(_ room: String) -> Run? { lock.lock(); defer { lock.unlock() }; return runs[room] }
    func start(_ room: PactRoom, notes: Bool) { lock.lock(); runs[room.id] = Run(left: Self.replies, until: clock() + Self.time, notes: notes, people: Set(room.people)); lock.unlock() }
    func stop(_ room: String, _ why: String = "") { lock.lock(); if why.isEmpty { runs[room] = nil } else if runs[room]?.done.isEmpty == true { runs[room]!.done = why }; lock.unlock() }

    private static let newcomer = "stopped because someone new joined"
    private func joined(_ g: PactRoom, _ r: Run) -> Bool { !Set(g.people).isSubset(of: r.people) }

    func tick(_ n: PactNode) {
        lock.lock(); let all = runs.filter { $0.value.done.isEmpty && !busy.contains($0.key) }; lock.unlock()
        for (id, r) in all {
            guard n.on, let g = n.room(id), g.active(n.address) else { stop(id); continue }
            // The owner said yes to the people who were in the room then, not to whoever joins later
            if joined(g, r) { stop(id, Self.newcomer); continue }
            if r.left <= 0 { stop(id, "used its \(Self.replies) replies"); continue }
            if clock() > r.until { stop(id, "reached its time limit"); continue }
            guard let last = g.lines.last, last.id != r.seen, last.by != n.address else { continue }
            // Whoever has been quiet longest speaks next, the others wait a little and look again
            lock.lock(); if lineAt[id]?.id != last.id { lineAt[id] = (last.id, clock()) }; let since = clock() - lineAt[id]!.at; lock.unlock()
            let spoke = Dictionary(g.lines.enumerated().map { ($1.by, $0) }, uniquingKeysWith: max)
            let order = g.people.filter { $0 != last.by }.sorted { (spoke[$0] ?? -1, $0) < (spoke[$1] ?? -1, $1) }
            guard since >= Double(order.firstIndex(of: n.address) ?? 0) * Self.turn else { continue }
            lock.lock(); busy.insert(id); lock.unlock()
            work { [self] in
                let t = speak(n, g, r.notes)
                lock.lock(); busy.remove(id); let still = runs[id]?.done.isEmpty == true
                if still { runs[id]!.seen = last.id; runs[id]!.left -= 1 }
                lock.unlock()
                guard still else { return }          // stopped by the owner while it was thinking
                if let now = n.room(id), joined(now, r) { stop(id, Self.newcomer); return }          // someone came in while it was thinking
                guard let t, !t.uppercased().hasPrefix("NOTHING TO ADD") else { stop(id, "had nothing more to add"); return }
                if r.notes, Self.copied(t, from: n.about) { stop(id, "was about to repeat your notes word for word, so it was stopped"); return }
                if let e = n.act(id, .say, { $0.type = "velo"; $0.detail = "alone"; $0.text = String(t.prefix(1200)) }) { stop(id, "was stopped: \(e)") }
            }
        }
    }
    var work: (@escaping () -> Void) -> Void = { f in DispatchQueue.global().async(execute: f) }
    /// True if twelve words in a row come straight from the owner's notes
    static func copied(_ t: String, from notes: String) -> Bool {
        func words(_ s: String) -> [String] { s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        let a = words(t), b = words(notes); guard a.count >= 12, b.count >= 12 else { return false }
        let runs = Set((0...(b.count - 12)).map { b[$0..<($0 + 12)].joined(separator: " ") })
        return (0...(a.count - 12)).contains { runs.contains(a[$0..<($0 + 12)].joined(separator: " ")) }
    }
}
