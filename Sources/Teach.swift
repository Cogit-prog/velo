import AppKit

/// Watch and learn: while the user demonstrates, Velo notes what was clicked (by name) and the shortcuts used, then repeats them when asked the same thing.
/// Typed text is never recorded (it may include passwords or personal information).
enum Teach {
    static var active = false
    static var name = ""
    static var steps: [[String: Any]] = []
    static var lastApp = ""
    static var typed = 0

    /// English ways to start a lesson; the capture group holds the name of what is being taught
    private static let startPatterns = [
        #"^(?:(?:ok|okay|now|so|velo|hey velo)[, ]+)*(?:let me|i'?ll|i will|i'?m going to|i am going to|i'?m gonna|i want to|i'?d like to|let'?s)?\s*(?:show|teach) you(?: how)?(?: to| i)?\b[\s,:]*(.*)$"#,
        #"^(?:(?:ok|okay|now|so|velo|hey velo)[, ]+)*watch (?:me|how i|how to)\b[\s,:]*(.*)$"#,
        #"^(?:(?:ok|okay|now|so|velo|hey velo)[, ]+)*watch and learn\b[\s,:]*(.*)$"#]
    /// "let me show you how to X", "watch me X", "watch and learn" → the name to learn (may be empty)
    static func parseStart(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "’", with: "'")
        for p in startPatterns {
            guard let m = Routes.match(p, t) else { continue }
            var n = m[0].trimmingCharacters(in: CharacterSet(charactersIn: " ,.!~:"))
            for head in ["how to ", "how i ", "to "] where n.lowercased().hasPrefix(head) { n = String(n.dropFirst(head.count)); break }
            return n
        }
        return nil
    }
    /// "I'm done", "that's it", "all done" (short utterances only)
    static func isEnd(_ text: String) -> Bool {
        let k = Routes.key(text)
        return k.count <= 30 && (["done", "finished", "thatsit", "thatsall", "thatsitdone"].contains(k) || ["imdone", "iamdone", "alldone", "imfinished", "donenow", "doneshowing", "donelearning", "thatsitfornow", "thatsthewholething", "endofthelesson", "endlesson", "stoplearning", "stopwatching", "lessonover"].contains(where: { k.contains($0) }))
    }
    static func start(_ n: String) { active = true; name = n; steps = []; lastApp = ""; typed = 0 }

    /// Called on every click by the user (clicks made by Velo's own hands do not arrive here)
    static func click(at p: CGPoint) {
        guard active else { return }
        let app = NSWorkspace.shared.frontmostApplication?.bundleURL?.deletingPathExtension().lastPathComponent ?? Screen.frontApp   // the real app name ("Calculator"), not the localized one
        if app == "Velo" || app.isEmpty { return }
        if app != lastApp { steps.append(["type": "open", "app": app]); steps.append(["type": "wait", "sec": 0.6]); lastApp = app }
        let label = Guard.element(at: p).label.trimmingCharacters(in: .whitespaces)
        var s: [String: Any] = ["type": "click", "_label": label, "_px": Double(p.x), "_py": Double(p.y), "taught": true]
        if !label.isEmpty { s["find"] = label }
        else if let o = Hands.windowOrigin() { s["dx"] = Double(p.x - o.x); s["dy"] = Double(p.y - o.y) }
        steps.append(s); steps.append(["type": "wait", "sec": 0.4])
    }
    /// Record shortcuts only (keys pressed with ⌘, ⌃ or ⌥)
    static func key(_ e: NSEvent) {
        guard active else { return }
        let f = e.modifierFlags
        guard f.contains(.command) || f.contains(.control) || f.contains(.option) else {
            if e.keyCode == 36 { steps.append(["type": "key", "keys": "return"]) } else { typed += 1 }
            return
        }
        var parts: [String] = []
        if f.contains(.command) { parts.append("cmd") }; if f.contains(.control) { parts.append("ctrl") }
        if f.contains(.option) { parts.append("alt") }; if f.contains(.shift) { parts.append("shift") }
        guard let ch = e.charactersIgnoringModifiers?.lowercased(), !ch.isEmpty else { return }
        let names: [UInt16: String] = [36: "return", 48: "tab", 49: "space", 51: "delete", 53: "esc", 123: "left", 124: "right", 125: "down", 126: "up"]
        parts.append(names[e.keyCode] ?? ch)
        steps.append(["type": "key", "keys": parts.joined(separator: "+")]); steps.append(["type": "wait", "sec": 0.3])
    }
    /// Finish: save it as a route and return what to tell the user
    static func finish() -> String {
        active = false
        while let l = steps.last, l["type"] as? String == "wait" { steps.removeLast() }
        let clicks = steps.filter { $0["type"] as? String == "click" }.count
        guard !steps.isEmpty, !name.isEmpty else { return "I didn't learn anything. Say a name and show me again. (For example: \"let me show you how to send an email\")" }
        Routes.learn(name, steps: steps)
        // also learn the common ways of asking for it
        for v in [name + " please", "please " + name, "can you " + name, name + " for me"] { Routes.learn(v, steps: steps) }
        var msg = "Learned «\(name)»: \(clicks) click\(clicks == 1 ? "" : "s"), \(steps.count) step\(steps.count == 1 ? "" : "s") in all. Next time, just say «\(name)» and I'll do it."
        if typed > 0 { msg += "\nI did not record the \(typed) keystroke\(typed == 1 ? "" : "s") you typed (privacy)." }
        return msg
    }
}
