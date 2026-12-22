import AppKit
import AVFoundation
import CoreML
import CryptoKit

/// Voice lock (optional): Velo answers only to enrolled voices.
/// A small speaker model runs on this Mac, turns a spoken sentence into a 192-number fingerprint, and compares it with the saved one.
/// Nothing leaves the Mac; recordings are never stored, only the fingerprint (~/.velo/voice.json).
/// This is a convenience against TVs and bystanders, not a security boundary: a recording of your voice can pass.
final class VoiceLock {
    static let shared = VoiceLock()

    // Text shown to the user (kept in one place so it is easy to translate)
    struct S {
        static let lines = ["Hi Velo, this is my voice. Please remember how I sound.",
                            "Open my notes, check my calendar, and help me get things done.",
                            "From now on, listen only to me, and ignore everyone else."]
        static let kicker = "VOICE LOCK", step = "STEP %d OF %d", read = "Read this aloud", hearing = "Listening…", keep = "Keep going…", gotIt = "Got it"
        static let privacy = "Your voice never leaves this Mac. Only a numeric fingerprint is saved, never a recording."
        static let cancelHint = "Say “cancel” to stop"
        static let doneTitle = "Velo knows your voice", doneSub = "Voice lock is on. Say “voice lock off” to turn it off."
        static let retryTitle = "Let’s try that again", retrySub = "Those takes sounded too different. Read each line in your normal voice."
        static let needModel = "Voice lock needs a one-time 80 MB model from Velo’s GitHub release. It runs only on this Mac. Say “download it” to continue."
        static let downloading = "Downloading the voice model…", downloadFail = "The voice model could not be downloaded. Voice lock stays off."
        static let on = "Voice lock is on. I answer only to enrolled voices.", off = "Voice lock is off. I answer to anyone."
        static let noVoice = "No voice is enrolled yet. Say “set up voice lock”.", forgot = "Forgot every enrolled voice. Voice lock is off."
        static let cancelled = "Voice setup cancelled.", level = "Voice lock strictness: %@."
        static let broken = "The voice model could not be loaded, so voice lock is off for now."
    }

    // MARK: saved state  (~/.velo/voice.json)
    struct Saved: Codable { var enabled = false; var level = "normal"; var voices: [[Float]] = [] }
    private(set) var saved = Saved()
    static let file = Config.dir.appendingPathComponent("voice.json")
    static let modelDir = Config.dir.appendingPathComponent("voice/VeloVoice.mlmodelc")
    static let modelURL = "https://github.com/Cogit-prog/velo/releases/download/voice-model-v1/VeloVoice.mlmodelc.zip"
    static let modelSHA = "9c45f6af9b9ea0d8fa5c1f361ec33d9415112a241879d2e0593719b91b20d507"
    static func threshold(_ level: String) -> Float { level == "loose" ? 0.32 : level == "strict" ? 0.50 : 0.40 }

    var say: ((String) -> Void)?
    var needListen: (() -> Void)?            // enrollment needs the microphone on
    private(set) var enrolling = false
    private var wantDownload = false
    var active: Bool { saved.enabled && !saved.voices.isEmpty }
    var hasModel: Bool { FileManager.default.fileExists(atPath: VoiceLock.modelDir.appendingPathComponent("model.mil").path) }

    private init() {
        if let d = try? Data(contentsOf: VoiceLock.file), let s = try? JSONDecoder().decode(Saved.self, from: d) { saved = s }
    }
    private func save() { if let d = try? JSONEncoder().encode(saved) { try? d.write(to: VoiceLock.file, options: .atomic) } }

    // MARK: audio in  (called from the microphone tap, any thread)
    private let lk = NSLock()
    private var ring: [Float] = []                 // the last seconds of 16 kHz mono sound
    private var conv: AVAudioConverter?
    private var convFrom: AVAudioFormat?
    private let out16 = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    private var take: [Float] = []                 // enrollment: sound of the line being read
    private var level: Float = 0, floorLv: Float = 0.004, lastLoud = Date.distantPast, loudSec: Double = 0

