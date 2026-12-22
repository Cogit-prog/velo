import AppKit

/// Live diagram: listens to people talking and draws boxes and arrows as they go (the canvas is SketchView).
/// It draws straight into Velo's own diagram window instead of clicking around in another app. The brain only
/// emits a short "what to add or change"; layout and drawing are done on the Mac. So the drawing follows within 1-2 seconds of a sentence.

/// Runs on the main thread and returns the value (in place if already on main)
func onMain<T>(_ f: () -> T) -> T { Thread.isMainThread ? f() : DispatchQueue.main.sync(execute: f) }

final class Sketch: NSObject, NSWindowDelegate {
    static let shared = Sketch()
    static let prompt = """
    You are 'Velo Diagram'. You listen to what people are saying and build a clean, good-looking diagram in real time.
    Each turn, what was just heard arrives inside «». It is speech-to-text, so it may contain typos or broken sentences: read it for meaning.
    Output exactly one JSON object. No other text, no code fences, no explanations.

    {"ops":[...]}

    What ops can contain:
    {"op":"title","text":"Diagram title"}
    {"op":"layout","dir":"down"}        (down = a tree growing from top to bottom. Use it for components, categories, org structures, concept breakdowns, mind maps. right = a flow going left to right. Use it for sequences, procedures, processes. The default is right)
    {"op":"node","id":"n1","text":"Short name","kind":"box","color":"yellow","icon":"bolt.fill"}
        kind: box=ordinary, main=the topic (the root, one per diagram), round=start, end, or a person, diamond=decision or fork, text=one line of text with no box (key point, condition, conclusion, caution)
        color: yellow, blue, pink, green, purple, orange, gray, red
        icon: an SF Symbols name, added only when the meaning fits exactly. Choose only from these: person.fill, person.2.fill, bolt.fill, waveform, video.fill, mic.fill, eye.fill, network, desktopcomputer, server.rack, cpu, brain, cloud.fill, iphone, globe, link, envelope.fill, paperplane.fill, lock.fill, key.fill, checkmark.circle.fill, xmark.circle.fill, exclamationmark.triangle.fill, clock.fill, calendar, gearshape.fill, doc.text.fill, folder.fill, cart.fill, creditcard.fill, magnifyingglass, bell.fill, star.fill, chart.bar.fill, house.fill, flag.fill, lightbulb.fill, shield.fill, arrow.triangle.2.circlepath
        Optional extras: "sub":"one small line of text", "near":"n1" (which node a text note sits next to)
    {"op":"edge","from":"n1","to":"n2","text":"relation"}        (leave text out if there is none)
    {"op":"set","id":"n1","text":"Corrected name"}               (kind, color, icon, sub, and near can be changed too)
    {"op":"del","id":"n1"}                                       (its connected arrows are removed with it)
    {"op":"deledge","from":"n1","to":"n2"}
    {"op":"clear"}                                               (erase everything and start over)

    Rules:
    1. Add only as much as the newly heard content. Do not output again what is already drawn. You choose the ids (n1, n2 …) and keep using the same ones to the end.
    2. Keep text short. Nodes 1-3 words (about 3-24 characters), arrow labels 0-2 words (up to about 16 characters), text notes one line of about 16-50 characters. Do not put in whole sentences: cut them down to the key words. Write all diagram text in the language the speaker is using (English by default); in dense scripts such as Chinese or Japanese use about half as many characters.
    3. For speech with nothing to draw (greetings, small talk, agreement, repeating the same thing), output only {"ops":[]}.
    4. Requests to change the drawing, such as "delete that", "flip the arrow", "rename it to ...", "start over", are applied as asked. To flip an arrow, output deledge and then edge.
    5. Follow the structure the speaker is describing. Do not invent content you did not hear. However, if the speaker only gives a topic and asks you to draw it, as in "draw a diagram of ...", draw a diagram of 6-10 nodes from what you know.
    6. Direction: set layout once when the first content arrives. If the speaker breaks something into parts, as in "there are three kinds of ..." or "... is made up of ...", use down and put the topic at the top as the main node. If the speaker gives an order, as in "first ... then ...", use right. If the nature of the talk changes midway, output layout again.
    7. Use color to show groups. Things in the same group (branches under the same parent, the same kind of thing, work done by the same person) get the same color; different groups get different colors. In a flow, color by role: for example start and end green, decisions yellow, failures and exceptions red, ordinary steps blue. Never draw without color.
    8. Key points, conditions, and conclusions the speaker stresses ("all of this runs at the same time", "if even one is slow, the whole thing is slow") are not made into boxes: write them as text notes and place them next to the related node with near. Warnings and problems get color red.
    9. Velo does the positioning itself. Do not output coordinates. Keep the diagram to 20 nodes or fewer; if it is about to go over, merge the less important ones.
    10. Add a title when the first content arrives, and revise it once the topic becomes clear.
    11. Draw arrows from cause to effect, earlier to later, higher-level concept to lower-level concept, sender to receiver. Output both nodes first, then the edge.
    12. A chunk with (still speaking) at the end of «…» is a sentence that has not finished yet. Draw only what is certain, and when the next chunk arrives, continue filling in or correct it.
    """

