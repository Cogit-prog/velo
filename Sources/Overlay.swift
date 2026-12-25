import AppKit

/// A transparent window that puts text and marks on top of the screen. Mouse events pass through it, and it stays out of screen captures.
final class OverlayView: NSView {
    var status = "Idle"            { didSet { needsDisplay = true } }
    var statusColor = NSColor.systemGray { didSet { needsDisplay = true } }
    var heard = ""                 { didSet { needsDisplay = true } }
    var said = ""                  { didSet { if said != oldValue { saidAnchor = mousePoint(); startTyping(from: oldValue) }; needsDisplay = true } }
    // Bubble text does not appear all at once: it is typed out a character at a time, at speaking pace
    private var typed: Double = 0
    private var typeTimer: Timer?
    /// True when at least half of the characters are ASCII (English and other Latin text); false for denser scripts.
    static func mostlyASCII(_ s: String) -> Bool {
        let u = s.unicodeScalars
        return !u.isEmpty && u.filter { $0.isASCII }.count * 2 >= u.count
    }
    /// Typing speed in characters per second: 40 for mostly-ASCII text, 17 for dense scripts
    static func typeRate(_ s: String) -> Double { mostlyASCII(s) ? 40 : 17 }
    /// Time for the text to finish typing out: 40 chars/s (17 for dense scripts); long text speeds up so it never takes more than 6 seconds
    static func typeTime(_ s: String) -> Double { min(6, Double(s.count) / typeRate(s)) }
    private func startTyping(from old: String) {
        typeTimer?.invalidate(); typeTimer = nil
        // Text that continues the previous text (progress updates) is not retyped from the start
        typed = (!old.isEmpty && said.hasPrefix(old)) ? min(typed, Double(old.count)) : 0
        let total = Double(said.count)
        guard total > 0 else { return }
        let perTick = max(OverlayView.typeRate(said) / 30, (total - typed) / (6 * 30))
        typeTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] t in
            guard let self = self else { t.invalidate(); return }
            self.typed = min(total, self.typed + perTick)
            self.needsDisplay = true
            if self.typed >= total { t.invalidate(); self.typeTimer = nil }
        }
    }
    private var saidShown: String { typed >= Double(said.count) ? said : String(said.prefix(max(1, Int(typed)))) }
    private var saidAnchor: CGPoint?        // where the bubble attaches (the cursor position when the text appeared; follows the cursor while working)
    private func mousePoint() -> CGPoint? {
        guard let win = window else { return nil }
        let m = NSEvent.mouseLocation
        return CGPoint(x: m.x - win.frame.minX, y: win.frame.maxY - m.y)
    }
    /// Color of Velo bubbles and underlines (warm orange)
    static let clayBase = NSColor(srgbRed: 0.80, green: 0.40, blue: 0.26, alpha: 0.97)
    // Text style changed by voice ("bigger", "make it red"): color name and size scale. Persists across restarts.
    static let palette: [String: (color: NSColor, darkText: Bool)] = [
        "red": (NSColor(srgbRed: 0.84, green: 0.18, blue: 0.16, alpha: 0.97), false), "blue": (NSColor(srgbRed: 0.15, green: 0.40, blue: 0.85, alpha: 0.97), false),
        "green": (NSColor(srgbRed: 0.13, green: 0.55, blue: 0.33, alpha: 0.97), false), "yellow": (NSColor(srgbRed: 0.98, green: 0.82, blue: 0.20, alpha: 0.97), true),
        "black": (NSColor(white: 0.08, alpha: 0.94), false), "white": (NSColor(white: 0.98, alpha: 0.97), true),
        "purple": (NSColor(srgbRed: 0.48, green: 0.28, blue: 0.78, alpha: 0.97), false), "pink": (NSColor(srgbRed: 0.90, green: 0.30, blue: 0.55, alpha: 0.97), false),
        "gray": (NSColor(white: 0.36, alpha: 0.96), false)]
    static var tintName = UserDefaults.standard.string(forKey: "bubbleColor") ?? ""
    static var scale: CGFloat = { let v = UserDefaults.standard.double(forKey: "bubbleScale"); return v > 0 ? CGFloat(v) : 1 }()
    static var clay: NSColor { palette[tintName]?.color ?? clayBase }
    static var ink: NSColor { (palette[tintName]?.darkText ?? false) ? NSColor(white: 0.1, alpha: 1) : .white }
    /// Splits an answer into sentences (at most 3 bands; overflow is merged into the last band).
    /// A sentence must be long enough to stand as its own band: 16 characters of English, 8 of dense scripts.
    static func bands(_ text: String) -> [String] {
        var out: [String] = [], cur = ""
        let ch = Array(text), least = mostlyASCII(text) ? 16 : 8
        for (k, c) in ch.enumerated() {
            if c == "\n" { if !cur.trimmingCharacters(in: .whitespaces).isEmpty { out.append(cur) }; cur = ""; continue }
            cur.append(c)
            let next: Character? = k + 1 < ch.count ? ch[k + 1] : nil
            if ".!?".contains(c), next == " " || next == nil, cur.count >= least { out.append(cur); cur = "" }
        }
        if !cur.trimmingCharacters(in: .whitespaces).isEmpty { out.append(cur) }
        out = out.map { $0.trimmingCharacters(in: .whitespaces) }
        if out.count > 3 { out = Array(out[0..<2]) + [out[2...].joined(separator: " ")] }
        return out.isEmpty ? [text] : out
    }
    /// Bubble: rounded orange bands next to the cursor (one band per sentence, white 18pt text). A thin curve links it to the spot it points at.
    private func bubble(_ text: String, near p: CGPoint, link: Bool) {
        let W = bounds.width, H = bounds.height
        let pstyle = NSMutableParagraphStyle(); pstyle.alignment = .left; pstyle.lineBreakMode = .byWordWrapping; pstyle.lineSpacing = 3
        let px: CGFloat = 18, py: CGFloat = 10, gap: CGFloat = 6
        let parts: [(NSAttributedString, CGSize)] = OverlayView.bands(text).map {
            let a = NSAttributedString(string: $0, attributes: [.font: NSFont.systemFont(ofSize: 18 * OverlayView.scale, weight: .semibold), .foregroundColor: OverlayView.ink, .paragraphStyle: pstyle])
            let r = a.boundingRect(with: CGSize(width: min(400 * OverlayView.scale, W * 0.62), height: 1200), options: [.usesLineFragmentOrigin, .usesFontLeading])
            return (a, CGSize(width: ceil(r.width), height: ceil(r.height)))
        }
        let w = (parts.map { $0.1.width }.max() ?? 0) + px * 2
        let h = parts.reduce(0) { $0 + $1.1.height + py * 2 } + gap * CGFloat(parts.count - 1)
        var x = p.x + 54, y = p.y + 30                       // below and to the right of the cursor, far enough for the curve to show
        if x + w > W - 12 { x = p.x - 54 - w }
        if y + h > H - 12 { y = p.y - 30 - h }
        x = min(max(x, 12), W - w - 12); y = min(max(y, 100), H - h - 12)
        if link {
            let left = x > p.x, e = CGPoint(x: left ? x : x + w, y: y + min(h / 2, 22))
            let c = NSBezierPath(); c.lineWidth = 2.2; c.lineCapStyle = .round
            c.move(to: CGPoint(x: p.x + (left ? 10 : -10), y: p.y + 4))
            c.curve(to: e, controlPoint1: CGPoint(x: p.x + (left ? 30 : -30), y: p.y - 6), controlPoint2: CGPoint(x: e.x + (left ? -26 : 26), y: e.y + 10))
            OverlayView.clay.setStroke(); c.stroke()
        }
        var yy = y
        for (a, sz) in parts {
            let rect = CGRect(x: x, y: yy, width: sz.width + px * 2, height: sz.height + py * 2)
            NSGraphicsContext.saveGraphicsState()
            let sh = NSShadow(); sh.shadowBlurRadius = 10; sh.shadowOffset = CGSize(width: 0, height: -2); sh.shadowColor = NSColor(white: 0, alpha: 0.28); sh.set()
            OverlayView.clay.setFill()
            NSBezierPath(roundedRect: rect, xRadius: min(20, rect.height / 2), yRadius: min(20, rect.height / 2)).fill()
            NSGraphicsContext.restoreGraphicsState()
            a.draw(with: CGRect(x: rect.minX + px, y: rect.minY + py, width: sz.width, height: sz.height), options: [.usesLineFragmentOrigin, .usesFontLeading])
            yy = rect.maxY + gap
        }
    }
    var waiting = ""               { didSet { needsDisplay = true } }      // the "Sure, I'll wait." band
    var doing = ""                 { didSet { needsDisplay = true } }      // what is being done right now, shown in the bar
    var question = ""              { didSet { needsDisplay = true } }
    var ring: CGPoint?             { didSet { needsDisplay = true } }
    var ringLabel = ""             { didSet { needsDisplay = true } }
    var notes: [String] = []       { didSet { needsDisplay = true } }
    var arrows: [(CGPoint, CGPoint)] = []        { didSet { needsDisplay = true } }
    var boxes: [CGRect] = []                     { didSet { needsDisplay = true } }
    var labels: [(CGPoint, String)] = []         { didSet { needsDisplay = true } }
    var unders: [(CGPoint, CGFloat)] = []        { didSet { needsDisplay = true } }
    var warns: [(CGRect, String)] = []           { didSet { needsDisplay = true } }
    var planMarks: [(CGPoint, Int)] = []         { didSet { needsDisplay = true } }
    var planText = ""                            { didSet { needsDisplay = true } }
    var todo: [(text: String, done: Bool)] = []  { didSet { needsDisplay = true } }      // task list at the side of the screen
    var jobs: [(n: Int, title: String, status: String, state: Int, sec: Int, tool: Bool)] = [] { didSet { needsDisplay = true } }   // Crew members working in the background
    private var todoBottom: CGFloat = 0

    // ── Shared card look: dark glass ──
    static let cardInk = NSColor(white: 1, alpha: 0.96), cardDim = NSColor(white: 1, alpha: 0.52)
    static let cardGreen = NSColor(srgbRed: 0.31, green: 0.86, blue: 0.56, alpha: 1)
    static func cardFont(_ size: CGFloat, _ w: NSFont.Weight, mono: Bool = false) -> NSFont {
        if mono { return NSFont.monospacedDigitSystemFont(ofSize: size, weight: w) }
        let f = NSFont.systemFont(ofSize: size, weight: w)
        if let d = f.fontDescriptor.withDesign(.rounded), let r = NSFont(descriptor: d, size: size) { return r }
        return f
    }
    /// Dark translucent panel + thin light border + soft glow at the top + header (small caps on the left, pill on the right)
    private func glassCard(_ rect: CGRect, title: String, accent: NSColor, badge: String) {
        NSGraphicsContext.saveGraphicsState()
        let sh = NSShadow(); sh.shadowBlurRadius = 28; sh.shadowOffset = CGSize(width: 0, height: -10); sh.shadowColor = NSColor(white: 0, alpha: 0.45); sh.set()
        let card = NSBezierPath(roundedRect: rect, xRadius: 20, yRadius: 20)
        NSColor(srgbRed: 0.075, green: 0.078, blue: 0.095, alpha: 0.975).setFill(); card.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.saveGraphicsState()
        card.addClip()
        NSGradient(colors: [accent.withAlphaComponent(0.20), accent.withAlphaComponent(0)])?.draw(in: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: 70), angle: 90)
        NSGraphicsContext.restoreGraphicsState()
        NSColor(white: 1, alpha: 0.13).setStroke(); let edge = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 19.5, yRadius: 19.5); edge.lineWidth = 1; edge.stroke()
        accent.setFill(); NSBezierPath(ovalIn: CGRect(x: rect.minX + 18, y: rect.minY + 19, width: 7, height: 7)).fill()
        NSAttributedString(string: title, attributes: [.font: OverlayView.cardFont(11.5, .bold), .foregroundColor: OverlayView.cardInk, .kern: 1.6]).draw(at: CGPoint(x: rect.minX + 32, y: rect.minY + 15))
        if !badge.isEmpty {
            let t = NSAttributedString(string: badge, attributes: [.font: OverlayView.cardFont(11, .semibold), .foregroundColor: NSColor(white: 1, alpha: 0.78)])
            let ts = t.size(), r = CGRect(x: rect.maxX - 16 - ts.width - 16, y: rect.minY + 12, width: ts.width + 16, height: 21)
            NSColor(white: 1, alpha: 0.10).setFill(); NSBezierPath(roundedRect: r, xRadius: 10.5, yRadius: 10.5).fill()
            t.draw(at: CGPoint(x: r.minX + 8, y: r.minY + 3.5))
        }
        NSColor(white: 1, alpha: 0.08).setFill(); CGRect(x: rect.minX + 16, y: rect.minY + 43, width: rect.width - 32, height: 1).fill()
    }
    private func glyph(_ name: String, in c: CGRect, size: CGFloat, color: NSColor) {
        guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: .bold).applying(.init(paletteColors: [color]))) else { return }
        let z = img.size
        img.draw(in: CGRect(x: c.midX - z.width / 2, y: c.midY - z.height / 2, width: z.width, height: z.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    private var jobsRect = CGRect.zero
    private var jobsTimer: Timer?
    /// Crew card: one row per Crew member working in the background (spinning ring · name · current activity · elapsed time)
    private func drawJobs() {
        let active = jobs.contains { $0.state == 1 }
        if active, jobsTimer == nil { jobsTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 24, repeats: true) { [weak self] _ in if let s = self { s.setNeedsDisplay(s.jobsRect.insetBy(dx: -40, dy: -40)) } } }
        if !active { jobsTimer?.invalidate(); jobsTimer = nil }
        guard !jobs.isEmpty else { jobsRect = .zero; return }
        let W = bounds.width, w: CGFloat = 312, px: CGFloat = 18, rowH: CGFloat = 52
        let tints: [NSColor] = [NSColor(srgbRed: 0.40, green: 0.66, blue: 1.0, alpha: 1), NSColor(srgbRed: 0.72, green: 0.56, blue: 1.0, alpha: 1), NSColor(srgbRed: 1.0, green: 0.62, blue: 0.36, alpha: 1)]
        let h = 50 + CGFloat(jobs.count) * rowH + 8
        var top: CGFloat = max(96, todoBottom + 14)
        if todoBottom == 0, let r = Ref.frame(in: window), r.maxX > W - w - 24 { top = max(top, r.maxY + 14) }
        let rect = CGRect(x: W - w - 24, y: max(60, min(top, bounds.height - h - 24)), width: w, height: h)
        jobsRect = rect
        let busy = jobs.filter { $0.state == 0 || $0.state == 1 }.count, asking = jobs.contains { $0.state == -1 }
        glassCard(rect, title: "CREW", accent: tints[1], badge: asking ? "Needs your OK" : busy > 0 ? "\(busy) working · hands-free" : "All done")
        var y = rect.minY + 50
        let ps = NSMutableParagraphStyle(); ps.lineBreakMode = .byTruncatingTail
        for (i, j) in jobs.enumerated() {
            let c = CGRect(x: rect.minX + px, y: y + 10, width: 30, height: 30), tint = j.tool ? tints[2] : tints[(j.n - 1) % tints.count]
            let mid = CGPoint(x: c.midX, y: c.midY)
            switch j.state {
            case 2:
                OverlayView.cardGreen.withAlphaComponent(0.18).setFill(); NSBezierPath(ovalIn: c).fill()
                glyph("checkmark", in: c, size: 12.5, color: OverlayView.cardGreen)
            case 3, 4:
                NSColor(white: 1, alpha: 0.09).setFill(); NSBezierPath(ovalIn: c).fill()
                glyph(j.state == 3 ? "exclamationmark" : "stop.fill", in: c, size: 11, color: NSColor(white: 1, alpha: 0.55))
            default:
                tint.withAlphaComponent(0.16).setFill(); NSBezierPath(ovalIn: c).fill()
                let track = NSBezierPath(ovalIn: c.insetBy(dx: 1.25, dy: 1.25)); track.lineWidth = 2.5; tint.withAlphaComponent(j.state == -1 ? 0.6 : 0.22).setStroke()
                if j.state == -1 { track.setLineDash([3, 4], count: 2, phase: 0) }      // dashed ring while waiting for permission
                track.stroke()
                if j.state == 1 {       // working: an arc that travels around the ring
                    let t = CGFloat(Date().timeIntervalSinceReferenceDate * 260).truncatingRemainder(dividingBy: 360)
                    let arc = NSBezierPath(); arc.appendArc(withCenter: mid, radius: 13.75, startAngle: t, endAngle: t + 110)
                    arc.lineWidth = 2.5; arc.lineCapStyle = .round; tint.setStroke(); arc.stroke()
                }
                if j.tool { glyph("bolt.fill", in: c, size: 12, color: tint) }
                else {
                    let num = NSAttributedString(string: "\(j.n)", attributes: [.font: OverlayView.cardFont(12.5, .bold), .foregroundColor: tint])
                    num.draw(at: CGPoint(x: mid.x - num.size().width / 2, y: mid.y - num.size().height / 2))
                }
            }
            let time = NSAttributedString(string: Crew.clock(j.sec), attributes: [.font: OverlayView.cardFont(11.5, .medium, mono: true), .foregroundColor: OverlayView.cardDim])
            time.draw(at: CGPoint(x: rect.maxX - px - time.size().width, y: y + 9))
            let tx = rect.minX + px + 42
            NSAttributedString(string: j.title, attributes: [.font: OverlayView.cardFont(14.5, .semibold), .foregroundColor: j.state >= 3 ? OverlayView.cardDim : OverlayView.cardInk, .paragraphStyle: ps])
                .draw(with: CGRect(x: tx, y: y + 6, width: rect.maxX - px - time.size().width - 8 - tx, height: 19), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            NSAttributedString(string: j.status, attributes: [.font: OverlayView.cardFont(11.5, .regular), .foregroundColor: j.state == 2 ? OverlayView.cardGreen.withAlphaComponent(0.9) : OverlayView.cardDim, .paragraphStyle: ps])
                .draw(with: CGRect(x: tx, y: y + 27, width: rect.maxX - px - tx, height: 16), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            if i < jobs.count - 1 { NSColor(white: 1, alpha: 0.06).setFill(); CGRect(x: tx, y: y + rowH - 0.5, width: rect.maxX - px - tx, height: 1).fill() }
            y += rowH
        }
    }

    /// Task list: a card at the right of the screen. Finished rows get a green check; the current row is bold.
    private func drawTodo() {
        todoBottom = 0
        guard !todo.isEmpty else { return }
        let W = bounds.width, w: CGFloat = 312, px: CGFloat = 18
        let cur = todo.firstIndex { !$0.done }
        let ps = NSMutableParagraphStyle(); ps.lineBreakMode = .byWordWrapping
        let rows: [(NSAttributedString, CGFloat)] = todo.enumerated().map { i, it in
            let a = NSAttributedString(string: it.text, attributes: [.font: OverlayView.cardFont(14, i == cur ? .semibold : .regular), .foregroundColor: it.done ? OverlayView.cardDim : OverlayView.cardInk, .paragraphStyle: ps])
            let r = a.boundingRect(with: CGSize(width: w - px * 2 - 32, height: 200), options: [.usesLineFragmentOrigin, .usesFontLeading])
            return (a, max(20, ceil(r.height)))
        }
        let h = 54 + rows.reduce(0) { $0 + $1.1 + 12 } + 4
        var top: CGFloat = 96
        if let r = Ref.frame(in: window), r.maxX > W - w - 24 { top = max(top, r.maxY + 14) }      // below the reference image if one is showing
        let rect = CGRect(x: W - w - 24, y: max(60, min(top, bounds.height - h - 24)), width: w, height: h)
        todoBottom = rect.maxY
        let done = todo.filter { $0.done }.count
        glassCard(rect, title: "TASKS", accent: OverlayView.orange, badge: "\(done) / \(todo.count)")
        // progress bar
        let bar = CGRect(x: rect.minX + 16, y: rect.minY + 43, width: (rect.width - 32) * CGFloat(done) / CGFloat(max(todo.count, 1)), height: 1.5)
        OverlayView.orange.setFill(); NSBezierPath(roundedRect: bar, xRadius: 0.75, yRadius: 0.75).fill()
        var y = rect.minY + 54
        for (i, (a, rh)) in rows.enumerated() {
            let c = CGRect(x: rect.minX + px, y: y, width: 20, height: 20)
            if todo[i].done {
                OverlayView.cardGreen.withAlphaComponent(0.18).setFill(); NSBezierPath(ovalIn: c).fill()
                glyph("checkmark", in: c, size: 9.5, color: OverlayView.cardGreen)
            } else {
                let o = NSBezierPath(ovalIn: c.insetBy(dx: 1.25, dy: 1.25)); o.lineWidth = 1.8
                (i == cur ? OverlayView.orange : NSColor(white: 1, alpha: 0.28)).setStroke(); o.stroke()
                if i == cur { OverlayView.orange.setFill(); NSBezierPath(ovalIn: c.insetBy(dx: 6, dy: 6)).fill() }
            }
            a.draw(with: CGRect(x: rect.minX + px + 32, y: y + 1, width: w - px * 2 - 32, height: rh), options: [.usesLineFragmentOrigin, .usesFontLeading])
            y += rh + 12
        }
    }

    override var isFlipped: Bool { true }

    private func box(_ s: String, font: NSFont, color: NSColor, maxWidth: CGFloat) -> (NSAttributedString, CGSize) {
        let p = NSMutableParagraphStyle(); p.alignment = .center; p.lineBreakMode = .byWordWrapping
        let a = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: p])
        let r = a.boundingRect(with: CGSize(width: maxWidth, height: 600), options: [.usesLineFragmentOrigin, .usesFontLeading])
        return (a, CGSize(width: ceil(r.width), height: ceil(r.height)))
    }

    private func pill(_ a: NSAttributedString, _ sz: CGSize, center: CGFloat, y: CGFloat, bg: NSColor, pad: CGFloat = 14) -> CGFloat {
        let rect = CGRect(x: center - sz.width / 2 - pad, y: y, width: sz.width + pad * 2, height: sz.height + pad)
        bg.setFill(); NSBezierPath(roundedRect: rect, xRadius: 14, yRadius: 14).fill()
        a.draw(with: CGRect(x: rect.minX + pad, y: rect.minY + pad / 2, width: sz.width, height: sz.height), options: [.usesLineFragmentOrigin, .usesFontLeading])
        return rect.maxY
    }

    // Things used by the status bar
    static let orange = NSColor(calibratedRed: 0.85, green: 0.44, blue: 0.24, alpha: 1)
    var typing = false             { didSet { needsDisplay = true } }      // while the text input field is showing over the bar
    private var started: Date?                                              // when work started (the timer starts)
    private var landed: Double?                                             // how long the job that just finished took
    private var ticker: Timer?
    // Statuses are set by other files (Agent, main).
    static let listeningWords: Set<String> = ["Listening"]
    static let stoppedWords: Set<String> = ["Stopped", "Error"]
    static let confirmWords: Set<String> = ["Awaiting OK", "Confirm?", "Confirm", "Confirming", "Needs OK", "Waiting for OK", "Awaiting confirmation"]
    static let idleWords: Set<String> = Set(["Idle", "Done", "Landed", "Ignored", "Skipped"]).union(listeningWords).union(stoppedWords).union(confirmWords)
    /// Where the text input field goes (window coordinates, top is 0)
    static func textRect(in bounds: CGRect) -> CGRect { CGRect(x: barOrigin.x + 36, y: barOrigin.y + 6, width: barSize.width - 36 - 112, height: 20) }

    func statusChanged() {
        let working = !OverlayView.idleWords.contains(status)
        if working, started == nil {
            started = Date(); landed = nil
            ticker = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.needsDisplay = true }
            // Velo cursor: follows the mouse while working
            cursorTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.trackCursor() }
            hideSystemCursor(true)
        } else if !working, let s = started, !OverlayView.confirmWords.contains(status) {
            landed = Date().timeIntervalSince(s); started = nil; ticker?.invalidate(); ticker = nil
            cursorTimer?.invalidate(); cursorTimer = nil; hideSystemCursor(false)
            if let c = cursor { cursor = nil; setNeedsDisplay(cursorRect(c)) }
        }
    }

    // ── Velo cursor ─────────────────────────────────────────────
    // While working, Velo's orange arrow mark is drawn over the system pointer to show that the hand moving right now is Velo's.
    private var cursor: CGPoint?
    private var cursorTimer: Timer?
    private func cursorRect(_ p: CGPoint) -> CGRect { CGRect(x: p.x - 24, y: p.y - 46, width: 48, height: 58) }
    private func trackCursor() {
        guard let win = window else { return }
        let m = NSEvent.mouseLocation
        let p = CGPoint(x: m.x - win.frame.minX, y: win.frame.maxY - m.y)       // to top-is-0 coordinates
        if let old = cursor, abs(old.x - p.x) < 0.5, abs(old.y - p.y) < 0.5 { return }
        if let old = cursor { setNeedsDisplay(cursorRect(old)) }
        cursor = p; if said.isEmpty { setNeedsDisplay(cursorRect(p)) } else { saidAnchor = p; needsDisplay = true }
    }
    /// Velo cursor: three chevrons (thin and faint at the top, thick and strong at the bottom). The tip of the lowest chevron is the click point. No text is attached.
    private func drawCursor(_ p: CGPoint) { OverlayView.paintCursor(p) }
    static func paintCursor(_ p: CGPoint) {
        let rows: [(tip: CGFloat, half: CGFloat, rise: CGFloat, w: CGFloat, c: NSColor)] = [
            (-21, 12.0, 9.5, 1.7, NSColor(calibratedRed: 0.93, green: 0.68, blue: 0.47, alpha: 1)),
            (-10.5, 12.5, 10.5, 3.2, NSColor(calibratedRed: 0.90, green: 0.57, blue: 0.33, alpha: 1)),
            (0, 13.0, 11.5, 5.2, NSColor(calibratedRed: 0.86, green: 0.46, blue: 0.18, alpha: 1)),
        ]
        func path(_ r: (tip: CGFloat, half: CGFloat, rise: CGFloat, w: CGFloat, c: NSColor), extra: CGFloat) -> NSBezierPath {
            let c = NSBezierPath(); let y = p.y + r.tip - r.w / 2
            c.move(to: CGPoint(x: p.x - r.half, y: y - r.rise)); c.line(to: CGPoint(x: p.x, y: y)); c.line(to: CGPoint(x: p.x + r.half, y: y - r.rise))
            c.lineWidth = r.w + extra; c.lineCapStyle = .round; c.lineJoinStyle = .round
            return c
        }
        // lay down a white outline and a shadow first so it shows on any background
        NSGraphicsContext.saveGraphicsState()
        let sh = NSShadow(); sh.shadowBlurRadius = 4; sh.shadowOffset = CGSize(width: 0, height: -1.5); sh.shadowColor = NSColor(white: 0, alpha: 0.35); sh.set()
        NSColor.white.withAlphaComponent(0.95).setStroke()
        for r in rows { path(r, extra: 2.4).stroke() }
        NSGraphicsContext.restoreGraphicsState()
        for r in rows { r.c.setStroke(); path(r, extra: 0).stroke() }
    }

    // While working, hide the Mac pointer so only the Velo cursor shows (tell the window server so a background app may hide it too)
    private var systemCursorHidden = false
    private func hideSystemCursor(_ hide: Bool) {
        guard hide != systemCursorHidden else { return }
        if hide {
            let cid = _CGSDefaultConnection()
            _ = CGSSetConnectionProperty(cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
            CGDisplayHideCursor(CGMainDisplayID())
        } else { CGDisplayShowCursor(CGMainDisplayID()) }
        systemCursorHidden = hide
    }

    private func symbol(_ name: String, _ color: NSColor, at p: CGPoint, size: CGFloat) {
        guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: .medium).applying(.init(paletteColors: [color]))) else { return }
        img.draw(in: CGRect(x: p.x - img.size.width / 2, y: p.y - img.size.height / 2, width: img.size.width, height: img.size.height),
                 from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    // Status bar: small and draggable. Its position is remembered for the next launch.
    static let barSize = CGSize(width: 330, height: 32)
    static var barOrigin: CGPoint = {
        let d = UserDefaults.standard, f = Screen.mainFrame
        if d.object(forKey: "barX") != nil { return CGPoint(x: min(max(d.double(forKey: "barX"), 0), f.width - 330), y: min(max(d.double(forKey: "barY"), 0), f.height - 32)) }
        return CGPoint(x: f.width / 2 - 165, y: 30)
    }()
    static var barRect: CGRect { CGRect(origin: barOrigin, size: barSize) }

    private func drawBar() -> CGFloat {
        let r = OverlayView.barRect, w = r.width, h = r.height
        let o = OverlayView.orange, ink = NSColor(white: 0.13, alpha: 1), dim = NSColor(white: 0.45, alpha: 1)
        NSGraphicsContext.saveGraphicsState()
        let sh = NSShadow(); sh.shadowBlurRadius = 14; sh.shadowOffset = CGSize(width: 0, height: -3); sh.shadowColor = NSColor(white: 0, alpha: 0.32); sh.set()
        NSColor(calibratedRed: 0.985, green: 0.975, blue: 0.955, alpha: 0.98).setFill()
        let body = NSBezierPath(roundedRect: r, xRadius: h / 2, yRadius: h / 2); body.fill()
        NSGraphicsContext.restoreGraphicsState()
        o.withAlphaComponent(0.55).setStroke(); body.lineWidth = 1; body.stroke()
        // Mark: three chevrons (Velo's own)
        let mx = r.minX + 19, my = r.midY
        for (i, a) in [CGFloat(0.35), 0.65, 1.0].enumerated() {
            let p = NSBezierPath(); let yy = my - 7.5 + CGFloat(i) * 5
            p.move(to: CGPoint(x: mx - 6, y: yy)); p.line(to: CGPoint(x: mx, y: yy + 4.5)); p.line(to: CGPoint(x: mx + 6, y: yy))
            p.lineWidth = 2.0; p.lineCapStyle = .round; p.lineJoinStyle = .round; o.withAlphaComponent(a).setStroke(); p.stroke()
        }
        // Middle: what was heard (a hint if nothing; the elapsed time if a job just finished)
        if !typing {
            let p = NSMutableParagraphStyle(); p.lineBreakMode = .byTruncatingHead
            var txt = heard.isEmpty ? "Speak or type" : heard
            if started != nil, !doing.isEmpty { txt = doing }
            if heard.isEmpty, let l = landed { txt = String(format: "Done · %.1fs", l) }
            NSAttributedString(string: txt, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .regular), .foregroundColor: heard.isEmpty ? dim : ink, .paragraphStyle: p])
                .draw(with: OverlayView.textRect(in: bounds).offsetBy(dx: 0, dy: 1), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
        // Right: microphone (orange while listening), status button
        let listening = OverlayView.listeningWords.contains(status)
        let hearing = listening || !heard.isEmpty && started == nil
        symbol(hearing ? "mic.fill" : "mic", hearing ? o : dim, at: CGPoint(x: r.maxX - 96, y: r.midY), size: 13)
        let bt = CGRect(x: r.maxX - 78, y: r.minY + 5, width: 72, height: h - 10)
        let fill: NSColor = OverlayView.stoppedWords.contains(status) ? .systemRed : listening ? NSColor(calibratedRed: 0.2, green: 0.62, blue: 0.4, alpha: 1) : o
        fill.setFill(); NSBezierPath(roundedRect: bt, xRadius: bt.height / 2, yRadius: bt.height / 2).fill()
        let label = status == "Idle" ? "Start" : status
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .bold), .foregroundColor: NSColor.white]
        var la = NSAttributedString(string: label, attributes: attrs)
        // While working, a status too long for the button gives way to the elapsed seconds (measured, so it works for any language)
        if let st = started, la.size().width > bt.width - 8 { la = NSAttributedString(string: String(format: "%.0fs", Date().timeIntervalSince(st)), attributes: attrs) }
        let ls = la.size()
        la.draw(at: CGPoint(x: bt.midX - ls.width / 2, y: bt.midY - ls.height / 2))
        return r.maxY
    }

    override func draw(_ dirty: NSRect) {
        let W = bounds.width, H = bounds.height, cx = W / 2
        let dark = NSColor(white: 0.08, alpha: 0.86)
        // Top: status bar (cream capsule: mark · VELO │ what was heard │ microphone · eye · status button)
        var y = drawBar() + 8
        let barCx = min(max(OverlayView.barRect.midX, 220), W - 220)
        for n in notes.suffix(4) {
            let (a, s) = box(n, font: .systemFont(ofSize: 14), color: .systemYellow, maxWidth: W * 0.4)
            y = pill(a, s, center: barCx, y: y, bg: dark, pad: 10) + 6
        }
        // Bottom: what the assistant says
        var by = H - 110
        if !question.isEmpty {
            let (a, s) = box("\(question)\n[ Yes / Enter = go ahead    No / Esc = cancel ]", font: .systemFont(ofSize: 22, weight: .bold), color: .white, maxWidth: W * 0.6)
            by -= s.height + 14
            _ = pill(a, s, center: cx, y: by, bg: NSColor(calibratedRed: 0.75, green: 0.25, blue: 0.1, alpha: 0.94))
            by -= 10
        }

        // Drawn marks: highlight boxes, arrows, labels
        NSColor.systemYellow.setStroke()
        for r in boxes { let b = NSBezierPath(roundedRect: r.insetBy(dx: -4, dy: -4), xRadius: 6, yRadius: 6); b.lineWidth = 3; b.stroke() }
        for (a, b) in arrows {
            let path = NSBezierPath(); path.lineWidth = 4; path.lineCapStyle = .round
            path.move(to: a); path.line(to: b)
            let ang = atan2(b.y - a.y, b.x - a.x)
            for d in [CGFloat.pi * 0.82, -CGFloat.pi * 0.82] { path.move(to: b); path.line(to: CGPoint(x: b.x + 18 * cos(ang + d), y: b.y + 18 * sin(ang + d))) }
            path.stroke()
        }
        // Underline: a slightly curved orange line, as if drawn by hand
        for (p, w) in unders {
            let path = NSBezierPath(); path.lineWidth = 3.5; path.lineCapStyle = .round
            path.move(to: CGPoint(x: p.x - 2, y: p.y + 1))
            path.curve(to: CGPoint(x: p.x + w + 2, y: p.y), controlPoint1: CGPoint(x: p.x + w * 0.3, y: p.y + 3.5), controlPoint2: CGPoint(x: p.x + w * 0.7, y: p.y - 1.5))
            OverlayView.clay.setStroke(); path.stroke()
        }
        NSColor.systemYellow.setStroke()
        if labels.count == 1, let (p, t) = labels.first {
            let (a, s) = box(t, font: .systemFont(ofSize: 15 * OverlayView.scale, weight: .semibold), color: OverlayView.ink, maxWidth: 360 * OverlayView.scale)
            _ = pill(a, s, center: min(max(p.x, s.width / 2 + 16), W - s.width / 2 - 16), y: min(max(p.y, 8), H - s.height - 24), bg: OverlayView.clay, pad: 8)
        } else if labels.count > 1 {
            let items = labels.sorted { $0.0.y < $1.0.y }.map { ($0.0, box($0.1, font: .systemFont(ofSize: 15 * OverlayView.scale, weight: .semibold), color: OverlayView.ink, maxWidth: 260 * OverlayView.scale)) }
            let colW = (items.map { $0.1.1.width }.max() ?? 0) + 24
            let maxX = items.map { $0.0.x }.max() ?? 0, minX = items.map { $0.0.x }.min() ?? 0
            let right = maxX + 150 + colW < W - 16 || minX - 150 - colW < 16
            let colX = right ? min(maxX + 150, W - colW - 16) : minX - 150 - colW
            let spread = maxX - minX > 380      // if the spots are far apart, do not align them in a column: put each label next to its own spot
            var ly: CGFloat = 0
            for (p, (a, sz)) in items {
                let ph = sz.height + 14
                let y = min(max(max(p.y - ph / 2, ly), 60), H - ph - 20); ly = y + ph + 10
                let own = p.x + 120 + sz.width + 24 < W - 16
                let right = spread ? own : right
                let rect = CGRect(x: spread ? (own ? p.x + 120 : p.x - 120 - sz.width - 24) : colX, y: y, width: sz.width + 24, height: ph)
                let e = CGPoint(x: right ? rect.minX : rect.maxX, y: rect.midY), d: CGFloat = right ? 1 : -1
                let c = NSBezierPath(); c.lineWidth = 2.2; c.lineCapStyle = .round; c.lineJoinStyle = .round
                let tip = CGPoint(x: p.x + d * 8, y: p.y)
                c.move(to: e); c.curve(to: tip, controlPoint1: CGPoint(x: e.x - d * 60, y: e.y), controlPoint2: CGPoint(x: tip.x + d * 60, y: tip.y))
                c.move(to: CGPoint(x: tip.x + d * 11, y: tip.y - 7)); c.line(to: tip); c.line(to: CGPoint(x: tip.x + d * 11, y: tip.y + 7))
                OverlayView.clay.setStroke(); c.stroke()
                OverlayView.clay.setFill(); NSBezierPath(roundedRect: rect, xRadius: ph / 2, yRadius: ph / 2).fill()
                a.draw(with: CGRect(x: rect.minX + 12, y: rect.minY + 7, width: sz.width, height: sz.height), options: [.usesLineFragmentOrigin, .usesFontLeading])
            }
        }
        // Warning: red border around something that looks like a scam
        for (r, t) in warns {
            let b = NSBezierPath(roundedRect: r.insetBy(dx: -6, dy: -6), xRadius: 8, yRadius: 8); b.lineWidth = 5
            NSColor.systemRed.setStroke(); b.stroke()
            NSColor.systemRed.withAlphaComponent(0.10).setFill(); b.fill()
            let (a, s) = box("⚠︎ " + t, font: .systemFont(ofSize: 16, weight: .bold), color: .white, maxWidth: 420)
            _ = pill(a, s, center: min(max(r.midX, s.width / 2 + 16), W - s.width / 2 - 16), y: min(r.maxY + 10, H - s.height - 24), bg: NSColor.systemRed.withAlphaComponent(0.95), pad: 8)
        }
        // Plan shown before acting: numbered spots + task list
        for (p, n) in planMarks {
            let c = CGRect(x: p.x - 15, y: p.y - 15, width: 30, height: 30)
            NSColor.systemBlue.withAlphaComponent(0.9).setFill(); NSBezierPath(ovalIn: c).fill()
            let a = NSAttributedString(string: "\(n)", attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .bold), .foregroundColor: NSColor.white])
            let sz = a.size(); a.draw(at: CGPoint(x: p.x - sz.width / 2, y: p.y - sz.height / 2))
        }
        if !planText.isEmpty {
            let (a, s) = box(planText, font: .systemFont(ofSize: 16, weight: .medium), color: .white, maxWidth: W * 0.5)
            by -= s.height + 14
            _ = pill(a, s, center: cx, y: by, bg: NSColor.systemBlue.withAlphaComponent(0.88))
        }
        // Pointing ring
        if let p = ring {
            let path = NSBezierPath(ovalIn: CGRect(x: p.x - 22, y: p.y - 22, width: 44, height: 44))
            path.lineWidth = 4; NSColor.systemOrange.setStroke(); path.stroke()
            if !ringLabel.isEmpty {
                let (a, s) = box(ringLabel, font: .systemFont(ofSize: 15, weight: .semibold), color: .white, maxWidth: 320)
                let lx = min(max(p.x, s.width / 2 + 20), W - s.width / 2 - 20)
                _ = pill(a, s, center: lx, y: min(p.y + 30, H - s.height - 30), bg: NSColor.systemOrange.withAlphaComponent(0.92), pad: 8)
            }
        }
        drawTodo()
        drawJobs()
        if !said.isEmpty { bubble(saidShown, near: cursor ?? saidAnchor ?? CGPoint(x: W / 2 - 200, y: H - 220), link: cursor != nil || saidAnchor != nil) }
        if !waiting.isEmpty {
            let (a, s) = box(waiting, font: .systemFont(ofSize: 15, weight: .semibold), color: OverlayView.ink, maxWidth: 320)
            _ = pill(a, s, center: 40 + s.width / 2 + 12, y: H - 96, bg: OverlayView.clay, pad: 12)
        }
        if let c = cursor { drawCursor(c) }      // Velo cursor on top of everything
    }
}