    func push(_ buf: AVAudioPCMBuffer) {
        guard active || enrolling, buf.frameLength > 0 else { return }
        if conv == nil || convFrom != buf.format { conv = AVAudioConverter(from: buf.format, to: out16); convFrom = buf.format }
        guard let c = conv, let out = AVAudioPCMBuffer(pcmFormat: out16, frameCapacity: AVAudioFrameCount(Double(buf.frameLength) * 16000 / buf.format.sampleRate) + 64) else { return }
        var fed = false, err: NSError?
        c.convert(to: out, error: &err) { _, st in
            if fed { st.pointee = .noDataNow; return nil }
            fed = true; st.pointee = .haveData; return buf
        }
        guard err == nil, let p = out.floatChannelData?[0], out.frameLength > 0 else { return }
        let s = Array(UnsafeBufferPointer(start: p, count: Int(out.frameLength)))
        var sum: Float = 0; for v in s { sum += v * v }
        let rms = (sum / Float(s.count)).squareRoot()
        lk.lock()
        ring.append(contentsOf: s); if ring.count > 16000 * 12 { ring.removeFirst(ring.count - 16000 * 12) }
        if rms < floorLv * 2 { floorLv = floorLv * 0.95 + rms * 0.05 }
        level = rms
        if enrolling {
            take.append(contentsOf: s)
            if rms > max(0.01, floorLv * 3) { lastLoud = Date(); loudSec += Double(s.count) / 16000 }
        }
        lk.unlock()
    }

    /// The sound of the sentence that just ended (at most 12 s)
    private var segment: [Float] = []
    /// `since` = when the first word of the sentence was recognized; only the sound from just before that moment is judged,
    /// so a TV that was talking before the user spoke does not get mixed into the user's sentence
    func cut(since: Date? = nil) {
        lk.lock()
        var seg = ring
        if let t = since {
            let keep = Int((Date().timeIntervalSince(t) + 1.0) * 16000)
            if keep < seg.count { seg = Array(seg[(seg.count - keep)...]) }
        }
        segment = seg; ring.removeAll(keepingCapacity: true); lk.unlock()
    }

    // MARK: fingerprint
    private var model: MLModel?
    private var modelTried = false
    private func loadModel() -> MLModel? {
        if let m = model { return m }
        if modelTried || !hasModel { return nil }
        modelTried = true
        let cfg = MLModelConfiguration(); cfg.computeUnits = .cpuOnly
        model = try? MLModel(contentsOf: VoiceLock.modelDir, configuration: cfg)
        if model == nil { log("voice lock: model failed to load") }
        return model
    }

    /// Keep only the frames that carry speech (30 ms frames above the midpoint between the room floor and the loud parts)
    /// `loudOnly` keeps just the strongest frames: when a TV talks under the user, the nearer voice is the louder one
    static func speech(_ x: [Float], loudOnly: Bool = false) -> [Float] {
        let fr = 480, n = x.count / fr
        guard n > 4 else { return [] }
        var e = [Float](repeating: 0, count: n)
        for i in 0..<n { var s: Float = 0; for j in 0..<fr { let v = x[i * fr + j]; s += v * v }; e[i] = (s / Float(fr)).squareRoot() }
        let sorted = e.sorted(), lo = sorted[n / 10], hi = sorted[min(n - 1, n * 97 / 100)]
        guard hi > lo * 2.5, hi > 0.003 else { return [] }                  // no clear voice above the room noise
        let thr = loudOnly ? hi * 0.42 : max(0.004, (lo * hi).squareRoot())
        var out: [Float] = []; out.reserveCapacity(x.count)
        for i in 0..<n where e[i] > thr { out.append(contentsOf: x[(i * fr)..<((i + 1) * fr)]) }
        return out
    }

