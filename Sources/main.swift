import AppKit
import Carbon.HIToolbox

// Global hotkeys (Carbon): work while another app is in front, and the key does not leak to that app
enum HotKeys {
    static var handlers: [UInt32: () -> Void] = [:]
    private static var refs: [EventHotKeyRef?] = []
    private static var installed = false

    static func register(id: UInt32, key: Int, mods: Int, _ f: @escaping () -> Void) {
        if !installed {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
                var hk = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
                HotKeys.handlers[hk.id]?()
                return noErr
            }, 1, &spec, nil, nil)
            installed = true
        }
        handlers[id] = f
        var ref: EventHotKeyRef?
        let e = RegisterEventHotKey(UInt32(key), UInt32(mods), EventHotKeyID(signature: OSType(0x4D414C44), id: id), GetApplicationEventTarget(), 0, &ref)
        if e != noErr { log("shortcut \(id) could not be registered (\(e)): another app may be using it") }
        refs.append(ref)
    }
}

final class InputPanel: NSPanel, NSTextFieldDelegate {
    let field = NSTextField()
    var onSubmit: ((String) -> Void)?
    var onCancel: (() -> Void)?

    var onVisible: ((Bool) -> Void)?

    /// One text field in a borderless transparent window, floating exactly over the middle of the status bar so it looks like typing into the bar
    init() {
        super.init(contentRect: CGRect(x: 0, y: 0, width: 362, height: 30), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true; level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1); isOpaque = false; backgroundColor = .clear; hasShadow = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        sharingType = ProcessInfo.processInfo.environment["VELO_DEBUG"] == "1" ? .readOnly : .none
        field.frame = CGRect(x: 0, y: 0, width: 182, height: 20); field.font = .systemFont(ofSize: 13); field.delegate = self
        field.isBordered = false; field.drawsBackground = false; field.focusRingType = .none; field.textColor = NSColor(white: 0.13, alpha: 1)
        contentView?.addSubview(field)
    }
    override var canBecomeKey: Bool { true }

    func show(prompt: String) {
        field.stringValue = ""
        field.placeholderAttributedString = NSAttributedString(string: prompt, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor(white: 0.5, alpha: 1)])
        let f = Screen.mainFrame, r = OverlayView.textRect(in: CGRect(origin: .zero, size: f.size))
        setFrame(CGRect(x: f.minX + r.minX, y: f.maxY - r.maxY, width: r.width, height: r.height), display: true)
        onVisible?(true)
        makeKeyAndOrderFront(nil); makeFirstResponder(field)
    }
    override func orderOut(_ sender: Any?) { super.orderOut(sender); onVisible?(false) }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.insertNewline(_:)) { let t = field.stringValue; orderOut(nil); onSubmit?(t); return true }
        if sel == #selector(NSResponder.cancelOperation(_:)) { orderOut(nil); onCancel?(); return true }
        return false
    }
}

