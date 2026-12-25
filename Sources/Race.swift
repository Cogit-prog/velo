import AppKit
import WebKit

/// Crew Race: one sentence and three crew members build the same screen at the same time, each in a different direction.
/// The builds show live in three panes; say "the second one" and only that design stays, ready for more changes.
/// Three run at once, so it uses about 3x the Claude usage. The user is told and asked for consent before it starts.
final class Race: NSObject, NSWindowDelegate {
    static let shared = Race()
    static let lanes: [(name: String, tint: NSColor, brief: String)] = [
        ("Clean", NSColor(srgbRed: 0.40, green: 0.66, blue: 1.0, alpha: 1), "A bright, simple screen with generous white space. Large type, a single accent color, and only the essentials on one screen."),
        ("Bold", NSColor(srgbRed: 1.0, green: 0.62, blue: 0.36, alpha: 1), "A colorful, lively screen. Rounded cards, gradients, and emoji or SVG illustrations."),
        ("Pro", NSColor(srgbRed: 0.72, green: 0.56, blue: 1.0, alpha: 1), "A tidy screen on a dark background. Summary figures and tables make the information readable at a glance.")]

    final class Lane {
        let n: Int
        var html = "", shown = "", status = "Queued"
        var state = 0                          // 0 queued, 1 building, 2 done, 3 failed
        var start = Date(), end: Date?
        var tokens = 0
        var proc: Process?
        var box: NSView?, web: WKWebView?, title: NSTextField?, info: NSTextField?
        init(_ n: Int) { self.n = n }
    }
    private var lanes: [Lane] = []
    private var task = "", dir = ""
    private var asking: String?                // the request waiting for consent
    private var askID = 0
    private(set) var winner: Int?
    private var panel: NSPanel?
    private var head: NSTextField?, sub: NSTextField?
    private var timer: Timer?
    private var rules: WKContentRuleList?
    private var cfg: Config?
    private weak var overlay: Overlay?
    private let lock = NSLock()

    func setup(cfg: Config, overlay: Overlay?) { self.cfg = cfg; self.overlay = overlay }
    var showing: Bool { panel?.isVisible == true }

