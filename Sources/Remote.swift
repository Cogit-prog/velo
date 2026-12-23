import Foundation
import Network

/// The door for the Velo iPad app: takes what you said there.
/// Opens only after ipad/setup.sh has made a key, and only on this Mac (127.0.0.1). Your other devices reach it through your own Tailscale network. Without the key it answers nothing.
enum Remote {
    static let port = NWEndpoint.Port(ProcessInfo.processInfo.environment["VELO_PORT"] ?? "") ?? 8799      // VELO_PORT: for a development copy
    /// Bundle ID of your copy of the iPad app (written by ipad/setup.sh)
    static let app: String = ((try? String(contentsOf: Config.dir.appendingPathComponent("ipad_app_id"), encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    private static let lock = NSLock()
    private static var now: [String: Any] = ["status": "", "said": "", "heard": "", "doing": "", "question": ""]
    private static var saidN = 0, lastAsk = Date.distantPast, tiny = false
    private static var listener: NWListener?
    static var onSay: ((String) -> Void)?, onStop: (() -> Void)?, onConfirm: ((Bool) -> Void)?, busy: (() -> Bool)?

    static let token: String = {
        let s = ((try? String(contentsOf: Config.dir.appendingPathComponent("remote_token"), encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return s.count >= 40 ? s : ""
    }()
    static func set(_ k: String, _ v: String) { lock.lock(); now[k] = v; if k == "said", !v.isEmpty { saidN += 1 }; lock.unlock() }
    /// Whether this job came from the iPad app (then questions bring that app to the front)
    static var asking: Bool { lock.lock(); defer { lock.unlock() }; return Date().timeIntervalSince(lastAsk) < 600 }
    /// Whether the app floats as a small window (then it is brought back on top when the job is done)
    static var floating: Bool { lock.lock(); defer { lock.unlock() }; return tiny && Date().timeIntervalSince(lastAsk) < 600 }
    static func heardHere() { lock.lock(); lastAsk = .distantPast; lock.unlock() }

    static func start() {
        guard !token.isEmpty else { return }          // iPad app not set up: no port is opened
        let p = NWParameters.tcp; p.allowLocalEndpointReuse = true
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port)
        guard let l = try? NWListener(using: p) else { log("remote: could not open the port"); return }
        l.newConnectionHandler = { c in c.start(queue: .global()); read(c, Data()) ; DispatchQueue.global().asyncAfter(deadline: .now() + 15) { c.cancel() } }
        l.stateUpdateHandler = { if case .failed(let e) = $0 { log("remote: error \(e)") } }
        l.start(queue: .global()); listener = l
    }
    private static func read(_ c: NWConnection, _ sofar: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { d, _, end, err in
            let all = sofar + (d ?? Data())
            guard err == nil, all.count < 65536 else { c.cancel(); return }
            guard let r = all.range(of: Data("\r\n\r\n".utf8)) else { if end { c.cancel() } else { read(c, all) }; return }
            let head = String(decoding: all[..<r.lowerBound], as: UTF8.self), body = all[r.upperBound...]
            let lines = head.components(separatedBy: "\r\n")
            func h(_ n: String) -> String { lines.first { $0.lowercased().hasPrefix(n + ":") }.map { $0.dropFirst(n.count + 1).trimmingCharacters(in: .whitespaces) } ?? "" }
            let need = Int(h("content-length")) ?? 0
            guard need >= 0, need < 32768 else { c.cancel(); return }
            if body.count < need { if end { c.cancel() } else { read(c, all) }; return }
            let (code, out) = answer(lines[0], key: h("x-velo-key"), body: Data(body.prefix(need)))
            let js = (try? JSONSerialization.data(withJSONObject: out)) ?? Data()
            let top = "HTTP/1.1 \(code)\r\nContent-Type: application/json\r\nContent-Length: \(js.count)\r\nConnection: close\r\n\r\n"
            c.send(content: Data(top.utf8) + js, completion: .contentProcessed { _ in c.cancel() })
        }
    }
    static func same(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8); guard x.count == y.count else { return false }
        return zip(x, y).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
    /// If you named neither the iPad nor the Mac, add the one picked in the app
    static func aim(_ t: String, _ target: String, _ device: String = "iPad") -> String {
        if target == "ipad" { return Pad.names(t) || Pad.namesMac(t) ? t : "on the \(device == "iPhone" ? "iPhone" : "iPad"), " + t }
        return Pad.names(t) || Pad.namesMac(t) ? t : "on my Mac, " + t
    }
    private static func answer(_ line: String, key: String, body: Data) -> (String, [String: Any]) {
        guard !token.isEmpty, same(key, token) else { return ("403 Forbidden", [:]) }
        let j = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        switch line.split(separator: " ").prefix(2).joined(separator: " ") {
        case "GET /state":
            lock.lock(); var s = now; s["n"] = saidN; lock.unlock(); s["busy"] = busy?() ?? false; return ("200 OK", s)
        case "POST /say":
            let t = (j["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty, t.count <= 2000 else { return ("400 Bad Request", [:]) }
            let full = (now["question"] as? String ?? "").isEmpty ? aim(t, j["target"] as? String ?? "mac", j["device"] as? String ?? "iPad") : t
            lock.lock(); lastAsk = Date(); tiny = j["small"] as? Bool ?? false; lock.unlock()
            log("remote  \(full)"); DispatchQueue.main.async { onSay?(full) }; return ("200 OK", ["ok": true])
        case "POST /stop": DispatchQueue.main.async { onStop?() }; return ("200 OK", ["ok": true])
        case "POST /confirm": let ok = j["ok"] as? Bool ?? false; DispatchQueue.main.async { onConfirm?(ok) }; return ("200 OK", ["ok": true])
        default: return ("404 Not Found", [:])
        }
    }
}
