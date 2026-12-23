import AppKit
import UserNotifications

/// Velo Pact inside Velo: the owner's own voice commands, the background mail run, and the relay.
/// Traffic goes one way: Velo can hand the owner's words to Pact. Nothing that arrives through Pact is ever handed to the part of Velo that moves the Mac.
final class Pact {
    static let shared = Pact()
    static let dir = Config.dir.appendingPathComponent("pact")
    private(set) var node: PactNode?
    private(set) var problem = ""
    private var running = false
    private static var relay: PactRelay?
    let auto = PactAuto()
    var cfg = Config()

    /// Reads (or, the first time, makes) the identity. Called only when the owner opens Pact.
    @discardableResult func open() -> PactNode? {
        if let node { return node }
        guard let me = PactIdentity.load(from: Self.dir.appendingPathComponent("identity")) else {
            problem = "Your Pact identity file cannot be opened on this Mac. It was not replaced. If it is lost, move ~/.velo/pact away to start with a new address."; return nil
        }
        let n = PactNode(me: me, file: Self.dir.appendingPathComponent("state"), name: NSFullUserName().split(separator: " ").first.map(String.init) ?? "Me")
        n.calendar = { PactCalendar.free($0, $1) }
        n.onMessage = { PactNotice.show($0, $1, $2) }
        auto.speak = { [weak self] n, r, notes in PactMind.speak(r, for: n.name, note: "", about: notes ? n.about : "", alone: true, name: { n.title($0, in: r) }, cfg: self?.cfg ?? Config()) }
        node = n; run(); return n
    }
    /// At launch: only if Pact has been used before
    func resume(cfg: Config) { self.cfg = cfg; if FileManager.default.fileExists(atPath: Self.dir.appendingPathComponent("identity").path) { open() } }
    private func run() {
        guard !running else { return }; running = true
        Thread.detachNewThread { [weak self] in while let n = self?.node { autoreleasepool { n.tick(); self?.auto.tick(n) }; Thread.sleep(forTimeInterval: 1.5) } }
    }
    /// The mailbox for you and your friends, on this Mac (127.0.0.1). Share it with `tailscale serve`.
    static func startRelay(port: UInt16 = 8797) -> Bool { if relay != nil { return true }; let r = PactRelay(); r.door = door; guard r.serve(port: port) else { return false }; relay = r; return true }
    /// The secret part of my mailbox's address: friends get it from you, strangers do not have it
    static let door: String = {
        let f = dir.appendingPathComponent("mailbox"), s = ((try? String(contentsOf: f, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if s.count == 32 { return s }
        let n = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined(); PactFile.write(Data(n.utf8), to: f); return n
    }()

    // MARK: the owner's words
    enum Command: Equatable { case show, cut, ask(String, day: String, part: String), badDay(String), none }
    static func parse(_ raw: String, friends: [String], now: Date = Date()) -> Command {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: ".!?")), low = t.lowercased()
        let k = Routes.key(low)
        if ["openpact", "openvelopact", "showpact", "showvelopact", "showmepact"].contains(k) { return .show }
        if ["disconnecteveryone", "cutoffeveryone", "disconnectpact", "cutoffpact", "disconnectallfriends"].contains(k) { return .cut }
        // "ask Ben if he's free on Saturday evening", "ask Ben's Velo whether she is free tomorrow"
        guard low.hasPrefix("ask "), low.range(of: #"\b(free|available|has time|have time)\b"#, options: .regularExpression) != nil else { return .none }
        let rest = String(low.dropFirst(4))
        guard let who = friends.sorted(by: { $0.count > $1.count }).first(where: { let f = $0.lowercased(); return rest.hasPrefix(f) && !(rest.dropFirst(f.count).first?.isLetter ?? false) }) else { return .none }
        let part = low.contains("morning") ? "morning" : low.contains("afternoon") || low.contains("lunch") ? "afternoon" : "evening"
        let cal = Calendar.current, f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        var day: Date?
        if low.contains("tomorrow") { day = cal.date(byAdding: .day, value: 1, to: now) }
        else if low.contains("today") || low.contains("tonight") || low.contains("this evening") || low.contains("this afternoon") { day = now }
        else if let i = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"].firstIndex(where: { low.contains($0) }) {
            day = cal.date(byAdding: .day, value: (i + 1 - cal.component(.weekday, from: now) + 7) % 7, to: now)
        } else if let m = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue).firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) { day = m.date }
        guard let day else { return .badDay(who) }
        return .ask(who, day: f.string(from: day), part: part)
    }
    /// True if these words were for Pact
    func handle(_ text: String, say: (String) -> Void) -> Bool {
        let names = node?.friends.filter { $0.state == "friend" }.map(\.name) ?? []
        switch Self.parse(text, friends: names) {
        case .none: return false
        case .show: PactWindow.show()
        case .cut: node?.setOn(false); say("Pact is disconnected. Nothing comes in or goes out until you turn it back on."); PactWindow.show()
        case .badDay(let n): say("Which day should I ask \(n) about? For example: \"ask \(n) if they're free on Saturday evening\".")
        case .ask(let n, let d, let p):
            guard let node, let f = node.friends.first(where: { $0.name == n }) else { return false }
            say(node.askFree(f.address, day: d, part: p) ?? "Asked \(n)'s Velo about \(Self.nice(d, p))."); PactWindow.show(f.address)
        }
        return true
    }
    static func nice(_ day: String, _ part: String) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; guard let d = f.date(from: day) else { return day }
        f.locale = Locale(identifier: "en_US"); f.dateFormat = "EEEE, MMM d"; return "\(f.string(from: d)), \(part)"
    }
}

/// An ordinary macOS notification for a new message. It only shows text; clicking it opens the conversation.
final class PactNotice: NSObject, UNUserNotificationCenterDelegate {
    private static let one = PactNotice()
    private static var last: [String: Date] = [:]
    private static let ok = Bundle.main.bundleURL.pathExtension == "app"
    static func ask() { guard ok else { return }; UNUserNotificationCenter.current().delegate = one; UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in } }
    static func show(_ who: String, _ text: String, _ id: String) {
        guard ok else { return }
        DispatchQueue.main.async {
            guard !PactWindow.looking(at: id), Date().timeIntervalSince(last[id] ?? .distantPast) > 3 else { return }          // a flood of messages makes one sound every few seconds at most
            last[id] = Date(); UNUserNotificationCenter.current().delegate = one
            let c = UNMutableNotificationContent(); c.title = who; c.body = String(text.prefix(200)); c.sound = .default; c.threadIdentifier = id; c.userInfo = ["id": id]
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
        }
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive r: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) { if let id = r.notification.request.content.userInfo["id"] as? String { PactWindow.show(id) }; done() }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent n: UNNotification, withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) { done([.banner, .sound]) }
}
