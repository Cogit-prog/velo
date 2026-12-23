import SwiftUI
import Speech
import AVFoundation
import AVKit

@main struct VeloApp: App { var body: some Scene { WindowGroup { Home() } } }

let orange = Color(red: 0.86, green: 0.46, blue: 0.18)
struct Line: Codable, Identifiable, Equatable { var id = UUID(); var mine: Bool; var text: String }

/// The line to Velo on the Mac: sends what you say and fetches the current state about once a second.
@MainActor final class Link: ObservableObject {
    @Published var lines: [Line] = []
    @Published var online = false
    @Published var busy = false
    @Published var status = ""
    @Published var doing = ""
    @Published var question = ""
    @Published var target = UserDefaults.standard.string(forKey: "target") ?? "ipad" { didSet { UserDefaults.standard.set(target, forKey: "target") } }
    var small = false                    // floating as a small window: the Mac brings it back on top after opening an app
    private var n = -1, misses = 0
    private let base = Bundle.main.object(forInfoDictionaryKey: "VeloHost") as? String ?? "", key = Bundle.main.object(forInfoDictionaryKey: "VeloKey") as? String ?? ""
    init() { if let d = UserDefaults.standard.data(forKey: "lines"), let l = try? JSONDecoder().decode([Line].self, from: d) { lines = l } }

    private func call(_ method: String, _ path: String, _ body: [String: Any]? = nil) async -> [String: Any]? {
        guard let u = URL(string: "http://\(base)\(path)") else { return nil }
        var r = URLRequest(url: u, timeoutInterval: 6); r.httpMethod = method; r.setValue(key, forHTTPHeaderField: "X-Velo-Key")
        if let b = body { r.httpBody = try? JSONSerialization.data(withJSONObject: b) }
        guard let (d, res) = try? await URLSession.shared.data(for: r), (res as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }
    private func add(_ l: Line) {
        lines.append(l); if lines.count > 60 { lines.removeFirst(lines.count - 60) }
        if let d = try? JSONEncoder().encode(lines) { UserDefaults.standard.set(d, forKey: "lines") }
    }
    func poll() async {
        while !Task.isCancelled {
            if let s = await call("GET", "/state") {
                misses = 0; online = true
                busy = s["busy"] as? Bool ?? false; status = s["status"] as? String ?? ""; doing = s["doing"] as? String ?? ""; question = s["question"] as? String ?? ""
                let k = s["n"] as? Int ?? 0, t = s["said"] as? String ?? ""
                if n >= 0, k != n, !t.isEmpty, lines.last?.text != t { add(Line(mine: false, text: t)) }
                n = k
            } else { misses += 1; if misses > 1 { online = false; busy = false; question = "" } }
            try? await Task.sleep(nanoseconds: 800_000_000)
        }
    }
    func say(_ t: String) {
        let t = t.trimmingCharacters(in: .whitespacesAndNewlines); guard !t.isEmpty else { return }
        add(Line(mine: true, text: t))
        Task { if await call("POST", "/say", ["text": t, "target": target, "small": small, "device": here]) == nil { add(Line(mine: false, text: "I could not reach your Mac. Check that it is on, Velo is running, and Tailscale is on here.")) } else { busy = true } }
    }
    func stop() { Task { _ = await call("POST", "/stop") } }
    func confirm(_ ok: Bool) { question = ""; Task { _ = await call("POST", "/confirm", ["ok": ok]) } }
    func clear() { lines = []; UserDefaults.standard.removeObject(forKey: "lines") }
}

/// Ears: tap to start listening. Ends by itself after a short silence.
@MainActor final class Ear: ObservableObject {
    @Published var on = false
    @Published var text = ""
    @Published var level: CGFloat = 0
    @Published var problem = ""
    private let engine = AVAudioEngine(), rec = SFSpeechRecognizer() ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private var req: SFSpeechAudioBufferRecognitionRequest?, task: SFSpeechRecognitionTask?, timer: Timer?, last = Date(), run = 0
    var done: ((String) -> Void)?

