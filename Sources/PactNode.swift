import CryptoKit
import Foundation

/// What travels between two friends. An unknown kind is refused.
struct PactMsg: Codable {
    enum Kind: String, Codable { case hello, accept, bye, chat, ask, answer, room, have }
    var id = UUID().uuidString, to = "", ts = Date().timeIntervalSince1970
    var kind: String
    var text = "", what = "", day = "", part = "", of = ""
    var event: PactSigned?          // room: one line of a room
    var have: [String]?             // have: the lines I already hold (first 16 letters each)
    init(_ k: Kind) { kind = k.rawValue }
}

/// Velo Pact, part 4: one person's agent. Letters come in here, the rules are applied here, and only then does anything reach the screen or go out.
/// Nothing in this file can click, type, open files or run commands, and it holds no reference to the parts of Velo that can.
final class PactNode {
    enum Permission: String, Codable, CaseIterable { case off, ask, auto }
    struct Friend: Codable, Identifiable {
        var address: String, name: String
        var state = "friend"                 // asked (I asked), waiting (they asked me), friend, blocked
        var why = "", checked = false        // checked: safety numbers compared
        var freeTime = Permission.ask
        var id: String { address }
    }
    struct Line: Codable, Identifiable {
        var id = UUID().uuidString, ts = Date().timeIntervalSince1970, mine = false, text = "", kind = "chat"      // chat, ask, answer, note
        var ask = "", day = "", part = "", open = false, warn = false
    }
    struct Entry: Codable { var n: Int; var ts: Double; var what: String; var who: String; var prev: String }
    private struct Saved: Codable {
        var name = "", relay = "", on = true
        var friends: [Friend] = [], chats: [String: [Line]] = [:], rooms: [String: [PactSigned]] = [:], from: [String: String] = [:], left: [String] = [], mine: [String] = [], agreedAt: [String: Double] = [:], about: String? = nil, read: [String: Int]? = nil, objected: [String] = [], closed: [String] = [], cheatAt: [String: Double] = [:]
        var seen: [String: Double] = [:], outbox: [Out] = [], myAsks: [String: String] = [:], counts: [String: Int] = [:]
        var journal: [PactSigned] = []
    }
    struct Out: Codable { var to: String; var msg: PactSigned; var at: Double; var bulk = false }

    let me: PactIdentity
    private let file: URL?
    private var s = Saved()
    private let lock = NSRecursiveLock()
    var post: PactPost?
    var clock: () -> Double = { Date().timeIntervalSince1970 }
    /// Free or busy at that time, or nil if this Mac cannot tell. An ordinary program, not an AI, and it answers with one word only.
    var calendar: (Date, String) -> Bool? = { _, _ in nil }
    var onChange: (() -> Void)?
    private var got: [String] = [], cardSent = false, logs: [String: PactLog] = [:], lastHave: [String: Double] = [:], dirty = false
    private(set) var online = false

