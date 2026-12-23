import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

/// The Pact window: friends and rooms on the left, the conversation on the right, and below it what the gate just did.
enum PactWindow {
    private static var win: NSWindow?
    private static var model: PactModel?
    static func looking(at id: String) -> Bool { win?.isKeyWindow == true && model?.selected == id }
    static func show(_ select: String? = nil) {
        DispatchQueue.main.async {
            PactNotice.ask()
            if win == nil {
                Pact.shared.open()
                let m = PactModel(); model = m
                let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1020, height: 680), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
                w.title = "Velo Pact"; w.titlebarAppearsTransparent = true; w.titleVisibility = .hidden; w.isReleasedWhenClosed = false; w.minSize = CGSize(width: 860, height: 520)
                let h = NSHostingView(rootView: PactView(m: m)); h.sizingOptions = []; w.contentView = h; w.setContentSize(CGSize(width: 1020, height: 680)); w.center(); win = w
            }
            if let select { model?.selected = select }
            model?.refresh(); NSApp.activate(ignoringOtherApps: true); win?.makeKeyAndOrderFront(nil)
        }
    }
}

final class PactModel: ObservableObject {
    @Published var friends: [PactNode.Friend] = []
    @Published var rooms: [PactRoom] = []
    @Published var journal: [PactNode.Entry] = []
    @Published var lines: [PactNode.Line] = []
    @Published var online = false
    @Published var on = true
    @Published var intact = true
    @Published var name = ""
    @Published var relay = ""
    @Published var error = ""
    @Published var thinking = ""
    @Published var takes: [String: String] = [:]
    @Published var showGate = false
    @Published var alone: PactAuto.Run?
    @Published var asking = false
    @Published var notes = false         // off every time: the owner decides anew whether what they taught may be used
    func together(_ r: PactRoom, notes use: Bool) { notes = false; Pact.shared.auto.start(r, notes: use); refresh() }
    @Published var unread: [String: Int] = [:]
    @Published var peek: [String: String] = [:]          // the last thing said, for the list
    @Published var selected = "" { didSet { refresh() } }
    @Published var draft: (room: String, of: String, title: String, text: String)?
    var node: PactNode? { Pact.shared.node }
    private var queued = false
    init() {
        node?.onChange = { [weak self] in DispatchQueue.main.async { self?.soon() } }
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.refresh() }
        refresh()
    }
    private func soon() { guard !queued else { return }; queued = true; DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.queued = false; self?.refresh() } }
    func refresh() {
        guard let n = node else { return }
        let sel = selected
        DispatchQueue.global(qos: .userInitiated).async {
            if !sel.isEmpty, DispatchQueue.main.sync(execute: { PactWindow.looking(at: sel) }) { n.markRead(sel) }
            let u = n.unread
            let f = n.friends, r = n.rooms, j = Array(n.journal.suffix(60).reversed()), l = n.chat(sel), ok = n.journalIntact, o = n.online, on = n.on, nm = n.name, re = n.relay
            var pk: [String: String] = [:]
            for x in f { if let t = n.chat(x.address).last(where: { $0.kind != "note" }) { pk[x.address] = (t.mine ? "You: " : "") + (t.kind == "chat" ? t.text : t.kind == "ask" ? "Free time question" : t.text.capitalized) } }
            for x in r { if let t = x.lines.last { pk[x.id] = (t.by == n.address ? (t.agent ? "Your Velo: " : "You: ") : n.title(t.by, in: x) + (t.agent ? "'s Velo: " : ": ")) + t.text } }
            DispatchQueue.main.async { withAnimation(.easeOut(duration: 0.2)) { self.unread = u; self.alone = Pact.shared.auto.run(self.selected); self.peek = pk; self.friends = f; self.rooms = r; self.journal = j; if self.selected == sel { self.lines = l }; self.intact = ok; self.online = o; self.on = on; self.name = nm; self.relay = re } }
        }
    }
    /// Four at the table: the owner, the friend and both Velos. Opens the room the two already share, if there is one.
    func meet(_ f: PactNode.Friend) {
        guard let n = node else { return }
        if let r = rooms.first(where: { $0.people.count == 2 && $0.people.contains(f.address) && $0.active(n.address) }) { selected = r.id; return }
        let id = n.found("\(n.name) & \(f.name)", with: [f.address]); refresh(); if !id.isEmpty { selected = id }
    }
    func fail(_ e: String?) { error = e ?? ""; refresh() }
    func title(_ a: String) -> String { node?.title(a) ?? "" }
    func opinion(_ r: PactRoom, _ p: PactRoom.Proposal) {
        thinking = p.id
        DispatchQueue.global().async { let t = PactMind.opinion(r, p, cfg: Pact.shared.cfg); DispatchQueue.main.async { self.thinking = ""; self.takes[p.id] = t ?? "Claude did not answer." } }
    }
    func speak(_ r: PactRoom, note: String) {
        guard let n = node, thinking.isEmpty else { return }; thinking = "speak"
        DispatchQueue.global().async { let t = PactMind.speak(r, for: n.name, note: note, about: n.about, name: { n.title($0, in: r) }, cfg: Pact.shared.cfg); DispatchQueue.main.async { self.thinking = ""; if let t { self.draft = (r.id, "", "Your Velo would say", t) } else { self.error = "Claude did not answer." } } }
    }
    func conclude(_ r: PactRoom, _ done: @escaping (String, String) -> Void) {
        guard let n = node, thinking.isEmpty else { return }; thinking = "conclude"
        DispatchQueue.global().async { let t = PactMind.conclude(r, name: { n.title($0, in: r) }, cfg: Pact.shared.cfg); DispatchQueue.main.async { self.thinking = ""; if let t { done(t.title, t.detail) } else { self.error = "Claude did not answer." } } }
    }
    func work(_ r: PactRoom, _ p: PactRoom.Proposal) {
        thinking = p.id
        DispatchQueue.global().async { let t = PactMind.draft(r, p, about: self.node?.about ?? "", talk: "\n\n" + PactMind.meeting(r) { self.node?.title($0, in: r) ?? "" }, cfg: Pact.shared.cfg); DispatchQueue.main.async { self.thinking = ""; if let t { self.draft = (r.id, p.id, p.title, t) } else { self.error = "Claude did not answer." } } }
    }
}

private func tone(_ light: UInt32, _ dark: UInt32) -> Color {
    func c(_ v: UInt32) -> NSColor { NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1) }
    return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? c(dark) : c(light) })
}
private let clay = tone(0xC8613C, 0xE07B54), paper = tone(0xFCF9F4, 0x1C1A19), rail = tone(0xF3ECE2, 0x242120), sheetTone = tone(0xFFFFFF, 0x2B2826), ink = tone(0x231F1C, 0xF3EEE8), quiet = tone(0x7C7168, 0xA79C92), edge = tone(0xE7DDD0, 0x3A3532), good = tone(0x2F8F5B, 0x5CC38A), stop = tone(0xC23A2E, 0xF0695C)
private func soft(_ c: Color = ink, _ o: Double = 0.06) -> Color { c.opacity(o) }
private let en = Locale(identifier: "en_US")