    /// 3-second windows for the model: short speech is repeated to fill one window, long speech is split with half overlap
    static func windows(_ x: [Float], size: Int = 48000) -> [[Float]] {
        guard !x.isEmpty else { return [] }
        if x.count <= size { var w = x; while w.count < size { w.append(contentsOf: x.prefix(size - w.count)) }; return [w] }
        var out: [[Float]] = [], i = 0
        while i + size <= x.count { out.append(Array(x[i..<(i + size)])); i += size / 2 }
        if out.count < 6, x.count - size > i - size / 2 { out.append(Array(x[(x.count - size)...])) }
        return Array(out.prefix(6))
    }

    static func unit(_ v: [Float]) -> [Float] { let n = v.reduce(0) { $0 + $1 * $1 }.squareRoot(); return n > 0 ? v.map { $0 / n } : v }
    static func cosine(_ a: [Float], _ b: [Float]) -> Float { guard a.count == b.count else { return 0 }; var s: Float = 0; for i in 0..<a.count { s += a[i] * b[i] }; return s }

    func embed(_ speech: [Float]) -> [Float]? {
        guard let m = loadModel() else { return nil }
        var acc = [Float](repeating: 0, count: 192), got = 0
        for w in VoiceLock.windows(speech) {
            guard let arr = try? MLMultiArray(shape: [1, 48000], dataType: .float32) else { continue }
            w.withUnsafeBufferPointer { src in arr.dataPointer.assumingMemoryBound(to: Float.self).update(from: src.baseAddress!, count: 48000) }
            guard let o = try? m.prediction(from: MLDictionaryFeatureProvider(dictionary: ["audio": arr])), let e = o.featureValue(for: "embedding")?.multiArrayValue, e.count == 192 else { continue }
            let p = e.dataPointer.assumingMemoryBound(to: Float.self)
            if e.dataType == .float32 { for i in 0..<192 { acc[i] += p[i] } } else { for i in 0..<192 { acc[i] += e[i].floatValue } }
            got += 1
        }
        return got > 0 ? VoiceLock.unit(acc) : nil
    }

    /// Is the sentence that just ended from an enrolled voice?  nil = lock is off (or cannot run), so everything passes
    func check() -> (pass: Bool, score: Float, speechSec: Double)? {
        guard active else { return nil }
        lk.lock(); let seg = segment; segment = []; lk.unlock()
        guard loadModel() != nil else { if !modelTried || model == nil { warnBroken() }; return nil }
        let sp = VoiceLock.speech(seg), sec = Double(sp.count) / 16000
        guard sec >= 0.25, let e = embed(sp) else { return (false, 0, sec) }
        var score = saved.voices.map { VoiceLock.cosine($0, e) }.max() ?? 0
        let loud = VoiceLock.speech(seg, loudOnly: true)
        if loud.count >= 16000 * 4 / 10, loud.count < sp.count * 9 / 10, let e2 = embed(loud) { score = max(score, saved.voices.map { VoiceLock.cosine($0, e2) }.max() ?? 0) }
        // very short words ("yes", "stop") carry less voice, so they get a little slack
        let thr = VoiceLock.threshold(saved.level) - (sec < 0.8 ? 0.06 : 0)
        return (score >= thr, score, sec)
    }
    private var warned = false
    private func warnBroken() { if !warned { warned = true; log("voice lock: model missing or broken, lock is off"); DispatchQueue.main.async { self.say?(S.broken) } } }