final class Overlay {
    let window: NSPanel
    let view = OverlayView()

    init() {
        let f = Screen.mainFrame
        window = NSPanel(contentRect: f, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.sharingType = ProcessInfo.processInfo.environment["VELO_DEBUG"] == "1" ? .readOnly : .none            // so the text we show does not end up in screenshots
        view.frame = CGRect(origin: .zero, size: f.size)
        window.contentView = view
        window.orderFrontRegardless()
    }

    private func ui(_ f: @escaping (OverlayView) -> Void) {
        if Thread.isMainThread { f(view) } else { DispatchQueue.main.async { f(self.view) } }
    }
    var micOn: (() -> Bool)?             // "Listening" is only shown while the microphone is really on
    func status(_ raw: String, _ col: NSColor) { let off = raw == "Listening" && micOn?() == false, s = off ? "Idle" : raw, c = off ? NSColor.systemGray : col; Remote.set("status", s); ui { $0.status = s; $0.statusColor = c; $0.statusChanged() } }
    func typing(_ on: Bool) { ui { $0.typing = on } }
    func heard(_ s: String) { Remote.set("heard", s); ui { $0.heard = s } }
    var onSay: ((String) -> Void)?
    private let slock = NSLock()
    private var saidNow = "", labelsNow = 0, todoNow = 0
    /// Text of the bubble showing right now (readable from any thread)
    var currentSaid: String { slock.lock(); defer { slock.unlock() }; return saidNow }
    /// Whether a bubble or label is showing / whether anything at all is showing, task list included
    var hasBubble: Bool { slock.lock(); defer { slock.unlock() }; return !saidNow.isEmpty || labelsNow > 0 }
    var hasAnything: Bool { slock.lock(); defer { slock.unlock() }; return !saidNow.isEmpty || labelsNow > 0 || todoNow > 0 }
    private func put(_ raw: String) { let s = raw.replacingOccurrences(of: NSHomeDirectory(), with: "~")      // a shared screen should not reveal the account name
        slock.lock(); saidNow = s; slock.unlock(); Remote.set("said", s); ui { $0.said = s }; if let f = onSay { DispatchQueue.main.async { f(s) } } }
    /// How long a bubble stays up: just long enough to read (2.5 s for short text, growing with length up to 9 s).
    /// 0.02 s per character for mostly-ASCII text, 0.045 s for dense scripts.
    static func readTime(_ s: String) -> Double { min(9, max(2.5, 1.2 + Double(s.count) * (OverlayView.mostlyASCII(s) ? 0.02 : 0.045))) }
    /// Shows a bubble. It types out a character at a time and stays until the next one arrives
    func say(_ s: String) { put(s) }      // stays up until the user speaks again (for brief notices use say(_:for:))
    /// A bubble that shows for a set time and then disappears
    func say(_ s: String, for sec: Double) { put(s); if !s.isEmpty { DispatchQueue.main.asyncAfter(deadline: .now() + sec) { if self.currentSaid == s { self.put("") } } } }
    /// Change the text style: grow is a factor applied to the current size, size is the font size (pt), color is a palette name ("" or orange = the default orange)
    func style(grow: CGFloat? = nil, size: CGFloat? = nil, color: String? = nil, reset: Bool = false) {
        ui { v in
            if reset { OverlayView.scale = 1; OverlayView.tintName = "" }
            if let g = grow { OverlayView.scale = min(2.4, max(0.7, OverlayView.scale * g)) }
            if let z = size { OverlayView.scale = min(2.4, max(0.7, z / 18)) }
            if let c = color { OverlayView.tintName = OverlayView.palette[c] == nil ? "" : c }
            UserDefaults.standard.set(Double(OverlayView.scale), forKey: "bubbleScale"); UserDefaults.standard.set(OverlayView.tintName, forKey: "bubbleColor")
            v.needsDisplay = true
        }
    }
    func todo(_ items: [String]) { slock.lock(); todoNow = items.count; slock.unlock(); ui { $0.todo = items.map { ($0, false) } } }
    func jobs(_ rows: [(n: Int, title: String, status: String, state: Int, sec: Int, tool: Bool)]) { ui { $0.jobs = rows } }
    func check(_ ns: [Int]) { ui { v in for n in ns where n >= 1 && n <= v.todo.count { v.todo[n - 1].done = true } } }
    /// Clears everything on screen (text, marks, task list)
    func clearAll() { say(""); clearMarks(); todo([]) }
    func ask(_ s: String) { Remote.set("question", s); ui { $0.question = s } }
    func point(_ p: CGPoint?, _ label: String = "") { ui { $0.ring = p; $0.ringLabel = label } }
    func note(_ s: String) { ui { $0.notes.append(s) } }
    func arrow(_ a: CGPoint, _ b: CGPoint) { ui { $0.arrows.append((a, b)) } }
    func highlight(_ r: CGRect) { ui { $0.boxes.append(r) } }
    func underline(_ p: CGPoint, _ w: CGFloat) { ui { $0.unders.append((p, w)) } }
    func label(_ p: CGPoint, _ t: String) { slock.lock(); labelsNow += 1; slock.unlock(); ui { $0.labels.append((p, t)) } }
    func warn(_ r: CGRect, _ t: String) { ui { $0.warns.append((r, t)) } }
    func plan(_ marks: [(CGPoint, Int)], _ text: String) { ui { $0.planMarks = marks; $0.planText = text } }
    func waiting(_ s: String) { ui { $0.waiting = s } }
    func doing(_ s: String) { Remote.set("doing", s); ui { $0.doing = s } }
    func moveBar(_ p: CGPoint) { OverlayView.barOrigin = p; ui { $0.needsDisplay = true } }
    func clearMarks() { slock.lock(); labelsNow = 0; slock.unlock(); ui { $0.warns = []; $0.planMarks = []; $0.planText = ""; $0.ring = nil; $0.ringLabel = ""; $0.notes = []; $0.waiting = ""; $0.unders = []; $0.arrows = []; $0.boxes = []; $0.labels = [] } }
}

@_silgen_name("_CGSDefaultConnection") private func _CGSDefaultConnection() -> Int32
@_silgen_name("CGSSetConnectionProperty") private func CGSSetConnectionProperty(_ cid: Int32, _ target: Int32, _ key: CFString, _ value: CFTypeRef) -> Int32