/// Velo's own sign: three falling arrows. Wherever it appears, an agent is speaking and not a person.
private struct Mark: View {
    var size: CGFloat = 14, color = clay
    var body: some View {
        Canvas { g, s in
            for i in 0..<3 {
                let w = s.width * (1 - 0.2 * CGFloat(2 - i)), y = s.height * (0.12 + 0.27 * CGFloat(i)); var p = Path()
                p.move(to: CGPoint(x: (s.width - w) / 2 + 1, y: y)); p.addLine(to: CGPoint(x: s.width / 2, y: y + w * 0.3)); p.addLine(to: CGPoint(x: (s.width + w) / 2 - 1, y: y))
                g.stroke(p, with: .color(color.opacity(0.45 + 0.275 * Double(i))), style: StrokeStyle(lineWidth: s.width * 0.13, lineCap: .round, lineJoin: .round))
            }
        }.frame(width: size, height: size)
    }
}
/// A person's color. Two people on this Mac never share one until all eight are used.
private enum Hue {
    static let all: [(UInt32, UInt32)] = [(0x4E7FD0, 0x2F5CA8), (0xE0894A, 0xBF6426), (0x4FA57A, 0x2E7C55), (0x9A6BC9, 0x7445A6), (0xD9657F, 0xB33F5B), (0x3FA3B0, 0x217A87), (0xC79A35, 0x9C7416), (0x7A7F92, 0x565B6E)]
    private static var taken: [String: Int] = [:]
    static func of(_ id: String) -> [Color] {
        let k: Int = taken[id] ?? {
            let h = id.unicodeScalars.reduce(7) { ($0 &* 31 &+ Int($1.value)) & 0xFFFFFF } % all.count, used = Set(taken.values)
            let k = (0..<all.count).map { (h + $0) % all.count }.first { !used.contains($0) } ?? h; taken[id] = k; return k
        }()
        func c(_ v: UInt32) -> Color { Color(red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255) }
        return [c(all[k].0), c(all[k].1)]
    }
}
/// A person, or with `agent` that person's Velo (rounded square with the sign on it)
private struct Face: View {
    let name: String, id: String; var size: CGFloat = 32, agent = false
    var body: some View {
        let fill = LinearGradient(colors: Hue.of(id), startPoint: .topLeading, endPoint: .bottomTrailing)
        ZStack(alignment: .bottomTrailing) {
            Circle().fill(fill).frame(width: size, height: size).overlay(Text(String(name.prefix(1)).uppercased()).font(.system(size: size * 0.42, weight: .bold, design: .rounded)).foregroundColor(.white))
            if agent { Mark(size: size * 0.32).padding(size * 0.07).background(Circle().fill(sheetTone)).overlay(Circle().stroke(edge)).offset(x: size * 0.16, y: size * 0.12) }
        }
    }
}
/// A filled shape inside a slightly larger one. A stroke this thin leaves specks at the round ends.
private struct Rim: View {
    let r: CGFloat, fill: Color, line: Color
    var body: some View { ZStack { RoundedRectangle(cornerRadius: r).fill(line); RoundedRectangle(cornerRadius: r - 1).fill(fill).padding(line == .clear ? 0 : 1) } }
}
private struct Pill: ButtonStyle {
    var main = false, danger = false
    func makeBody(configuration c: Configuration) -> some View {
        c.label.lineLimit(1).fixedSize().font(.system(size: 12.5, weight: .semibold)).padding(.horizontal, 15).padding(.vertical, 7.5).foregroundColor(main || danger ? .white : ink)
            .background(Rim(r: 15, fill: danger ? stop : main ? clay : sheetTone, line: main || danger ? .clear : edge)).opacity(c.isPressed ? 0.6 : 1)
    }
}

