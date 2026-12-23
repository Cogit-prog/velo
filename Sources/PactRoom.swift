import CryptoKit
import Foundation

/// Velo Pact rooms. Every member keeps the signed lines and works out the result alone, so there is no chairman to hack.
///
/// What makes the result the same on every Mac, even with a hacked member inside:
///  - A line's name is the hash of its content. A vote names a hash, so it can never be made to count for something else.
///  - Clocks decide nothing. A signed yes counts for good, and a proposal passes when enough signed yeses exist, in whatever order they arrive.
///  - A proposal lists who may vote. Leaving someone out is only valid with proof that they left or cheated.
///  - Changes to the room itself happen one after another (`epoch`) and need two steps: more than two thirds say yes, then, after a waiting time
///    each Mac measures by itself, more than two thirds confirm. An honest Mac confirms one change per state of the room, so two rival
///    changes cannot both succeed. Tasks are confirmed too (by half, at once), so a vote that was over cannot be revived later.
struct PactEvent: Codable, Equatable {
    enum Kind: String, Codable { case found, join, say, propose, vote, confirm, withdraw, draft, review, leave }
    var kind: Kind
    var room = ""                    // the room's name-hash; empty in the founding line itself
    var ts = Date().timeIntervalSince1970        // only for showing things in order
    var once = UUID().uuidString     // makes two otherwise equal lines different
    var text = ""                    // room name, message, proposal title, draft
    var detail = ""                  // proposal text; in found and join: what the author calls themselves
    var members: [String] = []       // found: the first members. propose: who may vote
    var epoch = ""                   // propose: the state of the room it was made in. review: the proposal the draft belongs to
    var of = ""                      // vote, confirm, withdraw, draft, review: which line
    var yes = false
    var type = ""                    // propose: task, admit, remove, rule
    var target = ""                  // task: who does it. admit, remove: whom. rule: which setting
    var value = 0
    init(_ k: Kind) { kind = k }
}

struct PactRoom {
    enum Phase: Equatable { case open, waiting, passed, failed, withdrawn, done }
    struct Draft: Identifiable { var id: String, by: String, ts: Double, text: String, reviews: [String: Bool] = [:], accepted = false }
    struct Proposal: Identifiable {
        var id: String, by: String, ts: Double, title: String, detail: String, type: String, target: String, value: Int, epoch: String, voters: [String]
        var said: [String: Bool] = [:], confirmed: Set<String> = [], phase = Phase.open, drafts: [Draft] = []
        var heavy: Bool { type != "task" }
        /// For a removal the person concerned is counted too, although they have no vote: otherwise two removals could both reach their number
        var need: Int { heavy ? max(2, min(voters.count, PactRoom.need(voters.count + (type == "remove" ? 1 : 0), heavy: true))) : PactRoom.need(voters.count, heavy: false) }
        var yes: Int { said.values.filter { $0 }.count }
        var no: Int { said.count - yes }
        var agreed: Bool { yes >= need }
        var sure: Bool { agreed && confirmed.count >= need }
    }
    struct Line: Identifiable { var id: String, by: String, ts: Double, text: String, agent = false, alone = false }          // agent: written by that person's Velo; alone: without the person reading it first

    var id = "", name = "", founder = "", began: Double = 0, epoch = ""
    var members: Set<String> = [], left: Set<String> = [], joined: Set<String> = [], ever: Set<String> = []
    var names: [String: String] = [:]                 // what members call themselves (checked by nobody)
    var cheats: Set<String> = []                      // signed both yes and no for one proposal: the two signatures are the proof
    var proposals: [Proposal] = [], lines: [Line] = [], score: [String: Int] = [:]
    var settings = ["messages_per_day": 200]
    static let bounds = ["messages_per_day": 10...1000]

    var people: [String] { members.subtracting(left).sorted { ($0 != founder ? 1 : 0, $0) < ($1 != founder ? 1 : 0, $1) } }
    func active(_ a: String) -> Bool { members.contains(a) && joined.contains(a) && !left.contains(a) }

    /// Signed yeses needed. A task: more than half of everyone. The room itself (members, settings): more than two thirds of everyone, and never a single person.
    static func need(_ n: Int, heavy: Bool) -> Int { heavy ? max(2, n * 2 / 3 + 1) : n / 2 + 1 }