/// Transparent click target laid over the status bar. The overlay window is click-through, so only the bar area takes clicks.
/// Click: mic = listening on/off, status button = stop while working, otherwise listen; elsewhere = type an instruction. Drag to move the bar.
final class BarButtons: NSView {
    var onMic: (() -> Void)?
    var onButton: (() -> Void)?
    var onText: (() -> Void)?
    var onMove: ((CGPoint) -> Void)?
    private var downAt = CGPoint.zero, winAt = CGPoint.zero, dragging = false
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) { downAt = NSEvent.mouseLocation; winAt = window?.frame.origin ?? .zero; dragging = false }
    override func mouseDragged(with e: NSEvent) {
        let m = NSEvent.mouseLocation, f = Screen.mainFrame, sz = OverlayView.barSize
        if !dragging, hypot(m.x - downAt.x, m.y - downAt.y) < 5 { return }
        dragging = true
        let x = min(max(winAt.x + m.x - downAt.x, f.minX), f.maxX - sz.width), y = min(max(winAt.y + m.y - downAt.y, f.minY), f.maxY - sz.height - 24)
        window?.setFrameOrigin(CGPoint(x: x, y: y))
        onMove?(CGPoint(x: x - f.minX, y: f.maxY - y - sz.height))      // top-left origin
    }
    override func mouseUp(with e: NSEvent) {
        if dragging { let o = OverlayView.barOrigin; UserDefaults.standard.set(Double(o.x), forKey: "barX"); UserDefaults.standard.set(Double(o.y), forKey: "barY"); log("bar moved \(Int(o.x)),\(Int(o.y))"); return }
        let x = convert(e.locationInWindow, from: nil).x, w = bounds.width
        if x >= w - 82 { onButton?() } else if x >= w - 110 { onMic?() } else { onText?() }
    }
    static func make() -> (NSPanel, BarButtons) {
        let f = Screen.mainFrame, b = OverlayView.barRect
        let r = CGRect(x: f.minX + b.minX, y: f.maxY - b.maxY, width: b.width, height: b.height)
        let win = NSPanel(contentRect: r, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        win.isOpaque = false; win.backgroundColor = NSColor(white: 1, alpha: 0.001); win.hasShadow = false
        win.level = .screenSaver
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        win.sharingType = .none
        let v = BarButtons(frame: CGRect(origin: .zero, size: r.size)); win.contentView = v
        win.orderFrontRegardless()
        return (win, v)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var barWin: NSPanel?
    let cfg = Config.load()
    var overlay: Overlay!
    var voice: Voice!
    var speaker: Process?
    var agent: Agent!
    var item: NSStatusItem!
    let panel = InputPanel()
    var lastEsc = Date.distantPast
    var confirming = false
    private var askedAt = Date.distantPast
    var moved: CGFloat = 0
    var movedAt = Date.distantPast

    func applicationDidFinishLaunching(_ n: Notification) {
        overlay = Overlay()
        Hands.pace = (["deliberate": 2.2, "balanced": 1.0, "fast": 0.45][cfg.actionSpeed] ?? 1.0)
        voice = Voice(cfg: cfg)
        agent = Agent(cfg: cfg, overlay: overlay)

        // Bar mic toggles listening; the status button stops while working, otherwise toggles listening
        let (bw, bv) = BarButtons.make(); barWin = bw
        bv.onMic = { [weak self] in log("bar mic clicked"); self?.toggleListen() }
        bv.onText = { [weak self] in log("bar text field clicked"); self?.showInput() }
        bv.onMove = { [weak self] p in self?.overlay.moveBar(p) }
        bv.onButton = { [weak self] in guard let self = self else { return }; log("bar button clicked"); if self.agent.isBusy { self.stopNow() } else { self.toggleListen() } }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.title = "Velo"
        let m = NSMenu()
        m.addItem(withTitle: "Listening On/Off  (⌥Space)", action: #selector(toggleListen), keyEquivalent: "")
        m.addItem(withTitle: "Type an Instruction  (⌥⇧Space)", action: #selector(showInput), keyEquivalent: "")
        m.addItem(withTitle: "Stop  (Esc twice)", action: #selector(stopNow), keyEquivalent: "")
        m.addItem(withTitle: "Live Diagram On/Off", action: #selector(toggleSketch), keyEquivalent: "")
        m.addItem(withTitle: "Velo Pact (friends)", action: #selector(openPact), keyEquivalent: "")
        m.addItem(.separator())
        let mm = NSMenu()
        for (i, x) in Config.models.enumerated() { let it = mm.addItem(withTitle: x.name, action: #selector(pickModel(_:)), keyEquivalent: ""); it.tag = i; it.target = self }
        mm.delegate = self
        let mi = m.addItem(withTitle: "Brain Model", action: nil, keyEquivalent: ""); mi.submenu = mm
        m.addItem(withTitle: "Open Journal (everything Velo did)", action: #selector(openJournal), keyEquivalent: "")
        m.addItem(withTitle: "Open Settings File", action: #selector(openConfig), keyEquivalent: "")
        m.addItem(withTitle: "Quit Velo", action: #selector(quit), keyEquivalent: "")
        for i in m.items { i.target = self }
        item.menu = m

        HotKeys.register(id: 1, key: kVK_Space, mods: optionKey) { [weak self] in self?.toggleListen() }
        HotKeys.register(id: 2, key: kVK_Space, mods: optionKey | shiftKey) { [weak self] in self?.showInput() }

        // Esc twice = stop; notice when the user takes the mouse (needs Accessibility permission)
        NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .mouseMoved]) { [weak self] e in
            guard let self = self else { return }
            if e.cgEvent?.getIntegerValueField(.eventSourceUserData) == Hands.marker { return }
            if e.type == .leftMouseDown, Teach.active { Teach.click(at: e.cgEvent?.location ?? CGEvent(source: nil)?.location ?? .zero); return }
            if e.type == .keyDown, Teach.active { Teach.key(e) }
            if e.type == .keyDown {
                // Typing means the user is at work: step aside, so that Velo does not start its next action in the middle of it
                guard e.keyCode == 53 else { self.agent.userTookOver(); return }
                if Date().timeIntervalSince(self.lastEsc) < 1 { self.stopNow() }
                self.lastEsc = Date()
            } else if e.type == .mouseMoved {
                // Step aside when the user clearly moves the mouse (ignore small nudges)
                self.moved += abs(e.deltaX) + abs(e.deltaY)
                if Date().timeIntervalSince(self.movedAt) > 0.5 { self.moved = 0 }
                self.movedAt = Date()
                if self.moved > 60 { self.moved = 0; self.agent.userTookOver() }
            } else { self.agent.userTookOver() }
        }

        if ProcessInfo.processInfo.environment["VELO_SERVER_ASR"] == "1" { voice.onDevice = false }
        voice.onPartial = { [weak self] t in self?.overlay.heard(t); if Sketch.active { Sketch.shared.heard(t) } else { self?.agent.prewarm() } }
        agent.onNeedListen = { [weak self] in if self?.voice.listening == false { self?.toggleListen() } }
        VoiceLock.shared.say = { [weak self] s in if s.isEmpty { self?.overlay.say("") } else { self?.overlay.say(s, for: 7) } }
        VoiceLock.shared.needListen = { [weak self] in if self?.voice.listening == false { self?.toggleListen() } }
        voice.onTrouble = { [weak self] s in self?.overlay.status("Error", .systemRed); self?.overlay.say(s) }
        overlay.micOn = { [weak self] in self?.voice.listening ?? false }
        voice.onFinal = { [weak self] t in
            if VoiceLock.shared.enrolling { VoiceLock.shared.heardWhileEnrolling(t); self?.overlay.heard(""); return }
            // Voice lock (optional): a sentence from a voice that is not enrolled is dropped here, before anything acts on it
            if let v = VoiceLock.shared.check() {
                log(String(format: "voice  %.2f %@ (%.1fs)", v.score, v.pass ? "ok" : "ignored", v.speechSec))      // never the words of someone who is not enrolled
                if !v.pass {
                    // say so in a bubble only when no answer is on screen (a TV should not wipe out what Velo just told you)
                    self?.overlay.heard("")
                    if self?.overlay.hasBubble == true { self?.overlay.doing("Not an enrolled voice") } else { self?.overlay.say("Not an enrolled voice. Ignored.", for: 3) }
                    return
                }
            }
            log("heard  \(t)"); Remote.heardHere(); self?.overlay.heard(t); self?.agent.submit(t)
        }
        // Read answers aloud (only when enabled). Listening pauses meanwhile so Velo does not hear its own voice as an instruction.
        if cfg.speak {
            overlay.onSay = { [weak self] text in
                guard let self = self, !text.isEmpty, !text.hasPrefix("Coding") else { return }
                self.speaker?.terminate()
                let was = self.voice.listening
                if was { self.voice.stop() }
                let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/say"); p.arguments = ["-r", "210", text]
                p.terminationHandler = { _ in DispatchQueue.main.async { if was, !self.voice.listening { _ = self.voice.start() } } }
                try? p.run(); self.speaker = p
            }
        }
        panel.onVisible = { [weak self] on in self?.overlay.typing(on) }
        panel.onSubmit = { [weak self] t in
            guard let self = self else { return }
            if self.confirming {
                // The question may appear while the user is typing somewhere else: what arrives in the first second was not meant for it
                if Date().timeIntervalSince(self.askedAt) < 1 { self.askedAt = Date(); self.panel.show(prompt: "Enter = go ahead, Esc = cancel"); return }
                self.agent.answerConfirm(t.isEmpty || Agent.saysClearYes(t))
            }
            else { self.overlay.heard(t); self.agent.submit(t) }
        }
        panel.onCancel = { [weak self] in if self?.confirming == true { self?.agent.answerConfirm(false) } }
        agent.onConfirmNeeded = { [weak self] q in self?.confirming = true; self?.askedAt = Date(); self?.panel.show(prompt: "Enter = go ahead, Esc = cancel") }
        agent.onConfirmDone = { [weak self] in self?.confirming = false; self?.panel.orderOut(nil) }
        // Words from the Velo iPad app (only if ipad/setup.sh has been run)
        Remote.onSay = { [weak self] t in self?.overlay.heard(t); self?.agent.submit(t) }
        Remote.onStop = { [weak self] in self?.agent.stop() }
        Remote.onConfirm = { [weak self] ok in self?.agent.answerConfirm(ok) }
        Remote.busy = { [weak self] in self?.agent.isBusy ?? false }
        Remote.start()
        if UserDefaults.standard.bool(forKey: "pactRelay") { _ = Pact.startRelay() }
        Pact.shared.resume(cfg: cfg)

        // Permissions: Accessibility (click, type), Screen Recording (see)
        let ax = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        let sc = CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess()
        log("permissions: accessibility \(ax), screen recording \(sc)")
        // Development: only when launched with VELO_DEBUG=1 can another process inject an instruction (Velo --say "text"). Off otherwise.
        if ProcessInfo.processInfo.environment["VELO_DEBUG"] == "1" {
            DistributedNotificationCenter.default().addObserver(forName: Notification.Name("app.velo.mac.voicefile"), object: nil, queue: .main) { [weak self] n in
                if let f = n.object as? String { self?.voice.feed(file: f) }
            }
            DistributedNotificationCenter.default().addObserver(forName: Notification.Name("app.velo.mac.listen"), object: nil, queue: .main) { [weak self] _ in self?.toggleListen() }
            DistributedNotificationCenter.default().addObserver(forName: Notification.Name("app.velo.mac.say"), object: nil, queue: .main) { [weak self] n in
                guard let t = n.object as? String else { return }
                // Test: imitate speaking time (pre-send the screen, instruction 2.5 s later)
                if ProcessInfo.processInfo.environment["VELO_PRESAY"] == "1" {
                    self?.overlay.heard("…"); self?.agent.prewarm()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { log("heard  \(t)"); self?.overlay.heard(t); self?.agent.submit(t) }
                } else { self?.overlay.heard(t); self?.agent.submit(t) }
            }
        }
        // Tell the user about unfinished work right after launch
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            if let w = Resume.pending { log("unfinished work  \(w.text)"); self?.overlay.say(Resume.describe(w)) }
            else if !Resume.crew.isEmpty { self?.overlay.say("The Crew has unfinished jobs: " + Resume.crew.map { $0.title }.joined(separator: ", ") + "\nSay \"continue\" to hand them back.") }
        }
        var need: [String] = []
        if !ax { need.append("Accessibility") }
        if !sc { need.append("Screen Recording") }
        let noClaude = cfg.resolveClaude() == nil
        overlay.status("Idle", .systemGray)
        overlay.say(Config.broken ? "Your settings file (~/.velo/config.json) has a typo, so Velo is using its defaults. Fix it and reopen Velo."
                    : noClaude ? "Velo needs the claude command, and it isn't on this Mac yet. The Claude desktop app alone is not enough. Step 1 of INSTALL.md shows how." + (need.isEmpty ? "" : " Also switch on: \(need.joined(separator: ", ")).")
                    : need.isEmpty ? "Ready. Press ⌥Space to start listening, or ⌥⇧Space to type."
                                 : "Needed first: \(need.joined(separator: ", ")). Allow Velo in System Settings › Privacy & Security, then relaunch.")
        Journal.prune(); LogFile.tidy()
        agent.warmUp()
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.agent.tick() }
    }

    @objc func toggleListen() {
        if voice.listening { voice.stop(); overlay.status("Idle", .systemGray); overlay.heard(""); return }
        Voice.authorize { [weak self] ok, why in
            guard let self = self else { return }
            guard ok else { self.overlay.say(why); return }
            if let err = self.voice.start() { self.overlay.say(err) } else { self.overlay.status("Listening", .systemGreen); self.overlay.say("") }
        }
    }
    @objc func showInput() { NSApp.activate(ignoringOtherApps: true); panel.show(prompt: "Type what you want, then Enter") }
    @objc func stopNow() { agent.stop() }
    @objc func openPact() { PactWindow.show() }
    @objc func toggleSketch() { agent.toggleSketch() }
    @objc func openJournal() { try? FileManager.default.createDirectory(at: Journal.dir, withIntermediateDirectories: true); NSWorkspace.shared.open(Journal.dir) }
    @objc func pickModel(_ it: NSMenuItem) { let id = Config.models[it.tag].id; DispatchQueue.global().async { self.agent.setModel(id) } }
    func menuNeedsUpdate(_ menu: NSMenu) { for it in menu.items { it.state = Config.models[it.tag].id == agent.modelID ? .on : .off } }
    @objc func openConfig() { NSWorkspace.shared.open(Config.file) }
    @objc func quit() { agent.brain.stop(); NSApp.terminate(nil) }
}

// Command-line test modes: see what the brain would do without touching the screen
let args = CommandLine.arguments
if args.contains("--outline") {      // Development: print the frontmost app's accessibility labels after 3 s
    Thread.sleep(forTimeInterval: 3); print(Hands.outline(scale: 2, limit: 200, budget: 1.5)); exit(0)
}
if let i = args.firstIndex(of: "--voicescore") { VoiceLock.scoreFiles(Array(args[(i + 1)...])); exit(0) }
if let i = args.firstIndex(of: "--pact-relay") {      // the mailbox alone, for example on a Mac that is always on: Velo --pact-relay [port]
    guard Pact.startRelay(port: i + 1 < args.count ? UInt16(args[i + 1]) ?? 8797 : 8797) else { print("Could not open the port."); exit(1) }
    print("Mailbox open on this Mac. Share it over HTTPS, for example: tailscale serve --bg 8797\nThen give your friends  https://<that address>/\(Pact.door)"); fflush(stdout); dispatchMain()
}
if args.contains("--pact") {      // only the Pact window, without the rest of Velo
    let app = NSApplication.shared; app.setActivationPolicy(.regular); Pact.shared.resume(cfg: Config.load()); PactWindow.show(); app.run()
}
if args.contains("--pact-selftest") { exit(PactTest.run() ? 0 : 1) }
if args.contains("--selftest") {
    var ok = true
    func expect(_ c: Bool, _ name: String) { print((c ? "PASS  " : "FAIL  ") + name); if !c { ok = false } }
    // result viewer: finds media in a job folder or its newest sub-folder, and the page the coder just wrote
    do {
        let fm = FileManager.default, root = NSTemporaryDirectory() + "velo_selftest_preview_\(getpid())"
        try? fm.createDirectory(atPath: root + "/results_1", withIntermediateDirectories: true)
        expect(Preview.mediaDir(root) == nil, "viewer: an empty job folder has nothing to play")
        fm.createFile(atPath: root + "/results_1/a.mp4", contents: Data([0]))
        expect(Preview.mediaDir(root) == root + "/results_1", "viewer: finds videos in a results sub-folder")
        fm.createFile(atPath: root + "/app.html", contents: Data("<p>x</p>".utf8))
        expect(Preview.newestPage(in: root) == root + "/app.html", "viewer: finds the page the coder just wrote")
        try? fm.removeItem(atPath: root)
    }
    // voice lock: pure helpers (no model needed)
    expect(VoiceLock.windows([Float](repeating: 0.1, count: 16000)).first?.count == 48000, "voice lock: short speech fills one window")
    expect(VoiceLock.windows([Float](repeating: 0.1, count: 48000 * 2)).count == 3, "voice lock: long speech is split with overlap")
    expect(abs(VoiceLock.cosine(VoiceLock.unit([3, 4]), VoiceLock.unit([3, 4])) - 1) < 0.0001 && abs(VoiceLock.cosine(VoiceLock.unit([1, 0]), VoiceLock.unit([0, 1]))) < 0.0001, "voice lock: cosine of unit vectors")
    expect(VoiceLock.speech([Float](repeating: 0.001, count: 16000)).isEmpty, "voice lock: steady room noise is not speech")
    expect({ var x = [Float](repeating: 0.001, count: 32000); for i in 8000..<20000 { x[i] = i % 2 == 0 ? 0.2 : -0.2 }; let n = VoiceLock.speech(x).count; return n >= 11000 && n <= 13000 }(), "voice lock: keeps only the loud part")
    expect(VoiceLock.threshold("strict") > VoiceLock.threshold("normal") && VoiceLock.threshold("normal") > VoiceLock.threshold("loose"), "voice lock: strictness order")
    expect(Routes.similar(Routes.key("where do I change the wifi settings"), Routes.key("where do I change wifi settings")) >= 0.75, "similar phrasing matches")
    expect(!Routes.sameIntent(Routes.key("turn bluetooth on"), Routes.key("turn bluetooth off")), "on/off told apart")
    expect(!Coder.looksLikeCode("In TextEdit, write a small HTML page and open it in Safari"), "app name present: not a coding task")
    let p = Plan.parse("Sure. {\"say\":\"OK\",\"actions\":[{\"type\":\"click\",\"x\":10,\"y\":20}],\"done\":false} Done.")
    expect(p?.say == "OK" && p?.actions.count == 1 && p?.done == false, "plan parse")
    expect(Plan.parse("{\"ignore\":true}")?.ignore == true, "plan parse: ignore flag")
    expect(Plan.parse("just words") == nil, "plan parse: reject non-JSON")
    expect(Hands.parseKeys("cmd+shift+a").map { $0.0 == 0 && $0.1.contains(.maskCommand) && $0.1.contains(.maskShift) } == true, "key combo parse")
    expect(Hands.parseKeys("cmd+nosuchkey") == nil, "key combo: reject unknown key")
    expect(Guard.isRisky("Send Email") != nil && Guard.isRisky("Send") != nil && Guard.isRisky("Close") == nil, "risky button words")
    expect(["보내기", "결제하기", "삭제", "送信", "購入する", "Löschen", "Jetzt kaufen", "Supprimer", "Enviar", "Excluir"].allSatisfy { Guard.isRisky($0) != nil } && ["취소", "닫기", "キャンセル", "Abbrechen", "Fermer", "Cerrar"].allSatisfy { Guard.isRisky($0) == nil }, "risky button words in other languages")
    expect(Guard.check(["type": "type", "text": "900101-1234567"], point: nil, approved: true) != .allow, "block typing resident ID number")
    expect(Guard.check(["type": "type", "text": "1234-5678-9012-3456"], point: nil, approved: true) != .allow, "block typing card number")
    expect(Guard.check(["type": "type", "text": "Hello there"], point: nil, approved: false) == .allow, "allow typing ordinary text")
    expect(Guard.check(["type": "key", "keys": "cmd+delete"], point: nil, approved: false) != .allow, "delete shortcut needs confirmation")
    expect(Routes.key("Open Safari, show the weather!") == Routes.key("open safari show the weather"), "route key: same phrase normalized")
    expect(Routes.learnable(["type": "open", "app": "Safari"]) && !Routes.learnable(["type": "click", "x": 1, "y": 1]) && Routes.learnable(["type": "click", "_label": "New Tab"]), "learnable actions filter")
    // Speed: pull actions out while the answer is still streaming
    let full = "{\"ignore\":false,\"confirm\":null,\"actions\":[{\"type\":\"open\",\"app\":\"Safari\"},{\"type\":\"type\",\"text\":\"a brace } and \\\"quotes\\\"\"}],\"done\":true,\"say\":\"OK\"}"
    let st = ActionStream(); var seen: [Int] = []; var acts: [[String: Any]] = []
    for ch in full { acts += st.feed(String(ch)); seen.append(acts.count) }
    let cut = full.distance(from: full.startIndex, to: full.range(of: "},{")!.lowerBound)
    expect(acts.count == 2 && seen[cut] == 1 && (acts[1]["text"] as? String) == "a brace } and \"quotes\"", "action stream: extract actions mid-reply")
    expect(ActionStream().feed("{\"ignore\":false,\"confirm\":\"Send the email?\",\"actions\":[{\"type\":\"click\",\"x\":1,\"y\":1}]").isEmpty, "action stream: no early run when confirm set")
    expect(ActionStream().feed("{\"ignore\":true,\"confirm\":null,\"actions\":[{\"type\":\"click\",\"x\":1,\"y\":1}]").isEmpty, "action stream: no early run when ignored")
    expect(ActionStream().feed("{\"actions\":[{\"type\":\"click\",\"x\":1,\"y\":1}],\"confirm\":null").isEmpty, "action stream: no early run when keys out of order")
    // Barge-in, text styles, to-dos, diagrams
    expect(Agent.paceWord("faster") == 0.5 && Agent.paceWord("slow down a bit please") == 2.0 && Agent.paceWord("press fast forward") == nil, "pace words")
    expect(Agent.styleCommand("bigger")?.grow == 1.25 && Agent.styleCommand("make it red")?.color == "red" && Agent.styleCommand("make the text much smaller")?.grow == 0.62, "text style: size and color")
    expect(Agent.styleCommand("clear it")?.clear == true && Agent.styleCommand("erase the bubble")?.clear == true && Agent.styleCommand("back to normal")?.reset == true, "text style: clear and reset")
    expect(Agent.styleCommand("make the window bigger") == nil && Agent.styleCommand("turn the sound up") == nil && Agent.styleCommand("erase it") == nil && Agent.styleCommand("click the green button") == nil && Agent.styleCommand("switch to dark mode") == nil, "text style: pass on unrelated requests")
    expect(Agent.sketchStart("listen to us talk and draw a diagram") && Agent.sketchStart("map out the login process as a flowchart") && !Agent.sketchStart("draw a flowchart in Excalidraw") && !Agent.sketchStart("explain this diagram"), "sketch start phrases")
    let os = ActionStream(key: "ops", strict: false); var ops: [[String: Any]] = []
    for ch in "{\"ops\":[{\"op\":\"node\",\"id\":\"n1\",\"text\":\"A\"},{\"op\":\"edge\",\"from\":\"n1\",\"to\":\"n2\"}]}" { ops += os.feed(String(ch)) }
    expect(ops.count == 2 && (ops[1]["to"] as? String) == "n2", "sketch: extract ops one by one")
    let sv = SketchView(frame: CGRect(x: 0, y: 0, width: 860, height: 560))
    for op in ops { sv.apply(op) }
    sv.apply(["op": "edge", "from": "n2", "to": "n1", "text": "loops back"]); sv.apply(["op": "node", "id": "n9", "text": "alone", "kind": "note"]); sv.apply(["op": "del", "id": "n2"])
    expect(sv.nodes.count == 2 && sv.edges.isEmpty && sv.png() != nil, "sketch: draw, cycle, delete")
    // Speed: quick routes
    expect(Overlay.readTime("OK") == 2.5 && Overlay.readTime(String(repeating: "あ", count: 400)) == 9 && abs(Overlay.readTime(String(repeating: "あ", count: 60)) - 3.9) < 0.01, "bubble: stays up just long enough to read")
    expect(abs(OverlayView.typeTime(String(repeating: "あ", count: 34)) - 2) < 0.01 && OverlayView.typeTime(String(repeating: "あ", count: 500)) == 6, "bubble: typewriter duration")
    expect(!Scout.scrub("\(NSHomeDirectory())/Desktop in Numbers pivot").contains(NSUserName()) && Scout.scrub(" Numbers pivot ") == "Numbers pivot", "scout: scrub personal info from query")
    expect(Pad.takes("open YouTube on my iPad", open: false) && !Pad.takes("open YouTube", open: false) && Pad.takes("play the next episode", open: true) && !Pad.takes("open Notes on my Mac", open: true) && !Pad.takes("new conversation", open: true), "iPad: which device")
    expect(Pad.device("open Maps on my iPhone") == "iPhone" && Pad.device("on the iPad, open Maps") == "iPad" && Pad.device("open Maps") == nil && !Pad.names("how much is the iPhone 17") && !Pad.names("write about iPhone sales") && !Pad.names("buy the case on the iPhone 17 page") && Pad.appToOpen("open Maps on my iPhone") == "Maps" && Pad.isClose("close the iPhone window") && Remote.aim("open Maps", "ipad", "iPhone") == "on the iPhone, open Maps", "iPhone: which device")
    expect(Pad.playWord("pause it") == false && Pad.playWord("on the iPad, resume") == true && Pad.playWord("play the next episode") == nil, "iPad: play and pause")
    expect(Pad.appToOpen("open YouTube on my iPad") == "YouTube" && Pad.appToOpen("On the iPad, open the Netflix app") == "Netflix" && Pad.appToOpen("open Safari and search for cafes") == nil && Pad.appToOpen("open the wifi settings in Settings") == nil && Pad.isClose("Close the iPad window.") && !Pad.isClose("close the tab on the iPad"), "iPad: open and close")
    expect(IPad.plain("P\u{feff}a\u{200b}y") == "Pay" && IPad.risky("P\u{feff}ay") == false && IPad.risky(IPad.plain("P\u{feff}ay now")) && IPad.risky("Get") && IPad.risky("$4.99") && !IPad.risky("Widgets"), "iPad: buttons to ask about")
    expect(Remote.aim("open YouTube", "ipad") == "on the iPad, open YouTube" && Remote.aim("open Notes", "mac") == "on my Mac, open Notes" && Remote.aim("close the iPad", "mac") == "close the iPad" && !Remote.same("a", "b") && Remote.same("ab", "ab"), "remote: where to send it")
    let old = Recall.compose([Recall.Turn(at: Date(), user: "fix the script", did: ["Open Terminal"], said: "Fixed.", code: "[folder ~/x] done", end: "done")], fresh: true)
    expect(old.contains("fix the script") && old.contains("Coding hand's answer") && old.contains("not a new instruction") && Recall.compose((0..<300).map { _ in Recall.Turn(at: Date(), user: String(repeating: "a", count: 400), did: [], said: String(repeating: "b", count: 400), code: nil, end: "done") }, fresh: true).count < 7000, "recall: earlier conversation, within its size")
    expect(Real.rescue("<p>plain steps</p>") == nil && Real.rescue("<div style='position:absolute'>your desktop</div>")?.contains("velo:desktop") == true, "examples: mock-up becomes the real desktop")
    expect(Brain.explain("API Error: Opus 5.5's safeguards flagged this session (https://www.anthropic.com/legal/aup)").contains("new conversation") && Brain.explain("You've hit your 5-hour limit · resets 12:50am (Asia/Seoul)").contains("12:50am") && Brain.explain("Please run /login · API Error: 401").contains("claude auth login") && !Brain.explain("").contains("auth login"), "errors: says the actual reason")
    expect(Resume.prompt(Resume.Work(text: "Make a note", at: Date(), steps: ["Open Notes"], why: "stopped")).contains("Open Notes"), "resume: continuation prompt")
    expect(Race.extract("```html\n<!DOCTYPE html><html><body><p>A</p><script>let a = ", final: false) == "<!DOCTYPE html><html><body><p>A</p>" && Race.extract("x <!DOCTYPE html><html></html> end", final: true) == "<!DOCTYPE html><html></html>", "race: extract HTML while generating")
    let mon = Date(timeIntervalSince1970: 1_798_446_000)      // a fixed day for the test
    let sat = { () -> String in let c = Calendar.current, f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f.string(from: c.date(byAdding: .day, value: (7 - c.component(.weekday, from: mon) + 7) % 7, to: mon)!) }()
    expect(Pact.parse("Ask Ben's Velo if he's free on Saturday evening.", friends: ["Ann", "Ben"], now: mon) == .ask("Ben", day: sat, part: "evening") && Pact.parse("ask Benjamin if he's free tomorrow", friends: ["Ben"], now: mon) == .none && Pact.parse("open Pact", friends: []) == .show && Pact.parse("disconnect everyone", friends: []) == .cut && Pact.parse("ask Ben if he is free", friends: ["Ben"]) == .badDay("Ben") && Pact.parse("open Safari", friends: ["Ben"]) == .none, "Pact: the owner's words")
    // English commands
    expect(Agent.saysYes("yes") && Agent.saysYes("ok go ahead") && !Agent.saysYes("look at this") && !Agent.saysYes("don't do it") && Agent.saysNo("no") && !Agent.saysNo("i know"), "English: yes / no as whole words")
    let ret: [String: Any] = ["type": "key", "keys": "return"], cmdRet: [String: Any] = ["type": "key", "keys": "cmd+return"]
    expect(Guard.sends(ret, app: "com.apple.MobileSMS", title: "") && Guard.sends(ret, app: "com.google.Chrome", title: "general | Acme | Slack") && Guard.sends(cmdRet, app: "com.google.Chrome", title: "Inbox (3) - Gmail")
           && Guard.sends(["type": "type", "text": "hi\n"], app: "com.hnc.Discord", title: "") && Guard.sends(["type": "key", "keys": "cmd+shift+d"], app: "com.apple.mail", title: ""), "Return that sends a message needs confirmation")
    expect(Guard.sends(["type": "key", "keys": "⌘+return"], app: "com.google.Chrome", title: "Gmail") && Guard.sends(["type": "key", "keys": "⇧+⌘+d"], app: "com.apple.mail", title: "") && !Guard.sends(["type": "key", "keys": "⇧+return"], app: "com.apple.MobileSMS", title: "")
           && Guard.check(["type": "key", "keys": "⌘+delete"], point: nil, approved: false) != .allow && !Guard.sends(ret, app: "com.apple.Terminal", title: "slack-bot"), "keys written as symbols are checked too")
    expect(!Routes.learnable(["type": "key", "keys": "return", "_asked": true]) && Routes.learnable(["type": "key", "keys": "return"]), "an action that was asked about is not learned")
    expect(!Guard.sends(ret, app: "com.apple.Safari", title: "Apple") && !Guard.sends(ret, app: "com.apple.mail", title: "") && !Guard.sends(["type": "key", "keys": "shift+return"], app: "com.apple.MobileSMS", title: "")
           && !Guard.sends(["type": "type", "text": "hi"], app: "com.apple.MobileSMS", title: "") && !Guard.sends(["type": "key", "keys": "cmd+a"], app: "com.apple.MobileSMS", title: ""), "ordinary Return, new lines and other keys do not ask")
    expect((Agent.blankPicture?.count ?? 0) > 500 && NSBitmapImageRep(data: Agent.blankPicture ?? Data())?.pixelsWide == 1280, "the warm-up picture is an empty one, not the screen")
    expect(["yes", "yes, go ahead", "Yes please.", "do it", "yes send it", "go ahead", "yes, go ahead and send it", "yes, delete it", "yes, thank you"].allSatisfy(Agent.saysClearYes), "a clear yes approves")
    expect(["okay, I'll call you back", "ok", "sure", "sure, see you at six", "yes I told him that", "is it ok?", "yes?", "did you say yes", "oh yes the blue one", "don't do it", "go ahead of me", "you do it", "do you do it", "you go ahead", "what do you think, should I do it"].allSatisfy { !Agent.saysClearYes($0) }, "talk in the room does not approve a send, payment or deletion")
    expect(Quick.match("open Safari") != nil && Quick.match("open it") == nil && Quick.match("open Safari and go to apple.com") == nil, "English: quick route, open app")
    expect((Quick.match("search cute cats on YouTube")?.actions.first?["url"] as? String) == "https://www.youtube.com/results?search_query=cute%20cats" && Quick.match("google it") == nil, "English: quick route, search")
    expect(Quick.match("volume up") != nil && Quick.match("mute") != nil && Quick.match("turn it up") == nil, "English: quick route, volume")
    if let (t, c) = Promises.parse("From now on, when I say good morning, open my mail") { expect(t == "good morning" && c == "open my mail", "English: shortcut phrase \(t) -> \(c)") } else { expect(false, "English: shortcut phrase") }
    expect(Promises.parse("from now on I'll use Chrome") == nil, "English: not a shortcut phrase")
    expect(Coder.looksLikeCode("write a python script that renames files") && !Coder.looksLikeCode("write an email to my boss"), "English: coding request")
    expect(Crew.parseAssign("in the background, organize my Downloads folder by date") == "organize my Downloads folder by date" && Crew.parseAssign("have the crew sort my receipts") == "sort my receipts" && Crew.parseAssign("what's running in the background") == nil, "English: Crew assign")
    do {
        let f = ISO8601DateFormatter(), now = Date(), old = f.string(from: now.addingTimeInterval(-8 * 86400)), new = f.string(from: now.addingTimeInterval(-3600))
        expect(LogFile.recent("[\(old)] heard a\nsecond line\n[\(new)] heard b\nmore\n", now: now) == "[\(new)] heard b\nmore\n", "log: lines older than a week are dropped")
    }
    expect(["네", "응", "네, 진행해 줘", "그래 시작해", "はい", "Ja", "sí", "oui"].allSatisfy(Agent.saysYes) && ["어", "응 어제 갔어", "네?", "네 아니요", "하지 마", "네 그건 어제 보냈어요", "si no quiero"].allSatisfy { !Agent.saysYes($0) }, "other languages: short yes and no")
    expect(["진행해", "네 보내 줘", "adelante"].allSatisfy(Agent.saysClearYes) && ["네", "응", "はい", "ja", "보내지 마", "네 안 돼"].allSatisfy { !Agent.saysClearYes($0) } && Agent.saysNo("아니") && Agent.saysNo("nein") && !Agent.saysNo("know"), "other languages: a chatty yes does not send, pay or delete")
    expect(Agent.saysYes(Race.bare(Remote.aim("yes", "mac")).lowercased()) && Agent.saysNo(Race.bare(Remote.aim("no", "mac")).lowercased()) && Crew.parseAssign(Race.bare(Remote.aim("have the crew sort my receipts", "mac"))) == "sort my receipts", "English: answering the Crew from the phone")
    expect(Crew.parseSave("save it as the receipt sorter tool") == "receipt sorter" && Crew.parseSave("list tools") == nil, "English: save as tool")
    expect(Race.parseStart("race: a pomodoro timer") == "a pomodoro timer" && Race.parseStart("a to-do list app in three designs") == "a to-do list app" && Race.parseStart("race cars are fast") == nil, "English: Crew Race start")
    if let (n, more) = Race.parsePick("the second one, make the buttons bigger") { expect(n == 2 && more == "make the buttons bigger", "English: Crew Race pick \(n) / \(more)") } else { expect(false, "English: Crew Race pick") }
    expect(Race.parsePick("go with the third")?.0 == 3 && Race.parsePick("turn the volume down two notches") == nil && Race.parsePick("make the title bold") == nil && Race.parsePick("first, open Safari") == nil, "English: not a Crew Race pick")
    expect(Race.parsePick(Race.bare(Remote.aim("the second one", "mac")))?.0 == 2 && Race.parseRefine(Race.bare(Remote.aim("design: make the title bigger", "mac"))) == "make the title bigger" && Race.bare("the second one") == "the second one", "English: Crew Race pick from the iPhone")
    expect(Race.parseRefine("design: make the title bigger") == "make the title bigger" && Race.parseRefine("design a logo for me") == nil, "English: Crew Race refine")
    expect(Resume.asksResume("continue") && Resume.asksResume("pick up where you left off") && !Resume.asksResume("continue scrolling down") && Resume.asksForget("forget the unfinished work") && !Resume.asksForget("forget it"), "English: unfinished work")
    expect(Teach.parseStart("let me show you how to send an email") == "send an email" && Teach.parseStart("watch this video") == nil && Teach.isEnd("I'm done") && !Teach.isEnd("done with the dishes yet?"), "English: teach by showing")
    expect(Scout.same("Numbers how to make a pivot table", "How do I create a pivot table in Numbers") && !Scout.same("Numbers how to make a pivot table", "Keynote how to make a pivot table"), "English: recall a looked-up method")
    expect(abs(OverlayView.typeTime(String(repeating: "a", count: 80)) - 2.0) < 0.01 && abs(Overlay.readTime(String(repeating: "a", count: 100)) - 3.2) < 0.01, "English: bubble typing and reading time")
    expect(Journal.describe(["type": "click"], target: "Send") == "Click 'Send'", "English: journal line")
    expect(Crew.mark(2) == "②" && Crew.clock(75) == "1m 15s", "crew: marker and clock")
    exit(ok ? 0 : 1)
}
if let i = args.firstIndex(of: "--lookup"), i + 1 < args.count {       // Test: run lookup-and-learn on its own
    let t0 = Date()
    if let hit = Scout.recall(args[i + 1]) { print(String(format: "(from memory, %.2f s)", Date().timeIntervalSince(t0))); print(hit); exit(0) }
    let out = Scout.search(args[i + 1], cfg: Config.load()) { print("  " + $0) }
    print(String(format: "(searched for %.1f s)", Date().timeIntervalSince(t0))); print(out ?? "failed"); exit(out == nil ? 1 : 0)
}
if let i = args.firstIndex(of: "--voicefile"), i + 1 < args.count {
    DistributedNotificationCenter.default().postNotificationName(Notification.Name("app.velo.mac.voicefile"), object: args[i + 1], userInfo: nil, deliverImmediately: true)
    exit(0)
}
if args.contains("--listen") {
    DistributedNotificationCenter.default().postNotificationName(Notification.Name("app.velo.mac.listen"), object: nil, userInfo: nil, deliverImmediately: true)
    exit(0)
}
if let i = args.firstIndex(of: "--say"), i + 1 < args.count {
    DistributedNotificationCenter.default().postNotificationName(Notification.Name("app.velo.mac.say"), object: args[i + 1], userInfo: nil, deliverImmediately: true)
    exit(0)
}
if let i = args.firstIndex(of: "--hear"), i + 1 < args.count {      // development: play a sound file into the ears (needs VELO_DEBUG=1 on the running app)
    DistributedNotificationCenter.default().postNotificationName(Notification.Name("app.velo.mac.voicefile"), object: args[i + 1], userInfo: nil, deliverImmediately: true)
    exit(0)
}
if args.contains("--listen") { DistributedNotificationCenter.default().postNotificationName(Notification.Name("app.velo.mac.listen"), object: nil, userInfo: nil, deliverImmediately: true); exit(0) }
if let i = args.firstIndex(of: "--pad"), i + 1 < args.count {      // development: run on the paired iPad and print each step (everything that needs approval is declined)
    Pad.testing = true
    let agent = Agent(cfg: Config.load(), overlay: nil), qs = Array(args[(i + 1)...])
    let app = NSApplication.shared; app.setActivationPolicy(.accessory)
    agent.onConfirmNeeded = { q in print("Asked: \(q) → declined"); agent.answerConfirm(false) }
    DispatchQueue.global().async {
        for q in qs { print("\n▶ \(q)"); Journal.mute = true; if !agent.runPad(q) { print("(handed back to the Mac)") } }
        exit(0)
    }
    app.run()
}
if let i = args.firstIndex(of: "--ask"), i + 1 < args.count {
    let agent = Agent(cfg: Config.load(), overlay: nil)
    agent.dryRun = true
    agent.warmUp()                       // Measure with the brain pre-warmed, like the real app
    var qs = Array(args[(i + 1)...])
    if let k = qs.firstIndex(of: "--recall") { Agent.recallInTest = true; qs.remove(at: k) }
    if let k = qs.firstIndex(of: "--shot"), k + 1 < qs.count { Screen.testShot = qs[k + 1]; qs.removeSubrange(k...(k + 1)) }
    for q in qs {                        // Several instructions can be tested in one go
        print("\n▶ \(q)")
        Thread.sleep(forTimeInterval: 0.3)
        agent.submit(q)
        while agent.isBusy { Thread.sleep(forTimeInterval: 0.05) }
    }
    agent.brain.stop()
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