struct PactView: View {
    @ObservedObject var m: PactModel
    @State private var sheet = ""
    var body: some View {
        HStack(spacing: 0) {
            side.frame(width: 236).background(rail)
            Rectangle().fill(edge).frame(width: 1)
            VStack(spacing: 0) { Group {
                if m.node == nil { note("lock.trianglebadge.exclamationmark", Pact.shared.problem) }
                else if m.relay.isEmpty { SetUp(m: m) }
                else if let r = m.rooms.first(where: { $0.id == m.selected }) { RoomView(m: m, r: r) }
                else if let f = m.friends.first(where: { $0.address == m.selected }) { ChatView(m: m, f: f) }
                else { MeView(m: m) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                if m.node != nil, !m.relay.isEmpty { gate }
            }.background(paper)
        }
        .foregroundColor(ink).ignoresSafeArea()
        .sheet(isPresented: Binding(get: { !sheet.isEmpty }, set: { if !$0 { sheet = "" } })) { if sheet == "friend" { AddFriend(m: m) { sheet = "" } } else { NewRoom(m: m) { sheet = "" } } }
        .sheet(isPresented: Binding(get: { m.draft != nil }, set: { if !$0 { m.draft = nil } })) { DraftView(m: m) }
        .alert("Velo Pact", isPresented: Binding(get: { !m.error.isEmpty }, set: { if !$0 { m.error = "" } })) { Button("OK") {} } message: { Text(m.error) }
    }
    private func note(_ i: String, _ t: String) -> some View { VStack(spacing: 14) { Image(systemName: i).font(.system(size: 34)).foregroundColor(clay); Text(t).multilineTextAlignment(.center).frame(maxWidth: 380) } }

    private var side: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) { Mark(size: 19); Text("Velo Pact").font(.system(size: 18, weight: .bold, design: .rounded)); Spacer() }.padding(.top, 46).padding(.bottom, 10).padding(.leading, 6)
            row(m.name, node: m.node?.address ?? "", sel: "", sub: !m.on ? "Disconnected" : m.online ? "You and your Velo" : "Connecting…", dot: !m.on ? stop : m.online ? good : .orange, agent: true)
            head("Friends") { sheet = "friend" }
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(m.friends) { f in row(f.name, node: f.address, sel: f.address, sub: ["asked": "Request sent", "waiting": "Wants to be friends", "blocked": "Blocked"][f.state] ?? m.peek[f.address] ?? (f.checked ? "Checked in person" : "Friend"), dot: f.state == "waiting" ? clay : f.state == "blocked" ? stop : f.checked ? good : nil) }
                    head("Rooms") { sheet = "room" }.padding(.top, 6)
                    ForEach(m.rooms, id: \.id) { r in
                        roomRow(r)
                    }
                }
            }
            Button { m.node?.setOn(!m.on); m.refresh() } label: { HStack { Image(systemName: m.on ? "bolt.slash.fill" : "bolt.fill"); Text(m.on ? "Disconnect everyone" : "Reconnect") }.font(.system(size: 12, weight: .semibold)).foregroundColor(m.on ? stop : .white).frame(maxWidth: .infinity).padding(.vertical, 9).background(RoundedRectangle(cornerRadius: 11).fill(m.on ? stop.opacity(0.1) : clay)) }.buttonStyle(.plain).padding(.bottom, 14)
        }.padding(.horizontal, 12)
    }
    private func roomRow(_ r: PactRoom) -> some View {
        let me = m.node?.address ?? "", mine = r.proposals.filter { $0.phase == .open && $0.voters.contains(me) && $0.said[me] == nil }.count
        return Button { m.selected = r.id } label: {
            HStack(spacing: 10) {
                Stack(ids: r.people, name: { m.node?.title($0, in: r) ?? "" })
                VStack(alignment: .leading, spacing: 2) { Text(r.name).font(.system(size: 13, weight: .semibold)).lineLimit(1); Text(r.active(me) ? m.peek[r.id] ?? "\(r.people.count) people" : "Invitation").font(.system(size: 11)).foregroundColor(quiet).lineLimit(1) }
                Spacer(minLength: 0)
                if mine > 0 { Image(systemName: "hand.raised.fill").font(.system(size: 10.5, weight: .bold)).foregroundColor(clay).help("Waiting for your vote") }
                Count(n: m.unread[r.id] ?? 0)
            }.padding(8).background(pick(r.id)).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    private func pick(_ s: String) -> some View { RoundedRectangle(cornerRadius: 12).fill(m.selected == s ? sheetTone : .clear).shadow(color: .black.opacity(m.selected == s ? 0.07 : 0), radius: 4, y: 1) }
    private func head(_ t: String, _ add: @escaping () -> Void) -> some View { HStack { Text(t).font(.system(size: 11.5, weight: .semibold)).foregroundColor(quiet); Spacer(); Button(action: add) { Image(systemName: "plus").font(.system(size: 11, weight: .bold)) }.buttonStyle(.plain).disabled(m.relay.isEmpty).help("Add") }.padding(.horizontal, 7).padding(.top, 10).padding(.bottom, 2) }
    private func row(_ n: String, node a: String, sel: String, sub: String, dot: Color?, agent: Bool = false) -> some View {
        Button { m.selected = sel } label: {
            HStack(spacing: 10) { Face(name: n, id: a, size: 34, agent: agent); VStack(alignment: .leading, spacing: 2) { Text(n).font(.system(size: 13, weight: .semibold)).lineLimit(1); HStack(spacing: 4) { if let dot { Circle().fill(dot).frame(width: 6, height: 6) }; Text(sub).font(.system(size: 11)).foregroundColor(quiet).lineLimit(1) } }; Spacer(minLength: 0); Count(n: m.unread[sel] ?? 0) }
                .padding(8).background(pick(sel)).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    private static func bad(_ w: String) -> Bool { ["Blocked", "Refused", "Not sent", "Warned", "Room '"].contains { w.hasPrefix($0) } }
    /// One line that always says what the gate did last. Opened up, the whole signed record.
    private var gate: some View {
        let last = m.journal.first, bad = !m.intact || last.map { Self.bad($0.what) } == true
        return VStack(spacing: 0) {
            Rectangle().fill(bad ? stop : edge).frame(height: 1)
            Button { withAnimation(.easeOut(duration: 0.2)) { m.showGate.toggle() } } label: {
                HStack(spacing: 9) {
                    Image(systemName: bad ? "hand.raised.fill" : "checkmark.shield.fill").font(.system(size: 13, weight: .semibold)); Text("The gate").font(.system(size: 12, weight: .bold))
                    Text(!m.intact ? "This record was altered." : (last.map { ($0.who.isEmpty ? "" : m.title($0.who) + " · ") + $0.what } ?? "Nothing has passed yet.")).font(.system(size: 12, weight: bad ? .semibold : .regular)).lineLimit(1).opacity(bad ? 1 : 0.75)
                    Spacer(minLength: 8); Image(systemName: m.showGate ? "chevron.down" : "chevron.up").font(.system(size: 10, weight: .bold)).opacity(0.6)
                }.foregroundColor(bad ? .white : ink).padding(.horizontal, 18).padding(.vertical, 11).background(bad ? stop : rail).contentShape(Rectangle())
            }.buttonStyle(.plain).help("Everything Pact did, signed line by line")
            if m.showGate { ScrollView { VStack(alignment: .leading, spacing: 0) { ForEach(m.journal, id: \.n) { e in
                let b = Self.bad(e.what)
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(Date(timeIntervalSince1970: e.ts).formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: en))).font(.system(size: 11).monospacedDigit()).foregroundColor(quiet).frame(width: 58, alignment: .trailing)
                    Circle().fill(b ? stop : good).frame(width: 7, height: 7)
                    Text(e.who.isEmpty ? e.what : "\(m.title(e.who)) · \(e.what)").font(.system(size: 12, weight: b ? .semibold : .regular)).foregroundColor(b ? stop : ink).fixedSize(horizontal: false, vertical: true); Spacer(minLength: 0)
                }.padding(.vertical, 5)
            } }.padding(.horizontal, 14).padding(.vertical, 8) }.frame(height: 190).background(rail) }
        }
    }
}

private struct Count: View {
    let n: Int
    var body: some View { if n > 0 { Text(n > 99 ? "99+" : "\(n)").font(.system(size: 10.5, weight: .bold)).foregroundColor(.white).padding(.horizontal, 5.5).frame(minWidth: 18, minHeight: 18).background(Capsule().fill(clay)).fixedSize() } }
}
private func hour(_ t: Double) -> some View { Text(Date(timeIntervalSince1970: t).formatted(Date.FormatStyle(date: Calendar.current.isDateInToday(Date(timeIntervalSince1970: t)) ? .omitted : .abbreviated, time: .shortened, locale: en))).font(.system(size: 10)).foregroundColor(quiet).fixedSize() }

/// Up to three members, overlapping
private struct Stack: View {
    let ids: [String], name: (String) -> String; var size: CGFloat = 34
    var body: some View {
        let few = Array(ids.prefix(3)), s = size * (few.count > 1 ? 0.62 : 1)
        ZStack { ForEach(Array(few.enumerated()), id: \.element) { i, a in Face(name: name(a), id: a, size: s).overlay(Circle().stroke(rail, lineWidth: 1.5)).offset(x: few.count == 1 ? 0 : few.count == 2 ? (i == 0 ? -s * 0.28 : s * 0.28) : [0, -s * 0.36, s * 0.36][i], y: few.count < 3 ? 0 : [-s * 0.3, s * 0.26, s * 0.26][i]) } }.frame(width: size, height: size)
    }
}

private struct SetUp: View {
    @ObservedObject var m: PactModel; @State private var url = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("One mailbox for you and your friends").font(.system(size: 22, weight: .bold))
            Text("Pact has no central server. One of you keeps the mailbox on a Mac, and the others enter its address. It only holds sealed letters: whoever runs it cannot read them, but can see when each address receives one.").foregroundColor(quiet).fixedSize(horizontal: false, vertical: true)
            HStack { TextField("https://…", text: $url).textFieldStyle(.roundedBorder); Button("Use this mailbox") { if m.node?.setRelay(url) != true { m.error = "Please enter an address that starts with https://." }; m.refresh() }.buttonStyle(Pill(main: true)) }
            Divider()
            Button("Keep the mailbox on this Mac") { if Pact.startRelay() { UserDefaults.standard.set(true, forKey: "pactRelay"); m.node?.setRelay("http://127.0.0.1:8797/\(Pact.door)"); m.refresh() } else { m.error = "Could not open the mailbox. Is another one already running?" } }.buttonStyle(Pill())
            Text("Then share it with your friends over HTTPS, for example with Tailscale:  tailscale serve --bg 8797\nThe address you give them ends with the secret part shown on your address page.").font(.system(size: 12)).foregroundColor(quiet).textSelection(.enabled)
        }.frame(maxWidth: 440).padding(30)
    }
}