    static func id(_ s: PactSigned) -> String { SHA256.hash(data: Data("velo-pact/1/line|\(s.by)|".utf8) + s.bytes).map { String(format: "%02x", $0) }.joined() }
    /// Who may vote on something proposed now. For a removal, not the person concerned.
    func voters(type: String, target: String, without: Set<String> = []) -> [String] { people.filter { !(cheats.contains($0) && without.contains($0)) && !(type == "remove" && $0 == target) } }

    /// The state of the room, worked out from its lines. A pure function of the set of lines: order and arrival time make no difference.
    static func build(_ all: [PactLine]) -> PactRoom? {
        guard let f = all.first(where: { $0.e.kind == .found }) else { return nil }
        var r = PactRoom(); r.id = f.id; r.epoch = f.id; r.name = PactRules.cleanName(f.e.text); r.founder = f.by; r.began = f.e.ts
        r.members = Set(f.e.members).union([f.by]); r.names[f.by] = PactRules.cleanName(f.e.detail); r.joined = [f.by]
        var yes: [String: Set<String>] = [:], no: [String: Set<String>] = [:], conf: [String: Set<String>] = [:], took: [String: Set<String>] = [:], drafts: [String: [PactLine]] = [:], props: [String: PactLine] = [:]
        for l in all where l.e.room == f.id || l.e.kind == .found {
            switch l.e.kind {
            case .found: break
            case .join: r.joined.insert(l.by); r.names[l.by] = PactRules.cleanName(l.e.detail)
            case .leave: r.left.insert(l.by)
            case .say: r.lines.append(Line(id: l.id, by: l.by, ts: l.e.ts, text: PactRules.clean(l.e.text), agent: l.e.type == "velo", alone: l.e.type == "velo" && l.e.detail == "alone"))
            case .propose: props[l.id] = l
            case .vote: if l.e.yes { yes[l.e.of, default: []].insert(l.by) } else { no[l.e.of, default: []].insert(l.by) }
            case .confirm: conf[l.e.of, default: []].insert(l.by)
            case .withdraw: took[l.e.of, default: []].insert(l.by)
            case .draft: drafts[l.e.of, default: []].append(l)
            case .review: break
            }
        }
        for (p, y) in yes { r.cheats.formUnion(y.intersection(no[p] ?? [])) }
        r.ever = r.members

        // Walk through the changes of the room one after another. Proposals are read in the state they were made in.
        let excused = r.left.union(r.cheats), byEpoch = Dictionary(grouping: props.values, by: { $0.e.epoch })
        var seen = Set<String>()
        while seen.insert(r.epoch).inserted {
            var next: Proposal?
            for l in (byEpoch[r.epoch] ?? []) {
                let e = l.e, voters = Set(e.members)
                guard r.members.contains(l.by), voters.count == e.members.count, voters.isSubset(of: r.members) else { continue }
                var absent = r.members.subtracting(voters)
                if e.type == "remove" { guard absent.remove(e.target) != nil else { continue } }          // the person concerned does not vote
                guard absent.isSubset(of: excused) else { continue }                                         // nobody else may be left out without proof
                switch e.type {
                case "task": guard r.members.contains(e.target) else { continue }
                case "admit": guard PactAddress.key(e.target) != nil, !r.members.contains(e.target), r.members.count < PactRules.roomMax else { continue }
                case "remove": break
                case "rule": guard bounds[e.target]?.contains(e.value) == true else { continue }
                default: continue
                }
                var p = Proposal(id: l.id, by: l.by, ts: e.ts, title: PactRules.clean(e.text, max: 120), detail: PactRules.clean(e.detail), type: e.type, target: e.target, value: e.value, epoch: e.epoch, voters: e.members)
                let y = (yes[l.id] ?? []).intersection(voters), n = (no[l.id] ?? []).intersection(voters)
                for v in n { p.said[v] = false }; for v in y { p.said[v] = true }          // a signed yes stays a yes, whatever is signed later
                p.confirmed = (conf[l.id] ?? []).intersection(voters)
                if p.sure { p.phase = p.heavy ? .waiting : .passed }
                else if took[l.id]?.contains(l.by) == true { p.phase = .withdrawn }
                else if p.voters.count - p.no < p.need { p.phase = .failed }
                else if p.agreed { p.phase = .waiting }
                if p.sure, p.heavy, next == nil || p.id < next!.id { next = p }
                if p.phase == .passed {
                    let judges = voters.subtracting([e.target])
                    for d in (drafts[l.id] ?? []) where d.by == e.target { p.drafts.append(Draft(id: d.id, by: d.by, ts: d.e.ts, text: PactRules.clean(d.e.text, max: 12000))) }
                    p.drafts.sort { ($0.ts, $0.id) < ($1.ts, $1.id) }
                    for i in p.drafts.indices {
                        for v in all where v.e.kind == .review && v.e.of == p.drafts[i].id && v.e.epoch == l.id && judges.contains(v.by) { p.drafts[i].reviews[v.by] = (p.drafts[i].reviews[v.by] ?? false) || v.e.yes }
                        if !judges.isEmpty, p.drafts[i].reviews.values.filter({ $0 }).count * 2 > judges.count { p.drafts[i].accepted = true; p.phase = .done }
                    }
                    if p.phase == .done { r.score[e.target, default: 0] += 1 }
                }
                r.proposals.append(p)
            }
            guard let n = next else { break }
            if let i = r.proposals.firstIndex(where: { $0.id == n.id }) { r.proposals[i].phase = .done }
            for i in r.proposals.indices where r.proposals[i].epoch == r.epoch && r.proposals[i].heavy && r.proposals[i].id != n.id { r.proposals[i].phase = .failed }      // the room has moved on
            switch n.type {
            case "admit": r.members.insert(n.target); r.ever.insert(n.target)
            case "remove": r.members.remove(n.target)
            default: r.settings[n.target] = n.value
            }
            r.epoch = n.id
        }
        for i in r.proposals.indices where r.proposals[i].epoch != r.epoch && [.open, .waiting].contains(r.proposals[i].phase) { r.proposals[i].phase = .failed }          // made before the room changed: propose it again
        r.proposals.sort { ($0.ts, $0.id) < ($1.ts, $1.id) }
        r.lines = r.lines.filter { r.ever.contains($0.by) }.sorted { ($0.ts, $0.id) < ($1.ts, $1.id) }
        return r
    }
}