    /// Developer check: fingerprint similarity between sound files (first file = the enrolled voice)
    static func scoreFiles(_ paths: [String]) {
        func read(_ path: String) -> [Float] {
            guard let f = try? AVAudioFile(forReading: URL(fileURLWithPath: path)), let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)), (try? f.read(into: buf)) != nil,
                  let c = AVAudioConverter(from: f.processingFormat, to: shared.out16),
                  let out = AVAudioPCMBuffer(pcmFormat: shared.out16, frameCapacity: AVAudioFrameCount(Double(buf.frameLength) * 16000 / f.processingFormat.sampleRate) + 1024) else { return [] }
            var fed = false, err: NSError?
            c.convert(to: out, error: &err) { _, st in if fed { st.pointee = .endOfStream; return nil }; fed = true; st.pointee = .haveData; return buf }
            guard let p = out.floatChannelData?[0] else { return [] }
            return Array(UnsafeBufferPointer(start: p, count: Int(out.frameLength)))
        }
        guard let first = paths.first, let ref = shared.embed(speech(read(first))) else { print("model or first file missing"); return }
        for p in paths.dropFirst() {
            let sp = speech(read(p)), t0 = Date()
            if let e = shared.embed(sp) { print(String(format: "%.3f  %.1fs speech  %.0f ms  %@", cosine(ref, e), Double(sp.count) / 16000, Date().timeIntervalSince(t0) * 1000, (p as NSString).lastPathComponent)) } else { print("no speech  " + p) }
        }
    }

    // MARK: spoken settings
    /// Returns true when the sentence was a voice-lock command
    func handle(_ text: String) -> Bool {
        let low = text.lowercased(), k = low.filter { $0.isLetter }
        if wantDownload {
            wantDownload = false
            if ["downloadit", "download", "yes", "yesdownloadit", "goahead", "ok", "okay", "sure"].contains(k) || k.hasPrefix("downloadthe") { download(); return true }
        }
        guard text.count <= 48, k.contains("voice") else { return false }
        let setup = (k.contains("setup") || k.contains("enroll") || k.contains("learn") || k.contains("teach") || k.contains("register") || k.contains("add")) && (k.contains("voicelock") || k.contains("myvoice") || k.contains("avoice") || k.contains("anothervoice") || k.contains("voiceid"))
        if setup { begin(adding: k.contains("add") || k.contains("another")); return true }
        if k.contains("forget") && (k.contains("myvoice") || k.contains("voices") || k.contains("thevoice")) { saved = Saved(); save(); say?(S.forgot); log("voice lock: forgot voices"); return true }
        guard k.contains("voicelock") else { return false }
        if k.hasSuffix("off") || k.contains("turnoff") || k.contains("disable") || k.contains("unlock") { saved.enabled = false; save(); say?(S.off); log("voice lock: off"); return true }
        for lv in ["loose", "normal", "strict"] where k.hasSuffix(lv) { saved.level = lv; save(); say?(String(format: S.level, lv)); log("voice lock: level \(lv)"); return true }
        if k.hasSuffix("on") || k.contains("turnon") || k.contains("enable") {
            if saved.voices.isEmpty { begin(adding: false) } else if !hasModel { askDownload() } else { saved.enabled = true; save(); say?(S.on); log("voice lock: on") }
            return true
        }
        return false
    }

    // MARK: model download (asked first, checked after)
    private func askDownload() { wantDownload = true; say?(S.needModel) }
    private func download() {
        say?(S.downloading); log("voice lock: downloading model")
        guard let url = URL(string: VoiceLock.modelURL) else { return }
        URLSession.shared.downloadTask(with: url) { tmp, resp, _ in
            var ok = false
            if let tmp = tmp, (resp as? HTTPURLResponse)?.statusCode == 200, let d = try? Data(contentsOf: tmp),
               SHA256.hash(data: d).map({ String(format: "%02x", $0) }).joined() == VoiceLock.modelSHA {
                let dir = VoiceLock.modelDir.deletingLastPathComponent()
                try? FileManager.default.removeItem(at: dir); try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto"); p.arguments = ["-x", "-k", tmp.path, dir.path]
                try? p.run(); p.waitUntilExit(); ok = p.terminationStatus == 0 && self.hasModel
            }
            DispatchQueue.main.async {
                self.modelTried = false
                if ok { log("voice lock: model ready"); self.begin(adding: !self.saved.voices.isEmpty) } else { log("voice lock: download failed"); self.say?(S.downloadFail) }
            }
        }.resume()
    }

    // MARK: enrollment
    private var panel: NSPanel?
    private var view: EnrollView?
    private var timer: Timer?
    private var step = 0, prints: [[Float]] = [], adding = false, stepStart = Date()

    func begin(adding: Bool) {
        guard !enrolling else { return }
        guard hasModel else { askDownload(); return }
        guard loadModel() != nil else { say?(S.broken); return }
        self.adding = adding; step = 0; prints = []
        say?(""); needListen?()
        let v = EnrollView(frame: CGRect(x: 0, y: 0, width: 1040, height: 600))
        let p = NSPanel(contentRect: v.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true; p.level = .statusBar; p.contentView = v
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        if let f = NSScreen.main?.visibleFrame { p.setFrameOrigin(CGPoint(x: f.midX - 520, y: f.midY - 300)) }
        p.alphaValue = 0; p.orderFrontRegardless(); NSAnimationContext.runAnimationGroup { $0.duration = 0.25; p.animator().alphaValue = 1 }
        panel = p; view = v
        startStep()
        lk.lock(); enrolling = true; lk.unlock()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.tick() }
        log("voice lock: enrollment started")
    }

    private func startStep() {
        lk.lock(); take = []; loudSec = 0; lastLoud = .distantPast; lk.unlock()
        stepStart = Date()
        view?.show(step: step, total: S.lines.count, line: S.lines[step])
    }

    static let needSec = 2.4
    private func tick() {
        guard enrolling, let v = view, v.mode == .reading else { return }
        lk.lock(); let lv = level, fl = floorLv, loud = loudSec, quiet = Date().timeIntervalSince(lastLoud); lk.unlock()
        v.feed(level: min(1, max(0, (lv - fl) / 0.08)), progress: min(1, loud / VoiceLock.needSec), speaking: quiet < 0.35)
        if (loud >= VoiceLock.needSec && quiet > 0.9) || loud >= 9 { finishStep() }
    }

    private func finishStep() {
        lk.lock(); let x = take; take = []; loudSec = 0; lk.unlock()
        view?.flash(S.gotIt)
        DispatchQueue.global(qos: .userInitiated).async {
            let e = self.embed(VoiceLock.speech(x))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                guard self.enrolling else { return }
                if let e = e { self.prints.append(e) }
                self.step += 1
                if self.step < S.lines.count { self.startStep() } else { self.finish() }
            }
        }
    }

    private func finish() {
        // the takes must agree with each other, otherwise something other than one calm voice was recorded
        var worst: Float = 1
        for i in 0..<prints.count { for j in (i + 1)..<max(i + 1, prints.count) { worst = min(worst, VoiceLock.cosine(prints[i], prints[j])) } }
        guard prints.count == S.lines.count, worst >= 0.45 else {
            log("voice lock: enrollment takes disagree (\(prints.count) takes, worst \(worst))")
            view?.result(title: S.retryTitle, sub: S.retrySub, ok: false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) { guard self.enrolling else { return }; self.step = 0; self.prints = []; self.startStep() }
            return
        }
        var mean = [Float](repeating: 0, count: 192)
        for p in prints { for i in 0..<192 { mean[i] += p[i] } }
        if !adding { saved.voices = [] }
        saved.voices.append(VoiceLock.unit(mean)); saved.enabled = true; save()
        log("voice lock: enrolled voice #\(saved.voices.count) (takes agree \(String(format: "%.2f", worst)))")
        view?.result(title: S.doneTitle, sub: S.doneSub, ok: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) { self.close() }
    }

    /// Words heard during enrollment are not instructions (only "cancel" is)
    func heardWhileEnrolling(_ text: String) {
        let k = text.lowercased().filter { $0.isLetter }
        if ["cancel", "cancelit", "stop", "nevermind", "quit"].contains(k) { close(); say?(S.cancelled); log("voice lock: enrollment cancelled") }
    }

    private func close() {
        lk.lock(); enrolling = false; take = []; lk.unlock()
        timer?.invalidate(); timer = nil
        if let p = panel { NSAnimationContext.runAnimationGroup({ $0.duration = 0.3; p.animator().alphaValue = 0 }, completionHandler: { p.orderOut(nil) }) }
        panel = nil; view = nil
    }
}