    init(me: PactIdentity, file: URL?, name: String) {
        self.me = me; self.file = file
        if let file, let d = try? Data(contentsOf: file) {
            if let b = try? ChaChaPoly.SealedBox(combined: d), let p = try? ChaChaPoly.open(b, using: me.diskKey), let v = try? JSONDecoder().decode(Saved.self, from: p) { s = v }
            else { try? FileManager.default.moveItem(at: file, to: file.appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970))")) }
        }
        for (k, v) in s.rooms { if let l = PactLog(saved: v), l.id == k { logs[k] = l } }
        if s.name.isEmpty { s.name = PactRules.cleanName(name) }
        if !s.relay.isEmpty { post = PactHTTP(s.relay) }
    }
    private var changed = Set<String>()
    private func sync<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }
    private func save() {
        dirty = false
        for (k, l) in logs where changed.contains(k) { s.rooms[k] = l.saved }; changed = []
        if let file, let d = try? JSONEncoder().encode(s), let b = try? ChaChaPoly.seal(d, using: me.diskKey) { PactFile.write(b.combined, to: file) }
        onChange?()
    }

    // MARK: reading
    var address: String { me.address }
    var name: String { sync { s.name } }
    var relay: String { sync { s.relay } }
    var on: Bool { sync { s.on } }
    var friends: [Friend] { sync { s.friends } }
    func friend(_ a: String) -> Friend? { sync { s.friends.first { $0.address == a } } }
    func chat(_ a: String) -> [Line] { sync { s.chats[a] ?? [] } }
    var rooms: [PactRoom] { sync { logs.values.map(\.room).sorted { ($0.began, $0.id) < ($1.began, $1.id) } } }
    func room(_ id: String) -> PactRoom? { sync { logs[id]?.room } }
    func rawRoom(_ id: String) -> [PactSigned] { sync { logs[id]?.saved ?? [] } }
    /// Someone who signed both yes and no is silenced for seven days from the moment this Mac saw the proof
    func silenced(_ a: String, in room: String) -> Bool { sync { (s.cheatAt["\(room)|\(a)"] ?? 0) + PactRules.suspension > clock() } }
    /// When my Mac will confirm a change of the room, if I do nothing
    func confirms(_ p: PactRoom.Proposal) -> Double? { sync { s.objected.contains(p.id) || p.confirmed.contains(address) || !p.voters.contains(address) ? nil : s.agreedAt[p.id].map { $0 + (p.type == "admit" ? PactRules.settle : PactRules.cooling) } } }
    var waitingLetters: Int { sync { s.outbox.count } }
    var savedSize: Int { sync { (try? JSONEncoder().encode(s))?.count ?? 0 } }
    func title(_ a: String) -> String { a == address ? name : (friend(a)?.name ?? PactAddress.short(a)) }
    /// In a room: your own name for a friend; for others the name they gave plus the end of their address, so a copied name cannot fool you
    func title(_ a: String, in r: PactRoom) -> String { a == address || friend(a) != nil ? title(a) : r.names[a].map { "\($0) ·\(a.suffix(4))" } ?? title(a) }
    func safety(_ a: String) -> String { PactAddress.safety(address, a) }

    // MARK: the record (each entry carries the hash of the one before and my signature, so a later change shows)
    static func hash(_ d: PactSigned) -> String { SHA256.hash(data: d.bytes + d.sig).map { String(format: "%02x", $0) }.joined() }
    private func note(_ what: String, _ who: String) {
        let e = Entry(n: (s.journal.last.flatMap { try? JSONDecoder().decode(Entry.self, from: $0.bytes) }?.n ?? -1) + 1, ts: clock(), what: what, who: who, prev: s.journal.last.map(Self.hash) ?? "")
        if let x = PactSigned.make(e, use: "journal", by: me) { s.journal.append(x) }
        if s.journal.count > 3000 { s.journal.removeFirst(500) }          // the oldest lines go; the rest still proves itself
    }
    var journal: [Entry] { sync { s.journal.compactMap { try? JSONDecoder().decode(Entry.self, from: $0.bytes) } } }
    static func intact(_ j: [PactSigned]) -> Bool {
        guard let f = j.first else { return true }
        guard var last = f.open(Entry.self, use: "journal"), last.n > 0 || last.prev.isEmpty else { return false }
        var prev = hash(f)
        for x in j.dropFirst() { guard let e = x.open(Entry.self, use: "journal"), x.by == f.by, e.n == last.n + 1, e.prev == prev else { return false }; prev = hash(x); last = e }
        return true
    }
    var journalIntact: Bool { sync { Self.intact(s.journal) } }
    var rawJournal: [PactSigned] { sync { s.journal } }

    // MARK: owner's actions
    var about: String { sync { s.about ?? "" } }
    func setAbout(_ t: String) { sync { s.about = PactRules.clean(t, max: 4000); save() } }
    func setName(_ n: String) { sync { s.name = PactRules.cleanName(n); cardSent = false; save() } }
    @discardableResult func setRelay(_ r: String) -> Bool { sync { guard let p = PactHTTP(r) else { return false }; s.relay = r; post = p; cardSent = false; save(); return true } }
    /// The big red button: nothing goes out and nothing comes in until the owner turns it on again
    func setOn(_ v: Bool) { sync { guard s.on != v else { return }; s.on = v; if !v { s.outbox = [] }; note(v ? "You reconnected Pact" : "You cut every connection", ""); save() } }

    enum Refusal: Error, Equatable { case text(String) }
    /// Puts a letter in the outbox. bulk: passing on or repeating other people's lines; it waits behind the owner's own letters, and no one person can hold more than a small share.
    @discardableResult private func send(_ m: PactMsg, to: String, bulk: Bool = false) -> Bool {
        var m = m; m.to = to; m.ts = clock()
        guard s.on, s.outbox.filter({ $0.to == to && $0.bulk == bulk }).count < (bulk ? 100 : 300), let x = PactSigned.make(m, use: "msg", by: me) else { return false }
        s.outbox.append(Out(to: to, msg: x, at: m.ts, bulk: bulk)); return true
    }
    private func addLine(_ a: String, _ l: Line) {
        s.chats[a] = ((s.chats[a] ?? []) + [l]).suffix(500)
        if !l.mine, l.kind != "note" { s.read = s.read ?? [:]; s.read![a, default: 0] += 1; onMessage?(title(a), l.warn ? "Asks for a secret or hides instructions." : l.kind == "chat" ? l.text : l.kind == "ask" ? "Their Velo asks when you are free." : "Their Velo answered.", a) }
    }
    /// New lines from others that the owner has not looked at yet, per friend or room
    var unread: [String: Int] { sync { s.read ?? [:] } }
    func markRead(_ id: String) { sync { if s.read?[id] != nil { s.read![id] = nil; save() } } }
    /// Told about every new line somebody else wrote (who, text, friend or room). Only for showing it.
    var onMessage: ((String, String, String) -> Void)?
    private func set(_ a: String, _ f: (inout Friend) -> Void) { if let i = s.friends.firstIndex(where: { $0.address == a }) { f(&s.friends[i]) } }

    func add(_ raw: String, as name: String) -> String? {
        let a = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return sync { () -> String? in
            guard PactAddress.key(a) != nil else { return "That is not a complete Pact address. Please copy it again." }
            guard a != address else { return "That is your own address." }
            if let f = friend(a), f.state == "friend" { return "You are already friends." }
            if friend(a)?.state == "waiting" { _ = accept(a); return nil }
            s.friends.removeAll { $0.address == a }
            s.friends.append(Friend(address: a, name: unique(PactRules.cleanName(name.isEmpty ? PactAddress.short(a) : name), a), state: "asked"))
            var m = PactMsg(.hello); m.text = s.name; send(m, to: a); note("You asked to be friends", a); save(); return nil
        }
    }
    /// Two friends can never show the same name, so nobody can pose as someone you know
    private func unique(_ n: String, _ a: String) -> String {
        func k(_ x: String) -> String { x.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).applyingTransform(.toLatin, reverse: false)?.lowercased().filter { $0.isLetter || $0.isNumber } ?? x }
        let used = Set((s.friends.filter { $0.address != a }.map(\.name) + [s.name]).map(k)); var out = n, i = 2
        while used.contains(k(out)) { out = "\(n) (\(i))"; i += 1 }
        return out
    }
    @discardableResult func accept(_ a: String) -> Bool {
        sync { guard friend(a)?.state == "waiting" else { return false }; set(a) { $0.state = "friend" }; var m = PactMsg(.accept); m.text = s.name; send(m, to: a); note("You accepted a friend", a); save(); return true }
    }
    func decline(_ a: String) { sync { s.friends.removeAll { $0.address == a && $0.state == "waiting" }; save() } }
    func rename(_ a: String, _ n: String) { sync { let u = unique(PactRules.cleanName(n), a); set(a) { $0.name = u }; save() } }
    func setChecked(_ a: String, _ v: Bool) { sync { set(a) { $0.checked = v }; note(v ? "You compared safety numbers" : "You cleared the safety check", a); save() } }
    func allow(_ a: String, _ p: Permission) { sync { set(a) { $0.freeTime = p }; note("You set 'free time' to \(p.rawValue)", a); save() } }
    func block(_ a: String, why: String = "you blocked them") { sync { cut(a, why, mine: true); save() } }
    func unblock(_ a: String) { sync { guard friend(a)?.state == "blocked" else { return }; s.friends.removeAll { $0.address == a }; note("You lifted a block (they must be added again)", a); save() } }
    private func cut(_ a: String, _ why: String, mine: Bool = false) {
        guard friend(a)?.state != "blocked" else { return }
        s.outbox.removeAll { $0.to == a }; send(PactMsg(.bye), to: a)
        set(a) { $0.state = "blocked"; $0.why = why; $0.freeTime = .off; $0.checked = false }
        s.myAsks = s.myAsks.filter { $0.value != a }
        s.chats[a] = s.chats[a]?.map { var l = $0; l.open = false; return l }
        for (k, l) in logs where s.from[k] == a && !l.room.joined.contains(address) { forget(k) }
        note(mine ? "You blocked a friend" : "Blocked: \(why)", a); addLine(a, Line(ts: clock(), text: mine ? "You blocked this address." : "Blocked by the gate: \(why).", kind: "note"))
    }

    /// A message the owner wrote. The gate still stops card numbers, keys and passwords.
    func say(_ t: String, to a: String) -> String? {
        sync {
            let t = PactRules.clean(t)
            guard !t.isEmpty else { return nil }
            guard friend(a)?.state == "friend" else { return "You are not friends." }
            guard s.on else { return "Pact is disconnected." }
            if let w = PactRules.leak(t) { note("Not sent: it contained \(w)", a); save(); return "Not sent. It looks like it contains \(w)." }
            var m = PactMsg(.chat); m.text = t; guard send(m, to: a) else { return "Not sent. Too many letters to this friend are still waiting to be delivered." }; addLine(a, Line(id: m.id, ts: clock(), mine: true, text: t)); save(); return nil
        }
    }
    func askFree(_ a: String, day: String, part: String) -> String? {
        sync {
            guard friend(a)?.state == "friend" else { return "You are not friends." }
            guard s.on else { return "Pact is disconnected." }
            guard PactRules.day(day, now: Date(timeIntervalSince1970: clock())) != nil, PactRules.parts.contains(part) else { return "I can only ask about a day within the next 60 days." }
            var m = PactMsg(.ask); m.what = "free_time"; m.day = day; m.part = part
            guard send(m, to: a) else { return "Not sent. Too many letters to this friend are still waiting to be delivered." }; s.myAsks[m.id] = a
            addLine(a, Line(id: m.id, ts: clock(), mine: true, kind: "ask", day: day, part: part, open: true)); note("You asked about free time", a); save(); return nil
        }
    }
    /// The owner answers a question that is waiting: free, busy or declined
    func reply(_ a: String, line id: String, _ v: String) {
        sync {
            guard ["free", "busy", "declined"].contains(v), friend(a)?.state == "friend", let i = s.chats[a]?.firstIndex(where: { $0.id == id && $0.open && !$0.mine && $0.kind == "ask" }) else { return }
            s.chats[a]![i].open = false; answer(a, s.chats[a]![i], v, "You answered"); save()
        }
    }
    private func answer(_ a: String, _ q: Line, _ v: String, _ how: String) {
        var m = PactMsg(.answer); m.of = q.ask; m.what = v; send(m, to: a)
        addLine(a, Line(id: m.id, ts: clock(), mine: true, text: v, kind: "answer", day: q.day, part: q.part)); note("\(how): \(v)", a)
    }

    // MARK: the gate
    private func count(_ k: String, per: Double, max: Int) -> Bool {
        let key = "\(k)|\(Int(clock() / per))|\(Int(per))"; s.counts[key, default: 0] += 1
        if s.counts.count > 600 { let now = clock(); s.counts = s.counts.filter { let p = $0.key.split(separator: "|"); if p.first == "welcome" { return true }; guard p.count >= 3, let n = Double(p[p.count - 2]), let w = Double(p[p.count - 1]) else { return false }; return (n + 2) * w > now } }
        return s.counts[key]! <= max
    }
    private func spent(_ k: String, per: Double) -> Int { s.counts["\(k)|\(Int(clock() / per))|\(Int(per))", default: 0] }
    /// One sealed letter from the mailbox. Everything a stranger or a hacked friend can do to this Mac goes through here.
    func receive(_ blob: Data) {
        guard let x = PactSeal.open(blob, me: me), let m = x.open(PactMsg.self, use: "msg") else { return }      // not sealed for me, or not really from who it says
        sync {
            guard s.on, x.by != address, m.to == address, m.ts.isFinite, [m.id, m.kind, m.what, m.day, m.part, m.of].allSatisfy({ $0.utf8.count <= 64 }), m.text.utf8.count <= 40_000 else { return }                       // a letter to someone else cannot be passed on to me
            let now = clock(), k = x.by + m.id
            guard m.ts > now - PactRules.keepLetters, m.ts < now + 300, s.seen[k] == nil else { return }           // old, or already seen
            // Letters from strangers are not remembered one by one: all they can do is ask to be friends, and that is limited below
            let k2 = PactMsg.Kind(rawValue: m.kind)
            if k2 == .room || k2 == .have { if friend(x.by) != nil || logs.values.contains(where: { $0.room.ever.contains(x.by) }) { handle(m, from: x.by, now: now) }; return }      // the same line twice does no harm, so nothing to remember
            if friend(x.by) != nil, !count("letters \(x.by)", per: 3600, max: 120) { return }
            if friend(x.by) != nil || logs.values.contains(where: { $0.room.ever.contains(x.by) }) {
                s.seen[k] = m.ts
                if s.seen.count > 6000 { s.seen = s.seen.filter { $0.value > now - PactRules.keepLetters - 600 } }
                handle(m, from: x.by, now: now); dirty = true
            } else if m.kind == "hello", count("strangers", per: 3600, max: 40) { handle(m, from: x.by, now: now); dirty = true }
        }
    }
    private func handle(_ m: PactMsg, from a: String, now: Double) {
        let f = friend(a), kind = PactMsg.Kind(rawValue: m.kind)
        if kind == .room || kind == .have { roomMail(m, from: a); return }        // members of a room need not be friends; the room's own rules apply
        if f?.state == "blocked" { return }
        guard let f, f.state == "friend" else {
            if kind == .hello, f == nil, s.friends.filter({ $0.state == "waiting" }).count < PactRules.strangersWaiting {
                s.friends.append(Friend(address: a, name: unique(PactRules.cleanName(m.text), a), state: "waiting")); note("Someone wants to be friends", a)
            } else if kind == .hello || kind == .accept, f?.state == "asked" { set(a) { $0.state = "friend" }; note("You are now friends", a) }
            else if kind == .bye, f != nil { s.friends.removeAll { $0.address == a } }
            return                                                                      // strangers can do nothing else
        }
        guard count("in \(a)", per: 3600, max: PactRules.messagesPerHour) else { if count("flood \(a)", per: 3600, max: 1) { note("Refused: too many messages this hour", a) }; return }
        switch kind {
        case .hello, .accept: if kind == .hello { var r = PactMsg(.accept); r.text = s.name; if count("again \(a)", per: 3600, max: 2) { send(r, to: a) } }
        case .bye: set(a) { $0.state = "blocked"; $0.why = "they ended the friendship" }; note("They ended the friendship", a)
        case .chat:
            let t = PactRules.clean(m.text); guard !t.isEmpty else { return }
            let bad = PactRules.smells(t); if bad { note("Warned you: a message asks for a secret or hides instructions", a) }
            addLine(a, Line(id: m.id, ts: now, text: t, warn: bad))                     // shown to the owner. It is never given to an AI.
        case .ask:
            if PactRules.forbidden.contains(m.what) { cut(a, "asked for '\(m.what)', which no agent may ask"); return }
            guard PactRules.known.contains(m.what), PactRules.day(m.day, now: Date(timeIntervalSince1970: now)) != nil, PactRules.parts.contains(m.part) else { note("Refused: a request outside the rules", a); return }
            guard f.freeTime != .off else { note("Refused: 'free time' is off for this friend", a); var r = PactMsg(.answer); r.of = m.id; r.what = "declined"; send(r, to: a); return }
            guard count("ask \(a)", per: 86400, max: PactRules.asksPerDay) else { note("Refused: too many questions today", a); return }
            var l = Line(id: m.id, ts: now, kind: "ask", ask: m.id, day: m.day, part: m.part, open: true)
            if f.freeTime == .auto, let d = PactRules.day(m.day, now: Date(timeIntervalSince1970: now)), let free = calendar(d, m.part) { l.open = false; addLine(a, l); answer(a, l, free ? "free" : "busy", "Your Velo answered from your calendar") }
            else { addLine(a, l); note("Waiting for your answer: a free time question", a) }
        case .answer:
            guard s.myAsks[m.of] == a, ["free", "busy", "declined"].contains(m.what), let i = s.chats[a]?.firstIndex(where: { $0.id == m.of }) else { note("Refused: an answer to something you never asked", a); return }
            s.myAsks[m.of] = nil; s.chats[a]![i].open = false
            addLine(a, Line(id: m.id, ts: now, text: m.what, kind: "answer", day: s.chats[a]![i].day, part: s.chats[a]![i].part)); note("They answered: \(m.what)", a)
        case .room, .have: break
        case nil: note("Refused: unknown kind of message", a)
        }
    }

    // MARK: rooms
    private func forget(_ id: String) { logs[id] = nil; s.rooms[id] = nil; s.from[id] = nil; s.left = (s.left + [id]).suffix(500) }
    private func pass(_ x: PactSigned, _ r: PactRoom, except: Set<String> = []) {
        for a in r.people where a != address && !except.contains(a) && r.joined.contains(a) { var m = PactMsg(.room); m.event = x; send(m, to: a, bulk: x.by != address) }
    }
    /// My own line. Everyone in the room gets it.
    private func emit(_ e: PactEvent, _ log: PactLog) -> Bool {
        guard let x = PactSigned.make(e, use: "room", by: me), let l = PactLine(x), log.take(l) == .new else { return false }
        changed.insert(log.id); s.mine = (s.mine + [l.id]).suffix(2000); pass(x, log.room); return true
    }
    private func roomMail(_ m: PactMsg, from a: String) {
        if m.kind == "have" { answerHave(m, a); return }
        guard let x = m.event, let l = PactLine(x), l.e.ts < clock() + 600, count("carry \(a)", per: 3600, max: 4000) else { return }
        if l.e.kind == .found {
            // Only a friend can invite me, only a few times, and the room's name is the hash of this very line, so nobody can pose as another room
            guard logs[l.id] == nil, !s.left.contains(l.id), friend(a)?.state == "friend", logs.count < 40, logs.values.filter({ s.from[$0.id] == a && !$0.room.joined.contains(address) }).count < 3,
                  count("invite \(a)", per: 86400, max: 10), let g = PactLog(l) else { return }
            logs[l.id] = g; s.from[l.id] = a; changed.insert(l.id); note("Invited to the room '\(PactRules.cleanName(l.e.text))'", a); return
        }
        guard let g = logs[l.e.room], g.room.ever.contains(a) else { return }
        // Counted against whoever wrote it, not whoever passed it on, and chatter apart from votes: a flood uses up only the flooder's share
        let share = "\(l.e.kind == .say ? "chat" : "line") \(g.id.prefix(8)) \(l.by)", most = l.e.kind == .say ? 300 : 600
        guard g.lines[l.id] == nil, g.room.ever.contains(l.by), spent(share, per: 3600) < most else { return }
        dirty = true; changed.insert(g.id)
        guard g.take(l) == .new else { return }          // a refused line costs its author nothing, or others could use up their share by repeating old lines
        _ = count(share, per: 3600, max: most)
        changed.insert(g.id)
        if l.e.kind == .say, g.room.active(address), !silenced(l.by, in: g.id), friend(l.by)?.state != "blocked" { s.read = s.read ?? [:]; s.read![g.id, default: 0] += 1; onMessage?("\(title(l.by, in: g.room)) in \(g.room.name)", PactRules.clean(l.e.text), g.id) }
        // Pass it on inside the same room, so nobody can tell members different stories. Not before I joined: an invitation alone must not make my Mac send anything.
        // Chat is only passed on when members compare notes, so a flood is not multiplied.
        if g.room.active(address), l.e.kind != .say { pass(x, g.room, except: [a, l.by]) }
        look(g)
    }
    /// What follows from the lines I hold: note cheats, start waiting times, confirm what waited long enough
    private func look(_ g: PactLog) {
        let r = g.room, now = clock()
        for c in r.cheats where s.cheatAt["\(g.id)|\(c)"] == nil { s.cheatAt["\(g.id)|\(c)"] = now; note("Room '\(r.name)': signed both yes and no for one proposal, silenced for 7 days", c); dirty = true }
        guard r.active(address) else { return }
        func confirm(_ p: PactRoom.Proposal) { var e = PactEvent(.confirm); e.room = g.id; e.ts = now; e.of = p.id; if emit(e, g) { dirty = true; if p.heavy { note("Room '\(r.name)': confirmed '\(p.title)'", "") } } }
        // What I once saw closed I never confirm, whatever is signed afterwards
        for p in r.proposals where [.failed, .withdrawn].contains(p.phase) && !s.closed.contains(p.id) { s.closed = (s.closed + [p.id]).suffix(3000); dirty = true }
        let open = r.proposals.filter { $0.phase == .waiting && $0.epoch == r.epoch && $0.voters.contains(address) && !s.closed.contains($0.id) }
        for p in open where !p.heavy && !p.confirmed.contains(address) { confirm(p) }
        // One confirmation per state of the room, for the first change that is ready
        let ready = open.filter(\.heavy)
        for p in ready where s.agreedAt[p.id] == nil { s.agreedAt[p.id] = now; dirty = true }
        guard !r.proposals.contains(where: { $0.heavy && $0.epoch == r.epoch && $0.confirmed.contains(address) }) else { return }
        // When a rival change becomes ready, the wait starts again for both, so that every Mac sees both before it chooses. Then the one more people confirmed, then the lower hash.
        let mine = ready.filter { confirms($0) != nil }, newest = mine.compactMap { s.agreedAt[$0.id] }.max() ?? now
        let due = mine.filter { (confirms($0)! - (s.agreedAt[$0.id] ?? now)) + newest <= now }
        if let p = due.min(by: { (-$0.confirmed.count, $0.id) < (-$1.confirmed.count, $1.id) }) { confirm(p) }
    }
    /// Now and then members tell each other which lines they hold; whoever has more sends the rest. This heals lost or held-back letters.
    private func compare() {
        let now = clock()
        for g in logs.values where g.room.active(address) && now - (lastHave[g.id] ?? 0) > 90 {
            let others = g.room.people.filter { $0 != address && g.room.joined.contains($0) }
            guard let a = others.randomElement() else { continue }
            lastHave[g.id] = now; sendHave(g, to: a)
        }
    }
    private func sendHave(_ g: PactLog, to a: String) { var m = PactMsg(.have); 
        // Large rooms are compared slice by slice, a random one each time
        let n = max(1, (g.lines.count + 799) / 800), i = Int.random(in: 0..<n)
        m.of = g.id; m.what = "\(n)"; m.part = "\(i)"; m.have = g.lines.keys.filter { Self.slice($0, n, m.id) == i }.map { String($0.prefix(32)) }; send(m, to: a, bulk: true)
    }
    /// Which slice a line falls in changes with every message, so nobody can craft lines that crowd one slice
    private static func slice(_ id: String, _ n: Int, _ salt: String) -> Int { n == 1 ? 0 : SHA256.hash(data: Data((salt + id).utf8)).prefix(4).reduce(0) { $0 << 8 | Int($1) } % n }
    private func answerHave(_ m: PactMsg, _ a: String) {
        guard let g = logs[m.of], let h = m.have, h.count <= 1400, m.id.count <= 64, let n = Int(m.what), let i = Int(m.part), (1...64).contains(n), (0..<n).contains(i), !s.outbox.contains(where: { $0.to == a && $0.bulk }), g.room.active(address), g.room.members.contains(a), !g.room.left.contains(a), count("have \(a) \(g.id)", per: 3600, max: 60) else { return }
        // Which missing lines are sent is chosen at random, so nobody can keep a real vote from ever getting its turn
        let theirs = Set(h), more = g.lines.values.filter { $0.e.kind != .found && Self.slice($0.id, n, m.id) == i && !theirs.contains(String($0.id.prefix(32))) }.shuffled()
        let first = more.filter { $0.e.kind == .propose }.prefix(30), votes = PactLog.ordered(Array(first) + Array(more.filter { $0.e.kind != .say && $0.e.kind != .propose }.prefix(50)))
        for l in votes + more.filter({ $0.e.kind == .say }).suffix(votes.isEmpty ? 15 : 0) {          // proposals and votes first, chatter only when nothing else is missing
            var x = PactMsg(.room); x.event = l.raw; send(x, to: a, bulk: true) }
        let ours = Set(g.lines.keys.map { String($0.prefix(32)) })
        if h.contains(where: { !ours.contains($0) }), clock() - (lastHave[g.id + a] ?? 0) > 60 { lastHave[g.id + a] = clock(); sendHave(g, to: a) }      // they have something I do not
    }
    @discardableResult func found(_ name: String, with: [String]) -> String {
        sync {
            var e = PactEvent(.found); e.ts = clock(); e.text = PactRules.cleanName(name); e.detail = s.name
            e.members = ([address] + with.filter { friend($0)?.state == "friend" }).prefix(PactRules.roomMax).map { $0 }
            guard s.on, let x = PactSigned.make(e, use: "room", by: me), let l = PactLine(x), let g = PactLog(l) else { return "" }
            logs[g.id] = g; changed.insert(g.id)
            for a in e.members where a != address { var m = PactMsg(.room); m.event = x; send(m, to: a) }
            note("You opened the room '\(e.text)'", ""); save(); return g.id
        }
    }
    /// Turn down an invitation, or drop a room for good
    func dismiss(_ room: String) { sync { guard let g = logs[room], !g.room.joined.contains(address) else { return }
        // Tell the friend who invited me, so that the others can decide without counting me
        if let a = s.from[room], friend(a)?.state == "friend" { var e = PactEvent(.leave); e.room = room; e.ts = clock(); var m = PactMsg(.room); m.event = PactSigned.make(e, use: "room", by: me); send(m, to: a) }
        forget(room); note("You turned down a room", ""); save() } }
    func closed(_ proposal: String) -> Bool { sync { s.closed.contains(proposal) } }
    func object(_ proposal: String) { sync { s.objected = (s.objected + [proposal]).suffix(500); note("You held back your confirmation", ""); save() } }

    /// Everything the owner does in a room goes out through here
    @discardableResult func act(_ room: String, _ kind: PactEvent.Kind, _ fill: (inout PactEvent) -> Void = { _ in }) -> String? {
        sync {
            guard s.on else { return "Pact is disconnected." }
            guard let g = logs[room] else { return "No such room." }
            let r = g.room
            var e = PactEvent(kind); fill(&e); e.room = room; e.ts = clock()
            if kind == .join { guard r.members.contains(address) else { return "The room has not let you in yet. Try again in a moment." }; e.detail = s.name } else if !r.active(address) { return "Join the room first." }
            if let w = PactRules.leak(e.text + "\n" + e.detail, mine: kind == .draft || e.type == "velo" ? PactRules.owner : []) { note("Not sent: it contained \(w)", ""); save(); return "Not sent. It looks like it contains \(w)." }
            switch kind {
            case .propose:
                e.epoch = r.epoch; e.members = r.voters(type: e.type, target: e.target, without: Set(r.cheats.filter { silenced($0, in: room) }))
                if e.type != "task", e.members.count < 2 { return "A room this small cannot decide that. You can leave it instead." }
                if r.proposals.filter({ $0.by == address && $0.phase == .open }).count >= 8 { return "You already have eight open proposals." }
            case .vote:
                guard let p = r.proposals.first(where: { $0.id == e.of }), p.voters.contains(address) else { return "You cannot vote on this." }
                if g.lines.values.contains(where: { $0.by == address && $0.e.kind == .vote && $0.e.of == e.of }) { return "You already voted. A vote cannot be changed." }
                guard p.phase == .open else { return "This vote is over." }
            case .review: guard let p = r.proposals.first(where: { $0.drafts.contains { $0.id == e.of } }) else { return "That draft is not here." }; if s.closed.contains(p.id) { return "This task was already closed." }; e.epoch = p.id
            case .draft: guard let p = r.proposals.first(where: { $0.id == e.of }), p.phase == .passed, p.target == address else { return "This task has not been approved." }; if s.closed.contains(p.id) { return "This task was already closed." }
            case .confirm, .found: return "Not possible."
            case .withdraw: guard r.proposals.first(where: { $0.id == e.of })?.by == address else { return "Only the person who proposed it can withdraw it." }
            default: break
            }
            guard emit(e, g) else { return "Could not add that. Please shorten it." }
            if kind == .leave { forget(room) } else if kind == .join { for a in Set([s.from[room] ?? r.founder, r.founder]) where a != address { sendHave(g, to: a) } }
            note(kind == .say && e.detail == "alone" ? "Your Velo wrote in a room on its own" : ["join": "You joined a room", "vote": "You voted \(e.yes ? "yes" : "no")", "propose": "You made a proposal", "withdraw": "You withdrew a proposal", "draft": "You shared a draft", "review": "You reviewed a draft", "leave": "You left a room"][kind.rawValue] ?? "You wrote in a room", "")
            if logs[room] != nil { look(g) }
            save(); return nil
        }
    }
    /// When someone I proposed is let in, my Mac sends them the invitation and the record so far
    private func welcome() {
        for g in logs.values { let r = g.room; guard r.active(address) else { continue }
            for p in r.proposals where p.type == "admit" && p.phase == .done && p.by == address && r.members.contains(p.target) && s.counts["welcome|\(p.id)"] == nil {
                s.counts["welcome|\(p.id)"] = 1; dirty = true
                // Who was let in or removed so far comes first: without it the newcomer cannot follow the rest
                let steps = Set(r.proposals.filter { $0.heavy && $0.phase == .done }.map(\.id))
                func early(_ l: PactLine) -> Bool { [.found, .join, .leave].contains(l.e.kind) || steps.contains(l.id) || steps.contains(l.e.of) }
                let all = g.lines.values.filter { $0.e.kind != .say }
                for l in (PactLog.ordered(all.filter(early)) + PactLog.ordered(all.filter { !early($0) })).prefix(100) { var m = PactMsg(.room); m.event = l.raw; send(m, to: p.target, bulk: l.e.kind != .found) }
            } }
    }

    // MARK: the mail run
    /// Sends what is waiting and picks up what arrived. Call it on a background thread.
    func tick() {
        guard on, let post = sync({ self.post }) else { sync { online = false }; return }
        if !sync({ cardSent }) {
            guard let c = sync({ PactSigned.make(PactCard(address: address, agree: me.agree.publicKey.rawRepresentation, name: s.name, ts: Date().timeIntervalSince1970), use: "card", by: me) }) else { return }
            let ok = post.put(card: c); sync { cardSent = ok; online = ok }; if !ok { onChange?(); return }
        }
        // Mail in first, so a full outbox can never keep me from hearing the others
        guard let q = PactSigned.make(PactRelay.Pull(ts: Date().timeIntervalSince1970, got: got), use: "pull", by: me), let l = post.pull(q) else { sync { online = false; cardSent = false }; onChange?(); return }
        got = l.prefix(20).map(\.id); for x in l.prefix(20) { receive(x.blob) }
        sync { online = true; for g in logs.values { look(g) }; welcome(); compare() }
        // A limited number per run; the rest waits its turn
        let out = sync { () -> [Out] in
            var o: [Out] = [], rest: [Out] = [], per: [String: Int] = [:]
            for x in s.outbox.filter({ !$0.bulk }) + s.outbox.filter(\.bulk) { if o.count < 60, per[x.to, default: 0] < 20 { o.append(x); per[x.to, default: 0] += 1 } else { rest.append(x) } }
            s.outbox = rest; if !o.isEmpty { dirty = true }; return o
        }
        var full = Set<String>()          // a mailbox that takes nothing is not tried again in this run
        var stay: [Out] = []
        for o in out {
            guard on else { break }          // the red button also stops a run in progress
            if full.contains(o.to) { stay.append(o); continue }
            var card = sync { cards[o.to] }
            if card == nil, let c = post.card(o.to), c.by == o.to, let v = c.open(PactCard.self, use: "card"), v.address == o.to { card = v; sync { cards[o.to] = v } }
            if let card, let b = PactSeal.seal(o.msg, for: card), post.drop(to: o.to, b) { continue }
            full.insert(o.to); sync { cards[o.to] = nil }; if clock() - o.at < (o.bulk ? 3600 : PactRules.keepLetters) { stay.append(o) }
        }
        sync { if s.on { s.outbox += stay }; if dirty { save() } }          // letters that could not be delivered go to the back of the line
    }
    private var cards: [String: PactCard] = [:]
}
