import AppKit

/// The worker: takes one spoken request and repeats "look at the screen → ask the brain → guard check → act with the hands" until done
final class Agent {
    let cfg: Config
    let overlay: Overlay?
    let brain: Brain
    lazy var coder = Coder(cfg: cfg)
    private let queue = DispatchQueue(label: "velo.agent")
    private let lock = NSLock()
    private var busy = false
    private var stopFlag = false
    private var extra: [String] = []                 // extra instructions that arrived while working
    private var confirmWait: DispatchSemaphore?
    private var confirmAnswer = false
    private var turns = 0
    private var lastUse = Date.distantPast
    var dryRun = false
    var onConfirmNeeded: ((String) -> Void)?
    var onConfirmDone: (() -> Void)?
    var onNeedListen: (() -> Void)?                   // when diagram mode starts with the mic off, asks to turn it on
    private var hurry = false                         // after hearing "faster": skip the preview pause before clicking
    private lazy var basePace = Hands.pace            // normal hand speed (restored when the job ends)
    private var lastVolume = Date.distantPast
    private var prevSaid = "", restoreSaid = false    // on a turn that only restyled the text, show the previous text again

    static let yes = ["yes", "yeah", "yep", "yup", "sure", "ok", "okay", "go ahead", "go for it", "do it", "please do", "sounds good", "confirm", "proceed"]
    static let no = ["no", "nope", "nah", "cancel", "don't", "dont", "do not", "stop", "never mind", "nevermind"]
    static let stopWords = ["stop", "halt", "abort", "hold it"]

