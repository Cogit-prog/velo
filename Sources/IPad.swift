import AppKit
import CoreGraphics

/// Eyes and hands for a paired iPad or iPhone. Xcode keeps WebDriverAgent (installed by ipad/setup.sh) running on the device, and commands go through the encrypted device tunnel.
/// Takes the same actions as Shot/Hands on the Mac. Coordinates are always pixels of the latest picture.
/// Do not call on the main thread (it blocks until the iPad answers).
final class IPad {
    struct Failure: Error, CustomStringConvertible { let description: String; init(_ s: String) { description = s } }
    struct Element { let id: String, kind: String, name: String, x: Int, y: Int, w: Int, h: Int }
    struct State: Codable { var udid: String, address: String, pid: Int32, session: String?, kind: String? = nil }

    static let longEdge: CGFloat = 1280          // long side of the picture, in pixels
    static let port = 8100
    /// The device Velo works on now, "iPad" or "iPhone": the one you named last. One at a time.
    private static let kindLock = NSLock()
    private static var kindNow: String = {
        let f = Config.dir.appendingPathComponent("ipad/state.json").path
        let k = FileManager.default.contents(atPath: f).flatMap { try? JSONDecoder().decode(State.self, from: $0) }?.kind
        return k == "iPhone" ? "iPhone" : "iPad"
    }()
    static var kind: String { get { kindLock.lock(); defer { kindLock.unlock() }; return kindNow } set { kindLock.lock(); kindNow = newValue; kindLock.unlock() } }
    let dir: String                              // folder for state and logs
    private(set) var state: State?
    private var portrait: CGSize?                // screen size in points, held upright
    private(set) var last: [Element] = []
    private var apps: [(name: String, id: String)] = []
    static let messengers = ["com.apple.MobileSMS", "com.iwilab.KakaoTalk", "com.apple.mobilemail", "com.google.Gmail", "org.telegram", "ph.telegra", "com.tinyspeck", "com.hammerandchisel", "com.burbn.instagram", "net.whatsapp", "jp.naver.line", "com.facebook"]
    /// Bundle ID of the app in front
    func front() -> String { ((try? http("GET", "/wda/activeAppInfo", timeout: 5)) as? [String: Any])?["bundleId"] as? String ?? "" }
    func locked() -> Bool { (try? http("GET", "/wda/locked", timeout: 5)) as? Bool ?? false }
    /// The spot an action refers to (picture coordinates)
    func spot(_ a: [String: Any]) -> CGPoint? {
        if let id = a["id"] as? String { return last.first { $0.id == id }.map { CGPoint(x: $0.x, y: $0.y) } }
        guard let x = (a["x"] as? NSNumber)?.doubleValue, let y = (a["y"] as? NSNumber)?.doubleValue else { return nil }
        return CGPoint(x: x, y: y)
    }
    func hasApp(_ name: String) -> Bool { (try? bundle(name)) != nil }