private struct MeView: View {
    @ObservedObject var m: PactModel; @State private var name = ""
    @State private var copied = false
    @State private var about = ""
    @State private var saved = ""
    private func qr(_ s: String) -> NSImage? {
        let f = CIFilter.qrCodeGenerator(); f.message = Data(s.utf8); f.correctionLevel = "M"
        guard let o = f.outputImage?.transformed(by: .init(scaleX: 8, y: 8)), let c = CIContext().createCGImage(o, from: o.extent) else { return nil }
        return NSImage(cgImage: c, size: o.extent.size)
    }
    var body: some View {
        let a = m.node?.address ?? ""
        ScrollView { VStack(spacing: 16) {
            Text("Your agent's address").font(.system(size: 22, weight: .bold)).padding(.top, 46)
            if let q = qr(a) { Image(nsImage: q).interpolation(.none).resizable().frame(width: 168, height: 168).padding(12).background(RoundedRectangle(cornerRadius: 16).fill(.white)).shadow(color: .black.opacity(0.12), radius: 10, y: 3) }
            Text(a).font(.system(size: 12, design: .monospaced)).multilineTextAlignment(.center).textSelection(.enabled).frame(maxWidth: 330)
            Button(copied ? "Copied" : "Copy address") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(a, forType: .string); copied = true; DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false } }.buttonStyle(Pill(main: true))
            HStack { Text("Shown to friends as").foregroundColor(quiet); TextField(m.name, text: $name).textFieldStyle(.roundedBorder).frame(width: 140).onSubmit { if !name.isEmpty { m.node?.setName(name); m.refresh() } } }.font(.system(size: 12))
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 7) { Mark(size: 14); Text("What your Velo knows from you").font(.system(size: 13, weight: .bold)) }
                Text("Your field, what you have learned, how you work. Your Velo uses it when it speaks or drafts for you. The notes stay on this Mac, and you read every word before it is shared.").font(.system(size: 11.5)).foregroundColor(quiet).fixedSize(horizontal: false, vertical: true)
                TextEditor(text: $about).font(.system(size: 13)).scrollContentBackground(.hidden).frame(height: 120).padding(8).background(RoundedRectangle(cornerRadius: 11).fill(sheetTone)).overlay(RoundedRectangle(cornerRadius: 11).stroke(edge))
                HStack { Spacer(); Button(about == saved ? "Saved" : "Save") { m.node?.setAbout(about); saved = about }.buttonStyle(Pill(main: about != saved)).disabled(about == saved) }
            }.frame(maxWidth: 440).onAppear { about = m.node?.about ?? ""; saved = about }
            if m.relay.hasPrefix("http://127") { Text("You keep the mailbox. Friends enter your HTTPS address followed by  /\(Pact.door)").font(.system(size: 11)).foregroundColor(quiet).textSelection(.enabled).multilineTextAlignment(.center).frame(maxWidth: 420) }
            VStack(alignment: .leading, spacing: 7) {
                Text("The constitution").font(.system(size: 13, weight: .bold))
                Text("Seven articles no vote can change.").font(.system(size: 11.5)).foregroundColor(quiet)
                ForEach(Array(PactRules.articles.enumerated()), id: \.offset) { i, t in HStack(alignment: .top, spacing: 8) { Text("\(i + 1)").font(.system(size: 11, weight: .bold)).foregroundColor(clay).frame(width: 12); Text(t).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true) } }
            }.padding(16).frame(maxWidth: 440, alignment: .leading).background(RoundedRectangle(cornerRadius: 14).fill(soft())).padding(.bottom, 24)
        }.frame(maxWidth: .infinity) }
    }
}

private struct AddFriend: View {
    @ObservedObject var m: PactModel; let close: () -> Void; @State private var a = ""
    @State private var n = ""
    @State private var why = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add a friend").font(.system(size: 17, weight: .bold))
            TextField("Their address (velo1…)", text: $a).textFieldStyle(.roundedBorder); TextField("Name you know them by", text: $n).textFieldStyle(.roundedBorder)
            Text(why.isEmpty ? "They have to accept before either of you can write." : why).font(.system(size: 12)).foregroundColor(why.isEmpty ? .secondary : .red)
            HStack { Spacer(); Button("Cancel", action: close).buttonStyle(Pill()); Button("Send request") { if let e = m.node?.add(a, as: n) { why = e } else { m.refresh(); close() } }.buttonStyle(Pill(main: true)) }
        }.padding(24).frame(width: 440).background(paper)
    }
}
private struct NewRoom: View {
    @ObservedObject var m: PactModel; let close: () -> Void; @State private var n = ""
    @State private var pick = Set<String>()
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New room").font(.system(size: 17, weight: .bold)); TextField("What are you working on together?", text: $n).textFieldStyle(.roundedBorder)
            ForEach(m.friends.filter { $0.state == "friend" }) { f in Toggle(isOn: Binding(get: { pick.contains(f.address) }, set: { if $0 { pick.insert(f.address) } else { pick.remove(f.address) } })) { HStack { Face(name: f.name, id: f.address, size: 22); Text(f.name) } } }
            HStack { Spacer(); Button("Cancel", action: close).buttonStyle(Pill()); Button("Open room") { guard !n.isEmpty, !pick.isEmpty, let id = m.node?.found(n, with: Array(pick)) else { return }; m.refresh(); m.selected = id; close() }.buttonStyle(Pill(main: true)) }
        }.padding(24).frame(width: 380).background(paper)
    }
}

private struct Composer: View {
    let hint: String, send: (String) -> Bool; var velo: ((String) -> Void)? = nil, busy = false, alone: (() -> Void)? = nil
    @State private var t = ""
    var body: some View {
        HStack(spacing: 8) {
            if let velo { Button { velo(t); t = "" } label: { HStack(spacing: 6) { Mark(size: 13); Text(busy ? "Thinking…" : "Let my Velo speak") } }.buttonStyle(Pill()).disabled(busy).help("Your Velo suggests what to say. Type a note first if you like. You read it before it is shared.") }
            if let alone { Button(action: alone) { HStack(spacing: 6) { Mark(size: 13); Text("Velos only") } }.buttonStyle(Pill()).help("Let the Velos work it out on their own") }
            TextField(hint, text: $t).textFieldStyle(.plain).padding(.horizontal, 14).padding(.vertical, 9).background(Rim(r: 16, fill: sheetTone, line: edge)).onSubmit(go)
            Button(action: go) { Image(systemName: "arrow.up").font(.system(size: 13, weight: .bold)).foregroundColor(.white).frame(width: 30, height: 30).background(Circle().fill(clay)) }.buttonStyle(.plain).help("Send")
        }.padding(12)
    }
    private func go() { if !t.trimmingCharacters(in: .whitespaces).isEmpty, send(t) { t = "" } }
}

