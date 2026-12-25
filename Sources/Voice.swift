import Foundation
import Speech
import AVFoundation

/// Ears: transcribes microphone audio live with the Mac's speech recognition. When it goes quiet, cuts it off as one sentence and passes it on.
final class Voice {
    private let recognizer: SFSpeechRecognizer?
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var generation = 0
    private var text = ""
    private var lastChange = Date()
    private var timer: Timer?
    private var tapInstalled = false
    private let silence: Double

    var onPartial: ((String) -> Void)?
    var onFinal: ((String) -> Void)?
    private(set) var listening = false
    private var lastError = ""
    private var buffers = 0
    var onDevice = true
    private var firstWord: Date?         // when the current sentence's first word was recognized
    var onTrouble: ((String) -> Void)?   // hearing stopped working: say so instead of showing "Listening"
    private var fails = 0
    private var feeding = false          // while test audio is being fed, microphone audio is not mixed in

    init(cfg: Config) {
        recognizer = SFSpeechRecognizer(locale: Locale(identifier: cfg.locale))
        silence = cfg.silenceSec
        // A headset connected or removed while listening stops the audio engine: start it again with the new microphone
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            guard let self = self, self.listening, !self.engine.isRunning else { return }
            log("microphone changed"); self.stop(); self.engine.inputNode.removeTap(onBus: 0); self.tapInstalled = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { if let why = self.start() { self.onTrouble?(why) } }
        }
    }

    static func authorize(_ done: @escaping (Bool, String) -> Void) {
        SFSpeechRecognizer.requestAuthorization { s in
            guard s == .authorized else { DispatchQueue.main.async { done(false, "Speech Recognition permission is off. Allow Velo in System Settings > Privacy & Security.") }; return }
            AVCaptureDevice.requestAccess(for: .audio) { ok in
                DispatchQueue.main.async { done(ok, ok ? "" : "Microphone permission is off. Allow Velo in System Settings > Privacy & Security.") }
            }
        }
    }

    func start() -> String? {
        guard !listening else { return nil }
        guard let r = recognizer, r.isAvailable else { return "Speech recognition isn't available for this language." }
        let input = engine.inputNode
        let fmt = input.outputFormat(forBus: 0)
        guard fmt.sampleRate > 0, fmt.channelCount > 0 else { return "No microphone found." }
        if !tapInstalled {
            input.installTap(onBus: 0, bufferSize: 2048, format: fmt) { [weak self] buf, _ in self?.buffers += 1; if self?.feeding != true { self?.level(buf); VoiceLock.shared.push(buf); self?.request?.append(buf) } }
            tapInstalled = true
        }
        engine.prepare()
        do { try engine.start() } catch { return "Couldn't open the microphone: \(error.localizedDescription)" }
        listening = true
        begin()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self = self else { return }
            log("ears: \(self.buffers) audio buffers in 2.5s, format \(fmt.sampleRate)Hz \(fmt.channelCount)ch, recognizer available \(self.recognizer?.isAvailable == true), on-device \(self.recognizer?.supportsOnDeviceRecognition == true), authorization \(SFSpeechRecognizer.authorizationStatus().rawValue)")
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in self?.tick() }
        return nil
    }

    func stop() {
        guard listening else { return }
        listening = false
        timer?.invalidate(); timer = nil
        generation += 1
        task?.cancel(); task = nil
        request?.endAudio(); request = nil
        engine.stop()
        text = ""
    }

    /// For development: feeds an audio file in at real speaking speed instead of the microphone (tests the path from ears to agent)
    func feed(file: String) {
        guard listening, let f = try? AVAudioFile(forReading: URL(fileURLWithPath: file)) else { return }
        feeding = true
        DispatchQueue.global().async {
            defer { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.feeding = false } }
            let fmt = f.processingFormat, chunk = AVAudioFrameCount(fmt.sampleRate / 10)
            while let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: chunk), (try? f.read(into: buf, frameCount: chunk)) != nil, buf.frameLength > 0 {
                self.level(buf); VoiceLock.shared.push(buf)
                DispatchQueue.main.sync { self.request?.append(buf) }
                usleep(100_000)
            }
        }
    }

    private func begin() {
        generation += 1
        let gen = generation
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if onDevice, recognizer?.supportsOnDeviceRecognition == true { req.requiresOnDeviceRecognition = true }   // so audio never leaves the Mac
        request = req
        text = ""
        task = recognizer?.recognitionTask(with: req) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self = self, gen == self.generation, self.listening else { return }
                if let r = result {
                    self.fails = 0
                    let t = r.bestTranscription.formattedString
                    if t != self.text { if self.text.isEmpty { self.firstWord = Date() }; self.text = t; self.lastChange = Date(); self.onPartial?(t) }
                    if r.isFinal { self.flush() }
                } else if let e = error {
                    // if the same error repeats, log it once and do not retry immediately (avoids spinning)
                    let msg = "\((e as NSError).domain) \((e as NSError).code) \(e.localizedDescription)"
                    if msg != self.lastError { self.lastError = msg; log("speech recognition error: \(msg)  (on-device \(self.recognizer?.supportsOnDeviceRecognition == true))") }
                    if ![203, 216, 301, 1110].contains((e as NSError).code) { self.fails += 1 }      // those mean silence or our own cancel
                    if self.fails >= 6 {
                        self.fails = 0; self.lastError = ""; self.stop()
                        self.onTrouble?("I stopped hearing you: \(e.localizedDescription) Check that Dictation is on in System Settings > Keyboard, then press ⌥Space."); return
                    }
                    let t = self.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.text = ""
                    VoiceLock.shared.cut(since: self.firstWord); self.firstWord = nil
                    if !t.isEmpty { self.onFinal?(t) }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { if self.listening, gen == self.generation { self.begin() } }
                }
            }
        }
    }

    // The end of speech is detected by sound, not text: when the voice stops for `silence`, the recognizer is told "end" so the full sentence comes back right away.
    // (Watching only for the text to stop would cut "open Calculator" off at "open")
    private let lv = NSLock()
    private var floor: Float = 0.004, lastVoice = Date.distantPast, spoke = false
    private var ending: Date?

    private func level(_ buf: AVAudioPCMBuffer) {
        guard let ch = buf.floatChannelData?[0], buf.frameLength > 0 else { return }
        var sum: Float = 0
        for i in 0..<Int(buf.frameLength) { sum += ch[i] * ch[i] }
        let rms = (sum / Float(buf.frameLength)).squareRoot()
        lv.lock()
        if rms < floor * 2 { floor = floor * 0.95 + rms * 0.05 }            // slowly tracks the ambient noise floor
        if rms > max(0.01, floor * 3) { lastVoice = Date(); spoke = true }
        lv.unlock()
    }

    private func tick() {
        guard listening else { return }
        lv.lock(); let quiet = Date().timeIntervalSince(lastVoice), did = spoke; lv.unlock()
        if let e = ending {
            if Date().timeIntervalSince(e) > 1.2 { flush() }                  // if no final result arrives, go with what was heard so far
            return
        }
        // signal the end only when there is transcribed text (cutting on ambient noise alone would miss the first word)
        if did, !text.isEmpty, quiet > silence { ending = Date(); request?.endAudio(); return }
        if !text.isEmpty, Date().timeIntervalSince(lastChange) > 1.5 { flush() }   // safety net for when noise is too loud to detect the end
    }

    /// Passes on what was heard so far as one sentence and starts listening afresh
    private func flush() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        task?.cancel(); request?.endAudio()
        VoiceLock.shared.cut(since: firstWord); firstWord = nil
        lv.lock(); spoke = false; lv.unlock(); ending = nil
        if listening { begin() }
        if !t.isEmpty { onFinal?(t) }
    }
}