/// A room line whose signature was checked
struct PactLine {
    let id: String, by: String, e: PactEvent, raw: PactSigned
    static let bytesMax = 24_000
    init?(_ s: PactSigned) {
        guard s.bytes.count <= Self.bytesMax, s.sig.count == 64, let e = s.open(PactEvent.self, use: "room"), s.bytes.count <= 1500 || [.found, .say, .propose, .draft].contains(e.kind), e.members.count <= PactRules.roomMax, e.ts.isFinite,
              [e.room, e.once, e.epoch, e.of, e.type, e.target].allSatisfy({ $0.utf8.count <= 64 }), e.members.allSatisfy({ $0.utf8.count <= 64 }) else { return nil }
        if e.kind == .found { guard e.room.isEmpty, Set(e.members).count == e.members.count, e.members.allSatisfy({ PactAddress.key($0) != nil }) else { return nil } } else { guard !e.room.isEmpty else { return nil } }
        id = PactRoom.id(s); by = s.by; self.e = e; raw = s
    }
    /// Two lines with the same slot say the same thing: only one is kept
    var slot: String { switch e.kind { case .found: return "found"; case .join, .leave: return "\(e.kind)|\(by)"; case .vote, .review: return "\(e.kind)|\(by)|\(e.of)|\(e.yes)"; case .confirm, .withdraw: return "\(e.kind)|\(by)|\(e.of)"; default: return id } }
}

