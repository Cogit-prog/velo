import CryptoKit
import Foundation
import Network

/// Velo Pact, part 3: the mailbox between friends. It holds sealed letters until they are picked up and cannot read them.
/// There is no Velo server. One of you runs this (`Velo --pact-relay`) and shares it over HTTPS, for example with `tailscale serve`.
final class PactRelay {
    struct Letter: Codable { var id: String; var blob: Data; var at: Double }
    struct Pull: Codable { var ts: Double; var got: [String] }
    static let blobMax = 96 * 1024, boxMax = 1000, boxesMax = 500, bytesMax = 256 * 1024 * 1024, boxBytesMax = 8 * 1024 * 1024, newBoxBytesMax = 512 * 1024          // 500 new boxes together stay below the total
    var newPerHour = 20; private var fresh = (hour: 0, n: 0)
    private let lock = NSLock()
    private var since: [String: Double] = [:], cards: [String: PactSigned] = [:], lastSeen: [String: Double] = [:], bytes = 0, boxes: [String: [Letter]] = [:], hits: [String: (Int, Int)] = [:]

    func put(card s: PactSigned) -> Bool {
        guard let c = s.open(PactCard.self, use: "card"), c.address == s.by, c.agree.count == 32, abs(Date().timeIntervalSince1970 - c.ts) < 86400 else { return false }
        lock.lock(); defer { lock.unlock() }
        if let old = cards[s.by]?.open(PactCard.self, use: "card"), old.ts > c.ts { return false }      // an old card cannot replace a newer one
        if cards[s.by] == nil, cards.count >= Self.boxesMax { sweep(); guard cards.count < Self.boxesMax else { return false } }
        if cards[s.by] == nil { let h = Int(Date().timeIntervalSince1970 / 3600); if fresh.hour != h { fresh = (h, 0) }; guard fresh.n < newPerHour else { return false }; fresh.n += 1 }
        if since[s.by] == nil { since[s.by] = Date().timeIntervalSince1970 }; cards[s.by] = s; lastSeen[s.by] = Date().timeIntervalSince1970; return true
    }
    /// Forgets addresses that have not picked up mail for 30 days, and letters nobody fetched
    private func sweep() {
        let now = Date().timeIntervalSince1970
        for a in cards.keys where now - (lastSeen[a] ?? 0) > 30 * 86400 { cards[a] = nil; boxes[a] = nil; lastSeen[a] = nil; since[a] = nil }
        for a in boxes.keys { boxes[a] = boxes[a]!.filter { $0.at > now - PactRules.keepLetters } }
        bytes = boxes.values.reduce(0) { $0 + $1.reduce(0) { $0 + $1.blob.count } }
    }
    func card(_ a: String) -> PactSigned? { lock.lock(); defer { lock.unlock() }; return cards[a] }
    func drop(to: String, _ blob: Data) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard cards[to] != nil, blob.count <= Self.blobMax else { return false }
        if bytes + blob.count > Self.bytesMax { sweep(); guard bytes + blob.count <= Self.bytesMax else { return false } }
        let old = Date().timeIntervalSince1970 - PactRules.keepLetters
        var b = (boxes[to] ?? []).filter { $0.at > old }
        guard b.count < Self.boxMax, b.reduce(0, { $0 + $1.blob.count }) + blob.count <= (old - (since[to] ?? .infinity) > 0 ? Self.boxBytesMax : Self.newBoxBytesMax) else { return false }
        b.append(Letter(id: UUID().uuidString, blob: blob, at: Date().timeIntervalSince1970)); boxes[to] = b; bytes += blob.count; return true
    }
    /// Only the owner of an address can empty its mailbox. A letter is thrown away once the owner says it arrived.
    func pull(_ s: PactSigned) -> [Letter]? {
        guard let p = s.open(Pull.self, use: "pull"), abs(Date().timeIntervalSince1970 - p.ts) < 120 else { return nil }
        lock.lock(); defer { lock.unlock() }
        guard cards[s.by] != nil else { return nil }
        lastSeen[s.by] = Date().timeIntervalSince1970
        let got = Set(p.got), old = Date().timeIntervalSince1970 - PactRules.keepLetters
        let was = boxes[s.by] ?? [], kept = was.filter { !got.contains($0.id) && $0.at > old }
        bytes -= was.reduce(0) { $0 + $1.blob.count } - kept.reduce(0) { $0 + $1.blob.count }; boxes[s.by] = kept
        var n = 0; return Array(boxes[s.by]!.prefix(20).prefix { n += $0.blob.count; return n < 1_500_000 || n == $0.blob.count })
    }

    // MARK: HTTP
    private var listener: NWListener?
    private func tooMany(_ who: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let m = Int(Date().timeIntervalSince1970 / 60); var h = hits[who] ?? (m, 0); if h.0 != m { h = (m, 0) }; h.1 += 1
        if hits.count > 5000 { hits.removeAll() }
        hits[who] = h; return h.1 > 1200
    }
    /// Part of the mailbox's address. Whoever does not know it gets no answer, so strangers cannot fill the mailbox.
    var door = ""
    func serve(port: UInt16) -> Bool {
        let p = NWParameters.tcp; p.allowLocalEndpointReuse = true
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)       // this Mac only; `tailscale serve` or a reverse proxy adds HTTPS
        guard let l = try? NWListener(using: p) else { return false }
        l.newConnectionHandler = { [weak self] c in c.start(queue: .global()); self?.read(c, Data()); DispatchQueue.global().asyncAfter(deadline: .now() + 15) { c.cancel() } }
        l.start(queue: .global()); listener = l; return true
    }
    private func read(_ c: NWConnection, _ sofar: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] d, _, end, err in
            guard let self else { c.cancel(); return }
            let all = sofar + (d ?? Data())
            guard err == nil, all.count < 256 * 1024 else { c.cancel(); return }
            guard let r = all.range(of: Data("\r\n\r\n".utf8)) else { if end { c.cancel() } else { self.read(c, all) }; return }
            let lines = String(decoding: all[..<r.lowerBound], as: UTF8.self).components(separatedBy: "\r\n"), body = all[r.upperBound...]
            func h(_ n: String) -> String { lines.first { $0.lowercased().hasPrefix(n + ":") }.map { $0.dropFirst(n.count + 1).trimmingCharacters(in: .whitespaces) } ?? "" }
            let need = Int(h("content-length")) ?? 0
            guard need >= 0, need < 200 * 1024 else { c.cancel(); return }
            if body.count < need { if end { c.cancel() } else { self.read(c, all) }; return }
            let who = h("x-forwarded-for").isEmpty ? "local" : h("x-forwarded-for")
            let (code, out) = self.tooMany(who) ? ("429 Too Many Requests", Data()) : self.answer(lines[0], Data(body.prefix(need)))
            c.send(content: Data("HTTP/1.1 \(code)\r\nContent-Type: application/json\r\nContent-Length: \(out.count)\r\nConnection: close\r\n\r\n".utf8) + out, completion: .contentProcessed { _ in c.cancel() })
        }
    }
    private func answer(_ line: String, _ body: Data) -> (String, Data) {
        var w = line.split(separator: " ").map(String.init); let dec = JSONDecoder(), enc = JSONEncoder(), no = ("400 Bad Request", Data())
        guard w.count >= 2 else { return no }
        if !door.isEmpty { guard w[1].hasPrefix("/"), let e = w[1].dropFirst().firstIndex(of: "/"), Remote.same(String(w[1][w[1].index(after: w[1].startIndex)..<e]), door) else { return ("404 Not Found", Data()) }; w[1] = String(w[1][e...]) }
        switch w[0] + " " + w[1].prefix(6) {
        case "POST /card": guard let s = try? dec.decode(PactSigned.self, from: body), put(card: s) else { return no }; return ("200 OK", Data("{}".utf8))
        case "GET /card/": guard let s = card(String(w[1].dropFirst(6))), let d = try? enc.encode(s) else { return ("404 Not Found", Data()) }; return ("200 OK", d)
        case "POST /drop/": guard drop(to: String(w[1].dropFirst(6)), body) else { return no }; return ("200 OK", Data("{}".utf8))
        case "POST /pull": guard let s = try? dec.decode(PactSigned.self, from: body), let l = pull(s), let d = try? enc.encode(l) else { return no }; return ("200 OK", d)
        default: return ("404 Not Found", Data())
        }
    }
}