    private var panel: NSPanel?
    private lazy var view = SketchView(frame: CGRect(x: 0, y: 0, width: 860, height: 560))      // touched on the main thread only
    private var brain: Brain?
    private let queue = DispatchQueue(label: "velo.sketch")
    private let lock = NSLock()
    private var on = false, running = false, needState = false
    private var pending: [String] = []
    private var turns = 0
    private var cfg = Config()

    private static let flag = NSLock()
    private static var isOn = false
    /// Whether diagram mode is on (readable from any thread)
    static var active: Bool { flag.lock(); defer { flag.unlock() }; return isOn }
    private static func set(_ v: Bool) { flag.lock(); isOn = v; flag.unlock() }
    /// Whether the diagram window is up and has a drawing in it
    var showing: Bool { onMain { (self.panel?.isVisible ?? false) && !self.view.isEmpty } }

    private func ui(_ f: @escaping () -> Void) { if Thread.isMainThread { f() } else { DispatchQueue.main.async(execute: f) } }

    func start(cfg c: Config, warm: Bool = true) {
        var c = c
        if !c.sketchModel.isEmpty { c.model = c.sketchModel }
        lock.lock(); cfg = c; on = true; pending = []; needState = false; turns = 0; early = 0; lock.unlock()
        Sketch.set(true)
        ui {
            if self.panel == nil {
                let p = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 860, height: 560), styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel], backing: .buffered, defer: false)
                p.isFloatingPanel = true; p.level = .floating; p.hidesOnDeactivate = false; p.isReleasedWhenClosed = false
                p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
                p.sharingType = ProcessInfo.processInfo.environment["VELO_DEBUG"] == "1" ? .readOnly : .none
                p.title = "Velo Diagram"; p.minSize = CGSize(width: 420, height: 300)
                self.view.autoresizingMask = [.width, .height]
                p.contentView = self.view; p.delegate = self
                let f = Screen.mainFrame
                p.setFrameOrigin(CGPoint(x: f.maxX - p.frame.width - 30, y: f.midY - p.frame.height / 2))
                self.panel = p
            }
            self.view.apply(["op": "clear"]); self.view.caption = ""; self.view.live = true
            self.panel?.orderFrontRegardless()
        }
        // Warm the brain up ahead of time (so the first sentence is not slow)
        queue.async {
            self.brain?.stop()
            let b = Brain(cfg: c, prompt: Sketch.prompt, key: "ops", strict: false)
            self.brain = b
            guard warm else { return }          // if the first utterance is already here, ask with it right away
            let t0 = Date()
            _ = b.ask(text: "[warm-up] Nothing has been heard yet. Output only {\"ops\":[]}.", jpeg: nil, timeout: 40)
            log(String(format: "sketch brain ready %.1fs (%@)", Date().timeIntervalSince(t0), c.model))
        }
    }

    /// Hands over one finished utterance. If a drawing turn is in progress, it is queued and sent all together on the next turn.
    /// If the front part was already handed over mid-speech (heard), only the remaining tail is handed over.
    func feed(_ text: String) {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.lock()
        let words = t.split(separator: " ")
        if early > 0 { t = early < words.count ? words[early...].joined(separator: " ") : "" }
        early = 0
        guard on, !t.isEmpty else { lock.unlock(); return }
        pending.append(t)
        let go = !running; if go { running = true }
        lock.unlock()
        ui { self.view.caption = t }
        if go { queue.async { self.drain() } }
    }
    private var early = 0          // number of words of this utterance already handed over
    /// Dictation while the user is still speaking. So the drawing keeps up with long, unbroken speech, the settled front part is handed over before the utterance ends.
    /// (The last two words are held back because dictation may still revise them.)
    /// The chunk must be long enough to mean something: about 45 characters of English, 22 of denser scripts.
    func heard(_ partial: String) {
        ui { self.view.caption = partial }
        let words = partial.split(separator: " ")
        lock.lock()
        guard on else { lock.unlock(); return }
        if words.count < early { early = 0 }
        let firm = words.count - 2
        guard firm > early else { lock.unlock(); return }
        let chunk = words[early..<firm].joined(separator: " ")
        guard chunk.count >= (OverlayView.mostlyASCII(chunk) ? 45 : 22) else { lock.unlock(); return }
        early = firm
        pending.append(chunk + " (still speaking)")
        let go = !running; if go { running = true }
        lock.unlock()
        if go { queue.async { self.drain() } }
    }

    private func drain() {
        while true {
            lock.lock()
            let batch = pending; pending = []
            if batch.isEmpty || !on { running = false; lock.unlock(); break }
            lock.unlock()
            guard let brain = brain else { lock.lock(); running = false; lock.unlock(); break }
            if turns > 40 { brain.stop(); turns = 0; needState = true }        // when the conversation gets long, restart the brain and tell it the current drawing
            var msg = batch.map { "«\($0)»" }.joined(separator: "\n")
            if needState { msg = DispatchQueue.main.sync { self.view.stateText } + "\n" + msg; needState = false }
            ui { self.view.busy = true }
            let t0 = Date(); var first: Double?
            let raw = brain.ask(text: msg, jpeg: nil, timeout: 60, onAction: { op in
                if first == nil { first = Date().timeIntervalSince(t0) }
                DispatchQueue.main.async { self.view.apply(op) }
            })
            turns += 1
            var count = 0
            if let raw = raw, let a = raw.firstIndex(of: "{"), let b = raw.lastIndex(of: "}"), a < b,
               let j = (try? JSONSerialization.jsonObject(with: Data(raw[a...b].utf8))) as? [String: Any], let ops = j["ops"] as? [[String: Any]] {
                count = ops.count
                let s = brain.streamed
                if ops.count > s { let rest = Array(ops[s...]); DispatchQueue.main.async { for op in rest { self.view.apply(op) } } }   // the rest that did not arrive by streaming
            } else if raw == nil { log("sketch brain did not answer"); brain.stop(); needState = true }
            log(String(format: "sketch  first %.1fs  total %.1fs  ops %d  %@", first ?? -1, Date().timeIntervalSince(t0), count, String(batch.joined(separator: " / ").prefix(80))))
            lock.lock(); let more = !pending.isEmpty; lock.unlock()
            if !more { ui { self.view.busy = false } }
        }
        ui { self.view.busy = false }
    }

    /// Turns diagram mode off (the drawing stays in the window)
    func end() {
        lock.lock(); let was = on; on = false; pending = []; lock.unlock()
        Sketch.set(false)
        guard was else { return }
        ui { self.view.live = false; self.view.caption = "" }
        queue.async { self.brain?.stop(); self.brain = nil }
        log("sketch end")
    }

    /// Starts the drawing over from scratch
    func reset() {
        lock.lock(); pending = []; needState = false; lock.unlock()
        ui { self.view.apply(["op": "clear"]) }
        queue.async { self.brain?.stop(); self.turns = 0 }      // fresh brain too (so it forgets the earlier talk)
    }

    /// Saves the current drawing as a PNG and returns the path
    func save(to dir: String) -> String? {
        guard let d = onMain({ self.view.isEmpty ? nil : self.view.png() }) else { return nil }
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd_HHmmss"
        let folder = (dir as NSString).expandingTildeInPath
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let path = folder + "/diagram_\(f.string(from: Date())).png"
        do { try d.write(to: URL(fileURLWithPath: path)); return path } catch { return nil }
    }

    func close() { end(); ui { self.panel?.orderOut(nil) } }
    func windowWillClose(_ n: Notification) { end() }
}