    func toggle() { on ? finish() : begin() }
    /// Wait longer when the sentence is clearly not over ("open Safari and …")
    static func goesOn(_ t: String) -> Bool {
        let w = t.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().split(separator: " ").last.map(String.init) ?? ""
        return ["and", "then", "to", "the", "a", "an", "of", "for", "with", "in", "on", "my", "um", "uh", "so", "but", "or"].contains(w)
    }
    private func begin() {
        problem = ""
        SFSpeechRecognizer.requestAuthorization { a in
            AVAudioApplication.requestRecordPermission { m in
                Task { @MainActor in
                    guard a == .authorized, m else { self.problem = "Turn on Microphone and Speech Recognition in Settings > Apps > Velo."; return }
                    do { try self.listen() } catch { self.problem = "Could not start the microphone. Tap again."; self.close() }
                }
            }
        }
    }
    private func listen() throws {
        guard !on else { return }
        guard let rec = rec, rec.isAvailable else { problem = "Speech recognition is not available right now. Type instead."; return }
        let s = AVAudioSession.sharedInstance()
        try s.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers, .defaultToSpeaker]); try s.setActive(true, options: .notifyOthersOnDeactivation)
        let r = SFSpeechAudioBufferRecognitionRequest(); r.shouldReportPartialResults = true; req = r
        let node = engine.inputNode, f = node.outputFormat(forBus: 0)
        guard f.sampleRate > 0 else { throw NSError(domain: "velo", code: 1) }
        node.removeTap(onBus: 0)
        node.installTap(onBus: 0, bufferSize: 1024, format: f) { [weak self] b, _ in
            r.append(b)
            guard let c = b.floatChannelData?[0] else { return }
            var sum: Float = 0; for i in 0..<Int(b.frameLength) { sum += c[i] * c[i] }
            let v = CGFloat(min(1, sqrt(sum / Float(max(1, b.frameLength))) * 9))
            Task { @MainActor in self?.level = v }
        }
        engine.prepare(); try engine.start()
        run += 1; let my = run
        text = ""; on = true; last = Date()
        task = rec.recognitionTask(with: r) { [weak self] res, err in
            Task { @MainActor in
                guard let s = self, s.run == my, s.on else { return }
                if let t = res?.bestTranscription.formattedString, t != s.text { s.text = t; s.last = Date() }
                if err != nil || res?.isFinal == true { s.finish() }
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let s = self, s.on else { return }
                if Date().timeIntervalSince(s.last) > (s.text.isEmpty ? 7 : Ear.goesOn(s.text) ? 4 : 1.5) { s.finish() }
            }
        }
    }
    private func close() {
        timer?.invalidate(); timer = nil; engine.stop(); engine.inputNode.removeTap(onBus: 0)
        req?.endAudio(); task?.cancel(); req = nil; task = nil; on = false; level = 0; run += 1
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
    func finish() { guard on else { return }; let t = text; close(); text = ""; if !t.isEmpty { done?(t) } }
}

/// The Velo mark: three chevrons pointing down
struct Mark: View {
    var size: CGFloat, color = orange
    var body: some View {
        Canvas { c, s in
            let w = s.width
            for (i, a) in [(0.0, 0.055, 0.55), (1.0, 0.095, 0.8), (2.0, 0.15, 1.0)].enumerated() {
                let y = s.height * (0.36 + 0.235 * CGFloat(i)); var p = Path()
                p.move(to: CGPoint(x: w * 0.2, y: y - w * 0.24)); p.addLine(to: CGPoint(x: w * 0.5, y: y)); p.addLine(to: CGPoint(x: w * 0.8, y: y - w * 0.24))
                c.stroke(p, with: .color(color.opacity(a.2)), style: StrokeStyle(lineWidth: w * a.1, lineCap: .round, lineJoin: .round))
            }
        }.frame(width: size, height: size)
    }
}