/// How a node reaches a mailbox
protocol PactPost { func put(card: PactSigned) -> Bool; func card(_ a: String) -> PactSigned?; func drop(to: String, _ blob: Data) -> Bool; func pull(_ s: PactSigned) -> [PactRelay.Letter]? }
extension PactRelay: PactPost {}

struct PactHTTP: PactPost {
    let base: URL
    /// HTTPS, or a relay on this very Mac. Letters are sealed either way; HTTPS also hides who is writing to whom from the network.
    init?(_ s: String) {
        guard let u = URL(string: s.trimmingCharacters(in: CharacterSet(charactersIn: "/ \n"))), let h = u.host, u.scheme == "https" || (u.scheme == "http" && ["127.0.0.1", "localhost"].contains(h)) else { return nil }
        base = u
    }
    /// Never follows a redirect (a hacked mailbox could point this Mac at other machines) and stops reading at a fixed size
    private final class Taker: NSObject, URLSessionDataDelegate {
        var data = Data(), ok = false; let done = DispatchSemaphore(value: 0)
        func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
        func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive r: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) { ok = (r as? HTTPURLResponse)?.statusCode == 200; completionHandler(ok ? .allow : .cancel) }
        func urlSession(_ s: URLSession, dataTask t: URLSessionDataTask, didReceive d: Data) { data.append(d); if data.count > 6_000_000 { ok = false; t.cancel() } }
        func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError e: Error?) { if e != nil { ok = false }; done.signal() }
    }
    private static let session: URLSession = { let c = URLSessionConfiguration.ephemeral; c.timeoutIntervalForRequest = 12; c.timeoutIntervalForResource = 25; c.httpShouldSetCookies = false; return URLSession(configuration: c) }()
    private func call(_ path: String, _ body: Data?) -> Data? {
        var r = URLRequest(url: base.appendingPathComponent(path)); if let body { r.httpMethod = "POST"; r.httpBody = body }
        let k = Taker(), t = Self.session.dataTask(with: r); t.delegate = k; t.resume(); k.done.wait()
        return k.ok ? k.data : nil
    }
    func put(card: PactSigned) -> Bool { (try? JSONEncoder().encode(card)).flatMap { call("card", $0) } != nil }
    func card(_ a: String) -> PactSigned? { PactAddress.key(a) == nil ? nil : call("card/\(a)", nil).flatMap { try? JSONDecoder().decode(PactSigned.self, from: $0) } }
    func drop(to: String, _ blob: Data) -> Bool { PactAddress.key(to) != nil && call("drop/\(to)", blob) != nil }
    func pull(_ s: PactSigned) -> [PactRelay.Letter]? { (try? JSONEncoder().encode(s)).flatMap { call("pull", $0) }.flatMap { try? JSONDecoder().decode([PactRelay.Letter].self, from: $0) } }
}