private struct ChatView: View {
    @ObservedObject var m: PactModel; let f: PactNode.Friend
    @State private var asking = false
    @State private var day = Date()
    @State private var part = "evening"
    @State private var showSafety = false
    private var iso: String { let x = DateFormatter(); x.locale = Locale(identifier: "en_US_POSIX"); x.dateFormat = "yyyy-MM-dd"; return x.string(from: day) }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Face(name: f.name, id: f.address, size: 40, agent: true)
                VStack(alignment: .leading, spacing: 2) { Text(f.name).font(.system(size: 17, weight: .bold, design: .rounded)); Text(f.name + " and their Velo · " + PactAddress.short(f.address)).font(.system(size: 11)).foregroundColor(quiet).lineLimit(1) }
                Spacer()
                if f.state == "friend" {
                    Button { m.meet(f) } label: { HStack(spacing: 6) { Mark(size: 12); Text("Meeting") } }.buttonStyle(Pill()).help("You, your Velo, \(f.name) and their Velo")
                    Button { showSafety.toggle() } label: { Label(f.checked ? "Checked" : "Check it's them", systemImage: f.checked ? "checkmark.seal.fill" : "seal") }.buttonStyle(Pill())
                        .popover(isPresented: $showSafety) { VStack(spacing: 10) { Text("Read these to each other").font(.system(size: 13, weight: .bold)); Text(m.node?.safety(f.address) ?? "").font(.system(size: 17, weight: .medium, design: .monospaced)); Text("In person or on a call. If they match, nobody sits in between.").font(.system(size: 11)).foregroundColor(quiet); Button(f.checked ? "Clear" : "They match") { m.node?.setChecked(f.address, !f.checked); showSafety = false; m.refresh() }.buttonStyle(Pill(main: true)) }.padding(18) }
                    Menu {
                        Section("Their Velo may ask when you're free") {
                            Button((f.freeTime == .off ? "✓ " : "") + "Never") { m.node?.allow(f.address, .off); m.refresh() }
                            Button((f.freeTime == .ask ? "✓ " : "") + "Ask me each time") { m.node?.allow(f.address, .ask); m.refresh() }
                            Button((f.freeTime == .auto ? "✓ " : "") + "Answer from my calendar (free or busy only)") { PactCalendar.request { ok in if ok { m.node?.allow(f.address, .auto); m.refresh() } else { m.error = "Calendar access is off. Allow Velo in System Settings › Privacy & Security › Calendars." } } }
                        }
                        Button("Block", role: .destructive) { m.node?.block(f.address); m.refresh() }
                    } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).frame(width: 34)
                }
            }.padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 13)
            Rectangle().fill(edge).frame(height: 1)
            GeometryReader { geo in ScrollViewReader { sc in ScrollView { VStack(spacing: 12) {
                Spacer(minLength: 0)
                VStack(spacing: 7) { HStack(spacing: 14) { Face(name: m.name, id: m.node?.address ?? "", size: 40, agent: true); Image(systemName: "lock.fill").font(.system(size: 12)).foregroundColor(good); Face(name: f.name, id: f.address, size: 40, agent: true) }; Text("Sealed on your Mac. Only \(f.name)'s Mac can open it.").font(.system(size: 11.5)).foregroundColor(quiet) }.padding(.bottom, 10)
                ForEach(m.lines) { l in line(l).id(l.id) }
            }.padding(20).frame(minHeight: geo.size.height) }.onChange(of: m.lines.last?.id) { _, id in if let id { withAnimation { sc.scrollTo(id, anchor: .bottom) } } }.onAppear { if let id = m.lines.last?.id { sc.scrollTo(id, anchor: .bottom) } } } }
            if f.state == "waiting" { HStack { Text("\(f.name) wants to be friends.").font(.system(size: 13)); Button("Accept") { m.node?.accept(f.address); m.refresh() }.buttonStyle(Pill(main: true)); Button("Decline") { m.node?.decline(f.address); m.selected = "" }.buttonStyle(Pill()) }.padding(18) }
            else if f.state == "blocked" { HStack { Text("Cut off: \(f.why).").font(.system(size: 13)).foregroundColor(.red); Button("Lift the block") { m.node?.unblock(f.address); m.selected = "" }.buttonStyle(Pill()) }.padding(18) }
            else if f.state == "asked" { Text("Waiting for \(f.name) to accept.").foregroundColor(quiet).padding(18) }
            else {
                if asking { HStack { DatePicker("", selection: $day, in: Date()..., displayedComponents: .date).labelsHidden(); Picker("", selection: $part) { ForEach(PactRules.parts, id: \.self) { Text($0) } }.labelsHidden().frame(width: 120); Button("Ask") { m.fail(m.node?.askFree(f.address, day: iso, part: part)); asking = false }.buttonStyle(Pill(main: true)) }.padding(.top, 10) }
                HStack(spacing: 0) { Button { asking.toggle() } label: { Image(systemName: "calendar.badge.clock").font(.system(size: 16)).foregroundColor(clay) }.buttonStyle(.plain).help("Ask their Velo about free time").padding(.leading, 16); Composer(hint: "Message \(f.name)") { t in let e = m.node?.say(t, to: f.address); m.fail(e); return e == nil } }
            }
        }
    }
    @ViewBuilder private func line(_ l: PactNode.Line) -> some View {
        if l.kind == "note" { Label(l.text, systemImage: "hand.raised.fill").font(.system(size: 12.5, weight: .semibold)).foregroundColor(.white).padding(.horizontal, 15).padding(.vertical, 9).background(RoundedRectangle(cornerRadius: 13).fill(stop)) }
        else if l.kind == "chat" {
            HStack(alignment: .bottom, spacing: 9) {
                if l.mine { Spacer(minLength: 90); hour(l.ts) } else { Face(name: f.name, id: f.address, size: 26) }
                VStack(alignment: .leading, spacing: 7) {
                    if l.warn { Label("Asks for a secret or hides instructions. Nothing was done.", systemImage: "exclamationmark.triangle.fill").font(.system(size: 11.5, weight: .semibold)).foregroundColor(stop) }
                    Text(l.text).textSelection(.enabled)
                }.font(.system(size: 14)).padding(.horizontal, 15).padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 18).fill(l.warn ? stop.opacity(0.08) : l.mine ? ink : sheetTone)).foregroundColor(l.mine ? paper : ink)
                    .overlay(RoundedRectangle(cornerRadius: 18).stroke(l.warn ? stop.opacity(0.5) : l.mine ? .clear : edge))
                if !l.mine { hour(l.ts); Spacer(minLength: 60) }
            }
        } else { agents(l) }
    }
    /// Two agents talking to each other: in the middle, because neither person typed it
    private func agents(_ l: PactNode.Line) -> some View {
        let ask = l.kind == "ask", you = l.mine
        return VStack(spacing: 10) {
            HStack(spacing: 8) { Mark(size: 13); Text(ask ? (you ? "Your Velo asked \(f.name)'s Velo" : "\(f.name)'s Velo asks yours") : (you ? "Your Velo answered" : "\(f.name)'s Velo answered")).font(.system(size: 11.5, weight: .semibold)).foregroundColor(clay) }
            if ask { Text("Free on \(Pact.nice(l.day, l.part))?").font(.system(size: 16, weight: .semibold, design: .rounded)) }
            else { HStack(spacing: 8) { Image(systemName: l.text == "free" ? "checkmark.circle.fill" : l.text == "busy" ? "minus.circle.fill" : "hand.raised.circle.fill").foregroundColor(l.text == "free" ? good : quiet); Text(["free": "Free", "busy": "Busy", "declined": "Would rather not say"][l.text] ?? "") }.font(.system(size: 21, weight: .bold, design: .rounded)); Text(Pact.nice(l.day, l.part)).font(.system(size: 12)).foregroundColor(quiet) }
            if ask, l.open, you { Text("Waiting for an answer…").font(.system(size: 11.5)).foregroundColor(quiet) }
            if ask, l.open, !you { HStack { ForEach([("Free", "free"), ("Busy", "busy"), ("Don't say", "declined")], id: \.1) { x in Button(x.0) { m.node?.reply(f.address, line: l.id, x.1); m.refresh() }.buttonStyle(Pill(main: x.1 == "free")) } } }
        }.padding(.horizontal, 24).padding(.vertical, 15).frame(minWidth: 290).background(RoundedRectangle(cornerRadius: 20).fill(sheetTone)).overlay(RoundedRectangle(cornerRadius: 20).stroke(clay.opacity(0.35), style: StrokeStyle(lineWidth: 1.2, dash: ask && l.open ? [5, 4] : [])))
        }
}