/// The device this app runs on. A phone is always full screen, so it never uses the floating bar
let phone = UIDevice.current.userInterfaceIdiom == .phone, here = phone ? "iPhone" : "iPad"

/// iOS does not let an app shrink its own window, so when another app opens Velo floats as a small picture-in-picture window.
/// It shows what Velo is doing over any app. Pause in it means Stop; the expand button comes back to Velo.
@MainActor final class Mini: NSObject, ObservableObject, @preconcurrency AVPictureInPictureControllerDelegate, @preconcurrency AVPictureInPictureSampleBufferPlaybackDelegate {
    @Published var on = false
    let layer = AVSampleBufferDisplayLayer()
    private var pip: AVPictureInPictureController?, timer: Timer?, was = false
    private weak var link: Link?
    static var works: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    func ready(_ l: Link) {
        guard pip == nil, Mini.works else { return }
        link = l; layer.videoGravity = .resizeAspect
        let p = AVPictureInPictureController(contentSource: .init(sampleBufferDisplayLayer: layer, playbackDelegate: self))
        p.delegate = self; p.requiresLinearPlayback = true; pip = p; paint()
    }
    /// While Velo works on the device it floats by itself as soon as another app opens
    func follow(busy: Bool) {
        guard let p = pip else { return }
        if busy { awake() }
        p.canStartPictureInPictureAutomaticallyFromInline = busy
        p.invalidatePlaybackState()
        if !busy, !on { rest() }
    }
    func toggle() { guard let p = pip else { return }; if on { p.stopPictureInPicture() } else { awake(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { p.startPictureInPicture() } } }
    func back() { if on { pip?.stopPictureInPicture() } }

    private func awake() {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .moviePlayback); try? s.setActive(true)      // iOS floats a window only for an app that is playing; no sound is played
        if timer == nil { timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in Task { @MainActor in self?.paint() } } }
        paint()
    }
    private func rest() { timer?.invalidate(); timer = nil; try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }

    private func paint() {
        guard let l = link else { return }
        let ask = !l.question.isEmpty
        let line = !l.online ? "Not connected to your Mac" : ask ? l.question : l.busy ? (l.doing.isEmpty ? l.status : l.doing) : l.lines.last.map { $0.mine ? "Ready" : $0.text } ?? "Ready"
        let r = ImageRenderer(content: MiniCard(line: line, busy: l.busy, ask: ask, at: Date().timeIntervalSinceReferenceDate)); r.scale = 2
        guard let cg = r.cgImage else { return }
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, cg.width, cg.height, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferCGImageCompatibilityKey: true] as CFDictionary, &pb)
        guard let b = pb else { return }
        CVPixelBufferLockBaseAddress(b, [])
        CGContext(data: CVPixelBufferGetBaseAddress(b), width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(b), space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)?.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        CVPixelBufferUnlockBaseAddress(b, [])
        var f: CMFormatDescription?, sb: CMSampleBuffer?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: b, formatDescriptionOut: &f)
        guard let f = f else { return }
        var t = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: b, formatDescription: f, sampleTiming: &t, sampleBufferOut: &sb)
        guard let sb = sb else { return }
        if let a = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true) as? [NSMutableDictionary] { a.first?[kCMSampleAttachmentKey_DisplayImmediately] = true }
        if layer.status == .failed { layer.flush() }
        layer.enqueue(sb)
    }

    func pictureInPictureControllerWillStartPictureInPicture(_ c: AVPictureInPictureController) { on = true }
    func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) { on = false; if link?.busy != true { rest() } }
    func pictureInPictureController(_ c: AVPictureInPictureController, failedToStartPictureInPictureWithError e: Error) { on = false; NSLog("velo: small window: %@", "\(e)") }
    func pictureInPictureController(_ c: AVPictureInPictureController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler done: @escaping (Bool) -> Void) { done(true) }
    func pictureInPictureController(_ c: AVPictureInPictureController, setPlaying go: Bool) { if !go, link?.busy == true { link?.stop() } }
    func pictureInPictureControllerTimeRangeForPlayback(_ c: AVPictureInPictureController) -> CMTimeRange { CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity) }
    func pictureInPictureControllerIsPlaybackPaused(_ c: AVPictureInPictureController) -> Bool { link?.busy != true }
    func pictureInPictureController(_ c: AVPictureInPictureController, didTransitionToRenderSize s: CMVideoDimensions) {}
    func pictureInPictureController(_ c: AVPictureInPictureController, skipByInterval i: CMTime, completion done: @escaping () -> Void) { done() }
}
/// What the small window shows
struct MiniCard: View {
    let line: String, busy: Bool, ask: Bool, at: Double
    var body: some View {
        HStack(spacing: 12) {
            Mark(size: 44, color: ask ? .white : orange).offset(y: busy ? 2.5 * sin(at * 4) : 0)
            Text(ask ? "Open Velo to answer: " + line : line).font(.system(size: 18, weight: .semibold)).foregroundStyle(.white).lineLimit(3).minimumScaleFactor(0.7).frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.horizontal, 16).frame(width: 320, height: 100).background(ask ? orange : Color(red: 0.11, green: 0.11, blue: 0.13))
    }
}
/// The picture the small window grows out of (has to be on screen; hidden behind the Velo mark)
struct MiniHost: UIViewRepresentable {
    let mini: Mini
    final class V: UIView { var l: CALayer?; override func layoutSubviews() { super.layoutSubviews(); l?.frame = bounds } }
    func makeUIView(context: Context) -> V { let v = V(); v.l = mini.layer; v.layer.addSublayer(mini.layer); return v }
    func updateUIView(_ v: V, context: Context) {}
}