/// One room's lines on this Mac, with limits so that no member can fill it up
final class PactLog {
    private(set) var lines: [String: PactLine] = [:]
    private var slots: [String: String] = [:], built: PactRoom?
    let id: String
    init?(_ found: PactLine) { guard found.e.kind == .found else { return nil }; id = found.id; put(found) }
    init?(saved: [PactSigned]) { let l = saved.compactMap(PactLine.init); guard let f = l.first(where: { $0.e.kind == .found }) else { return nil }; id = f.id; put(f); for x in l where x.id != f.id && x.e.room == f.id { put(x) } }
    private func put(_ l: PactLine) { lines[l.id] = l; slots[l.slot] = l.id; built = nil }
    /// Whatever refers to a dropped line goes with it
    private func drop(_ l: PactLine) { for x in lines.values where x.e.of == l.id || (x.e.kind == .review && x.e.epoch == l.id) { lines[x.id] = nil; slots[x.slot] = nil }; lines[l.id] = nil; slots[l.slot] = nil; built = nil }
    var room: PactRoom { if let b = built { return b }; let b = PactRoom.build(Array(lines.values))!; built = b; return b }
    var saved: [PactSigned] { lines.values.map(\.raw) }

    enum Taken { case new, known, refused }
    /// Refused lines are not lost: members compare what they have from time to time and send it again
    func take(_ l: PactLine) -> Taken {
        guard l.e.kind != .found, l.e.room == id else { return .refused }
        if lines[l.id] != nil { return .known }
        // The same statement signed twice in different wording: everyone keeps the one with the lower hash, so all end up holding the same line
        if let old = slots[l.slot] { if l.id < old { lines[old] = nil; put(l) }; return .known }
        let r = room
        guard r.ever.contains(l.by) else { return .refused }                                    // only people who are or were members
        func mine(_ k: PactEvent.Kind) -> [PactLine] { lines.values.filter { $0.by == l.by && $0.e.kind == k } }
        switch l.e.kind {
        case .found: return .refused
        case .join, .leave: break
        case .say: let m = mine(.say); if m.count >= 300, let old = m.min(by: { ($0.e.ts, $0.id) < ($1.e.ts, $1.id) }) { drop(old) }
        case .propose:
            // At most 60 kept per person that nobody else reacted to; the oldest makes room
            let used = Set(lines.values.filter { $0.by != l.by }.map(\.e.of)), m = mine(.propose).filter { !used.contains($0.id) }
            if m.count >= 60, let old = m.min(by: { ($0.e.ts, $0.id) < ($1.e.ts, $1.id) }) { drop(old) }
        case .vote, .confirm, .withdraw: guard lines[l.e.of]?.e.kind == .propose else { return .refused }
        case .draft:
            // At most five that nobody else has reviewed. One that someone reviewed is always taken, or two Macs could keep different ones for good.
            guard let p = lines[l.e.of], p.e.kind == .propose, p.e.target == l.by else { return .refused }
            let wanted = Set(lines.values.filter { $0.e.kind == .review && $0.by != l.by }.map(\.e.of))
            if !wanted.contains(l.id) {
                let m = mine(.draft).filter { $0.e.of == l.e.of && !wanted.contains($0.id) }
                if m.count >= 5, let top = m.max(by: { $0.id < $1.id }) { guard l.id < top.id else { return .refused }; lines[top.id] = nil; slots[top.slot] = nil }
            }
        case .review:
            // A review of a draft I hold is always taken. It may also arrive before its draft; of those, each person gets the twenty with the lowest hashes.
            guard lines[l.e.epoch]?.e.kind == .propose else { return .refused }
            if let d = lines[l.e.of] { guard d.e.kind == .draft, d.e.of == l.e.epoch else { return .refused } }
            else {
                let m = mine(.review).filter { $0.e.epoch == l.e.epoch && lines[$0.e.of] == nil }
                if m.count >= 20, let top = m.max(by: { $0.id < $1.id }) { guard l.id < top.id else { return .refused }; lines[top.id] = nil; slots[top.slot] = nil }
            }
        }
        put(l); return .new
    }
    /// Lines in an order in which each can be understood (what it refers to comes first)
    static func ordered(_ l: [PactLine]) -> [PactLine] {
        func rank(_ k: PactEvent.Kind) -> Int { switch k { case .found: return 0; case .join, .leave: return 1; case .propose: return 2; case .vote, .confirm, .withdraw: return 3; case .review: return 4; case .draft: return 5; case .say: return 6 } }
        return l.sorted { (rank($0.e.kind), $0.e.ts, $0.id) < (rank($1.e.kind), $1.e.ts, $1.id) }
    }
}