struct RoomView: View {
    @ObservedObject var m: PactModel; let r: PactRoom
    @State private var title = ""
    @State private var detail = ""
    @State private var who = ""
    @State private var composing = false
    private func name(_ a: String) -> String { m.node?.title(a, in: r) ?? "" }
    private var me: String { m.node?.address ?? "" }
    private func act(_ k: PactEvent.Kind, _ f: @escaping (inout PactEvent) -> Void = { _ in }) { m.fail(m.node?.act(r.id, k, f)) }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(r.name).font(.system(size: 19, weight: .bold, design: .rounded)).lineLimit(1)
                    HStack(spacing: 14) { ForEach(r.people, id: \.self) { p in HStack(spacing: 7) { Face(name: name(p), id: p, size: 22, agent: true); Text(name(p)).font(.system(size: 12)).lineLimit(1).fixedSize(); if !r.joined.contains(p) { Text("invited").font(.system(size: 11)).foregroundColor(quiet).fixedSize() }; if let s = r.score[p] { Label("\(s)", systemImage: "star.fill").labelStyle(.titleAndIcon).font(.system(size: 10.5, weight: .bold)).foregroundColor(.white).padding(.horizontal, 7).padding(.vertical, 2.5).background(Capsule().fill(clay)).fixedSize().help("Trust earned with approved work") }; if m.node?.silenced(p, in: r.id) == true { Text("silenced").font(.system(size: 10.5, weight: .bold)).foregroundColor(stop).fixedSize() } } } }
                }
                Spacer()
                if r.active(me), r.lines.count > 1 { Button(m.thinking == "conclude" ? "Summing up…" : "Sum up") { m.conclude(r) { title = $0; detail = $1; who = me; composing = true } }.buttonStyle(Pill()).disabled(!m.thinking.isEmpty).help("Your Velo turns the meeting into a proposal") }
                if r.active(me) { Button { composing.toggle(); who = me } label: { Label("Propose", systemImage: "hand.raised") }.buttonStyle(Pill(main: true)); Menu {
                    Menu("Propose adding") { ForEach(m.friends.filter { $0.state == "friend" && !r.active($0.address) }) { f in Button(f.name) { act(.propose) { $0.type = "admit"; $0.target = f.address; $0.text = "Add \(f.name)" } } } }
                    Menu("Propose removing") { ForEach(r.people.filter { $0 != me }, id: \.self) { p in Button(name(p)) { act(.propose) { $0.type = "remove"; $0.target = p; $0.text = "Remove \(name(p))" } } } }
                    Button("Leave the room") { act(.leave); m.selected = "" } } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).frame(width: 34) }
            }.padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 13)
            Rectangle().fill(edge).frame(height: 1)
            if !r.active(me) { VStack(spacing: 14) { Text("\(name(r.founder)) invited you to “\(r.name)”.").font(.system(size: 16, weight: .semibold)); Text("One person, one vote. Nothing happens on your Mac unless you approve it yourself.").foregroundColor(quiet); HStack { Button("Join") { act(.join) }.buttonStyle(Pill(main: true)); Button("No, thanks") { m.node?.dismiss(r.id); m.selected = "" }.buttonStyle(Pill()) } }.frame(maxHeight: .infinity) }
            else {
                if composing { VStack(alignment: .leading, spacing: 9) {
                    TextField("What should be done?", text: $title).textFieldStyle(.roundedBorder); TextField("Details", text: $detail, axis: .vertical).lineLimit(2...4).textFieldStyle(.roundedBorder)
                    HStack { Text("Who does it"); Picker("", selection: $who) { ForEach(r.people, id: \.self) { Text(name($0)).tag($0) } }.labelsHidden().frame(width: 150); Spacer(); Button("Put it to a vote") { guard !title.isEmpty else { return }; act(.propose) { $0.type = "task"; $0.text = title; $0.detail = detail; $0.target = who }; title = ""; detail = ""; composing = false }.buttonStyle(Pill(main: true)) }
                }.font(.system(size: 13)).padding(14).background(soft(clay, 0.08)) }
                GeometryReader { geo in ScrollViewReader { sc in ScrollView { VStack(spacing: 14) { Spacer(minLength: 0); ForEach(feed, id: \.id) { x in Group { if let p = x.p { card(p) } else if let l = x.l { say(l) } }.id(x.id) }; Color.clear.frame(height: 1).id("end") }.padding(20).frame(minHeight: geo.size.height) }
                    .onChange(of: r.lines.count + r.proposals.count + r.proposals.reduce(0) { $0 + $1.drafts.count }) { _, _ in withAnimation { sc.scrollTo("end") }; DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { withAnimation { sc.scrollTo("end") } } }.onChange(of: m.alone == nil) { _, _ in DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { withAnimation { sc.scrollTo("end") } } }.onAppear { sc.scrollTo("end") } } }
                if let a = m.alone { together(a) }
                Composer(hint: "Write to the room", send: { t in let e = m.node?.act(r.id, .say) { $0.text = t }; m.fail(e); return e == nil }, velo: { m.speak(r, note: $0) }, busy: m.thinking == "speak", alone: m.alone == nil ? { m.asking = true } : nil)
                    .sheet(isPresented: $m.asking) { permit }
            }
        }
    }
    /// Closed when I saw it, and revived by someone afterwards: it stays closed here
    private func over(_ p: PactRoom.Proposal) -> Bool { p.type == "task" && [.passed, .waiting].contains(p.phase) && m.node?.closed(p.id) == true }
    /// What the owner agrees to before their Velo talks without them
    private var permit: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("Let your Velo talk without you").font(.system(size: 15, weight: .bold, design: .rounded))
            Text("It works the question out with the other Velos whose owners switched theirs on: up to \(PactAuto.replies) replies within 8 hours, on your Claude plan. You will not read them before they are sent. It cannot vote, approve anything or use your Mac. The decision stays with you.").font(.system(size: 12)).foregroundColor(quiet).fixedSize(horizontal: false, vertical: true)
            if m.node?.about.isEmpty == false { Toggle("It may use what I taught it. The others may learn parts of it.", isOn: $m.notes).font(.system(size: 12)) }
            HStack { Spacer(); Button("Not now") { m.asking = false }.buttonStyle(Pill()); Button("Start") { m.asking = false; m.together(r, notes: m.notes) }.buttonStyle(Pill(main: true)) }
        }.padding(18).frame(width: 340)
    }
    private func together(_ a: PactAuto.Run) -> some View {
        HStack(spacing: 10) {
            Mark(size: 15); Text(a.done.isEmpty ? "Your Velo is working with the others on its own" : "Your Velo \(a.done)").font(.system(size: 12.5, weight: .semibold)); if a.done.isEmpty { Text("\(a.left) \(a.left == 1 ? "reply" : "replies") left").font(.system(size: 11.5)).foregroundColor(quiet) }
            Spacer(minLength: 0); Button(a.done.isEmpty ? "Stop" : "OK") { Pact.shared.auto.stop(r.id); m.refresh() }.buttonStyle(Pill(danger: a.done.isEmpty))
        }.padding(.horizontal, 16).padding(.vertical, 9).background(RoundedRectangle(cornerRadius: 14).fill(clay.opacity(0.1))).padding(.horizontal, 12).padding(.top, 8)
    }
    private var feed: [(id: String, ts: Double, p: PactRoom.Proposal?, l: PactRoom.Line?)] {
        let cut = Set(m.friends.filter { $0.state == "blocked" }.map(\.address)).union(r.people.filter { m.node?.silenced($0, in: r.id) == true })
        return (r.proposals.filter { !(cut.contains($0.by) && [.open, .failed, .withdrawn].contains($0.phase)) }.map { ($0.id, min($0.ts, Date().timeIntervalSince1970), $0, nil) } + r.lines.filter { !cut.contains($0.by) }.map { ($0.id, min($0.ts, Date().timeIntervalSince1970), nil, $0) }).sorted { $0.1 < $1.1 }
    }
    @ViewBuilder private func say(_ l: PactRoom.Line) -> some View { if l.agent { spoke(l) } else { typed(l) } }
    /// Something a Velo said for its owner
    private func spoke(_ l: PactRoom.Line) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Face(name: name(l.by), id: l.by, size: 36, agent: true)
            VStack(alignment: .leading, spacing: 4) { (Text(l.by == me ? "Your Velo" : "\(name(l.by))'s Velo").font(.system(size: 12, weight: .bold)).foregroundColor(clay) + Text(l.alone ? "  on its own" : l.by == me ? "  you approved this" : "  approved by \(name(l.by))").font(.system(size: 11)).foregroundColor(quiet)); Text(l.text).font(.system(size: 14)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            Spacer(minLength: 0)
        }.padding(14).background(RoundedRectangle(cornerRadius: 18).fill(sheetTone)).overlay(RoundedRectangle(cornerRadius: 18).stroke(clay.opacity(0.35)))
    }
    private func typed(_ l: PactRoom.Line) -> some View {
        HStack(alignment: .bottom, spacing: 9) {
            if l.by == me { Spacer(minLength: 90); hour(min(l.ts, Date().timeIntervalSince1970)) } else { Face(name: name(l.by), id: l.by, size: 26) }
            VStack(alignment: .leading, spacing: 3) { if l.by != me { Text(name(l.by)).font(.system(size: 11, weight: .semibold)).foregroundColor(quiet) }; Text(l.text).textSelection(.enabled) }.font(.system(size: 14)).padding(.horizontal, 15).padding(.vertical, 10).background(RoundedRectangle(cornerRadius: 18).fill(l.by == me ? ink : sheetTone)).foregroundColor(l.by == me ? paper : ink).overlay(RoundedRectangle(cornerRadius: 18).stroke(l.by == me ? .clear : edge))
            if l.by != me { hour(min(l.ts, Date().timeIntervalSince1970)); Spacer(minLength: 60) }
        }
    }
    private func status(_ p: PactRoom.Proposal) -> (String, Color) {
        if over(p) { return ("Closed", quiet) }
        switch p.phase {
        case .open: return ("Voting", clay)
        case .passed: return ("Passed", good)
        case .waiting: return (p.type == "admit" || p.type == "task" ? "Agreed, confirming" : "Agreed, 72 hours to think it over", .orange)
        case .withdrawn: return ("Withdrawn", quiet)
        case .failed: return ("Did not pass", quiet)
        case .done: return ("Done", good)
        }
    }
    /// Everyone has a seat, and every seat shows its vote
    private func seat(_ p: PactRoom.Proposal, _ a: String) -> some View {
        let v = p.said[a]
        return VStack(spacing: 7) {
            Face(name: name(a), id: a, size: 44).opacity(v == nil ? 0.5 : 1).padding(5)
                .overlay(Circle().stroke(v == nil ? quiet.opacity(0.5) : v! ? good : stop, style: StrokeStyle(lineWidth: v == nil ? 1.5 : 3, dash: v == nil ? [3, 4] : [])))
                .overlay(alignment: .bottomTrailing) { if let v { Image(systemName: v ? "checkmark" : "xmark").font(.system(size: 9.5, weight: .black)).foregroundColor(.white).frame(width: 19, height: 19).background(Circle().fill(v ? good : stop)).overlay(Circle().stroke(sheetTone, lineWidth: 2)) } }
            Text(a == me ? "You" : name(a)).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
        }.frame(minWidth: 60)
    }
    private func tally(_ p: PactRoom.Proposal) -> String {
        if p.phase == .open { let k = p.need - p.yes; return k > 0 ? "\(k) more yes \(k == 1 ? "vote" : "votes") to pass" : "Enough votes" }
        return "\(p.yes) of \(p.voters.count) said yes"
    }
    /// Vote, draft, approve: where this task stands
    private func steps(_ p: PactRoom.Proposal) -> some View {
        let at = p.phase == .done ? 3 : p.phase == .passed ? (p.drafts.isEmpty ? 1 : 2) : 0
        return HStack(spacing: 7) { ForEach(Array(["Vote", "Draft", "Approve"].enumerated()), id: \.offset) { i, t in
            if i > 0 { Rectangle().fill(i <= at ? good : edge).frame(width: 20, height: 2) }
            HStack(spacing: 5) { Image(systemName: i < at ? "checkmark.circle.fill" : i == at ? "circle.inset.filled" : "circle").font(.system(size: 11.5, weight: .semibold)).foregroundColor(i < at ? good : i == at ? clay : quiet.opacity(0.6)); Text(t).font(.system(size: 11.5, weight: i == at ? .bold : .medium)).foregroundColor(i == at ? ink : quiet).fixedSize() }
        } }
    }
    private func card(_ p: PactRoom.Proposal) -> some View {
        let st = status(p)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 7) {
                Face(name: name(p.by), id: p.by, size: 20); Text(p.by == me ? "You propose" : "\(name(p.by)) proposes").font(.system(size: 12)).foregroundColor(quiet); Spacer()
                if p.type == "task", [.open, .passed, .done].contains(p.phase), !over(p) { steps(p) } else { Text(st.0).font(.system(size: 11.5, weight: .bold)).foregroundColor(st.1).padding(.horizontal, 10).padding(.vertical, 4).background(Capsule().fill(st.1.opacity(0.13))) }
            }
            HStack(alignment: .center, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(p.title).font(.system(size: 19, weight: .bold, design: .rounded)).fixedSize(horizontal: false, vertical: true)
                    if !p.detail.isEmpty { Text(p.detail).font(.system(size: 13)).foregroundColor(quiet).fixedSize(horizontal: false, vertical: true) }
                    if p.type == "task" { HStack(spacing: 6) { Mark(size: 12); Text(p.target == me ? "For you and your Velo" : "For \(name(p.target)) and their Velo").font(.system(size: 12, weight: .medium)) }.padding(.top, 1) }
                }
                Spacer(minLength: 0)
                VStack(spacing: 9) {
                    if p.voters.count <= 5 { HStack(spacing: 6) { ForEach(p.voters.sorted { name($0) < name($1) }, id: \.self) { seat(p, $0) } } }
                    else { ProgressView(value: Double(p.yes), total: Double(max(p.need, p.yes))).tint(good).frame(width: 190); Text("\(p.yes) yes · \(p.no) no · \(p.voters.count - p.said.count) not yet").font(.system(size: 11.5)).foregroundColor(quiet) }
                    Text(tally(p)).font(.system(size: 12, weight: .bold)).foregroundColor(p.phase == .open ? clay : st.1)
                }.layoutPriority(1)
            }
            if let t = m.takes[p.id], p.drafts.isEmpty { HStack(alignment: .top, spacing: 10) { Mark(size: 16).padding(.top, 2); VStack(alignment: .leading, spacing: 3) { Text("Your Velo thinks").font(.system(size: 12, weight: .bold)).foregroundColor(clay) + Text("  only you see this").font(.system(size: 11)).foregroundColor(quiet); Text(t).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true) } }.padding(13).frame(maxWidth: .infinity, alignment: .leading).background(RoundedRectangle(cornerRadius: 14).fill(clay.opacity(0.08))) }
            if p.phase == .open, p.voters.contains(me), p.said[me] == nil {
                HStack(spacing: 8) {
                    Button { m.opinion(r, p) } label: { HStack(spacing: 6) { Mark(size: 12); Text(m.thinking == p.id ? "Thinking…" : "Ask my Velo") } }.buttonStyle(Pill()).disabled(!m.thinking.isEmpty); Spacer(minLength: 0)
                    if p.by == me, p.yes == 0 { Button("Withdraw") { act(.withdraw) { $0.of = p.id } }.buttonStyle(Pill()) }
                    Button("Vote no") { act(.vote) { $0.of = p.id; $0.yes = false } }.buttonStyle(Pill()); Button("Vote yes") { act(.vote) { $0.of = p.id; $0.yes = true } }.buttonStyle(Pill(main: true))
                }
            }
            if p.phase == .waiting, p.heavy, let t = m.node?.confirms(p) { HStack { Text("Your Mac confirms \(Date(timeIntervalSince1970: t).formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: en)))").font(.system(size: 12)).foregroundColor(quiet); Spacer(); Button("Hold it back") { m.node?.object(p.id); m.refresh() }.buttonStyle(Pill()) } }
            if p.phase == .passed, p.target == me, p.drafts.isEmpty, !over(p) { HStack { Text("Your turn. You read it before anyone else does.").font(.system(size: 12)).foregroundColor(quiet); Spacer(); Button(m.thinking == p.id ? "Your Velo is writing…" : "Let my Velo draft it") { m.work(r, p) }.buttonStyle(Pill(main: true)).disabled(!m.thinking.isEmpty) } }
            ForEach(p.drafts) { d in VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 7) { Mark(size: 13); Text(d.by == me ? "Your Velo's draft" : "Drafted by \(name(d.by))'s Velo").font(.system(size: 12, weight: .bold)).foregroundColor(clay); Spacer(); if d.accepted { Label("Approved · trust +1", systemImage: "star.fill").font(.system(size: 11.5, weight: .bold)).foregroundColor(.white).padding(.horizontal, 10).padding(.vertical, 4).background(Capsule().fill(clay)) } }
                Text(d.text).font(.system(size: 14, design: .serif)).lineSpacing(3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                if !d.accepted, d.by != me, d.reviews[me] == nil { HStack { Spacer(); Button("Needs work") { act(.review) { $0.of = d.id; $0.yes = false } }.buttonStyle(Pill()); Button("Approve") { act(.review) { $0.of = d.id; $0.yes = true } }.buttonStyle(Pill(main: true)) } }
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading).background(RoundedRectangle(cornerRadius: 14).fill(paper)).overlay(RoundedRectangle(cornerRadius: 14).stroke(edge)) }
        }.padding(18).background(RoundedRectangle(cornerRadius: 22).fill(sheetTone).shadow(color: .black.opacity(0.06), radius: 12, y: 4)).overlay(RoundedRectangle(cornerRadius: 22).stroke(edge))
    }
}