    /// Guard reads Mac elements only, so the iPad side is checked here with the same words, plus App Store "Get" and price buttons.
    static func risky(_ name: String) -> Bool {
        let l = name.lowercased().trimmingCharacters(in: .whitespaces)
        if ["get", "order", "subscribe", "transfer", "reset"].contains(where: { l == $0 || l.hasPrefix($0 + " ") || l.hasSuffix(", " + $0) }) { return true }
        if l.range(of: #"^[$€£¥₩]\s?\d"#, options: .regularExpression) != nil { return true }
        return Guard.riskyWords.contains { l.contains($0) }
    }
    /// Drops invisible characters some apps put inside button names. Left in, a risky name such as "Pay" would not be recognized.
    static func plain(_ s: String) -> String {
        var o = String.UnicodeScalarView()
        for u in s.unicodeScalars { if u.value == 0xa0 { o.append(" ") } else if u.properties.generalCategory != .format { o.append(u) } }
        return String(o)
    }
    struct NeedsConfirm: Error, CustomStringConvertible { let label: String; var description: String { "Needs confirmation: about to press '\(label)'." } }

    init(dir: String) {
        self.dir = dir
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        if let d = FileManager.default.contents(atPath: dir + "/state.json") { state = try? JSONDecoder().decode(State.self, from: d) }
    }
    private func save() {
        if let s = state, let d = try? JSONEncoder().encode(s) { try? d.write(to: URL(fileURLWithPath: dir + "/state.json")) }
        else { try? FileManager.default.removeItem(atPath: dir + "/state.json") }
    }

    // MARK: Xcode tools

    /// The newest Xcode found. The one xcode-select points to may be older than the iPad. Override with VELO_XCODE=/path/to/Xcode.app.
    static let developerDir: String? = {
        if let x = ProcessInfo.processInfo.environment["VELO_XCODE"] { return x + "/Contents/Developer" }
        let fm = FileManager.default
        let roots = ["/Applications"] + ((try? fm.contentsOfDirectory(atPath: "/Volumes")) ?? []).map { "/Volumes/" + $0 }
        var best: (String, String)?
        for r in roots {
            for n in (try? fm.contentsOfDirectory(atPath: r)) ?? [] where n.hasPrefix("Xcode") && n.hasSuffix(".app") {
                let p = "\(r)/\(n)"
                guard let v = NSDictionary(contentsOfFile: p + "/Contents/version.plist")?["CFBundleShortVersionString"] as? String else { continue }
                if best == nil || v.compare(best!.1, options: .numeric) == .orderedDescending { best = (p, v) }
            }
        }
        return best.map { $0.0 + "/Contents/Developer" }
    }()

    private static func process(_ args: [String]) throws -> Process {
        guard let d = developerDir else { throw Failure("Xcode was not found") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun"); p.arguments = args
        var env = ProcessInfo.processInfo.environment; env["DEVELOPER_DIR"] = d; p.environment = env
        p.standardInput = FileHandle.nullDevice
        return p
    }

    private func devicectl(_ args: [String]) throws -> [String: Any] {
        let out = NSTemporaryDirectory() + "velo_ipad_\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: out) }
        let p = try IPad.process(["devicectl"] + args + ["--timeout", "20", "--json-output", out])
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        let j = FileManager.default.contents(atPath: out).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        guard p.terminationStatus == 0, let r = j?["result"] as? [String: Any] else {
            let why = ((j?["error"] as? [String: Any])?["userInfo"] as? [String: Any])?["NSLocalizedDescription"] as? [String: Any]
            throw Failure("devicectl failed: " + (why?["string"] as? String ?? args.joined(separator: " ")))
        }
        return r
    }

    // MARK: Start and stop

    /// Checks each requirement in turn and throws with what the user has to do.
    func check() throws -> (udid: String, address: String, runner: String) {
        let kind = IPad.kind
        if ProcessInfo.processInfo.environment["VELO_SIMULATOR"] == "1" { throw Failure("Simulator only: real devices are left alone") }      // development copy
        let list = try devicectl(["list", "devices"])["devices"] as? [[String: Any]] ?? []
        func dig(_ d: [String: Any], _ a: String, _ b: String) -> Any? { (d[a] as? [String: Any])?[b] }
        let pads = list.filter { dig($0, "hardwareProperties", "deviceType") as? String == kind && dig($0, "hardwareProperties", "reality") as? String == "physical" }
        guard let pad = pads.first(where: { dig($0, "connectionProperties", "transportType") != nil }) ?? pads.first,
              let udid = dig(pad, "hardwareProperties", "udid") as? String else { throw Failure("No \(kind) is connected. Plug it in and tap Trust This Computer on the \(kind).") }
        let d = try devicectl(["device", "info", "details", "--device", udid])
        guard dig(d, "connectionProperties", "pairingState") as? String == "paired" else { throw Failure("Tap Trust This Computer on the \(kind).") }
        guard dig(d, "deviceProperties", "developerModeStatus") as? String == "enabled" else { throw Failure("Turn on Settings > Privacy & Security > Developer Mode on the \(kind).") }
        guard let ip = dig(d, "connectionProperties", "tunnelIPAddress") as? String else { throw Failure("The tunnel to the \(kind) did not open. Unlock the \(kind) and reconnect it.") }
        let apps = try devicectl(["device", "info", "apps", "--device", udid])["apps"] as? [[String: Any]] ?? []
        guard let r = apps.compactMap({ $0["bundleIdentifier"] as? String }).first(where: { $0.contains("WebDriverAgentRunner") && $0.hasSuffix(".xctrunner") })
        else { throw Failure("The helper is not installed on the \(kind). Run ipad/setup.sh\(kind == "iPhone" ? " --iphone" : "").") }
        return (udid, ip, r)
    }

    func start() throws {
        let kind = IPad.kind
        if (state?.kind ?? "iPad") == kind, (try? http("GET", "/status", timeout: 3)) != nil { return }
        stop(); portrait = nil; last = []; apps = []      // the other device has its own size and apps
        // right after unplugging or changing Wi-Fi it takes a few seconds until the iPad shows up again
        var got: (udid: String, address: String, runner: String)?, why: Error = Failure("The \(kind) was not found")
        for n in 0..<4 { do { got = try check(); break } catch { why = error; if n < 3 { Thread.sleep(forTimeInterval: 3) } } }
        guard let c = got else { throw why }
        let env = ["USE_PORT": "\(IPad.port)", "USE_IP": c.address]      // bind to the device tunnel only. Otherwise anyone on the same Wi-Fi could drive the iPad
        let run: [String: Any] = [
            "__xctestrun_metadata__": ["FormatVersion": 1],
            "WebDriverAgentRunner": ["UseDestinationArtifacts": true, "TestHostBundleIdentifier": c.runner,
                "TestBundleDestinationRelativePath": "__TESTHOST__/PlugIns/WebDriverAgentRunner.xctest",
                "UITargetAppBundleIdentifier": "com.apple.Preferences", "ProductModuleName": "WebDriverAgentRunner",
                "IsUITestBundle": true, "IsXCTRunnerHostedTestBundle": true, "SystemAttachmentLifetime": "deleteOnSuccess",
                "PreferredScreenCaptureFormat": "screenshots", "EnvironmentVariables": env, "TestingEnvironmentVariables": env] as [String: Any]]
        let file = dir + "/wda.xctestrun", logPath = dir + "/wda.log"
        try PropertyListSerialization.data(fromPropertyList: run, format: .xml, options: 0).write(to: URL(fileURLWithPath: file))
        FileManager.default.createFile(atPath: logPath, contents: nil)
        let p = try IPad.process(["xcodebuild", "test-without-building", "-xctestrun", file, "-destination", "id=\(c.udid),arch=arm64", "-derivedDataPath", dir + "/dd"])
        let log = FileHandle(forWritingAtPath: logPath)
        p.standardOutput = log; p.standardError = log
        try p.run()
        state = State(udid: c.udid, address: c.address, pid: p.processIdentifier, session: nil, kind: kind); save()
        let end = Date().addingTimeInterval(60)
        while Date() < end {
            if (try? http("GET", "/status", timeout: 2)) != nil { return }
            if !p.isRunning { break }
            Thread.sleep(forTimeInterval: 0.5)
        }
        let tail = ((try? String(contentsOfFile: logPath, encoding: .utf8)) ?? "").suffix(700)
        stop()
        throw Failure("The helper on the \(kind) did not start. Check that the \(kind) is unlocked, that no passcode prompt is showing, and that the 7-day signature has not expired (run ipad/setup.sh again).\n\(tail)")
    }

    func stop() {
        guard let s = state else { return }
        // the pid may have been reused, so make sure it is ours before ending it
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/ps"); p.arguments = ["-o", "command=", "-p", "\(s.pid)"]; p.standardOutput = pipe
        try? p.run()
        let cmd = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        if s.pid > 1, cmd.contains("xcodebuild"), cmd.contains("wda.xctestrun") { kill(s.pid, SIGTERM) }
        state = nil; save()
    }

    // MARK: Transport

    @discardableResult
    private func http(_ method: String, _ path: String, _ body: [String: Any]? = nil, timeout: Double = 20) throws -> Any? {
        guard let s = state, let url = URL(string: "http://[\(s.address)]:\(IPad.port)\(path)") else { throw Failure("The \(IPad.kind) connection is off") }
        var r = URLRequest(url: url, timeoutInterval: timeout); r.httpMethod = method
        if let b = body { r.httpBody = try JSONSerialization.data(withJSONObject: b); r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let sem = DispatchSemaphore(value: 0); var data: Data?, err: Error?
        URLSession.shared.dataTask(with: r) { d, _, e in data = d; err = e; sem.signal() }.resume()
        sem.wait()
        if let e = err { throw Failure("The \(IPad.kind) does not answer: \(e.localizedDescription)") }
        guard let j = data.flatMap({ try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any] else { throw Failure("Could not read the \(IPad.kind)'s answer") }
        if let v = j["value"] as? [String: Any], let e = v["error"] as? String { throw Failure("\(e): \((v["message"] as? String ?? "").prefix(200))") }
        return j["value"]
    }

    /// Commands that need a session. If the session is gone, open a new one once.
    @discardableResult
    private func call(_ method: String, _ path: String, _ body: [String: Any]? = nil) throws -> Any? {
        if state?.session == nil { try open() }
        do { return try http(method, "/session/\(state?.session ?? "")\(path)", body) }
        catch let e as Failure where e.description.hasPrefix("invalid session id") { try open(); return try http(method, "/session/\(state?.session ?? "")\(path)", body) }
    }
    private func open() throws {
        let v = try http("POST", "/session", ["capabilities": ["alwaysMatch": ["shouldWaitForQuiescence": false]]]) as? [String: Any]
        guard let id = v?["sessionId"] as? String else { throw Failure("Could not open a session") }
        state?.session = id; save()
        try http("POST", "/session/\(id)/appium/settings", ["settings": ["waitForIdleTimeout": 0, "animationCoolOffTimeout": 0]])
    }

    // MARK: Eyes

    /// Current screen size in points. Width and height swap when the iPad is turned.
    func size() throws -> CGSize {
        if portrait == nil {
            guard let s = (try http("GET", "/wda/screen") as? [String: Any])?["screenSize"] as? [String: Any],
                  let w = (s["width"] as? NSNumber)?.doubleValue, let h = (s["height"] as? NSNumber)?.doubleValue else { throw Failure("Could not read the screen size") }
            portrait = CGSize(width: min(w, h), height: max(w, h))
        }
        let land = (try http("GET", "/orientation") as? String ?? "").contains("LANDSCAPE"), p = portrait!
        return land ? CGSize(width: p.height, height: p.width) : p
    }

    /// picture pixels → iPad points
    private func scale(_ s: CGSize) -> CGFloat { max(s.width, s.height) / IPad.longEdge }

    func shot() throws -> (jpeg: Data, size: CGSize) {
        guard let b = try http("GET", "/screenshot") as? String, let d = Data(base64Encoded: b, options: .ignoreUnknownCharacters),
              let cg = NSBitmapImageRep(data: d)?.cgImage else { throw Failure("Could not capture the iPad screen") }
        let k = IPad.longEdge / CGFloat(max(cg.width, cg.height))
        let w = Int((CGFloat(cg.width) * k).rounded()), h = Int((CGFloat(cg.height) * k).rounded())
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw Failure("Could not resize the picture") }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let o = ctx.makeImage(), let j = NSBitmapImageRep(cgImage: o).representation(using: .jpeg, properties: [.compressionFactor: 0.7]) else { throw Failure("Could not encode the picture") }
        return (j, CGSize(width: w, height: h))
    }

    /// Named elements inside the screen (coordinates are centers, in picture pixels).
    /// Asking the iPad whether each one is visible takes 18 s on the home screen (0.8 s without), so it is not asked. Covered elements may be included.
    func elements() throws -> [Element] {
        let screen = try size(), k = 1 / scale(screen), land = screen.width > screen.height; var out: [Element] = []
        // The home screen reports upright positions even in landscape. Only z=270 has been verified; for the other way, leave them out rather than give wrong spots.
        let z = land ? ((try http("GET", "/rotation") as? [String: Any])?["z"] as? NSNumber)?.intValue ?? 0 : 0
        func walk(_ n: [String: Any], turned: Bool = false) {
            let kind = n["type"] as? String ?? "", r = n["rect"] as? [String: Any] ?? [:]
            func v(_ s: String) -> CGFloat { CGFloat((r[s] as? NSNumber)?.doubleValue ?? 0) * k }
            let turned = turned || (land && kind == "Window" && v("height") > v("width") && abs(v("height") - IPad.longEdge) < 2)
            if turned, z != 270 { return }
            let w = turned ? v("height") : v("width"), h = turned ? v("width") : v("height")
            let x = turned ? v("y") : v("x"), y = turned ? screen.height * k - v("x") - v("width") : v("y")
            let name = [n["label"], n["value"], n["name"]].compactMap { $0 as? String }.first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } .map(IPad.plain) ?? ""
            if !["Application", "Window", "Other", "ScrollView", "CollectionView", "Table"].contains(kind), !name.isEmpty, w > 0, h > 0,
               x + w / 2 >= 0, y + h / 2 >= 0, x + w / 2 < screen.width * k, y + h / 2 < screen.height * k,
               !out.contains(where: { $0.name == name.prefix(50) && abs($0.x - Int(x + w / 2)) < 4 && abs($0.y - Int(y + h / 2)) < 4 }) {
                out.append(Element(id: "e\(out.count + 1)", kind: kind, name: String(name.prefix(50)), x: Int(x + w / 2), y: Int(y + h / 2), w: Int(w), h: Int(h)))
            }
            if turned, kind == "Icon", !name.isEmpty { return }        // elements inside a widget use widget coordinates
            for c in n["children"] as? [[String: Any]] ?? [] { walk(c, turned: turned) }
        }
        if let root = try http("GET", "/source?format=json&excluded_attributes=visible,customActions,accessible,traits") as? [String: Any] { walk(root) }
        last = out
        return out
    }

    // MARK: Hands

    /// Performs one Velo action on the iPad. Unknown actions throw instead of being skipped silently.
    func perform(_ a: [String: Any]) throws {
        let screen = try size(), k = scale(screen)
        func num(_ key: String) -> CGFloat? { (a[key] as? NSNumber).map { CGFloat(truncating: $0) } }
        func pt(_ x: String, _ y: String) throws -> CGPoint? {
            var p: CGPoint?
            if x == "x", let id = a["id"] as? String {
                guard let e = last.first(where: { $0.id == id }) else { throw Failure("There is no element \(id)") }
                p = CGPoint(x: CGFloat(e.x) * k, y: CGFloat(e.y) * k)
            } else if let px = num(x), let py = num(y) { p = CGPoint(x: px * k, y: py * k) }
            if let q = p, !CGRect(origin: .zero, size: screen).contains(q) { throw Failure("That spot is off the screen") }
            return p
        }
        let kind = a["type"] as? String ?? ""
        switch kind {
        case "click":
            guard let p = try pt("x", "y") else { throw Failure("click has no coordinates or id") }
            if a["approved"] as? Bool != true {
                let x = Int(p.x / k), y = Int(p.y / k)
                let keep = last; defer { last = keep }          // keep element numbers stable for the next action of this turn
                let hit = try elements().filter { abs($0.x - x) * 2 <= $0.w && abs($0.y - y) * 2 <= $0.h }
                // the x button of a search field only empties the field, so do not ask
                let harmless = ["clear text"]
                if let e = hit.first(where: { e in !harmless.contains(e.name.lowercased()) && IPad.risky(e.name) }) { throw NeedsConfirm(label: e.name) }
            }
            let hold = (a["button"] as? String) == "right" ? 800 : 60      // right click = touch and hold
            try touch((0..<max(1, min(3, (a["count"] as? Int) ?? 1))).flatMap { _ in [move(p, 0), ["type": "pointerDown", "button": 0], pause(hold), ["type": "pointerUp", "button": 0], pause(60)] })
        case "drag":
            guard let p = try pt("x", "y"), let q = try pt("x2", "y2") else { throw Failure("drag is missing coordinates") }
            let quick = a["quick"] as? Bool == true; try stroke(p, q, hold: quick ? 0 : 500, ms: quick ? 250 : 600)
        case "scroll":
            let dy = num("dy") ?? -5, p = try pt("x", "y") ?? CGPoint(x: screen.width / 2, y: screen.height / 2)
            let d = min(abs(dy) * 60, screen.height * 0.6) * (dy < 0 ? -1 : 1)      // negative dy = down = finger moves up
            let top = screen.height * 0.12, bottom = screen.height * 0.88            // stay away from system gestures at the edges
            let from = min(max(p.y, d < 0 ? min(bottom, top - d) : top), d > 0 ? max(top, bottom - d) : bottom)
            try stroke(CGPoint(x: p.x, y: from), CGPoint(x: p.x, y: min(max(from + d, top), bottom)), hold: 0, ms: 350)
        case "type":
            guard let t = a["text"] as? String, !t.isEmpty else { return }
            if Guard.secretPattern.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil { throw Failure("I do not type numbers that look like an ID or card number") }
            guard let f = try? call("GET", "/element/active") as? [String: Any], let id = f.values.first as? String else { throw Failure("No text field is selected. Tap the field first.") }
            if (try call("GET", "/element/\(id)/name") as? String ?? "").contains("SecureTextField") { throw Failure("I do not type into password fields. Please type it yourself.") }
            if a["replace"] as? Bool == true { try call("POST", "/element/\(id)/clear", [:]) }          // empty the field first
            try call("POST", "/wda/keys", ["value": [t]])
        case "key": try key(a["keys"] as? String ?? "")
        case "open":
            try call("POST", "/wda/apps/activate", ["bundleId": try bundle(a["app"] as? String ?? "")])
        case "url": try call("POST", "/url", ["url": a["url"] as? String ?? ""])
        case "home": try http("POST", "/wda/homescreen", [:])
        case "wait": Thread.sleep(forTimeInterval: min(5, max(0.2, Double(num("sec") ?? 1))))
        default: throw Failure("The action '\(kind)' is not available on the iPad")
        }
    }

    private func move(_ p: CGPoint, _ ms: Int) -> [String: Any] { ["type": "pointerMove", "duration": ms, "x": Double(p.x), "y": Double(p.y), "origin": "viewport"] }
    private func pause(_ ms: Int) -> [String: Any] { ["type": "pause", "duration": ms] }
    private func touch(_ steps: [[String: Any]]) throws {
        try call("POST", "/actions", ["actions": [["type": "pointer", "id": "f1", "parameters": ["pointerType": "touch"], "actions": steps] as [String: Any]]])
    }
    private func stroke(_ a: CGPoint, _ b: CGPoint, hold: Int, ms: Int) throws {
        try touch([move(a, 0), ["type": "pointerDown", "button": 0], pause(hold), move(b, ms), pause(80), ["type": "pointerUp", "button": 0]])
    }

    /// Keys such as "cmd+space", pressed like a keyboard attached to the iPad.
    private func key(_ s: String) throws {
        let named = ["return": "XCUIKeyboardKeyReturn", "enter": "XCUIKeyboardKeyReturn", "tab": "XCUIKeyboardKeyTab", "esc": "XCUIKeyboardKeyEscape", "delete": "XCUIKeyboardKeyDelete",
                     "up": "XCUIKeyboardKeyUpArrow", "down": "XCUIKeyboardKeyDownArrow", "left": "XCUIKeyboardKeyLeftArrow", "right": "XCUIKeyboardKeyRightArrow", "space": "XCUIKeyboardKeySpace"]
        let mods: [String: Int] = ["shift": 1 << 1, "ctrl": 1 << 2, "control": 1 << 2, "opt": 1 << 3, "option": 1 << 3, "alt": 1 << 3, "cmd": 1 << 4, "command": 1 << 4]
        var flags = 0, main: String?
        for part in s.lowercased().split(separator: "+").map(String.init) {
            if let m = mods[part] { flags |= m } else if main == nil, let n = named[part] ?? (part.count == 1 ? part : nil) { main = n } else { throw Failure("Unknown key: \(s)") }
        }
        guard let k = main else { throw Failure("Unknown key: \(s)") }
        // iPadOS ignores a lone delete sent as a key event, so it goes through text input
        if flags == 0, let c = ["delete": "\u{8}", "return": "\n", "enter": "\n", "tab": "\t", "space": " "][s.lowercased()] { try call("POST", "/wda/keys", ["value": [c]]); return }
        guard let e = try call("POST", "/element", ["using": "class name", "value": "XCUIElementTypeApplication"]) as? [String: Any], let id = e.values.first as? String else { throw Failure("Could not find the app in front") }
        try call("POST", "/wda/element/\(id)/keyboardInput", ["keys": [["key": k, "modifierFlags": flags] as [String: Any]]])
    }

    private static let known = ["settings": "com.apple.Preferences", "safari": "com.apple.mobilesafari", "notes": "com.apple.mobilenotes", "photos": "com.apple.mobileslideshow", "calendar": "com.apple.mobilecal",
        "maps": "com.apple.Maps", "mail": "com.apple.mobilemail", "messages": "com.apple.MobileSMS", "music": "com.apple.Music", "files": "com.apple.DocumentsApp", "reminders": "com.apple.reminders", "camera": "com.apple.camera",
        "clock": "com.apple.mobiletimer", "app store": "com.apple.AppStore", "netflix": "com.netflix.Netflix", "youtube": "com.google.ios.youtube"]
    private func bundle(_ name: String) throws -> String {
        if let b = IPad.known[name.lowercased()] { return b }
        if name.hasPrefix("com."), name.split(separator: ".").count >= 3 { return name }
        func flat(_ s: String) -> String { s.lowercased().filter { !$0.isWhitespace } }
        func hit() -> String? { apps.first { flat($0.name) == flat(name) || $0.id == name }?.id }
        if hit() == nil {
            apps = (try devicectl(["device", "info", "apps", "--include-all-apps", "--device", state?.udid ?? ""])["apps"] as? [[String: Any]] ?? []).compactMap { d in (d["bundleIdentifier"] as? String).map { (d["name"] as? String ?? "", $0) } }
        }
        guard let b = hit() else { throw Failure("There is no app named '\(name)' on the iPad") }
        return b
    }
}