struct Home: View {
    @StateObject private var link = Link()
    @StateObject private var ear = Ear()
    @StateObject private var mini = Mini()
    @Environment(\.scenePhase) private var phase
    @State private var typed = ""
    @FocusState private var typing: Bool
    @State private var size = CGSize(width: 800, height: 1000)
    private var side: CGFloat { phone ? 118 : 160 }
    private var tiny: Bool { !phone && (size.width < 560 || size.height < 460) }

    var body: some View {
        Group { if tiny { small(size) } else { full } }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: tiny, initial: true) { _, t in link.small = t }
        // The window itself, without the keyboard: an open keyboard must not look like a small window
        .background(GeometryReader { g in Color.clear.onChange(of: g.size, initial: true) { _, z in size = z } }.ignoresSafeArea(.keyboard))
        .background(Color(.systemBackground))
        .background(WindowSize())
        .animation(.snappy(duration: 0.25), value: link.question)
        .task(id: phase != .background || mini.on) { if phase != .background || mini.on { await link.poll() } }
        .onChange(of: link.busy) { _, b in mini.follow(busy: b && link.target == "ipad" && !tiny) }
        .onChange(of: phase) { _, p in if p == .background, ear.on { ear.finish() }; if p == .active { mini.back() } }
        .onAppear { ear.done = { link.say($0) }; mini.ready(link) }
    }

    /// Small window: one bar, like Velo on the Mac, plus the answer
    private func small(_ z: CGSize) -> some View {
        let line = ear.on ? (ear.text.isEmpty ? "Listening" : ear.text) : !ear.problem.isEmpty ? ear.problem : !link.online ? "Not connected to your Mac" : link.busy ? (link.doing.isEmpty ? link.status : link.doing) : "What can I do?"
        return VStack(spacing: 10) {
            HStack(spacing: 10) {
                Mark(size: 26)
                Text(line).font(.subheadline.weight(.medium)).lineLimit(1).truncationMode(.head).foregroundStyle(link.online ? Color.primary : Color.red)
                Spacer(minLength: 4)
                Button { link.target = link.target == "ipad" ? "mac" : "ipad" } label: { Text(link.target == "ipad" ? here : "Mac").font(.caption.weight(.semibold)).padding(.horizontal, 10).padding(.vertical, 6).background(Color(.tertiarySystemFill), in: Capsule()) }.buttonStyle(.plain)
                if link.busy && !ear.on { Button { link.stop() } label: { Image(systemName: "stop.fill").font(.system(size: 15)).foregroundStyle(.white).frame(width: 38, height: 38).background(Color.red, in: Circle()) }.buttonStyle(.plain).accessibilityLabel("Stop") }
                Button { ear.toggle() } label: { Image(systemName: ear.on ? "stop.fill" : "mic.fill").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white).frame(width: 42, height: 42).background(ear.on ? Color.red : orange, in: Circle()).scaleEffect(1 + 0.14 * ear.level) }.buttonStyle(.plain).accessibilityLabel(ear.on ? "Stop listening" : "Speak")
            }.padding(.leading, 14).padding(.trailing, 7).padding(.vertical, 6)
                .background(Color(.systemBackground), in: Capsule()).overlay(Capsule().stroke(orange.opacity(0.55), lineWidth: 1.5)).shadow(color: .black.opacity(0.08), radius: 6, y: 2)
            if !link.question.isEmpty {
                Text(link.question).font(.subheadline.weight(.semibold)).multilineTextAlignment(.center)
                HStack(spacing: 10) {
                    Button { link.confirm(false) } label: { Text("No").frame(maxWidth: .infinity) }.buttonStyle(.bordered).tint(.secondary)
                    Button { link.confirm(true) } label: { Text("Yes, go ahead").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent).tint(orange)
                }
            } else if link.lines.last?.mine == false, let l = link.lines.last, !ear.on {
                ScrollView { Text(l.text).font(.subheadline).foregroundStyle(.white).padding(.horizontal, 14).padding(.vertical, 9).background(Color(red: 0.16, green: 0.36, blue: 0.80), in: RoundedRectangle(cornerRadius: 18, style: .continuous)).frame(maxWidth: .infinity) }
            }
            Spacer(minLength: 0)
        }.padding(.horizontal, 12).padding(.top, 36).frame(width: z.width, height: z.height, alignment: .top)
    }

    private var full: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Mark(size: 30).background(MiniHost(mini: mini).frame(width: 32, height: 10).opacity(0.02)); Text("Velo").font(.title2.weight(.bold))
                Spacer()
                Circle().fill(link.online ? .green : .red).frame(width: 9, height: 9)
                Text(link.online ? (phone ? "Connected" : "Connected to your Mac") : "Not connected").font(.subheadline).foregroundStyle(.secondary)
                if Mini.works { Button { mini.toggle() } label: { Image(systemName: "pip.enter").font(.title3) }.tint(.secondary).padding(.leading, 6).accessibilityLabel("Float as a small window") }
                Menu { Button("Clear conversation", role: .destructive) { link.clear() } } label: { Image(systemName: "ellipsis.circle").font(.title3) }.tint(.secondary).padding(.leading, 6)
            }.padding(.horizontal, 22).padding(.vertical, 14)
            Divider()
            talk
            if !link.question.isEmpty { ask }
            bottom
        }
    }

    private var talk: some View {
        ScrollViewReader { sc in
            ScrollView {
                LazyVStack(spacing: 12) {
                    if link.lines.isEmpty {
                        VStack(spacing: 10) {
                            Mark(size: 84).padding(.bottom, 8)
                            Text("What can I do for you?").font(.title.weight(.semibold))
                            Text("“Open Safari”\n“Find coffee near Pike Place in Maps”").font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center).lineSpacing(5)
                        }.padding(.top, 110)
                    }
                    ForEach(link.lines) { l in
                        HStack {
                            if l.mine { Spacer(minLength: 70) }
                            Text(l.text).font(.body).textSelection(.enabled).padding(.horizontal, 16).padding(.vertical, 11)
                                .foregroundStyle(l.mine ? Color.white : Color.primary)
                                .background(l.mine ? orange : Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                            if !l.mine { Spacer(minLength: 70) }
                        }.id(l.id)
                    }
                    if link.busy {
                        HStack(spacing: 10) { ProgressView(); Text(link.doing.isEmpty ? link.status : link.doing).font(.subheadline).foregroundStyle(.secondary); Spacer() }.padding(.leading, 6)
                    }
                    Color.clear.frame(height: 1).id("end")
                }.frame(maxWidth: 720).padding(20).frame(maxWidth: .infinity)
            }
            .onChange(of: link.lines) { withAnimation { sc.scrollTo("end") } }
            .onAppear { sc.scrollTo("end") }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private var ask: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Needs your OK", systemImage: "hand.raised.fill").font(.subheadline.weight(.semibold)).foregroundStyle(orange)
            Text(link.question).font(.title3.weight(.medium))
            HStack(spacing: 12) {
                Button { link.confirm(false) } label: { Text("No").frame(maxWidth: .infinity).padding(.vertical, 8) }.buttonStyle(.bordered).tint(.secondary)
                Button { link.confirm(true) } label: { Text("Yes, go ahead").frame(maxWidth: .infinity).padding(.vertical, 8) }.buttonStyle(.borderedProminent).tint(orange)
            }.font(.headline)
        }.padding(18).frame(maxWidth: 720).background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 24, style: .continuous)).padding(.horizontal, 20).padding(.bottom, 10)
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private var bottom: some View {
        VStack(spacing: 16) {
            Text(ear.on ? (ear.text.isEmpty ? "Listening" : ear.text) : ear.problem).font(ear.on ? .title3.weight(.medium) : .footnote).foregroundStyle(ear.on ? Color.primary : Color.red)
                .multilineTextAlignment(.center).frame(minHeight: ear.on ? 28 : 0).padding(.horizontal)
            HStack(spacing: phone ? 12 : 44) {
                Picker("", selection: $link.target) { Text(here).tag("ipad"); Text("Mac").tag("mac") }.pickerStyle(.segmented).frame(width: side)
                Button { typing = false; ear.toggle() } label: {
                    ZStack {
                        Circle().fill(orange.opacity(0.18)).frame(width: 84 + 46 * ear.level, height: 84 + 46 * ear.level).opacity(ear.on ? 1 : 0)
                        Circle().fill(ear.on ? Color.red : orange).frame(width: 84, height: 84)
                        Image(systemName: ear.on ? "stop.fill" : "mic.fill").font(.system(size: 34, weight: .semibold)).foregroundStyle(.white)
                    }.frame(width: 100, height: 100).animation(.easeOut(duration: 0.12), value: ear.level)
                }.buttonStyle(.plain).accessibilityLabel(ear.on ? "Stop listening" : "Speak")
                Button { link.stop() } label: { Label("Stop", systemImage: "xmark.octagon.fill").frame(width: side - 32) }.buttonStyle(.bordered).tint(.red).disabled(!link.busy).frame(width: side)
            }
            HStack(spacing: 10) {
                TextField("Type an instruction", text: $typed).focused($typing).submitLabel(.send).onSubmit(send).padding(.horizontal, 16).padding(.vertical, 11)
                    .background(Color(.secondarySystemBackground), in: Capsule())
                Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.system(size: 34)) }.tint(orange).disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
            }.frame(maxWidth: 720).padding(.horizontal, 20)
        }.padding(.top, 10).padding(.bottom, 16)
    }
    private func send() { link.say(typed); typed = "" }
}

/// Lets the window shrink down to little more than the bar
struct WindowSize: UIViewRepresentable {
    final class V: UIView {
        override func didMoveToWindow() { super.didMoveToWindow(); window?.windowScene?.sizeRestrictions?.minimumSize = CGSize(width: 320, height: 120) }
    }
    func makeUIView(context: Context) -> V { V() }
    func updateUIView(_ v: V, context: Context) {}
}