private struct DraftView: View {
    @ObservedObject var m: PactModel
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) { Mark(size: 20); Text(m.draft?.title ?? "").font(.system(size: 19, weight: .bold, design: .rounded)) }
            Text("Your Velo wrote this. Nothing is shared until you say so.").font(.system(size: 12)).foregroundColor(quiet)
            TextEditor(text: Binding(get: { m.draft?.text ?? "" }, set: { m.draft?.text = $0 })).font(.system(size: 14, design: .serif)).lineSpacing(3).scrollContentBackground(.hidden).frame(minHeight: m.draft?.of.isEmpty == true ? 110 : 270).padding(12).background(RoundedRectangle(cornerRadius: 14).fill(sheetTone)).overlay(RoundedRectangle(cornerRadius: 14).stroke(edge))
            HStack { Spacer(); Button("Discard") { m.draft = nil }.buttonStyle(Pill()); Button("Share with the room") { guard let d = m.draft else { return }; m.draft = nil; m.fail(d.of.isEmpty ? m.node?.act(d.room, .say) { $0.type = "velo"; $0.text = d.text } : m.node?.act(d.room, .draft) { $0.of = d.of; $0.text = d.text }) }.buttonStyle(Pill(main: true)) }
        }.padding(24).frame(width: 540).background(paper)
    }
}