    // ── Understanding speech ──
    static let starters = ["crew race"]
    private static let kinds = "(?:designs|versions|variations|mockups)"
    /// English ways to start a race; the last capture group(s) hold what to build
    private static let startPatterns = [
        #"^(?:please )?(?:(?:start|run|do|have) (?:a |the )?)?crew race(?: to (?:build|make|create|design)| for| on|:|,)?\s+(.+)$"#,
        #"^race(?::|,| to (?:build|make|create|design))\s*(.+)$"#,
        #"^(?:please )?(?:(?:give|show|make|build|create|design) me )?(?:three|3) (?:different )?\#(kinds) (?:of|for) (.+)$"#,
        #"^(.+?),? (?:in|as|with) (?:three|3) (?:different )?\#(kinds)\b(.*)$"#]
    /// "race: a to-do app", "a to-do app in three designs" → what to build. Otherwise nil.
    static func parseStart(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        func tidy(_ s: String) -> String { s.split(whereSeparator: { " ,.:".contains($0) }).joined(separator: " ") }
        for p in startPatterns {
            guard let m = Routes.match(p, t) else { continue }
            let rest = tidy(m.joined(separator: " "))
            if rest.count >= 4 { return rest }
        }
        let low = text.lowercased()
        guard let s = starters.first(where: { low.contains($0) }), let r = low.range(of: s) else { return nil }
        let rest = tidy(String(low[..<r.lowerBound]) + " " + String(low[r.upperBound...]))
        return rest.count >= 4 ? rest : nil
    }
    private static let ordinals: [String: Int] = ["first": 1, "1st": 1, "left": 1, "clean": 1, "second": 2, "2nd": 2, "middle": 2, "center": 2, "bold": 2, "third": 3, "3rd": 3, "right": 3, "pro": 3]
    private static let cardinals: [String: Int] = ["one": 1, "1": 1, "two": 2, "2": 2, "three": 3, "3": 3]
    /// "the second one, make the buttons bigger" → (2, "make the buttons bigger"). Nil when it is not a pick.
    static func parsePick(_ text: String) -> (Int, String)? {
        let low = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "’", with: "'")
        // English: [filler] [verb] [the|number|option|design|#] <which> [one] [, change]
        // groups: 1 verb, 2 "number"-style prefix, 3 which, 4 "one"-style suffix, 5 the rest
        if let m = Routes.match(#"^(?:(?:ok|okay|yeah|yes|hmm|um|well|so|actually)[, ]+)?(?:(?:let'?s |i'?ll |i'?d |we'?ll |i )?(go with|pick|choose|take|use|select|like|want|prefer|keep)\s+)?(?:the )?(number |option |design |version |#)?(first|1st|second|2nd|third|3rd|left|middle|center|right|clean|bold|pro|one|two|three|[123])\b( one| design| option| version)?(.*)$"#, low) {
            let verb = !m[0].isEmpty, numbered = !m[1].isEmpty, one = !m[3].isEmpty
            var rest = m[4]
            let n = Race.ordinals[m[2]] ?? (numbered ? Race.cardinals[m[2]] : nil)      // a bare "two" only counts after "number"/"option"/…
            if let n = n {
                // drop praise and joining words: "… looks best", "…, and make it darker"
                if let r = rest.range(of: #"^\s*(?:(?:is|looks|seems)\s+)?(?:the\s+)?(?:best|better|good|great|nice|perfect|please)\b"#, options: .regularExpression) { rest = String(rest[r.upperBound...]) }
                let joined = rest.range(of: #"^\s*(?:[,.;:!]|and\b|but\b|then\b|with\b|just\b|except\b)"#, options: .regularExpression) != nil
                let bare = rest.trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:!")).isEmpty
                // "the first one …" may be followed by anything; otherwise the pick must stand alone, or follow a verb/"number" and be followed by a clear break
                // ("right click the icon", "use the first tab" are not picks). A bare "left"/"right" is not a pick either ("right." is just agreement).
                let side = ["left", "middle", "center", "right"].contains(m[2])
                if one || (bare && (!side || verb)) || ((verb || numbered) && joined) {
                    rest = rest.trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:!"))
                    while let r = rest.range(of: #"^(?:and|but|then|also|please)\b\s*"#, options: .regularExpression) { rest = String(rest[r.upperBound...]) }
                    return (n, rest.count >= 3 ? rest : "")
                }
            }
        }
        return nil
    }
    /// After a pick: "design: make the title bigger", "on the design, add a dark mode" → the change. Otherwise nil.
    static func parseRefine(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let m = Routes.match(#"^(?:(?:on|in|for|to) the design|design(?![a-z]))(?>\s*[,:]?\s*)(?!(?:a|an|me|us|another|some|new)\b)(.+)$"#, t) { return m[0].count >= 3 ? m[0] : nil }
        return nil
    }

    /// From the iPhone or iPad, words arrive as "on my Mac, the second one". The place is not part of the answer.
    static func bare(_ t: String) -> String { t.lowercased().hasPrefix("on my mac, ") ? String(t.dropFirst(11)) : t }

    /// Handles anything said about the Race; returns true if it did
    func handle(_ said: String) -> Bool {
        let text = Race.bare(said)
        let low = text.lowercased(), w = Set(Routes.words(low))
        func has(_ list: [String]) -> Bool { list.contains(where: { w.contains($0) }) }
        if let t = asking, Routes.short(text, 25) {       // waiting for consent
            if ["just one", "only one", "one only", "just 1"].contains(where: { low.contains($0) }) { asking = nil; begin(t, count: 1); return true }
            if Agent.saysNo(low) { asking = nil; overlay?.say("OK, I didn't start the Crew Race.", for: 4); log("race consent declined"); return true }
            if Agent.saysYes(low) { asking = nil; begin(t, count: 3); return true }
        }
        if let t = Race.parseStart(text) { ask(t); return true }
        guard showing else { return false }
        let about = has(["race", "designs", "design"])
        if Routes.short(text, 30), about, has(["close", "dismiss", "hide"]) { close(); return true }
        if Routes.short(text, 30), about, has(["stop", "cancel", "halt"]) { stopAll(); overlay?.say("Stopped the Crew Race.", for: 4); return true }
        if let (n, more) = Race.parsePick(text), n <= lanes.count, winner == nil || winner == n { pick(n, more); return true }
        if winner != nil, let change = Race.parseRefine(text) { edit(change); return true }
        return false
    }

    /// Before starting, tell the user what it costs and get consent
    func ask(_ t: String) {
        asking = t; askID += 1; let id = askID
        log("race ask  \(t)")
        overlay?.say("Crew Race: 3 crew members will each build «\(t.count > 40 ? String(t.prefix(40)) + "…" : t)» a different way, at the same time.\n⚠︎ This uses about 3x the Claude usage of a single build.\nSay «yes» to start, «just one» for a single build, or «no» to cancel.", for: 40)
        DispatchQueue.main.asyncAfter(deadline: .now() + 40) { if self.askID == id, self.asking != nil { self.asking = nil; log("race no consent → canceled"); self.overlay?.say("No answer, so I didn't start the Crew Race.", for: 5) } }
    }

    // ── Start ──
    private func begin(_ t: String, count: Int) {
        guard let cfg = cfg else { return }
        stopAll()
        task = t; winner = nil
        let f = DateFormatter(); f.dateFormat = "MMdd_HHmmss"
        dir = (cfg.codeDir as NSString).expandingTildeInPath + "/Race_" + f.string(from: Date())
        lanes = (1...count).map { Lane($0) }
        for l in lanes { try? FileManager.default.createDirectory(atPath: "\(dir)/\(l.n)", withIntermediateDirectories: true) }
        log("race start \(count)  \(t)")
        overlay?.say(count == 3 ? "3 crew members are building at the same time. When you see one you like, say something like «the second one»." : "1 crew member is building it.", for: 7)
        onMain {
            self.buildWindow()
            for l in self.lanes { self.launch(l, prompt: self.makePrompt(l), cfg: cfg) }
        }
    }

    private func makePrompt(_ l: Lane) -> String {
        let lane = Race.lanes[(l.n - 1) % Race.lanes.count]
        return """
        Build a single-file web screen. Request: «\(task)»
        Design direction (\(lane.name)): \(lane.brief)
        Rules:
        - Output exactly one complete HTML document. Start with <!DOCTYPE html> and end with </html>; no explanation and no code fences (```).
        - Put the CSS and JavaScript inside the document. No external files, fonts, images or network requests (draw with CSS, SVG and emoji).
        - Write the visible text in the language of the request (English by default). It must really work when clicked (calculate, add, delete, select and so on, as the request calls for).
        - Make it look good in a window 400-560px wide; if it overflows, let it scroll vertically.
        - Order: <style> → page structure and content → <script>. (The user watches it being built live.)
        - Stay under 350 lines. Fill in store names and values the user did not give with plausible samples, and make it clear they are examples.
        """
    }

    private func launch(_ l: Lane, prompt: String, cfg: Config) {
        guard let path = cfg.resolveClaude() else { l.state = 3; l.status = "Claude Code not found"; return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path); p.environment = Config.env(for: path)
        p.arguments = ["-p", "--strict-mcp-config", "--disable-slash-commands", prompt, "--output-format", "stream-json", "--verbose", "--include-partial-messages", "--model", cfg.codeModel, "--max-turns", "1", "--tools", "", "--system-prompt", "You are a designer and developer who builds single-file web screens. Output only the requested HTML document."]
        p.currentDirectoryURL = Config.dir
        let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        l.state = 1; l.start = Date(); l.end = nil; l.status = "Thinking"; l.html = ""; l.proc = p
        var buf = Data(), raw = "", finished = false
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard let self = self else { return }
            if d.isEmpty { h.readabilityHandler = nil; if !finished { self.done(l, text: raw, ok: !Race.extract(raw, final: true).isEmpty, tokens: 0) }; return }
            buf.append(d)
            while let i = buf.firstIndex(of: 0x0A) {
                let line = buf.subdata(in: buf.startIndex..<i); buf.removeSubrange(buf.startIndex...i)
                guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                switch o["type"] as? String {
                case "stream_event":
                    if let e = o["event"] as? [String: Any], let delta = e["delta"] as? [String: Any], let t = delta["text"] as? String {
                        raw += t
                        self.lock.lock(); l.html = Race.extract(raw, final: false); l.status = "Building · \(raw.count / 1000 + 1)k chars"; self.lock.unlock()
                    }
                case "result":
                    finished = true
                    let u = o["usage"] as? [String: Any] ?? [:]
                    let tok = ["input_tokens", "output_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"].reduce(0) { $0 + ((u[$1] as? NSNumber)?.intValue ?? 0) }
                    let text = (o["result"] as? String) ?? raw
                    self.done(l, text: text.count > raw.count ? text : raw, ok: (o["is_error"] as? Bool) != true, tokens: tok)
                default: break
                }
            }
        }
        do { try p.run() } catch { l.state = 3; l.status = "Could not start" }
    }

    /// Pull just the HTML out of the text received so far. While building, a half-written <script> is cut off so the page does not break.
    static func extract(_ raw: String, final: Bool) -> String {
        let low = raw.lowercased()
        guard let a = low.range(of: "<!doctype") ?? low.range(of: "<html") else { return "" }
        var s = String(raw[a.lowerBound...])
        if let e = s.lowercased().range(of: "</html>") { s = String(s[..<e.upperBound]) }
        else if !final, let open = s.lowercased().range(of: "<script", options: .backwards) {
            if s.lowercased().range(of: "</script>", options: .backwards).map({ $0.lowerBound < open.lowerBound }) ?? true { s = String(s[..<open.lowerBound]) }
        }
        return s
    }

    private func done(_ l: Lane, text: String, ok: Bool, tokens: Int) {
        let html = Race.extract(text, final: true)
        let good = ok && html.count > 200
        lock.lock()
        guard l.state == 1 else { lock.unlock(); return }
        l.state = good ? 2 : 3; l.end = Date(); l.tokens = tokens; l.proc = nil
        if good { l.html = html }
        l.status = good ? "Done" : "Failed"
        lock.unlock()
        if good { try? html.write(toFile: "\(dir)/\(l.n)/index.html", atomically: true, encoding: .utf8) }
        log("race \(good ? "done" : "failed") #\(l.n) \(Race.lanes[(l.n - 1) % 3].name)  \(Int(Date().timeIntervalSince(l.start)))s  tokens \(tokens)  html \(html.count) chars")
        lock.lock(); let allDone = lanes.allSatisfy { $0.state >= 2 }, okCount = lanes.filter { $0.state == 2 }.count, total = lanes.reduce(0) { $0 + $1.tokens }; lock.unlock()
        if allDone, winner == nil, lanes.count > 1 {
            overlay?.say(okCount == 0 ? "The Crew Race failed." : "\(okCount) design\(okCount == 1 ? " is" : "s are") ready (about \(Race.kilo(total)) tokens in total). Try them out, then pick one by saying something like «the first one».")
        } else if allDone, let w = winner, l.n == w { overlay?.say(good ? "Updated. For more changes, say «design: …»." : "I couldn't make that change.", for: 7) }
    }
    static func kilo(_ n: Int) -> String { n >= 1000 ? String(format: "%.1fk", Double(n) / 1000) : "\(n)" }

    // ── Picking · refining ──
    private func pick(_ n: Int, _ more: String) {
        guard let l = lanes.first(where: { $0.n == n }) else { return }
        guard l.state == 2 || l.state == 1 else { overlay?.say("Design \(Crew.mark(n)) wasn't built. Please pick another one.", for: 5); return }
        for o in lanes where o.n != n { o.proc?.terminate(); o.proc = nil; if o.state <= 1 { o.state = 3; o.status = "Stopped" } }
        winner = n
        log("race pick #\(n)  \(more)")
        onMain { self.layout() }
        let path = ("\(dir)/\(n)/index.html" as NSString).abbreviatingWithTildeInPath
        if more.isEmpty { overlay?.say("Going with \(Crew.mark(n)) \(Race.lanes[(n - 1) % 3].name). File: \(path)\nFor more changes, say «design: …».") }
        else { edit(more) }
    }
    private func edit(_ ask: String) {
        guard let cfg = cfg, let w = winner, let l = lanes.first(where: { $0.n == w }) else { return }
        guard l.state == 2 else { overlay?.say("It's still being built. Ask again once it's done.", for: 5); return }
        log("race refine  \(ask)")
        overlay?.say("Updating: \(ask)", for: 6)
        let prompt = """
        Revise the single-file web screen below. Change requested: «\(ask)»
        Change only what was asked and leave everything else as it is (keep the visible text in the language the screen already uses). Output the whole finished HTML document after the change, from <!DOCTYPE html> to </html>. No explanation and no code fences. No external files or network requests.

        \(l.html)
        """
        onMain { self.launch(l, prompt: prompt, cfg: cfg) }
    }
    func stopAll() {
        lock.lock(); for l in lanes where l.state <= 1 { l.proc?.terminate(); l.proc = nil; l.state = 3; l.status = "Stopped"; l.end = Date() }; lock.unlock()
    }
    func close() { stopAll(); onMain { self.timer?.invalidate(); self.timer = nil; self.panel?.orderOut(nil); self.panel = nil }; lanes = []; winner = nil }
    func windowWillClose(_ n: Notification) { stopAll(); timer?.invalidate(); timer = nil; panel = nil }

    // ── Window ──
    private func label(_ s: String, _ size: CGFloat, _ w: NSFont.Weight, _ c: NSColor) -> NSTextField {
        let t = NSTextField(labelWithString: s); t.font = OverlayView.cardFont(size, w); t.textColor = c; t.lineBreakMode = .byTruncatingTail; return t
    }
    private func buildWindow() {
        panel?.orderOut(nil)
        guard let scr = NSScreen.main else { return }
        let vf = scr.visibleFrame, n = CGFloat(lanes.count)
        let w = min(vf.width - 80, n == 1 ? 620 : 1560), h = min(vf.height - 80, 780)
        let p = NSPanel(contentRect: CGRect(x: vf.midX - w / 2, y: vf.midY - h / 2, width: w, height: h), styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        p.titlebarAppearsTransparent = true; p.titleVisibility = .hidden; p.isMovableByWindowBackground = true
        p.level = .floating; p.hidesOnDeactivate = false; p.isReleasedWhenClosed = false; p.delegate = self
        p.backgroundColor = NSColor(srgbRed: 0.075, green: 0.078, blue: 0.095, alpha: 1); p.appearance = NSAppearance(named: .darkAqua)
        if ProcessInfo.processInfo.environment["VELO_DEBUG"] == "1" { p.sharingType = .readOnly }
        let root = NSView(frame: CGRect(x: 0, y: 0, width: w, height: h)); p.contentView = root
        let hd = label("CREW RACE", 12, .bold, NSColor(white: 1, alpha: 0.96)); hd.frame = CGRect(x: 84, y: h - 34, width: 200, height: 18); hd.autoresizingMask = [.minYMargin]
        let sb = label("", 12, .medium, NSColor(white: 1, alpha: 0.55)); sb.frame = CGRect(x: 190, y: h - 34, width: w - 210, height: 18); sb.autoresizingMask = [.minYMargin, .width]; sb.alignment = .right
        root.addSubview(hd); root.addSubview(sb); head = hd; sub = sb
        let conf = { () -> WKWebViewConfiguration in
            let c = WKWebViewConfiguration()
            if let r = self.rules { c.userContentController.add(r) }
            return c
        }
        for l in lanes {
            let lane = Race.lanes[(l.n - 1) % Race.lanes.count]
            let box = NSView(); box.wantsLayer = true; box.layer?.cornerRadius = 14; box.layer?.masksToBounds = true
            box.layer?.backgroundColor = NSColor(white: 1, alpha: 0.05).cgColor; box.layer?.borderWidth = 1; box.layer?.borderColor = NSColor(white: 1, alpha: 0.10).cgColor
            let t = label("\(Crew.mark(l.n))  \(lane.name)", 14, .bold, lane.tint)
            let i = label("", 11.5, .medium, NSColor(white: 1, alpha: 0.55)); i.alignment = .right
            let web = WKWebView(frame: .zero, configuration: conf())
            web.setValue(false, forKey: "drawsBackground")
            box.addSubview(t); box.addSubview(i); box.addSubview(web); root.addSubview(box)
            l.box = box; l.web = web; l.title = t; l.info = i; l.shown = ""
        }
        panel = p
        layout()
        p.orderFrontRegardless()
        // Block outgoing requests (so a generated screen cannot send anything to or fetch anything from the internet)
        if rules == nil {
            WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "velo-race-offline", encodedContentRuleList: "[{\"trigger\":{\"url-filter\":\"^https?://\"},\"action\":{\"type\":\"block\"}}]") { [weak self] list, _ in
                guard let self = self, let list = list else { return }
                self.rules = list
                for l in self.lanes { l.web?.configuration.userContentController.add(list) }
            }
        }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: true) { [weak self] _ in self?.tick() }
    }
    func windowDidResize(_ n: Notification) { layout() }
    private func layout() {
        guard let p = panel, let root = p.contentView else { return }
        let shownLanes = lanes.filter { winner == nil || $0.n == winner }
        if let w = winner, lanes.count > 1, root.bounds.width > 700 {       // after a pick, keep only that design and narrow the window
            var f = p.frame; let nw: CGFloat = 640; f.origin.x += (f.width - nw) / 2; f.size.width = nw
            for l in lanes where l.n != w { l.box?.isHidden = true }
            p.setFrame(f, display: true, animate: true)
        }
        let W = root.bounds.width, H = root.bounds.height, pad: CGFloat = 14, gap: CGFloat = 12, top: CGFloat = 46
        let cw = (W - pad * 2 - gap * CGFloat(max(shownLanes.count - 1, 0))) / CGFloat(max(shownLanes.count, 1))
        for (i, l) in shownLanes.enumerated() {
            let r = CGRect(x: pad + CGFloat(i) * (cw + gap), y: pad, width: cw, height: H - top - pad)
            l.box?.isHidden = false; l.box?.frame = r
            l.title?.frame = CGRect(x: 14, y: r.height - 30, width: 150, height: 20)
            l.info?.frame = CGRect(x: 160, y: r.height - 29, width: r.width - 174, height: 17)
            l.web?.frame = CGRect(x: 0, y: 0, width: r.width, height: r.height - 38)
        }
    }
    private func tick() {
        lock.lock()
        let snap = lanes.map { (l: $0, html: $0.html, status: $0.status, state: $0.state, sec: Int(($0.end ?? Date()).timeIntervalSince($0.start)), tok: $0.tokens) }
        lock.unlock()
        var total = 0
        for s in snap {
            total += s.tok
            s.l.info?.stringValue = s.status + (s.state >= 1 ? " · " + Crew.clock(s.sec) : "") + (s.tok > 0 ? " · \(Race.kilo(s.tok)) tokens" : "")
            s.l.info?.textColor = s.state == 2 ? OverlayView.cardGreen : NSColor(white: 1, alpha: 0.55)
            if s.html != s.l.shown, !s.html.isEmpty {
                s.l.shown = s.html
                s.l.web?.loadHTMLString(s.html, baseURL: nil)
            }
        }
        let busy = snap.filter { $0.state <= 1 }.count
        sub?.stringValue = (busy > 0 ? "\(busy) building" : winner != nil ? "Picked \(Crew.mark(winner!))" : "Pick one: say «the first one»") + (total > 0 ? "  ·  \(Race.kilo(total)) tokens" : "") + "  ·  " + (task.count > 36 ? String(task.prefix(36)) + "…" : task)
    }
}