    /// Lowercased words of a sentence (letters, digits and apostrophes kept; everything else separates words)
    static func words(_ s: String) -> [String] {
        s.lowercased().replacingOccurrences(of: "’", with: "'").split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "'") }).map(String.init)
    }
    /// Keyword match: English (ASCII) keywords must appear as whole words or phrases ("no" does not match "know"); non-ASCII keywords match as substrings
    static func hears(_ keys: [String], _ s: String) -> Bool {
        let low = s.lowercased(), padded = " " + words(s).joined(separator: " ") + " "
        return keys.contains { key in key.unicodeScalars.allSatisfy({ $0.isASCII }) ? padded.contains(" \(key) ") : low.contains(key) }
    }
    /// True when the first real word (after "please", "can you", ...) is one of the given verbs
    static func leads(_ s: String, _ verbs: [String]) -> Bool {
        let skip: Set<String> = ["please", "ok", "okay", "now", "and", "then", "just", "can", "could", "would", "you", "let's", "lets", "go", "ahead"]
        return words(s).first(where: { !skip.contains($0) }).map { verbs.contains($0) } ?? false
    }
    // Short answers in other languages. The whole answer has to be made of these words, so a longer sentence never counts as a yes.
    // `clear` ones are plain orders ("go ahead", "send it"); the everyday "yes" of a chat is not enough to send, pay or delete.
    static let localYes: Set<String> = ["네", "넵", "예", "응", "그래", "좋아", "좋아요", "はい", "うん", "お願いします", "ja", "sí", "si", "vale", "oui", "d'accord", "sim", "是", "好", "好的"]
    static let localClear: Set<String> = ["진행해", "진행해줘", "진행해요", "시작해", "시작해줘", "보내", "보내줘", "해줘", "確認", "進めて", "送って", "adelante", "confirmo", "bestätigen", "mach", "weiter", "confirmer", "allez-y", "confirmar", "确认"]
    static let localFill: Set<String> = ["해", "줘", "주세요", "진행", "시작", "벨로", "velo", "bitte", "por", "favor", "s'il", "vous", "plaît"]
    static let localNo: Set<String> = ["아니", "아니요", "아니오", "아뇨", "취소", "취소해", "그만", "하지마", "안돼", "마", "いいえ", "だめ", "キャンセル", "やめて", "nein", "abbrechen", "nicht", "non", "annuler", "pas", "não", "nao", "cancelar", "不", "取消"]
    private static func localYes(_ s: String, clear: Bool) -> Bool {
        let w = words(s)
        guard !w.isEmpty, w.count <= 4, !s.contains("?"), !s.contains("？"), !saysNo(s), w.allSatisfy({ localYes.contains($0) || localClear.contains($0) || localFill.contains($0) }) else { return false }
        return w.contains(where: localClear.contains) || s.contains("진행 해") || s.contains("시작 해") || (!clear && w.contains(where: localYes.contains))
    }
    static func saysNo(_ s: String) -> Bool { hears(no, s) || words(s).contains(where: localNo.contains) }
    /// A yes is a short answer made of nothing but yes words: "yes, go ahead". "Okay, I'll call you back", said to someone in the room, is not one. "Don't do it" is a no.
    static func saysYes(_ s: String) -> Bool {
        let w = words(s.lowercased().replacingOccurrences(of: "thank you", with: "thanks"))       // "you do it" is not a yes, so "you" is not in the list
        let polite: Set<String> = ["please", "velo", "thanks", "that's", "fine", "it", "that", "this", "them", "now", "and", "the", "send", "pay", "buy", "delete", "post", "message", "email", "mail", "file", "files", "order"]
        let own = Set(yes.flatMap { $0.split(separator: " ").map(String.init) })
        if localYes(s, clear: false) { return true }
        return w.count <= 8 && !s.contains("?") && hears(yes, s) && !hears(no, s) && w.allSatisfy { own.contains($0) || polite.contains($0) }
    }
    /// Before sending, paying or deleting, a bare "ok" or "sure" is not enough: people say those to each other all day
    static func saysClearYes(_ s: String) -> Bool { localYes(s, clear: true) || saysYes(s) && hears(["yes", "go ahead", "go for it", "do it", "please do", "confirm", "proceed"], s) }
    static func saysStop(_ s: String) -> Bool { hears(stopWords, s) }

    // ── Interrupting while working: pace ("faster", "slow down") ──
    static func paceWord(_ low: String) -> Double? {
        var k = Routes.key(low)
        guard k.count <= 30 else { return nil }
        for w in ["please", "alittle", "abit", "much", "alot", "just"] { k = k.replacingOccurrences(of: w, with: "") }
        if ["faster", "gofaster", "hurryup", "hurry", "speedup", "speeditup", "quicker", "morequickly", "doitfaster"].contains(k) { return 0.5 }
        if ["slower", "goslower", "slowdown", "slowitdown", "moreslowly", "notsofast", "takeyourtime"].contains(k) { return 2.0 }
        return nil
    }
    private func setPace(_ f: Double) {
        _ = basePace
        Hands.pace = min(3, max(0.12, Hands.pace * f)); hurry = f < 1
        overlay?.doing(f < 1 ? "Speeding up" : "Slowing down"); log("pace → \(Hands.pace)")
    }

    // ── Restyling Velo's on-screen text by voice: "bigger", "make it red", "clear it" ──
    static let colorWords: [(String, [String])] = [
        ("red", ["red"]), ("blue", ["blue"]), ("green", ["green"]),
        ("yellow", ["yellow"]), ("black", ["black"]), ("white", ["white"]),
        ("purple", ["purple"]), ("pink", ["pink"]), ("gray", ["gray", "grey"]), ("orange", ["orange"])]
    /// If the words ask to restyle the text, returns what to change. If other words are mixed in (window, volume, button...) returns nil and the brain handles it.
    static func styleCommand(_ text: String) -> (grow: CGFloat?, color: String?, reset: Bool, clear: Bool, explicit: Bool)? {
        var k = Routes.key(text.lowercased())
        guard k.count <= 45 else { return nil }
        var grow: CGFloat?, color: String?, reset = false, clear = false
        let explicit = ["bubble", "text", "font", "letters", "caption"].contains { k.contains($0) }
        func take(_ words: [String]) -> Bool { var hit = false; for w in words where k.contains(w) { k = k.replacingOccurrences(of: w, with: ""); hit = true }; return hit }
        let much = take(["much", "alot", "way", "really", "very"])
        if take(["backtonormal", "backtodefault", "reset", "default"]) { reset = true }
        if take(["getridof", "dismiss", "clear", "hide"]) { clear = true }
        else if take(["erase", "delete", "remove"]) { clear = true; if !(explicit || ["marks", "markers", "list", "picture", "diagram", "drawing"].contains { k.contains($0) }) { return nil } }   // a bare "erase it" may mean something else
        if take(["bigger", "larger", "enlarge", "big", "large"]) { grow = much ? 1.6 : 1.25 } else if take(["smaller", "shrink", "tinier", "small"]) { grow = much ? 0.62 : 0.8 }
        for (name, ws) in colorWords where color == nil { if take(ws) { color = name } }
        guard grow != nil || color != nil || reset || clear else { return nil }
        var fill = ["bubble", "text", "fontsize", "font", "letters", "caption", "colour", "color", "size", "please", "alittle", "abit", "more", "make", "turn", "change", "set", "and", "them", "that", "this", "the", "it", "to", "in", "a"]
        if clear { fill = ["checklist", "markers", "marks", "list", "picture", "image", "diagram", "drawing", "screen", "everything", "reference", "example", "todos", "todo", "all"] + fill }
        for w in fill { k = k.replacingOccurrences(of: w, with: "") }
        return k.isEmpty ? (grow, color, reset, clear, explicit) : nil
    }

    // ── Live diagram ──
    static let sketchNouns = ["diagram", "flowchart", "mindmap", "orgchart"]
    /// Whether the words ask Velo to draw a diagram (drawing in another app is left to the brain)
    static func sketchStart(_ low: String) -> Bool {
        let k = Routes.key(low)
        guard sketchNouns.contains(where: { k.contains($0) }) else { return false }
        if ["excalidraw", "keynote", "powerpoint", "figma", "drawio", "freeform", "intheapp", "inanapp", "inapp", "file", "website", "site", "open"].contains(where: { k.contains($0) }) { return false }
        return ["draw", "sketch", "make", "create", "build", "start", "turnon", "organize", "layout", "mapout"].contains { k.contains($0) }
    }
    func startSketch(_ first: String?) {
        let f = (first ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        overlay?.clearMarks()
        Sketch.shared.start(cfg: cfg, warm: f.isEmpty)
        DispatchQueue.main.async { self.onNeedListen?() }
        overlay?.say("I'll draw a diagram as you talk. Say \"end diagram\" when you're done.", for: 5)
        log("sketch start  \(f)")
        if !f.isEmpty { Sketch.shared.feed(f) }
    }
    func endSketch(close: Bool = false) {
        guard Sketch.active else { return }
        if close { Sketch.shared.close() } else { Sketch.shared.end() }
        overlay?.say(close ? "Diagram closed." : "Diagram finished. To keep it, say \"save the diagram\".", for: 6)
    }
    private func saveSketch() {
        if let p = Sketch.shared.save(to: cfg.codeDir) { overlay?.say("Diagram saved: \((p as NSString).abbreviatingWithTildeInPath)", for: 8); log("sketch saved \(p)") }
        else { overlay?.say("There's no diagram to save.", for: 4) }
    }
    func toggleSketch() { if Sketch.active { endSketch() } else if !isBusy { startSketch(nil) } }

    init(cfg: Config, overlay: Overlay?) { self.cfg = cfg; self.overlay = overlay; brain = Brain(cfg: cfg); Crew.shared.setup(cfg: cfg, overlay: overlay); Race.shared.setup(cfg: cfg, overlay: overlay) }

    var isBusy: Bool { lock.lock(); defer { lock.unlock() }; return busy }
    var awaitingConfirm: Bool { lock.lock(); defer { lock.unlock() }; return confirmWait != nil }

    /// Start the brain ahead of time and call it once (so the first request isn't slow)
    func warmUp() { queue.async { self.warm() } }
    private func warm() {
        guard brain.isRunning || brain.start() else { return }
        // The first turn with an image is unusually slow, so send one: an empty gray picture, never the user's screen, because nothing was asked yet
        _ = brain.ask(text: "[Ready] There is no request yet. Output only {\"ignore\":true}.", jpeg: Agent.blankPicture, timeout: 40)
        lastUse = Date()
        // Warm up the coder in the default folder as well
        let d = (cfg.codeDir as NSString).expandingTildeInPath
        try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        if !dryRun, let safe = Coder.safeDir(d) { coder.warm(in: safe) }
    }
    static let blankPicture: Data? = {
        let b = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1280, pixelsHigh: 720, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        if let b = b, let p = b.bitmapData { memset(p, 0x80, b.bytesPerRow * b.pixelsHigh) }
        return b?.representation(using: .jpeg, properties: [.compressionFactor: 0.5])
    }()
    /// Send the screen ahead while the user is still speaking. When they finish, only the text needs to go, so the first reaction is faster.
    private var pre: (shot: Shot, outline: String, at: Date)?
    private var preBusy = false
    func prewarm() {
        // With voice lock or a wake word, nobody knows yet whether these words are meant for Velo, so the screen stays here
        guard cfg.prewarm, !VoiceLock.shared.active, cfg.wakeWord.isEmpty else { return }
        lock.lock(); let skip = busy || preBusy || (pre.map { Date().timeIntervalSince($0.at) < 4 } ?? false); if !skip { preBusy = true }; lock.unlock()
        if skip { return }
        DispatchQueue.global(qos: .userInitiated).async {
            defer { self.lock.lock(); self.preBusy = false; self.lock.unlock() }
            guard self.brain.isRunning, let shot = Screen.capture(cfg: self.cfg) else { return }
            let outline = Hands.outline(scale: shot.scale)
            var ctx = "[Preview] The user is speaking. This is the screen right now. The request will arrive as text shortly. For now output only {\"ignore\":true}.\nFront app: \(Screen.frontApp)\nImage size: \(Int(shot.size.width))x\(Int(shot.size.height))"
            if !shot.redacted.isEmpty { ctx += "\nRedacted windows (blacked out, do not touch): \(shot.redacted.joined(separator: ", "))" }
            if !outline.isEmpty { ctx += "\nScreen element labels (id kind 'name' @image coordinates):\n" + outline }
            let t0 = Date()
            guard self.brain.ask(text: ctx, jpeg: shot.jpeg, timeout: 20) != nil else { return }
            self.lock.lock(); self.pre = (shot, outline, Date()); self.lock.unlock()
            log("prewarm \(String(format: "%.1f", Date().timeIntervalSince(t0)))s")
        }
    }

    /// Swap in a fresh brain while idle. Swapping when a request arrives would cost 4-6 seconds. (called every 30 seconds)
    func tick() {
        guard !isBusy, turns > 0, Date().timeIntervalSince(lastUse) > 240 else { return }
        queue.async {
            guard self.turns > 0, Date().timeIntervalSince(self.lastUse) > 240 else { return }
            self.brain.stop(); self.turns = 0; self.warm()
        }
    }

    /// Where the user's words come in (spoken or typed)
    func submit(_ raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let low = text.lowercased()
        if awaitingConfirm {
            if Agent.saysNo(low) { answerConfirm(false) }
            else if Agent.saysClearYes(low) { answerConfirm(true) }
            else { overlay?.waiting("Say \"yes, go ahead\" or \"no\".") }
            return
        }
        if VoiceLock.shared.handle(text) { return }
        if !dryRun, !Sketch.active, !Teach.active, Pact.shared.handle(text, say: { self.overlay?.say($0, for: 6) }) { return }      // "open Pact", "ask Ben if he's free on Saturday"
        // iPad mode: words meant for the iPad go straight there
        if Pad.isClose(text) { if isBusy, padBusy { stop() }; Pad.close(); overlay?.say("Closed the \(IPad.kind) window.", for: 4); return }
        if isBusy ? padBusy : (cfg.wakeWord.isEmpty && !Sketch.active && !Teach.active && Pad.takes(text)) {
            if isBusy, text.count <= 20, Agent.saysStop(low) { stop("Stopped."); return }
            enqueue(text); return
        }
        // "show it", "open the app", "run it" right after coding: the page the coder just built opens in a Velo window
        if text.count <= 32, Date().timeIntervalSince(coder.lastUse) < 900, let d = coder.currentDir,
           ["show it", "open it", "run it", "show me", "open the app", "show the app", "run the app", "launch it", "try it"].contains(where: { low.contains($0) }),
           let page = Preview.newestPage(in: d) { Preview.presentApp(page: page); log("app preview  \(page)"); return }
        // Live diagram mode: everything heard goes to the diagram window (only "end diagram", "save it", "start over" are handled here)
        if Sketch.active {
            let k = Routes.key(low)
            let bare = ["done", "stop", "end", "finish", "finished", "enough", "thatsall", "thatsit", "imdone", "weredone", "alldone", "stopit", "endit", "stopdrawing"].contains(k)
            let noun = Agent.sketchNouns.contains(where: { k.contains($0) })
            let shut = Agent.leads(low, ["close", "dismiss", "hide"])
            let namedEn = text.count <= 40 && noun && (shut || Agent.leads(low, ["end", "stop", "finish", "quit", "exit"]) || ["done", "finished", "off", "over"].contains(Agent.words(low).last ?? "") || k.contains("donewith"))
            if bare || namedEn { endSketch(close: namedEn && shut); return }
            if text.count <= 40 && Agent.leads(low, ["save", "export"]) { saveSketch(); return }
            if text.count <= 35 && ["startover", "fromscratch", "startfresh", "clearall", "eraseall", "clearitall", "cleareverything", "eraseeverything"].contains(where: { k.contains($0) }) { Sketch.shared.reset(); return }
            Sketch.shared.feed(text); return
        }
        // Crew: "in the background, do ...", "save it as the X tool", "run X" (accepted even while Velo is doing something else)
        if Race.shared.handle(text) { return }
        if Crew.shared.handle(text) { return }
        // Restyle Velo's on-screen text by voice (right away, without asking the brain)
        if let st = Agent.styleCommand(text), let ov = overlay {
            if st.clear {
                if ov.hasAnything || Show.isVisible || Preview.isVisible || Ref.isVisible || Sketch.shared.showing || Crew.shared.hasCards || Race.shared.showing {
                    ov.clearAll(); Show.close(); Preview.close(); Ref.close(); Sketch.shared.close(); Crew.shared.clearDone(); Race.shared.close(); log("cleared  \(text)"); return
                }
            } else if ov.hasBubble, st.explicit || Date().timeIntervalSince(lastVolume) > 30 {       // right after a volume change, "bigger" may be about the sound
                ov.style(grow: st.grow, color: st.color, reset: st.reset); log("text style  \(text)"); return
            }
        }
        let lk = Routes.key(low)
        if !isBusy, Agent.sketchStart(low) { startSketch(text); return }
        if !isBusy, Sketch.shared.showing, text.count <= 40 && Agent.sketchNouns.contains(where: { lk.contains($0) }) && Agent.leads(low, ["save", "export"]) { saveSketch(); return }
        if !isBusy, ["whatdidyoudo", "whatdidyoujustdo", "whathaveyoudone", "whatyoudid", "whatyoujustdid"].contains(where: { lk.contains($0) }) {
            overlay?.clearMarks()
            overlay?.say(Journal.last.isEmpty ? "I haven't done anything just now." : "What I just did:\n" + Journal.last.enumerated().map { "\($0 + 1). \($1)" }.joined(separator: "\n"))
            return
        }
        if !isBusy, text.count <= 50 && lk.contains("route") && Agent.hears(["forget", "clear", "erase", "wipe", "reset"], low) {
            let n = Routes.count; Routes.forgetAll(); overlay?.say("Forgot \(n) saved route\(n == 1 ? "" : "s")."); return
        }
        let stopAsk = Agent.saysStop(low) && text.count <= 20     // short commands only
        if isBusy, stopAsk { stop("Stopped."); return }
        if !isBusy, stopAsk { let w = stopWatch(); overlay?.clearMarks(); overlay?.say(w ? "Stopped watching." : "Stopped."); return }   // "stop" while idle doesn't go to the brain
        if !cfg.wakeWord.isEmpty {
            guard let r = text.range(of: cfg.wakeWord, options: .caseInsensitive) else { return }
            text = String(text[r.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))
            guard !text.isEmpty else { return }
        }
        // Shortcut phrase: "from now on, when I say X, do Y" → hearing X counts as asking for Y
        if !isBusy, let (trig, cmd) = Promises.parse(text) {
            Promises.add(trig, cmd); overlay?.say("Got it. From now on, when you say «\(trig)», I'll run «\(cmd)»."); return
        }
        if !isBusy, text.count <= 50 && lk.contains("shortcutphrase") && Agent.hears(["forget", "clear", "erase", "delete", "wipe", "reset"], low) {
            Promises.clear(); overlay?.say("Cleared all shortcut phrases."); return
        }
        // Choosing the brain model: "switch the model to Fable", "brain to Opus", "what model is this"
        if !isBusy, Agent.hears(["model", "brain"], low) {
            if let m = Config.models.first(where: { $0.words.contains { low.contains($0) } }) { setModel(m.id); return }
            if text.count <= 60 && Agent.hears(["what", "what's", "whats", "which", "list", "current"], low) {
                overlay?.say("The current brain is \(Config.modelName(brain.model)). Available brains: " + Config.models.map { $0.name }.joined(separator: ", ") + "."); return
            }
        }
        // Watch and learn (teach a task by showing it)
        if Teach.active, Teach.isEnd(text) { overlay?.say(Teach.finish()); overlay?.status("Listening", .systemGreen); return }
        if !isBusy, !Teach.active, let n = Teach.parseStart(text) {
            if n.isEmpty { overlay?.say("Tell me what you're going to show me, with a name. (e.g. \"let me show you how to send an email\")"); return }
            Teach.start(n); overlay?.status("Watching and learning 👀", .systemPurple)
            overlay?.say("I'll watch and learn: «\(n)». Show me how, then say \"all done\". (Typed text is not recorded)"); return
        }
        // Unfinished work: "pick up where you left off" → continue with what remains, "forget the unfinished work" → drop it
        if !isBusy, Resume.asksForget(text) { Resume.clear(); overlay?.say("Forgot the unfinished work.", for: 4); return }
        if !isBusy, ["newconversation", "startanewconversation", "startnewconversation"].contains(Routes.key(low)) { Recall.fresh(); Resume.clear(); brain.stop(); turns = 0; warmUp(); overlay?.say("Started a new conversation. I still remember the tools I made.", for: 5); return }
        if !isBusy, text.count <= 40, ["forgetthisconversation", "forgetourconversation", "forgettheconversation", "clearconversation", "clearourconversation", "cleartheconversation"].contains(where: { Routes.key(low).contains($0) }) { Recall.clear(); brain.stop(); turns = 0; warmUp(); overlay?.say("Cleared the conversation memory.", for: 4); return }
        if !isBusy, Resume.asksResume(text) {
            let cw = Resume.crew
            if let w = Resume.pending { log("resume  \(w.text)"); resumeText = w.text; resumeKeep = w.steps; text = Resume.prompt(w) }
            else if !cw.isEmpty { Resume.crew = []; Crew.shared.assign(cw.map { $0.task }.joined(separator: " and ")); return }
            else if Recall.turns.isEmpty { overlay?.say("There's nothing to continue.", for: 4); return }     // no unfinished job, but the brain can continue from the earlier conversation
        }
        if let cmd = Promises.match(text) { log("promise \(text) → \(cmd)"); text = cmd }
        enqueue(text)
    }

    private func enqueue(_ text: String) {
        let low = text.lowercased()
        lock.lock()
        if busy {
            // Words that arrive while working: pace changes apply on the spot; anything else cuts the current step and is taken into the next one
            lock.unlock()
            if let f = Agent.paceWord(low) { setPace(f); return }
            lock.lock(); let still = busy; if still { extra.append(text) }; lock.unlock()
            if still { overlay?.doing("Heard: " + String(text.prefix(32))); log("interrupt  \(text)"); return }
            lock.lock()
        }
        busy = true; stopFlag = false; lock.unlock()
        queue.async {
            var t = text
            while true {
                self.finishedOK = false
                Resume.begin(self.resumeText ?? t, keep: self.resumeKeep); self.resumeText = nil; self.resumeKeep = []
                self.finalSay = ""; self.codeSaid = nil; self.asked = false; self.padRan = false
                self.run(t)
                if !self.dryRun, !self.wasIgnored { Recall.add(t, did: Journal.last, said: self.finalSay, code: self.codeSaid, end: self.stopped ? "stopped midway" : self.finishedOK || !self.asked ? "done" : "not finished", known: self.asked && !self.padRan) }
                self.wasIgnored = false
                Resume.end(finished: self.finishedOK, why: self.stopped ? "stopped at your request" : "could not finish")
                // If more words arrived while finishing, don't drop them: carry on with them
                self.lock.lock()
                if self.extra.isEmpty || self.stopFlag { self.busy = false; self.extra = []; self.lock.unlock(); break }
                t = self.extra.joined(separator: " "); self.extra = []; self.lock.unlock()
                log("continue  \(t)")
            }
            Hands.pace = self.basePace; self.hurry = false
        }
    }

    /// Switch the brain model and write it to the config
    func setModel(_ id: String) {
        if isBusy { overlay?.say("I can't switch brains while working."); return }
        brain.use(model: id); Config.saveModel(id); log("brain switched → \(id)")
        overlay?.say("Switched the brain to \(Config.modelName(id))."); warm()
    }
    var modelID: String { brain.model }

    func stop(_ why: String = "Stopped.") {
        lock.lock(); let was = busy; stopFlag = true; lock.unlock()
        if Sketch.active { endSketch() }
        stopWatch()
        if was { coder.stop() }
        answerConfirm(false)
        if was { overlay?.say(why); overlay?.status("Stopped", .systemRed) }
    }

    /// The user used the mouse or keyboard while Velo was working. The job is not dropped: the hands pause, and once the user lets go Velo looks at the screen again and continues.
    func userTookOver() { if isBusy, !awaitingConfirm, Date().timeIntervalSince(guideAt) > 20 { lock.lock(); userAt = Date(); lock.unlock() } }
    private var userAt = Date.distantPast
    private var userIdle: TimeInterval { lock.lock(); defer { lock.unlock() }; return Date().timeIntervalSince(userAt) }
    /// If the user is at the controls, wait until they let go. Returns true if it waited (the screen may have changed).
    private func yieldToUser() -> Bool {
        guard userIdle < 0.9 else { return false }
        overlay?.status("Stepping aside", .systemGray)
        let t0 = Date()
        while userIdle < 0.9, !stopped, Date().timeIntervalSince(t0) < 120 { Thread.sleep(forTimeInterval: 0.05) }
        log(String(format: "yield %.1fs", Date().timeIntervalSince(t0)))
        return true
    }
    /// During guide mode (the user is the one clicking) the user's mouse is not treated as taking over
    private var guideAt = Date.distantPast
    private lazy var padBrain = Brain(cfg: cfg, prompt: Pad.prompt)
    private var padTurns = 0, padRan = false          // padRan: the iPad brain did this job
    private var padFlag = false
    private var padBusy: Bool { lock.lock(); defer { lock.unlock() }; return padFlag }
    private var finalSay = "", codeSaid: String?, asked = false, wasIgnored = false     // what goes into the conversation memory
    private var toldGen = -1             // the brain that has been given the earlier conversation
    private var finishedOK = false       // whether this job ran to the end (used for unfinished-work memory)
    private var resumeText: String?, resumeKeep: [String] = []     // original request and steps already done, for a resumed job
    private var yielded = false          // whether Velo stepped aside for the user during this step

    func answerConfirm(_ ok: Bool) {
        lock.lock(); let w = confirmWait; confirmWait = nil; confirmAnswer = ok; lock.unlock()
        w?.signal()
    }

    /// `here`: the answer is about the window in front now, so it no longer counts if another one is there when the answer comes
    private var movedAway = false
    private func confirm(_ q: String, here: Bool = true) -> Bool {
        movedAway = false
        if dryRun { print("Confirmation request: \(q)"); return false }
        let sem = DispatchSemaphore(value: 0), place = here ? Guard.place : ""
        lock.lock(); confirmWait = sem; confirmAnswer = false; lock.unlock()
        overlay?.ask(q); overlay?.status("Confirm", .systemOrange); overlay?.waiting("Sure, I'll wait.")
        DispatchQueue.main.async { self.onConfirmNeeded?(q) }
        let timedOut = sem.wait(timeout: .now() + 60) == .timedOut
        lock.lock(); confirmWait = nil; let ok = confirmAnswer && !timedOut; lock.unlock()
        overlay?.ask("")
        // Go on only after the question field is closed, or the next key would land in it
        let closed = DispatchSemaphore(value: 0)
        DispatchQueue.main.async { self.onConfirmDone?(); closed.signal() }
        _ = closed.wait(timeout: .now() + 2)
        guard ok, here else { return ok }
        for _ in 0..<15 { Thread.sleep(forTimeInterval: 0.1); if Guard.place == place { return true } }
        movedAway = true; log("confirm: another window is in front, so nothing was done")
        overlay?.say("Another window came to the front while I waited, so I did nothing.")
        return false
    }

    private var stopped: Bool { lock.lock(); defer { lock.unlock() }; return stopFlag }
    private var hasExtra: Bool { lock.lock(); defer { lock.unlock() }; return !extra.isEmpty }
    private func takeExtra() -> [String] { lock.lock(); defer { lock.unlock() }; let e = extra; extra = []; return e }

    private static let blank = Shot(jpeg: Data(), scale: 1, size: .zero, redacted: [])
    private static let touching: Set<String> = ["click", "type", "key", "drag"]          // actions that are previewed before they run
    private static let drawing: Set<String> = ["show", "point", "arrow", "highlight", "underline", "label", "note", "warn", "clear", "wait", "waitclick", "guide", "look", "watch", "todo", "check", "style", "ref", "sketch"]

    static var recallInTest = false      // use the conversation memory in test mode too (--recall)
    private func run(_ text: String) {
        let began = Date()
        func took() -> String { String(format: "%.1fs", Date().timeIntervalSince(began)) }
        Journal.begin(text)
        prevSaid = overlay?.currentSaid ?? ""; restoreSaid = false; lookups = 0; found = nil
        overlay?.clearMarks(); overlay?.say(""); overlay?.todo([])
        if !dryRun, Pad.takes(text), runPad(text) { return }
        // 0) Instant route: words with only one possible meaning are done on the spot without asking
        if cfg.quick, let q = Quick.match(text) {
            overlay?.status("Instant ⚡", .systemYellow)
            var fail: String?
            for a in q.actions { var rec = a; if let why = execute(a, shot: Agent.blank, approved: false, record: &rec) { fail = why; break } }
            if dryRun { print("Instant route (\(took())): \(q.say)") }
            overlay?.say(fail ?? q.say); overlay?.status("Listening", .systemGreen)
            log("quick \(took())  \(text)")
            return
        }
        // 0-1) Obvious coding work goes straight to the coder without the look-and-think step (continues in the folder just used, if any)
        if cfg.quick, !dryRun, Coder.looksLikeCode(text) || coder.isFollowUp(text) {
            var a: [String: Any] = ["type": "code", "task": text]
            if let d = coder.currentDir, Date().timeIntervalSince(coder.lastUse) < 300 { a["dir"] = d }
            var rec = a
            if let why = execute(a, shot: Agent.blank, approved: false, record: &rec) { overlay?.say(why) }
            overlay?.status("Listening", .systemGreen); log("code-direct \(took())  \(text)")
            return
        }
        // 1) A known route is taken right away without thinking
        if cfg.learnRoutes, !dryRun, let route = Routes.find(text) {
            overlay?.status("Known route ⚡", .systemYellow)
            if replay(route) { overlay?.say("Done using a saved route. (\(route.count) step\(route.count == 1 ? "" : "s"))"); overlay?.status("Listening", .systemGreen); log("route \(took())  \(text)"); return }
            Routes.forget(text)
            overlay?.say("The screen looks different from last time, so I'm thinking it through again.")
        }
        // Restart the brain when the conversation gets long (so old screenshots don't pile up). Swaps while idle are done ahead by tick.
        if turns > 30 { brain.stop(); turns = 0 }
        let nowF = DateFormatter(); nowF.locale = Locale(identifier: "en_US"); nowF.dateFormat = "EEEE, MMMM d, yyyy h:mm a"
        if !brain.isRunning { _ = brain.start() }
        let memo = dryRun && !Agent.recallInTest ? "" : Recall.brief(fresh: brain.generation != toldGen)
        if !memo.isEmpty { log("recall \(brain.generation != toldGen ? "all" : "missed") \(memo.count) chars") }
        toldGen = brain.generation; asked = true
        var message = memo + "[Now] \(nowF.string(from: Date()))\nUser said: «\(text)»"
        var approved = false
        var done: [[String: Any]] = []     // actions actually performed (candidates to remember)
        var clean = true                   // whether it finished without blocks, confirmations or extra instructions
        // Guide mode: even if the user quits before clicking to the end, remember the route up to where it pointed (next time it points right away)
        var learned = false
        defer {
            if !learned, cfg.learnRoutes, !dryRun, clean, done.contains(where: { ($0["type"] as? String) == "guide" }), done.allSatisfy(Routes.learnable) {
                Routes.learn(text, steps: done); log("learned guide \(done.count) steps")
            }
        }
        for step in 1...max(1, cfg.maxSteps) {
            if stopped { return }
            if ProcessInfo.processInfo.environment["VELO_DEBUG"] == "1" { log("step \(step) start") }
            overlay?.status("Looking at the screen", .systemTeal); overlay?.doing("Looking at the screen"); overlay?.waiting("")
            // If a screen was sent ahead while the user spoke (within 8 seconds), don't capture and send again
            lock.lock(); let ready = (step == 1) ? pre : nil; pre = nil; lock.unlock()
            let usePre = ready.map { Date().timeIntervalSince($0.at) < 8 } ?? false
            guard let shot = usePre ? ready!.shot : Screen.capture(cfg: cfg) else { overlay?.say("I couldn't capture the screen. Please check the Screen Recording permission."); overlay?.status("Error", .systemRed); return }
            if cfg.keepShots, !dryRun { Journal.shot(shot.jpeg, step: step) }
            var ctx = "\nFront app: \(Screen.frontApp)\nImage size: \(Int(shot.size.width))x\(Int(shot.size.height))"
            if !shot.redacted.isEmpty { ctx += "\nRedacted windows (blacked out, do not touch): \(shot.redacted.joined(separator: ", "))" }
            if usePre { Hands.marks = [:]; _ = Hands.outline(scale: shot.scale); ctx = "\n(The screen is exactly the preview just sent. The element labels are the same.)" }
            else { let outline = Hands.outline(scale: shot.scale); if !outline.isEmpty { ctx += "\nScreen element labels (id kind 'name' @image coordinates):\n" + outline } }
            // Zoomed view: if the previous turn issued look, this turn sends only that region at native resolution
            let zoomNow = zoom; zoom = nil
            var sendJpeg = shot.jpeg
            if let z = zoomNow {
                if let j = Screen.region(z, cfg: cfg) {
                    sendJpeg = j
                    ctx = "\n[Zoomed image] This is an enlarged capture of only the region you just requested with look. Use it for reading only. Do not output any action with coordinates (x,y) or an id this turn. If something needs to be marked or clicked, leave done=false. The full screen comes back next turn."
                } else { ctx += "\n(The requested region overlaps a redacted window, so it could not be zoomed. This is the full screen.)" }
            }
            let zoomed = zoomNow != nil && sendJpeg != shot.jpeg
            let more = takeExtra()
            if !more.isEmpty { ctx += "\nUser follow-up: " + more.map { "«\($0)»" }.joined(separator: " "); clean = false }
            overlay?.status("Thinking", .systemPurple); overlay?.doing("Thinking")

            // Ask the brain but don't wait: each action is taken and run as soon as it is complete
            let t0 = Date()
            let ch = Chan()
            let brain = self.brain, ask = message + ctx
            DispatchQueue.global(qos: .userInitiated).async {
                let raw = brain.ask(text: ask, jpeg: (usePre && !zoomed) ? nil : sendJpeg, onAction: { ch.push(.action($0)) })
                ch.push(.end(raw, brain.streamed))
            }
            var list: [(a: [String: Any], at: Date)] = []      // actions received and when
            var next = 0                                       // index of the next one to run
            var plan: Plan?
            var ended = false, abort = false, first: Double?
            var notes: [String] = []
            var redirected = false
            let stepApproved = approved
            func show() {
                let real = list.filter { !Agent.drawing.contains($0.a["type"] as? String ?? "") }
                guard cfg.previewSec > 0, !real.isEmpty, !dryRun else { return }
                var marks: [(CGPoint, Int)] = []; var lines: [String] = []
                for (i, e) in real.prefix(8).enumerated() {
                    if let x = (e.a["x"] as? NSNumber)?.doubleValue, let y = (e.a["y"] as? NSNumber)?.doubleValue { marks.append((CGPoint(x: x * Double(shot.scale), y: y * Double(shot.scale)), i + 1)) }
                    lines.append("\(i + 1). \(Journal.describe(e.a))")
                }
                if real.count > 8 { lines.append("… and \(real.count - 8) more") }
                overlay?.plan(marks, lines.joined(separator: "\n"))
            }
            while true {
                if stopped { overlay?.plan([], ""); return }
                // If the user adds words midway, drop the rest of this turn's actions and think again with those words
                if !redirected, hasExtra { redirected = true; abort = true; clean = false; overlay?.plan([], ""); notes.append("The user added words midway, so the remaining actions of this turn were not run") }
                // Take everything new (don't wait if there is work left; otherwise wait briefly)
                var got = false
                while let e = ch.pop(wait: (next < list.count || got) ? 0 : 0.03) {
                    got = true
                    switch e {
                    case .action(let a):
                        if first == nil { first = Date().timeIntervalSince(t0) }
                        list.append((a, Date()))
                    case .end(let raw, let streamed):
                        ended = true
                        turns += 1; lastUse = Date()
                        guard let raw = raw else { let why = brain.trouble; finalSay = why; overlay?.say(why); overlay?.status("Error", .systemRed); self.brain.stop(); return }
                        log(String(format: "step %d  ttft %.1fs  first %.1fs  total %.1fs  %@", step, brain.ttft, first ?? -1, Date().timeIntervalSince(t0), raw.replacingOccurrences(of: "\n", with: " ")))
                        if dryRun { print(String(format: "(first token %.1fs, first action %@, full answer %.1fs)", brain.ttft, first.map { String(format: "%.1fs", $0) } ?? "none", Date().timeIntervalSince(t0))) }
                        guard let p = Plan.parse(raw) else { overlay?.say("I couldn't understand the answer."); overlay?.status("Error", .systemRed); return }
                        plan = p
                        if p.actions.count > streamed { for a in p.actions[streamed...] { list.append((a, Date())) } }   // the rest that wasn't streamed ahead
                    }
                }
                if got { show() }
                if next < list.count {
                    let e = list[next]; next += 1
                    if abort { continue }
                    let type = e.a["type"] as? String ?? ""
                    // Clicks and typing wait until previewSec has passed after the plan appeared. "No" or Esc can block them in that window.
                    if Agent.touching.contains(type), cfg.previewSec > 0, !dryRun, !hurry {
                        overlay?.status("Here's what I'll do", .systemBlue)
                        let until = e.at.addingTimeInterval(cfg.previewSec)
                        while Date() < until, !stopped { Thread.sleep(forTimeInterval: 0.02) }
                        if stopped { overlay?.plan([], ""); return }
                    }
                    // Before an action that touches the screen: if the user is at the controls, step aside, then look again and continue once they let go
                    if ["click", "type", "key", "drag", "scroll", "move"].contains(type), !dryRun, yieldToUser() {
                        if stopped { overlay?.plan([], ""); return }
                        yielded = true; abort = true; clean = false; overlay?.plan([], "")
                        notes.append("The user took the controls midway, so the remaining actions of this turn (from \(type)) were not run"); continue
                    }
                    if zoomed, e.a["x"] != nil || e.a["id"] != nil { notes.append("This was a zoomed-image turn, so the coordinate action (\(type)) was not run. Issue it again on the full screen."); continue }
                    overlay?.status("Working", .systemBlue)
                    var rec = e.a
                    if let why = execute(e.a, shot: shot, approved: stepApproved, record: &rec) {
                        notes.append(why); if !why.hasPrefix("Guide step 1:"), !why.contains("did not click"), why != "Canceled: stopped" || !(e.a["type"] as? String == "guide") { clean = false }     // a first step whose name wasn't found is corrected and learned later
                        if why.hasPrefix("Blocked") || why.hasPrefix("Canceled") { abort = true }
                        if e.a["type"] as? String == "guide", why == "Canceled: stopped" || why.contains("did not click") { done.append(rec) }   // a guide is kept as a route even if the user didn't click
                    } else { done.append(rec) }
                    continue
                }
                if ended { break }
            }
            overlay?.plan([], "")
            approved = false
            guard let plan = plan else { return }
            if yielded, !hasExtra {
                yielded = false
                Screen.settle(max: 0.6)
                message = "[New screen] The user used the mouse or keyboard midway. Look at the screen again; do not repeat what is already done, and continue with only what remains. To avoid disturbing what the user was doing, touch the place the user just worked on only when necessary." + (notes.isEmpty ? "" : "\nResults: " + notes.joined(separator: " / "))
                continue
            }
            yielded = false
            if hasExtra {
                if !plan.say.isEmpty { overlay?.say(plan.say) }
                clean = false
                Screen.settle(max: 0.6)
                message = "[New screen] The user added words while you were working. Treat 'User follow-up' below as the most recent instruction and continue." + (notes.isEmpty ? "" : "\nResults: " + notes.joined(separator: " / "))
                if let c = codeResult { message += "\nCoder's answer: " + String(c.prefix(1500)); codeResult = nil }
            if let f = found { message += "\nLooked-up method (read from the web; if it differs from the screen, trust the screen): " + String(f.prefix(1800)); found = nil }
                if let f = found { message += "\nLooked-up method (read from the web; if it differs from the screen, trust the screen): " + String(f.prefix(1800)); found = nil }
                continue
            }
            if plan.ignore, list.isEmpty { wasIgnored = true; overlay?.status(dryRun ? "Ignored" : "Listening", .systemGreen); if dryRun { print("(judged not to be a request; ignored)") }; return }
            if !plan.say.isEmpty { finalSay = plan.say; overlay?.say(plan.say); if dryRun { print("say: \(plan.say)") } }
            else if restoreSaid, !prevSaid.isEmpty { overlay?.say(prevSaid) }
            restoreSaid = false
            if let q = plan.confirm, list.isEmpty {
                clean = false
                if confirm(q) { log("confirm yes"); approved = true; message = "The user approved. Run the action you just asked about."; continue }
                overlay?.say("Canceled."); overlay?.status("Listening", .systemGreen); return
            }
            if plan.done && notes.isEmpty {
                codeResult = nil                     // the coding hand's answer reaches the next question through the conversation memory (codeSaid)
                // 3) A job that finished cleanly is remembered as a route
                if cfg.learnRoutes, !dryRun, clean, !done.isEmpty, done.allSatisfy(Routes.learnable) { Routes.learn(text, steps: done); learned = true }
                log("done \(took())  \(text)"); finishedOK = true
                overlay?.status(dryRun ? "Done" : "Listening", .systemGreen); return
            }
            if dryRun { print("(test mode: stopping here, done=\(plan.done))"); return }
            Screen.settle(max: 1.0)          // next step as soon as the screen settles
            message = "[New screen] Continue." + (notes.isEmpty ? "" : "\nResults: " + notes.joined(separator: " / "))
            if let c = codeResult { message += "\nCoder's answer: " + String(c.prefix(1500)); codeResult = nil }
            if let f = found { message += "\nLooked-up method (read from the web; if it differs from the screen, trust the screen): " + String(f.prefix(1800)); found = nil }
        }
        overlay?.say("Stopped at the step limit (\(cfg.maxSteps))."); overlay?.status("Listening", .systemGreen)
    }

    /// Replay a saved route as is. If the button name at a click point differs, give up and return false.
    private func replay(_ route: [[String: Any]]) -> Bool {
        for a in route {
            if stopped { return true }
            let type = a["type"] as? String ?? ""
            var p: CGPoint?
            if let x = (a["_px"] as? NSNumber)?.doubleValue, let y = (a["_py"] as? NSNumber)?.doubleValue { p = CGPoint(x: x, y: y) }
            if type == "click", a["taught"] as? Bool == true {
                // A taught click: find it by name; without a name, use the same spot inside the window
                let want = a["_label"] as? String ?? ""
                if !want.isEmpty, Guard.isRisky(want) != nil { return false }
                var q: CGPoint? = nil; let t0 = Date()
                while q == nil, Date().timeIntervalSince(t0) < 2.5, !stopped {
                    if let f = a["find"] as? String { q = Hands.find(f) }
                    else if let dx = (a["dx"] as? NSNumber)?.doubleValue, let dy = (a["dy"] as? NSNumber)?.doubleValue, let o = Hands.windowOrigin() { q = CGPoint(x: o.x + dx, y: o.y + dy) }
                    if q == nil { Thread.sleep(forTimeInterval: 0.1) }
                }
                guard let q = q else { return false }
                perform(["type": "click"], p: q, q: nil, scale: 1); Screen.settle(max: 0.8)
                Journal.action(a, app: Screen.frontApp, target: want, result: "taught route"); continue
            }
            if type == "click" {
                guard let p = p, let want = a["_label"] as? String, !want.isEmpty, Guard.element(at: p).label == want else { return false }
                if Guard.isRisky(want) != nil { return false }
            }
            if case .allow = Guard.check(a, point: p, approved: false) {} else { return false }
            if type == "guide" { overlay?.status("Guide mode", .systemBlue); if let why = runGuide(a), !stopped, !why.contains("did not click") { return false }; continue }   // stopping or not clicking doesn't mean the route is wrong
            var a = a
            if type == "open", let real = Quick.resolveApp(a["app"] as? String ?? "", loose: true) { a["app"] = real }
            perform(a, p: p, q: nil, scale: 1)
            if type == "open" { let t0 = Date(); while Date().timeIntervalSince(t0) < 3, !stopped, Screen.frontApp != (a["app"] as? String ?? ""), NSWorkspace.shared.frontmostApplication?.bundleURL?.deletingPathExtension().lastPathComponent != (a["app"] as? String ?? "") { Thread.sleep(forTimeInterval: 0.05) } }
            Journal.action(a, app: Screen.frontApp, target: a["_label"] as? String ?? "", result: "saved route")
        }
        return true
    }

    /// Run one action. If there is a problem, return the reason (it is passed back to the brain).
    private func execute(_ a: [String: Any], shot: Shot, approved: Bool, record: inout [String: Any]) -> String? {
        func num(_ k: String) -> CGFloat? { (a[k] as? NSNumber).map { CGFloat(truncating: $0) } }
        func pt(_ kx: String = "x", _ ky: String = "y") -> CGPoint? {
            guard let x = num(kx), let y = num(ky), x >= 0, y >= 0, x <= shot.size.width, y <= shot.size.height else { return nil }
            return CGPoint(x: x * shot.scale, y: y * shot.scale)
        }
        let type = a["type"] as? String ?? ""
        var p = pt()
        if let id = a["id"] as? String, let m = Hands.marks[id] { p = m }      // a tag id, when given, is the exact spot
        if dryRun { print("action: \(Journal.describe(a))  \(a)"); return nil }
        // Without Accessibility, macOS silently drops our clicks and keys: say so instead of pretending
        if ["click", "move", "drag", "scroll", "type", "key", "tile"].contains(type), !Guard.trusted {
            overlay?.say("I can't click or type yet. Switch on Velo in System Settings > Privacy & Security > Accessibility.")
            return "Blocked: Accessibility permission is off. Do not retry; set done=true and tell the user to turn it on"
        }
        if ["click", "move", "drag"].contains(type), p == nil { return "The coordinates are outside the image" }
        if type == "drag", pt("x2", "y2") == nil { return "The coordinates are outside the image" }
        let target = (type == "click" && p != nil) ? Guard.element(at: p!).label : ""
        if let p = p { record["_px"] = Double(p.x); record["_py"] = Double(p.y) }
        record["_label"] = target
        switch Guard.check(a, point: p, approved: approved) {
        case .block(let why):
            overlay?.say(why); Journal.action(a, app: Screen.frontApp, target: target, result: "Blocked: \(why)"); return "Blocked: \(why)"
        case .confirm(let q):
            if !confirm(q) { if !movedAway { overlay?.say("Canceled.") }; Journal.action(a, app: Screen.frontApp, target: target, result: "canceled by user"); return "Canceled: the user did not approve" }
            record["_label"] = ""; record["_asked"] = true       // an action that needed confirmation is not remembered
        case .allow: break
        }
        var a = a
        if type == "ipad" { _ = runPad(a["task"] as? String ?? "", handed: true); return nil }
        if type == "code" { return code(a) }
        if type == "lookup" { return lookup(a) }
        if type == "look" {
            func n(_ k: String) -> Double? { (a[k] as? NSNumber)?.doubleValue }
            guard let x = n("x"), let y = n("y"), let w = n("w"), let h = n("h"), w > 4, h > 4 else { return "look needs x,y,w,h" }
            let k = Double(shot.scale), f = Screen.mainFrame
            var r = CGRect(x: x * k, y: y * k, width: w * k, height: h * k).insetBy(dx: -8, dy: -8)
            r = r.intersection(CGRect(x: 0, y: 0, width: f.width, height: f.height))
            guard r.width > 20, r.height > 20 else { return "The look region is off screen" }
            zoom = r; return nil
        }
        if type == "watch" {
            let cond = (a["for"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            guard !cond.isEmpty else { return "watch needs for (the condition)" }
            if dryRun { print("watch: \(cond)"); return nil }
            startWatch(cond, minutes: min(60, max(1, (a["min"] as? NSNumber)?.doubleValue ?? 10)))
            return nil
        }
        if type == "open", let real = Quick.resolveApp(a["app"] as? String ?? "", loose: true) { a["app"] = real; record["app"] = real }   // spoken app name → real app name
        if type == "key", Hands.parseKeys(a["keys"] as? String ?? "") == nil { return "Unknown key: \(a["keys"] ?? "")" }
        if !["click", "move", "drag", "scroll", "type", "key", "open", "url", "wait", "volume", "code", "tile", "show", "waitclick", "guide", "point", "note", "arrow", "look", "watch", "highlight", "underline", "label", "warn", "clear", "todo", "check", "style", "ref", "sketch", "job", "lookup", "race"].contains(type) { return "Unknown action: \(type)" }
        if type == "ref" {
            if a["close"] as? Bool == true { Ref.close(); return nil }
            let title = a["title"] as? String ?? "Reference"
            var img: NSImage?, why = "ref needs x,y,w,h or path or url"
            if let path = a["path"] as? String { img = NSImage(contentsOfFile: (path as NSString).expandingTildeInPath); why = "Could not open the reference image file: \(path)" }
            else if let u = a["url"] as? String { overlay?.doing("Fetching reference image"); img = Ref.fetch(u); why = "Could not fetch the reference image (not an image address, or no response)" }
            else if let p = p, let w = num("w"), let h = num("h"), w > 8, h > 8 {
                let r = CGRect(x: p.x, y: p.y, width: w * shot.scale, height: h * shot.scale).intersection(CGRect(origin: .zero, size: Screen.mainFrame.size))
                if !r.isNull, r.width > 8, let j = Screen.region(r, cfg: cfg) { img = NSImage(data: j) }
                why = "That region overlaps a redacted window or is off screen, so it cannot be clipped as a reference image"
            }
            guard let image = img else { return why }
            Ref.present(title: title, image: image); Journal.action(a, app: Screen.frontApp, target: title, result: ""); return nil
        }
        // What the brain pointed at from the image (point) and what it waited for the user to click (waitclick) are rewritten as a "guide step found by name", using the real name at that spot.
        // That way the same request next time can be pointed out right away without asking the brain.
        if type == "point", let p = p, a["text"] != nil {
            let label = Guard.element(at: p).label
            if !label.isEmpty { record = ["type": "guide", "steps": [["find": label, "text": a["text"] as? String ?? ""]]] }
            else if let o = Hands.windowOrigin() { record = ["type": "guide", "steps": [["dx": Double(p.x - o.x), "dy": Double(p.y - o.y), "app": Screen.frontApp, "text": a["text"] as? String ?? ""]]] }
        }
        if type == "waitclick" { record = ["type": "wait", "sec": 0.2] }
        if type == "guide" { let why = runGuide(a); if why == nil { Journal.action(a, app: Screen.frontApp, target: target, result: "") }; return why }
        if type == "__never" {
            let steps = a["steps"] as? [[String: Any]] ?? []
            for (i, st) in steps.enumerated() {
                let name = st["find"] as? String ?? "", t0 = Date(); var c: CGPoint?
                while c == nil, Date().timeIntervalSince(t0) < 2.0, !stopped { c = Hands.find(name); if c == nil { Thread.sleep(forTimeInterval: 0.12) } }
                guard let at = c else {
                    let rest = steps[i...].map { $0["text"] as? String ?? "" }.joined(separator: " → ")
                    return "Guide step \(i + 1): could not find '\(name)' by name. Look at the screen and continue the remaining steps with point+waitclick: \(rest)"
                }
                let text = st["text"] as? String ?? "Click '\(name)'"
                overlay?.point(at, text); log("point \(Int(at.x)),\(Int(at.y)) \(text)")
                if !waitUserClick() { return stopped ? "Canceled: stopped" : "The user did not click for 90 seconds, so guide mode stopped" }
            }
            Journal.action(a, app: Screen.frontApp, target: target, result: ""); return nil
        }
        perform(a, p: p, q: pt("x2", "y2"), scale: shot.scale)
        // Opening an app is not taken on trust: if the app comes to the front, move on at once; if not, report it as is
        if type == "open", !Hands.waitFront(a["app"] as? String ?? "") {
            let why = "The app '\(a["app"] as? String ?? "")' did not come to the front"
            Journal.action(a, app: Screen.frontApp, target: target, result: why); return why
        }
        Journal.action(a, app: Screen.frontApp, target: target, result: "")
        return nil
    }

    private var zoom: CGRect?           // region to enlarge next turn (screen point coordinates)
    private var watchID = 0             // id of the current watch (when it changes, the old watch ends)
    private(set) var watching: String?  // the condition being watched for
    /// Watch the screen and notify when the condition comes true. The brain is asked only when the screen changed (or every 30 seconds).
    private func startWatch(_ cond: String, minutes: Double) {
        lock.lock(); watchID += 1; let my = watchID; watching = cond; lock.unlock()
        log("watch start \(Int(minutes))min  \(cond)")
        DispatchQueue.global(qos: .utility).async {
            let end = Date().addingTimeInterval(minutes * 60)
            var prev = Screen.thumb(); var lastAsk = Date(); var asks = 0
            func alive() -> Bool { self.lock.lock(); defer { self.lock.unlock() }; return self.watchID == my }
            while alive(), Date() < end, asks < 80 {
                Thread.sleep(forTimeInterval: 2)
                if self.isBusy { continue }
                guard let cur = Screen.thumb() else { continue }
                let changed = prev.map { Screen.diff($0, cur) > 1.2 } ?? true
                let since = Date().timeIntervalSince(lastAsk)
                guard (changed && since > 6) || since > 30 else { continue }
                Screen.settle(max: 1.0)
                prev = Screen.thumb(); lastAsk = Date(); asks += 1
                var hit: String?
                self.queue.sync {
                    guard alive(), !self.isBusy, self.brain.isRunning || self.brain.start(), let shot = Screen.capture(cfg: self.cfg) else { return }
                    let q = "[Watch] The condition the user asked for: «\(cond)». This is the screen right now. If the condition has come true, output {\"ignore\":false,\"confirm\":null,\"actions\":[],\"done\":true,\"say\":\"one sentence on what happened, in the language the user spoke (English by default)\"}; if not yet, output only {\"ignore\":true}. Do not output any other action."
                    guard let raw = self.brain.ask(text: q, jpeg: shot.jpeg, timeout: 40), let p = Plan.parse(raw) else { return }
                    self.turns += 1; self.lastUse = Date()
                    if !p.ignore, !p.say.isEmpty { hit = p.say }
                }
                if let h = hit, alive() {
                    self.lock.lock(); self.watchID += 1; self.watching = nil; self.lock.unlock()
                    log("watch alert (looked \(asks) times)  \(h)")
                    self.overlay?.say("🔔 " + h); self.overlay?.status("Alert", .systemOrange)
                    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/afplay"); p.arguments = ["/System/Library/Sounds/Glass.aiff"]; try? p.run()
                    return
                }
            }
            if alive() {
                self.lock.lock(); self.watching = nil; self.lock.unlock()
                log("watch end (no alert, looked \(asks) times)")
                self.overlay?.say("Finished watching. «\(cond)» didn't happen.")
            }
        }
    }
    /// Stop watching. Returns true if something was being watched.
    @discardableResult func stopWatch() -> Bool { lock.lock(); defer { lock.unlock() }; let was = watching != nil; watchID += 1; watching = nil; return was }
    private var found: String?          // looked-up method, handed to the brain to follow on the next step
    private var lookups = 0             // number of lookups in this job
    /// When stuck, find and read how to do it on the web. If it was looked up before, use that right away.
    private func lookup(_ a: [String: Any]) -> String? {
        let q = a["q"] as? String ?? ""
        guard !q.isEmpty else { return "The lookup query is empty" }
        if let hit = Scout.recall(q) {
            found = hit; overlay?.say("Using a method I looked up before.", for: 4); log("lookup recall  \(q)"); return nil
        }
        guard lookups < 2 else { return "You have already looked things up twice in this job. Go with what you know now, or ask the user" }
        lookups += 1
        let t0 = Date()
        overlay?.status("Looking it up", .systemTeal); overlay?.say("I'm stuck, so I'm looking up how to do this…")
        let out = Scout.search(q, cfg: cfg) { [weak self] line in self?.overlay?.say("Looking up how to do this… " + line) }
        let sec = String(format: "%.1fs", Date().timeIntervalSince(t0))
        Journal.action(a, app: "Web", target: q, result: out == nil ? "failed" : sec)
        log("lookup \(sec)  \(q)  → \((out ?? "failed").prefix(100).replacingOccurrences(of: "\n", with: " "))")
        guard let out = out else { return stopped ? "Canceled: stopped" : "The lookup failed (no internet or the search failed). Go with what you know now" }
        found = out; overlay?.say("Found how to do it. Continuing.", for: 4)
        return nil
    }
    private var codeResult: String?     // the coder's answer, handed to the brain to use on the next step
    /// Hand off coding. A folder touched for the first time is confirmed once; approved folders are remembered.
    private func code(_ a: [String: Any]) -> String? {
        let task = a["task"] as? String ?? ""
        guard !task.isEmpty else { return "The coding task is empty" }
        let fallback = (cfg.codeDir as NSString).expandingTildeInPath
        try? FileManager.default.createDirectory(atPath: fallback, withIntermediateDirectories: true)
        guard let dir = Coder.safeDir((a["dir"] as? String) ?? fallback) ?? Coder.safeDir(fallback) else { return "Blocked: the folder for the code cannot be used" }
        if dir != Coder.safeDir(fallback), !Coder.trusted.contains(dir) {
            if !confirm("I'm about to edit files in '\(dir)'. Go ahead?", here: false) { return "Canceled: the user did not approve" }
            Coder.trusted.append(dir)
        }
        let t0 = Date()
        overlay?.status("Coding", .systemIndigo); overlay?.say("Coding… (\((dir as NSString).lastPathComponent))")
        if dryRun { print("coding folder: \(dir)") }
        let out = coder.run(task: task, in: dir) { [weak self] line in self?.overlay?.say("Coding… " + line); if self?.dryRun == true { print("  " + line) } }
        let sec = String(format: "%.1fs", Date().timeIntervalSince(t0))
        Journal.action(a, app: "Claude Code", target: dir, result: out == nil ? "failed" : sec)
        log("code \(sec)  \(task.prefix(60))")
        guard let out = out else { return stopped ? "Canceled: stopped" : "The coder (Claude Code) did not answer" }
        codeResult = out; codeSaid = "[folder \((dir as NSString).abbreviatingWithTildeInPath)] " + out
        let short = out.count > 260 ? String(out.prefix(260)) + "…" : out
        overlay?.say("\(short)  (\(sec))"); if dryRun { print("coding result (\(sec)): \(out)") }
        return nil
    }

    /// Guide mode that finds and points by name: the brain is not asked at each step. Returns nil when all done, otherwise the reason.
    private func runGuide(_ a: [String: Any]) -> String? {
        let steps = a["steps"] as? [[String: Any]] ?? []
        for (i, st) in steps.enumerated() {
            let name = st["find"] as? String ?? "", t0 = Date(); var c: CGPoint?
            if let dx = (st["dx"] as? NSNumber)?.doubleValue, let dy = (st["dy"] as? NSNumber)?.doubleValue {      // unnamed button: the remembered spot inside the window
                Thread.sleep(forTimeInterval: 0.3)
                if Screen.frontApp == (st["app"] as? String ?? ""), let o = Hands.windowOrigin() { c = CGPoint(x: o.x + dx, y: o.y + dy) }
            }
            while c == nil, !name.isEmpty, Date().timeIntervalSince(t0) < 1.2, !stopped { c = Hands.find(name); if c == nil { Thread.sleep(forTimeInterval: 0.1) } }
            guard let at = c else {
                let rest = steps[i...].map { $0["text"] as? String ?? "" }.joined(separator: " → ")
                return "Guide step \(i + 1): could not find '\(name)' by name. Look at the screen and continue the remaining steps with point+waitclick: \(rest)"
            }
            let text = st["text"] as? String ?? "Click '\(name)'"
            overlay?.point(at, text); log("point \(Int(at.x)),\(Int(at.y)) \(text)")
            if !waitUserClick() { return stopped ? "Canceled: stopped" : "The user did not click for 90 seconds, so guide mode stopped" }
        }
        return nil
    }

    /// Wait until the user clicks (90 seconds at most). On a click, clear the marks.
    private func waitUserClick() -> Bool {
        let t0 = Date(); guideAt = Date()
        overlay?.waiting("Sure, I'll wait."); defer { overlay?.waiting("") }
        while Date().timeIntervalSince(t0) < 90, !stopped {
            Thread.sleep(forTimeInterval: 0.05); guideAt = Date()
            if CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown) < Date().timeIntervalSince(t0) - 0.2 {
                overlay?.clearMarks(); Thread.sleep(forTimeInterval: 0.25); return true
            }
        }
        return false
    }

    /// Actually move the hands or draw on the screen (the checks are already done)
    private func perform(_ a: [String: Any], p: CGPoint?, q: CGPoint?, scale: CGFloat) {
        func num(_ k: String) -> CGFloat? { (a[k] as? NSNumber).map { CGFloat(truncating: $0) } }
        let kind = a["type"] as? String ?? ""
        let what: [String: String] = ["click": "Clicking", "move": "Pointing", "drag": "Dragging", "scroll": "Scrolling", "key": "Pressing keys", "wait": "Waiting", "code": "Coding", "tile": "Arranging windows", "volume": "Adjusting volume", "look": "Zooming in", "guide": "Guiding", "waitclick": "Waiting for your click"]
        switch kind {
        case "type": overlay?.doing("Typing: " + String((a["text"] as? String ?? "").prefix(30)))
        case "open": overlay?.doing("Opening " + (a["app"] as? String ?? "app"))
        case "url": overlay?.doing("Opening page")
        default: if let w = what[kind] { overlay?.doing(w) }
        }
        switch kind {
        case "click":
            guard let p = p else { return }
            overlay?.point(p)
            Hands.click(at: p, right: (a["button"] as? String) == "right", count: (a["count"] as? Int) ?? 1)
            Thread.sleep(forTimeInterval: 0.1)
        case "move": if let p = p { Hands.glide(to: p) }
        case "drag": if let p = p, let q = q { Hands.drag(from: p, to: q) }
        case "scroll": Hands.scroll(at: p ?? CGPoint(x: Screen.mainFrame.midX, y: Screen.mainFrame.midY), dy: (a["dy"] as? Int) ?? -5)
        case "type":
            // Line breaks inside the text are pressed as the return key (a trailing line break after an address or search term = enter)
            let parts = (a["text"] as? String ?? "").components(separatedBy: "\n")
            for (i, part) in parts.enumerated() { if !part.isEmpty { if part.count <= 2, part.unicodeScalars.allSatisfy({ $0.isASCII }) { Hands.type(part) } else { Hands.paste(part) } }; if i < parts.count - 1 { Hands.key("return") } }   // text goes in by paste
        case "key": Hands.key(a["keys"] as? String ?? ""); Thread.sleep(forTimeInterval: 0.08)
        case "open": Hands.open(app: a["app"] as? String ?? "")          // execute checks whether it came to the front
        case "url": Hands.open(url: a["url"] as? String ?? "", app: (a["app"] as? String).flatMap { Quick.resolveApp($0, loose: true) }, newWindow: (a["window"] as? String) == "new")
            if (a["window"] as? String) == "new" { Thread.sleep(forTimeInterval: 0.5) }      // time for the new window to come to the front
            Screen.settle(max: 1.5)
        case "show": Show.present(title: a["title"] as? String ?? "Example", html: a["html"] as? String ?? "")
        case "tile": Hands.tile(a["side"] as? String ?? "left"); Thread.sleep(forTimeInterval: 0.2)
        case "wait": Screen.settle(max: min(5, max(0.2, Double(truncating: (a["sec"] as? NSNumber) ?? 1))))   // moves on early once the screen settles
        case "volume": Hands.volume(delta: (a["delta"] as? NSNumber)?.intValue ?? 0, mute: a["mute"] as? Bool); lastVolume = Date()
        case "todo": overlay?.todo((a["items"] as? [Any] ?? []).compactMap { $0 as? String }.prefix(8).map { String($0.prefix(40)) })
        case "check":
            var ns: [Int] = []
            if let n = (a["n"] as? NSNumber)?.intValue { ns = [n] } else if let l = a["n"] as? [Any] { ns = l.compactMap { ($0 as? NSNumber)?.intValue } }
            overlay?.check(ns)
        case "style":
            var grow: CGFloat?, size: CGFloat?
            if let z = (a["size"] as? NSNumber)?.doubleValue { size = CGFloat(z) }
            else if let z = a["size"] as? String { grow = ["bigger": 1.25, "big": 1.25, "smaller": 0.8, "small": 0.8][z.lowercased()].map { CGFloat($0) } }
            overlay?.style(grow: grow, size: size, color: (a["color"] as? String)?.lowercased(), reset: a["reset"] as? Bool ?? false)
            restoreSaid = true
        case "sketch": startSketch(a["text"] as? String)
        case "job": if let t = a["task"] as? String, !t.isEmpty { Crew.shared.assign(t) }
        case "race": if let t = a["task"] as? String, !t.isEmpty { Race.shared.ask(t) }
        case "waitclick": if waitUserClick() { Screen.settle(max: 1.0) }
        case "point": if let p = p { overlay?.point(p, a["text"] as? String ?? ""); if ProcessInfo.processInfo.environment["VELO_DEBUG"] == "1" { log("point \(Int(p.x)),\(Int(p.y)) \(a["text"] as? String ?? "")") } }
        case "note": overlay?.note(a["text"] as? String ?? "")
        case "arrow": if let p = p, let q = q { overlay?.arrow(p, q) }
        case "highlight": if let p = p, let w = num("w"), let h = num("h") { overlay?.highlight(CGRect(x: p.x, y: p.y, width: w * scale, height: h * scale)) }
        case "underline": if let p = p, let w = num("w") { overlay?.underline(p, w * scale) }
        case "label": if let p = p { overlay?.label(p, a["text"] as? String ?? "") }
        case "warn": if let p = p, let w = num("w"), let h = num("h") { overlay?.warn(CGRect(x: p.x, y: p.y, width: w * scale, height: h * scale), a["text"] as? String ?? "Caution") }
        case "clear": overlay?.clearMarks()
        default: break
        }
    }
}

/// The line that carries events from the brain's thread to the worker (one action at a time, then the end)
enum BrainEvent { case action([String: Any]); case end(String?, Int) }
final class Chan {
    private let cond = NSCondition()
    private var items: [BrainEvent] = []
    func push(_ e: BrainEvent) { cond.lock(); items.append(e); cond.signal(); cond.unlock() }
    func pop(wait: Double) -> BrainEvent? {
        cond.lock(); defer { cond.unlock() }
        if items.isEmpty, wait > 0 { _ = cond.wait(until: Date().addingTimeInterval(wait)) }
        return items.isEmpty ? nil : items.removeFirst()
    }
}

// MARK: iPad mode
extension Agent {
    /// Ask for approval. If the job came from the iPad app, bring that app to the front to answer there, then go back.
    private func padConfirm(_ q: String) -> Bool {
        guard Remote.asking else { return confirm(q, here: false) }
        let pad = Pad.hand, was = pad.front()
        if !was.isEmpty, was != Remote.app { try? pad.perform(["type": "open", "app": Remote.app]) }
        let ok = confirm(q, here: false)
        if !was.isEmpty, was != Remote.app { try? pad.perform(["type": "open", "app": was]); Pad.settle(max: 1.5) }
        return ok
    }
    /// Works on the iPad. false = it was not an iPad job after all (the main brain takes over).
    @discardableResult
    func runPad(_ text: String, handed: Bool = false) -> Bool {
        lock.lock(); padFlag = true; lock.unlock()
        defer { lock.lock(); padFlag = false; lock.unlock(); Pad.caption("") }
        if let k = Pad.device(text), k != IPad.kind { IPad.kind = k; Pad.lastApp = ""; Pad.close(); padBrain.stop(); padTurns = 0; padBrain = Brain(cfg: cfg, prompt: Pad.prompt) }
        let pad = Pad.hand, began = Date()
        func end(_ say: String, ok: Bool) -> Bool {
            padRan = true; asked = true; finalSay = say; finishedOK = ok
            if !say.isEmpty { overlay?.say(say) }
            // if a job from the iPad app failed or needs an answer, bring the Velo app to the front so the user can see it
            let f = pad.front(); if !f.isEmpty, f != Remote.app, f != "com.apple.springboard" { Pad.lastApp = f }
            if Remote.floating { try? pad.perform(["type": "open", "app": Remote.app]) }
            else if Remote.asking, !say.isEmpty, !ok || say.contains("?") { try? pad.perform(["type": "open", "app": Remote.app]) }
            overlay?.status("Listening", .systemGreen); log(String(format: "ipad %@ %.1fs  %@  → %@", ok ? "done" : "not finished", Date().timeIntervalSince(began), text, say))
            if Pad.testing { print("Says: \(say)  [\(ok ? "done" : "not finished") \(String(format: "%.1f", Date().timeIntervalSince(began)))s]") }
            return true
        }
        overlay?.status("Connecting to \(IPad.kind)", .systemTeal); overlay?.doing("Connecting to \(IPad.kind)")
        do { try pad.start() } catch { return end("I could not connect to the \(IPad.kind). " + "\(error)".prefix(240), ok: false) }
        if pad.locked() { return end("The \(IPad.kind) is locked. Unlock it and ask me again.", ok: false) }
        Pad.show()
        // just opening an app needs no model
        if let app = Pad.appToOpen(text), pad.hasApp(app) {
            Pad.caption("Opening \(app)")
            do { try pad.perform(["type": "open", "app": app]) } catch { return end("\(error)", ok: false) }
            if Remote.floating { Pad.settle(max: 2) }
            Journal.action(["type": "open", "app": app], app: IPad.kind, target: "", result: "\(IPad.kind), instant route")
            return end("Opened \(app) on the \(IPad.kind).", ok: true)
        }
        // if the Velo app is in front, bring back the app we were working in
        if !Pad.lastApp.isEmpty, pad.front() == Remote.app { try? pad.perform(["type": "open", "app": Pad.lastApp]); Pad.settle(max: 1.2) }
        if let want = Pad.playWord(text) {
            overlay?.status("Working on \(IPad.kind)", .systemBlue)
            if let r = Pad.play(want) { Journal.action(["type": "click"], app: IPad.kind, target: want ? "Play" : "Pause", result: "\(IPad.kind), instant route"); return end(r, ok: true) }
        }
        if padTurns > 24 { padBrain.stop(); padTurns = 0 }
        let fresh = padTurns == 0 || !padBrain.isRunning
        let past = fresh && !Pad.testing ? Recall.turns.filter { $0.did.contains { $0.contains("\(IPad.kind)") } }.suffix(4) : []
        var message = (past.isEmpty ? "" : Recall.compose(Array(past), fresh: true)) + "User: «\(text)»"
        var approved = false
        for step in 1...20 {
            if stopped { return end("", ok: false) }
            overlay?.status("Looking at \(IPad.kind)", .systemTeal); overlay?.doing("Looking at \(IPad.kind)"); Pad.caption("Looking")
            let app = pad.front()
            if cfg.redactApps.contains(where: { app.localizedCaseInsensitiveContains($0) }) || app.lowercased().contains("1password") || app == "com.apple.Passwords" {
                return end("A password app is open, so I did not look at the screen.", ok: false)
            }
            var seen = try? pad.shot()
            if seen == nil { overlay?.status("Reconnecting to \(IPad.kind)", .systemTeal); Pad.caption("Reconnecting"); if (try? pad.start()) != nil { seen = try? pad.shot() } }     // switched between cable and Wi-Fi
            guard let shot = seen else { return end("I could not see the \(IPad.kind) screen. Check the connection (cable or same Wi-Fi) and that it is unlocked.", ok: false) }
            let marks = (try? pad.elements()) ?? []
            if cfg.keepShots, !Pad.testing { Journal.shot(shot.jpeg, step: step) }
            let more = takeExtra()
            var ctx = "\nApp in front: \(app)\nPicture size: \(Int(shot.size.width))x\(Int(shot.size.height))"
            if !marks.isEmpty { ctx += "\nElements on screen (id kind 'name' @picture coordinates):\n" + marks.filter { $0.kind != "Key" }.prefix(110).map { "\($0.id) \($0.kind) '\($0.name)' @\($0.x),\($0.y)" }.joined(separator: "\n") }
            if !more.isEmpty { ctx += "\nThe user added (latest instruction): " + more.map { "«\($0)»" }.joined(separator: " ") }
            overlay?.status("Thinking", .systemPurple); overlay?.doing("Thinking"); Pad.caption("Thinking")
            let raw = padBrain.ask(text: message + ctx, jpeg: shot.jpeg); padTurns += 1
            guard let raw = raw else { let why = padBrain.trouble; padBrain.stop(); padTurns = 0; return end(why, ok: false) }
            if Pad.testing { print("step \(step) [\(app)] \(String(format: "%.1f", Date().timeIntervalSince(began)))s: \(raw.replacingOccurrences(of: "\n", with: " "))") }
            log("ipad step \(step)  " + raw.replacingOccurrences(of: "\n", with: " "))
            if raw.contains("\"mac\":true"), !handed { Pad.close(); return false }
            guard let plan = Plan.parse(raw) else { return end("I could not read the answer.", ok: false) }
            if plan.ignore { wasIgnored = true; padRan = true; overlay?.status("Listening", .systemGreen); return true }
            if let q = plan.confirm {
                Pad.caption("Waiting for your OK")
                guard padConfirm(q) else { return end("Cancelled.", ok: false) }
                approved = true; message = "The user approved. Do only the action you just asked about."; continue
            }
            var notes: [String] = []
            for var a in plan.actions {
                if stopped { return end("", ok: false) }
                if hasExtra { notes.append("the user added something, so the remaining actions were not done"); break }
                a["approved"] = nil                           // only the user approves; drop anything the model wrote here
                let type = a["type"] as? String ?? ""
                let name = (a["id"] as? String).flatMap { id in pad.last.first { $0.id == id }?.name } ?? ""
                overlay?.status("Working on \(IPad.kind)", .systemBlue); overlay?.doing("Working on \(IPad.kind)")
                Pad.caption(name.isEmpty ? Journal.describe(a) : "Tap '\(name)'")
                if let p = pad.spot(a) { Pad.glide(p); if stopped { return end("", ok: false) } }
                if type == "point" { Pad.caption(a["text"] as? String ?? "Right here"); Pad.tap(); Thread.sleep(forTimeInterval: 2.5); continue }
                do {
                    // a return that sends a message has no button name to check, so ask separately
                    let sends = (type == "key" && ["return", "enter"].contains((a["keys"] as? String ?? "").lowercased())) || (type == "type" && (a["text"] as? String ?? "").contains("\n"))
                    if sends, !approved, IPad.messengers.contains(where: { app.hasPrefix($0) }) { throw IPad.NeedsConfirm(label: "return (send the message)") }
                    if type == "click" { Pad.tap() }
                    if approved { a["approved"] = true }
                    try pad.perform(a)
                    if type == "drag", let x = (a["x2"] as? NSNumber)?.doubleValue, let y = (a["y2"] as? NSNumber)?.doubleValue { Pad.glide(CGPoint(x: x, y: y), sec: 0.2) }
                    Journal.action(a, app: IPad.kind, target: name, result: "\(IPad.kind)")
                } catch let e as IPad.NeedsConfirm {
                    Pad.caption("Waiting for your OK")
                    guard padConfirm("Press '\(e.label)' on the \(IPad.kind)?") else { Journal.action(a, app: IPad.kind, target: e.label, result: "\(IPad.kind), cancelled by the user"); return end("Cancelled.", ok: false) }
                    a["approved"] = true
                    do { try pad.perform(a); Journal.action(a, app: IPad.kind, target: e.label, result: "\(IPad.kind), approved") } catch { notes.append("\(error)"); break }
                } catch { notes.append("\(error)"); if Pad.testing { print("  failed: \(error)") }; break }
                if type == "click" || type == "open" || type == "url" { Pad.settle(max: type == "click" ? 1.2 : 3) }
            }
            approved = false
            if plan.done, notes.isEmpty, !hasExtra { return end(plan.say, ok: true) }
            Pad.settle(max: 2)
            message = "[New screen] Carry on." + (notes.isEmpty ? "" : "\nResult: " + notes.joined(separator: " / "))
        }
        return end("I reached the step limit and stopped.", ok: false)
    }
}