/// The enrollment card: one big line to read, a live level meter and a progress ring
final class EnrollView: NSView {
    enum Mode { case reading, flash, result }
    private(set) var mode = Mode.reading
    private var step = 0, total = 3, line = "", flashText = "", title = "", sub = "", ok = true
    private var bars = [CGFloat](repeating: 0, count: 44), progress: CGFloat = 0, shown: CGFloat = 0, speaking = false, born = Date()
    override var isFlipped: Bool { true }

    func show(step: Int, total: Int, line: String) { self.step = step; self.total = total; self.line = line; mode = .reading; progress = 0; shown = 0; born = Date(); needsDisplay = true }
    func feed(level: Float, progress: Double, speaking: Bool) {
        bars.removeFirst(); bars.append(CGFloat(level)); self.progress = CGFloat(progress); shown += (self.progress - shown) * 0.25; self.speaking = speaking; needsDisplay = true
    }
    func flash(_ s: String) { flashText = s; mode = .flash; shown = 1; needsDisplay = true }
    func result(title: String, sub: String, ok: Bool) { self.title = title; self.sub = sub; self.ok = ok; mode = .result; born = Date(); needsDisplay = true }

    private static let warm = NSColor(srgbRed: 1.0, green: 0.48, blue: 0.27, alpha: 1), rose = NSColor(srgbRed: 0.96, green: 0.33, blue: 0.52, alpha: 1)
    private static func font(_ size: CGFloat, _ w: NSFont.Weight) -> NSFont { NSFont.systemFont(ofSize: size, weight: w) }
    private func text(_ s: String, _ f: NSFont, _ c: NSColor, in r: CGRect, kern: CGFloat = 0, line: CGFloat = 0) {
        let p = NSMutableParagraphStyle(); p.alignment = .center; p.lineBreakMode = .byWordWrapping; if line > 0 { p.lineSpacing = line }
        NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: c, .paragraphStyle: p, .kern: kern]).draw(with: r, options: [.usesLineFragmentOrigin])
    }

    override func draw(_ dirty: CGRect) {
        let r = bounds.insetBy(dx: 20, dy: 20), card = NSBezierPath(roundedRect: r, xRadius: 34, yRadius: 34)
        NSGraphicsContext.saveGraphicsState()
        let sh = NSShadow(); sh.shadowBlurRadius = 40; sh.shadowOffset = CGSize(width: 0, height: -14); sh.shadowColor = NSColor(white: 0, alpha: 0.55); sh.set()
        NSColor(srgbRed: 0.055, green: 0.058, blue: 0.075, alpha: 0.985).setFill(); card.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.saveGraphicsState(); card.addClip()
        NSGradient(colors: [EnrollView.warm.withAlphaComponent(0.20), EnrollView.rose.withAlphaComponent(0.05), .clear])?.draw(fromCenter: CGPoint(x: r.midX, y: r.minY - 60), radius: 0, toCenter: CGPoint(x: r.midX, y: r.minY - 60), radius: 620, options: [])
        NSGraphicsContext.restoreGraphicsState()
        NSColor(white: 1, alpha: 0.12).setStroke(); let edge = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 33.5, yRadius: 33.5); edge.lineWidth = 1; edge.stroke()

        if mode == .result {
            let c = CGPoint(x: r.midX, y: r.minY + 190), t = min(1, CGFloat(Date().timeIntervalSince(born)) / 0.5)
            let ring = NSBezierPath(); ring.appendArc(withCenter: c, radius: 58, startAngle: -90, endAngle: -90 + 360 * t); ring.lineWidth = 6; ring.lineCapStyle = .round
            (ok ? EnrollView.warm : NSColor(white: 1, alpha: 0.5)).setStroke(); ring.stroke()
            let mark = NSBezierPath(); mark.lineWidth = 7; mark.lineCapStyle = .round; mark.lineJoinStyle = .round
            if ok { mark.move(to: CGPoint(x: c.x - 24, y: c.y + 2)); mark.line(to: CGPoint(x: c.x - 7, y: c.y + 19)); mark.line(to: CGPoint(x: c.x + 26, y: c.y - 17)) }
            else { mark.appendArc(withCenter: c, radius: 22, startAngle: 40, endAngle: 320) }
            NSColor(white: 1, alpha: t).setStroke(); mark.stroke()
            text(title, EnrollView.font(46, .bold), .white, in: CGRect(x: r.minX + 60, y: r.minY + 290, width: r.width - 120, height: 64), kern: -1.2)
            text(sub, EnrollView.font(21, .medium), NSColor(white: 1, alpha: 0.62), in: CGRect(x: r.minX + 100, y: r.minY + 364, width: r.width - 200, height: 70))
            if Date().timeIntervalSince(born) < 0.6 { DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 30) { self.needsDisplay = true } }
            return
        }

        // header: kicker · step dots
        text(VoiceLock.S.kicker + "  ·  " + String(format: VoiceLock.S.step, step + 1, total), EnrollView.font(15, .bold), EnrollView.warm, in: CGRect(x: r.minX, y: r.minY + 44, width: r.width, height: 22), kern: 2.4)
        for i in 0..<total {
            let d = CGRect(x: r.midX - CGFloat(total) * 13 + CGFloat(i) * 26 + 4, y: r.minY + 80, width: 18, height: 5)
            (i < step ? EnrollView.warm : i == step ? NSColor.white : NSColor(white: 1, alpha: 0.2)).setFill(); NSBezierPath(roundedRect: d, xRadius: 2.5, yRadius: 2.5).fill()
        }
        text(mode == .flash ? flashText : (speaking ? (progress > 0.55 ? VoiceLock.S.keep : VoiceLock.S.hearing) : VoiceLock.S.read), EnrollView.font(21, .semibold), NSColor(white: 1, alpha: mode == .flash ? 0.95 : 0.6), in: CGRect(x: r.minX, y: r.minY + 112, width: r.width, height: 28))

        // the line to read, big
        let appear = min(1, CGFloat(Date().timeIntervalSince(born)) / 0.35)
        text("“" + line + "”", EnrollView.font(50, .bold), NSColor(white: 1, alpha: 0.35 + 0.65 * appear), in: CGRect(x: r.minX + 70, y: r.minY + 168, width: r.width - 140, height: 200), kern: -1.3, line: 6)

        // live level meter
        let n = bars.count, bw: CGFloat = 7, gap: CGFloat = 6, x0 = r.midX - (CGFloat(n) * (bw + gap) - gap) / 2, cy = r.minY + 420
        for i in 0..<n {
            let h = max(6, bars[i] * 84), fr = CGFloat(i) / CGFloat(n - 1)
            let col = NSColor(srgbRed: 1.0 - 0.04 * fr, green: 0.48 - 0.15 * fr, blue: 0.27 + 0.25 * fr, alpha: bars[i] > 0.04 ? 0.95 : 0.28)
            col.setFill(); NSBezierPath(roundedRect: CGRect(x: x0 + CGFloat(i) * (bw + gap), y: cy - h / 2, width: bw, height: h), xRadius: 3.5, yRadius: 3.5).fill()
        }
        // progress track
        let track = CGRect(x: r.midX - 210, y: r.minY + 486, width: 420, height: 6)
        NSColor(white: 1, alpha: 0.12).setFill(); NSBezierPath(roundedRect: track, xRadius: 3, yRadius: 3).fill()
        if shown > 0.01 {
            let fill = CGRect(x: track.minX, y: track.minY, width: track.width * shown, height: 6)
            NSGraphicsContext.saveGraphicsState(); NSBezierPath(roundedRect: fill, xRadius: 3, yRadius: 3).addClip()
            NSGradient(starting: EnrollView.warm, ending: EnrollView.rose)?.draw(in: track, angle: 0); NSGraphicsContext.restoreGraphicsState()
        }
        text(VoiceLock.S.privacy, EnrollView.font(14, .medium), NSColor(white: 1, alpha: 0.42), in: CGRect(x: r.minX + 60, y: r.maxY - 62, width: r.width - 120, height: 20))
        text(VoiceLock.S.cancelHint, EnrollView.font(13, .medium), NSColor(white: 1, alpha: 0.28), in: CGRect(x: r.minX + 60, y: r.maxY - 38, width: r.width - 120, height: 18))
    }
}
