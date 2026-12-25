import AppKit

/// Crew: say "in the background, ..." and Velo splits into several crew members that work at the same time without touching the screen or mouse.
/// Each crew member is a Claude Code that works directly on files and the terminal (it finishes with code, not by clicking buttons).
/// A job done once is left behind as `rerun.sh`; after "save it as a tool" it runs right away next time, without the brain.
final class Crew {
    static let shared = Crew()
    struct Job {
        var n: Int, title: String, task: String, dir: String
        var state = 0                       // -1 waiting for consent, 0 queued, 1 working, 2 done, 3 failed, 4 stopped
        var status = "Queued", summary = ""
        var start = Date(), end: Date?
        var proc: Process?
        var tool = false                    // whether it left a reusable `rerun.sh`
        var isTool = false                  // whether this job runs a saved tool (no brain)
    }
    private var jobs: [Job] = []
    private var counter = 0
    private let lock = NSLock()
    private var cfg: Config?
    private weak var overlay: Overlay?
    private var timer: Timer?
    private let queue = DispatchQueue(label: "velo.crew", attributes: .concurrent)
    static let maxAtOnce = 3
    static let script = "rerun.sh"

    func setup(cfg: Config, overlay: Overlay?) { self.cfg = cfg; self.overlay = overlay }

    // ── Understanding speech (handled directly, without asking the brain; accepted even while Velo is busy) ──
    static let starters = ["in the background", "background:", "background,", "have the crew", "ask the crew to", "ask the crew", "tell the crew to", "tell the crew", "get the crew to", "let the crew"]
    /// First words that mean the sentence is a question or a command about the crew, not a job to hand over
    static let notTasks: Set<String> = ["what", "whats", "who", "whos", "is", "are", "anything", "how", "why", "which", "stop", "cancel", "kill", "show"]
    /// "in the background, sort my downloads" / "have the crew sort my downloads" / "sort my downloads in the background" → the job to hand over. Otherwise nil.
    static func parseAssign(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        func isTask(_ rest: String) -> Bool {
            guard rest.count >= 4, !rest.contains("?") else { return false }
            return !notTasks.contains(Routes.words(rest).first ?? "")
        }
        for s in starters {
            guard let r = t.range(of: s, options: [.caseInsensitive, .anchored]) else { continue }
            // an English starter must end at a word boundary ("in the backgrounds…" is not a starter)
            if let last = s.unicodeScalars.last, last.isASCII, CharacterSet.letters.contains(last), let next = t[r.upperBound...].unicodeScalars.first, CharacterSet.alphanumerics.contains(next) { continue }
            let rest = String(t[r.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " ,.:"))
            if isTask(rest) { return rest }
        }
        // English word order: "<task> in the background"
        let body = t.trimmingCharacters(in: CharacterSet(charactersIn: " .!"))
        if let r = body.range(of: " in the background", options: [.caseInsensitive, .anchored, .backwards]) {
            let rest = String(body[..<r.lowerBound]).trimmingCharacters(in: CharacterSet(charactersIn: " ,.:"))
            if rest.count >= 8, isTask(rest) { return rest }
        }
        return nil
    }
    /// "save it as the receipt sorter tool" / "save this as receipts" → the name (empty means use the job title). Nil when it is not a request to save.
    static func parseSave(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if Routes.match(#"^(?:please )?(?:make|turn) (?:it|this|that) (?:into )?a tool[\s.!]*$"#, t) != nil { return "" }
        if let m = Routes.match(#"^(?:please )?(?:save|keep|store) (?:(?:it|this|that|this one|that one|the last one) )?as (?:an? |the )?(.+?)[\s.!]*$"#, t) {
            var name = m[0]
            if ["tool", "new tool"].contains(name.lowercased()) { return "" }
            if name.lowercased().hasSuffix(" tool") { name = String(name.dropLast(5)) }
            return name.trimmingCharacters(in: .whitespaces)
        }
        return nil
    }
    static func people(_ n: Int) -> String { n == 1 ? "1 crew member" : "\(n) crew members" }

    /// Handles anything said about the crew or tools; returns true if it did
    func handle(_ said: String) -> Bool {
        let text = Race.bare(said)                          // from the iPhone or iPad it arrives as "on my Mac, yes"
        let low = text.lowercased(), k = Routes.key(low), w = Set(Routes.words(low))
        func has(_ list: [String]) -> Bool { list.contains(where: { w.contains($0) }) }
        // While a crew is waiting for consent: "yes" → start, "no" → drop it
        if Routes.short(text, 20), hasPending {
            if Agent.saysNo(low) { dropPending(); overlay?.say("OK, I didn't hand it to the Crew.", for: 4); return true }
            if Agent.saysYes(low) { approve(); return true }
        }
        if let task = Crew.parseAssign(text) { assign(task); return true }
        // "save this as <name>" without the word "tool" only counts when a finished job is waiting to be saved (it could be meant for an app otherwise)
        if let name = Crew.parseSave(text), w.contains("tool") || hasSavable { overlay?.say(saveTool(named: name), for: 9); return true }
        if Routes.short(text, 35), has(["crew", "background", "workers"]) && has(["stop", "cancel", "halt", "kill"]) {
            let n = cancelAll(); overlay?.say(n > 0 ? "Stopped \(Crew.people(n))." : "No crew is working right now.", for: 5); return true
        }
        // "play it", "play both", "show me the videos": the finished job's videos and pictures, side by side in a Velo window
        // (after a restart there is no job in memory, so the newest job folder on disk is used)
        if Routes.short(text, 40), has(["play", "watch", "preview"]) || (has(["show", "see"]) && has(["video", "videos", "vlog", "vlogs", "film", "clip", "clips", "picture", "pictures"])) {
            var dir = lastDone()?.dir, title = lastDone()?.title ?? "Crew result"
            if dir == nil {
                let root = ((cfg?.codeDir ?? "~/Desktop/velo_work") as NSString).expandingTildeInPath
                let newest = ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []).filter { $0.hasPrefix("Crew_") }.sorted().last
                if let n = newest { dir = root + "/" + n; title = n.split(separator: "_").dropFirst(4).joined(separator: " ") }
            }
            if let d = dir, let md = Preview.mediaDir(d) {
                overlay?.say(""); Preview.present(dir: md, title: title.isEmpty ? "Crew result" : title); log("crew preview  \(title)"); return true
            }
        }
        if Routes.short(text, 40), has(["results", "result", "crew"]) && has(["show", "open", "where", "see"]), let d = lastDone()?.dir {
            NSWorkspace.shared.open(URL(fileURLWithPath: d)); return true
        }
        if Routes.short(text, 30), has(["tools", "tool"]) && has(["list", "show", "what", "which"]) && !has(["run", "rerun"]) {
            let t = Crew.tools(cfg)
            overlay?.say(t.isEmpty ? "No saved tools yet. After the Crew finishes a job, say \"save it as the ○○ tool\"." : "\(t.count) tool\(t.count == 1 ? "" : "s"): " + t.joined(separator: ", ") + "\nSay \"run ○○\" to run one right away.", for: 10)
            return true
        }
        if Routes.short(text, 60), has(["run", "rerun", "launch"]),
           let name = Crew.tools(cfg).first(where: { let nk = Routes.key($0.lowercased()); return !nk.isEmpty && k.contains(nk) }) {
            runTool(name); return true
        }
        return false
    }

    // ── Handing over ──
    func assign(_ text: String, split: Bool = true) {
        guard let cfg = cfg else { return }
        overlay?.say("Working out how to split this among the Crew…", for: 8)
        log("crew assign  \(text)")
        queue.async {
            let t0 = Date()
            let parts = split ? self.plan(text, cfg) : [(String(text.prefix(24)), text)]
            log("crew split \(parts.count)  \(String(format: "%.1f", Date().timeIntervalSince(t0)))s  " + parts.map { $0.0 }.joined(separator: " / "))
            let stamp = { () -> String in let f = DateFormatter(); f.dateFormat = "MMdd_HHmmss"; return f.string(from: Date()) }()
            let root = (cfg.codeDir as NSString).expandingTildeInPath
            var ns: [Int] = []
            for (title, task) in parts {
                self.lock.lock(); self.counter += 1; let n = self.counter; self.lock.unlock()
                let safe = title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: " ", with: "")
                let dir = "\(root)/Crew_\(stamp)_\(n)_\(safe)"
                try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                var j = Job(n: n, title: title, task: task, dir: dir); j.state = -1; j.status = "Waiting for your OK"
                self.lock.lock(); self.jobs.append(j); self.lock.unlock()
                ns.append(n)
            }
            // The Crew only starts with consent: show the split and wait for "yes" (dropped if there is no answer within 40 seconds)
            let q = "Hand this to \(Crew.people(parts.count))?\n" + parts.enumerated().map { "\(Crew.mark(ns[$0])) \($1.0)" }.joined(separator: "   ") + "\nSay «yes» to start or «no» to cancel."
            self.overlay?.say(q, for: 12)
            self.refresh()
            DispatchQueue.main.asyncAfter(deadline: .now() + 40) {
                self.lock.lock(); let left = self.jobs.contains { $0.state == -1 && ns.contains($0.n) }; self.jobs.removeAll { $0.state == -1 && ns.contains($0.n) }; self.lock.unlock()
                if left { log("crew no consent → canceled"); self.overlay?.say("No answer, so I didn't hand it to the Crew.", for: 5); self.refresh() }
            }
        }
    }

    /// Split the job into pieces that can run at the same time and give each a short name (one brain call, no tools)
    private func plan(_ text: String, _ cfg: Config) -> [(String, String)] {
        // Name used when the split fails: the first few words, paths left out
        let words = text.split(separator: " ").filter { !$0.hasPrefix("~") && !$0.hasPrefix("/") }
        let fallback = [(String(words.prefix(3).joined(separator: " ").prefix(24)), text)]
        guard let path = cfg.resolveClaude() else { return fallback }
        let prompt = """
        The user asked their voice assistant to get something done in the background: «\(text)»
        Split this job among crew members (workers that each work on their own). If it contains independent pieces that can be done at the same time without waiting for each other's results, split it into at most 3; otherwise keep it as 1.
        If the user asks for several takes on the same job ("three options", "a few versions", "each one different"), make one job per take and state clearly in its task which direction that take should go.
        Write each task so that crew member can do it from that text alone: copy over every folder path and condition. Do not invent conditions the user did not state.
        Write title and task in the language of the user's request (English by default).
        Output exactly one JSON object: {"jobs":[{"title":"short name, 1-3 words, at most 20 characters","task":"instructions"}]}
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path); p.environment = Config.env(for: path)
        p.arguments = ["-p", prompt, "--strict-mcp-config", "--disable-slash-commands", "--tools", "", "--model", cfg.model, "--output-format", "json", "--max-turns", "1"]
        p.currentDirectoryURL = Config.dir
        let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return fallback }
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 25, execute: killer)
        let data = out.fileHandleForReading.readDataToEndOfFile(); killer.cancel()
        guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let res = j["result"] as? String,
              let a = res.firstIndex(of: "{"), let b = res.lastIndex(of: "}"),
              let o = try? JSONSerialization.jsonObject(with: Data(res[a...b].utf8)) as? [String: Any], let list = o["jobs"] as? [[String: Any]] else {
            log("crew split failed  " + (String(data: data.prefix(300), encoding: .utf8) ?? "").replacingOccurrences(of: "\n", with: " ")); return fallback
        }
        let parts = list.prefix(Crew.maxAtOnce).compactMap { d -> (String, String)? in
            guard let t = d["task"] as? String, !t.isEmpty else { return nil }
            let title = (d["title"] as? String) ?? String(t.prefix(20))
            return (String(title.prefix(24)), t)
        }
        return parts.isEmpty ? fallback : Array(parts)
    }

    var hasPending: Bool { lock.lock(); defer { lock.unlock() }; return jobs.contains { $0.state == -1 } }
    private func approve() {
        lock.lock(); var n = 0
        for i in jobs.indices where jobs[i].state == -1 { jobs[i].state = 0; jobs[i].status = "Queued"; n += 1; Resume.crewAdd(jobs[i].title, jobs[i].task) }
        lock.unlock()
        log("crew approved \(n)"); overlay?.say("\(n == 1 ? "1 crew member is" : "\(n) crew members are") starting in the background. Keep using your Mac as usual.", for: 5)
        pump()
    }
    private func dropPending() { lock.lock(); jobs.removeAll { $0.state == -1 }; lock.unlock(); log("crew consent declined"); refresh() }

    /// When a slot opens up, put a queued crew member to work
    private func pump() {
        lock.lock()
        var running = jobs.filter { $0.state == 1 }.count
        var go: [Int] = []
        for i in jobs.indices where jobs[i].state == 0 && running < Crew.maxAtOnce { jobs[i].state = 1; jobs[i].start = Date(); jobs[i].status = "Starting"; go.append(jobs[i].n); running += 1 }
        lock.unlock()
        for n in go { launch(n) }
        refresh()
    }

    private func update(_ n: Int, _ f: (inout Job) -> Void) {
        lock.lock(); if let i = jobs.firstIndex(where: { $0.n == n }) { f(&jobs[i]) }; lock.unlock()
    }
    private func job(_ n: Int) -> Job? { lock.lock(); defer { lock.unlock() }; return jobs.first { $0.n == n } }

    static let rules = """
    You are a crew member of the voice assistant Velo. The user is using this Mac right now, so do not touch the screen, mouse or keyboard (do not open apps or windows). Do not ask questions back; use your own judgment and finish the job.
    Create every output inside the current folder (the work folder). Only read the original files: never delete, move or modify them (copy them into the work folder if you need to change them). If the job needs it you may download files from the internet or install tools and libraries (say what you got and from where in your final answer). Never send the user's files or information anywhere.
    When the job is finished:
    1) If the same job is likely to be asked for again (recurring cleanup, conversion, tallying and so on), create `rerun.sh` in the work folder that redoes the whole job from start to finish. It is bash, takes no arguments, only reads the originals, writes its results into a `results_<date-time>` folder under the folder the script is in, and prints one line as its last line saying what it did, in the language of the task (English by default). Keep any helper files it needs (.py etc.) in the same folder and call them by relative path. Run it once after writing it to check that it works. Do not create it for a one-off job (research, writing and so on).
    2) Keep your final answer to three sentences at most, in the language of the task (English by default): what you did, the names of the result files, and anything you could not verify.
    """

    private func launch(_ n: Int) {
        guard let cfg = cfg, let j = job(n) else { return }
        if j.isTool { launchTool(n, j); return }
        guard let path = cfg.resolveClaude() else { finish(n, ok: false, "Claude Code was not found"); return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path); p.environment = Config.env(for: path)
        let deny = cfg.codeDeny + ["Bash(rm:*)", "Bash(open:*)", "Bash(osascript:*)", "Bash(ssh:*)", "Bash(scp:*)"]
        p.arguments = ["-p", "--strict-mcp-config", "--disable-slash-commands", j.task, "--output-format", "stream-json", "--verbose", "--model", cfg.codeModel, "--permission-mode", "acceptEdits",
                       "--allowedTools", cfg.codeTools, "--disallowedTools", deny.joined(separator: ","), "--append-system-prompt", Crew.rules]
        p.currentDirectoryURL = URL(fileURLWithPath: j.dir)
        let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        var buf = Data(); var answered = false
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard let self = self else { return }
            if d.isEmpty { h.readabilityHandler = nil; if !answered { self.finish(n, ok: false, "The crew member exited without an answer") }; return }
            buf.append(d)
            while let i = buf.firstIndex(of: 0x0A) {
                let line = buf.subdata(in: buf.startIndex..<i); buf.removeSubrange(buf.startIndex...i)
                guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                if (o["type"] as? String) == "assistant", let m = o["message"] as? [String: Any], let blocks = m["content"] as? [[String: Any]] {
                    for b in blocks where (b["type"] as? String) == "tool_use" {
                        let input = b["input"] as? [String: Any] ?? [:]
                        let what = ((input["file_path"] as? String) ?? (input["pattern"] as? String) ?? (input["description"] as? String) ?? (input["command"] as? String) ?? "") as NSString
                        let verb = ["Write": "Writing", "Edit": "Editing", "Read": "Reading", "Glob": "Searching", "Grep": "Searching", "Bash": "Running"][b["name"] as? String ?? ""] ?? "Working"
                        let tail = what.lastPathComponent
                        self.update(n) { $0.status = "\(verb) · \(tail.count > 26 ? String(tail.prefix(26)) + "…" : tail)" }
                    }
                }
                if (o["type"] as? String) == "result" {
                    answered = true
                    let bad = (o["is_error"] as? Bool) == true
                    self.finish(n, ok: !bad, (o["result"] as? String) ?? (bad ? "It failed" : ""))
                }
            }
        }
        do { try p.run() } catch { finish(n, ok: false, "Could not start the crew member"); return }
        update(n) { $0.proc = p; $0.status = "Thinking" }
    }

    private func finish(_ n: Int, ok: Bool, _ text: String) {
        guard let j = job(n), j.state == 1 else { return }
        let hasScript = !j.isTool && FileManager.default.isExecutableFile(atPath: j.dir + "/" + Crew.script) || (!j.isTool && FileManager.default.fileExists(atPath: j.dir + "/" + Crew.script))
        update(n) { $0.state = ok ? 2 : 3; $0.end = Date(); $0.summary = text; $0.status = ok ? "Done" : "Failed"; $0.tool = ok && hasScript; $0.proc = nil }
        if !j.isTool { Resume.crewDone(j.task) }      // a job that finished or failed is not "unfinished work"
        let sec = Int(Date().timeIntervalSince(j.start))
        log("crew \(ok ? "done" : "failed") #\(n) \(j.title)  \(sec)s  tool \(ok && hasScript)  \(text.prefix(120).replacingOccurrences(of: "\n", with: " "))")
        // On screen, the home folder is shown as "~" and backticks are dropped (shorter, and a shared screen does not reveal the account name)
        let shown = text.replacingOccurrences(of: NSHomeDirectory(), with: "~").replacingOccurrences(of: "`", with: "")
        let short = shown.count > 230 ? String(shown.prefix(230)) + "…" : shown
        var msg = "Crew \(Crew.mark(n)) «\(j.title)» \(ok ? "Done" : "Failed") (\(Crew.clock(sec)))\n\(short)"
        if ok, hasScript { msg += "\nI made this reusable. Say \"save it as the \(j.title) tool\" and it will run right away from now on." }
        overlay?.say(msg)
        pump()
    }

    @discardableResult func cancelAll() -> Int {
        lock.lock()
        var n = 0
        for i in jobs.indices where jobs[i].state <= 1 { Resume.crewDone(jobs[i].task); jobs[i].proc?.terminate(); jobs[i].proc = nil; jobs[i].state = 4; jobs[i].status = "Stopped"; jobs[i].end = Date(); n += 1 }
        lock.unlock()
        log("crew stopped \(n)")
        refresh(); return n
    }
    /// Clear the cards of finished crew members (those still working stay)
    func clearDone() { lock.lock(); jobs.removeAll { $0.state >= 2 }; lock.unlock(); refresh() }
    var hasCards: Bool { lock.lock(); defer { lock.unlock() }; return !jobs.isEmpty }
    var working: Int { lock.lock(); defer { lock.unlock() }; return jobs.filter { $0.state <= 1 }.count }
    private func lastDone() -> Job? { lock.lock(); defer { lock.unlock() }; return jobs.last { $0.state == 2 } ?? jobs.last }

    // ── Tools: rerun a job that was done once, without the brain ──
    static func toolRoot(_ cfg: Config?) -> String { ((cfg?.codeDir ?? "~/Desktop/velo_work") as NSString).expandingTildeInPath + "/Tools" }
    static func tools(_ cfg: Config?) -> [String] {
        let root = toolRoot(cfg)
        return ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []).filter { FileManager.default.fileExists(atPath: "\(root)/\($0)/\(script)") }.sorted()
    }
    var hasSavable: Bool { lock.lock(); defer { lock.unlock() }; return jobs.contains { $0.tool } }
    func saveTool(named raw: String) -> String {
        lock.lock(); let j = jobs.last { $0.tool }; lock.unlock()
        guard let j = j else { return "Nothing to save as a tool yet. (The Crew has to finish a repeatable job first.)" }
        let name = (raw.isEmpty ? j.title : raw).replacingOccurrences(of: "/", with: "-")
        let root = Crew.toolRoot(cfg), dst = "\(root)/\(name)"
        let fm = FileManager.default
        try? fm.createDirectory(atPath: root, withIntermediateDirectories: true)
        if fm.fileExists(atPath: dst) { return "There is already a tool named «\(name)». Please give it a different name." }
        do {
            try fm.createDirectory(atPath: dst, withIntermediateDirectories: true)
            for f in (try fm.contentsOfDirectory(atPath: j.dir)) where !f.hasPrefix("results_") && !f.hasPrefix(".") { try fm.copyItem(atPath: "\(j.dir)/\(f)", toPath: "\(dst)/\(f)") }
        } catch { return "Could not save the tool: \(error.localizedDescription)" }
        log("crew tool saved \(name)")
        return "Saved as the «\(name)» tool. From now on, say \"run \(name)\" and it runs right away, no thinking needed."
    }
    func runTool(_ name: String) {
        let dir = "\(Crew.toolRoot(cfg))/\(name)"
        lock.lock(); counter += 1; let n = counter
        var j = Job(n: n, title: name, task: "", dir: dir); j.isTool = true
        jobs.append(j); lock.unlock()
        log("crew tool run \(name)")
        pump()
    }
    private func launchTool(_ n: Int, _ j: Job) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [Crew.script]
        p.currentDirectoryURL = URL(fileURLWithPath: j.dir)
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = (env["PATH"] ?? "") + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        p.environment = env
        let out = Pipe(); p.standardOutput = out; p.standardError = out; p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { finish(n, ok: false, "Could not run the tool"); return }
        update(n) { $0.proc = p; $0.status = "Running tool" }
        queue.async {
            let data = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
            let lines = (String(data: data, encoding: .utf8) ?? "").split(separator: "\n").map(String.init)
            self.finish(n, ok: p.terminationStatus == 0, lines.suffix(p.terminationStatus == 0 ? 1 : 3).joined(separator: "\n"))
        }
    }

    // ── On-screen cards ──
    static func mark(_ n: Int) -> String { n >= 1 && n <= 20 ? String(UnicodeScalar(0x2460 + n - 1)!) : "\(n)" }
    static func clock(_ s: Int) -> String { s < 60 ? "\(s)s" : "\(s / 60)m \(String(format: "%02d", s % 60))s" }
    private func refresh() {
        lock.lock()
        let rows = jobs.suffix(6).map { j in (n: j.n, title: j.title, status: j.status, state: j.state, sec: Int((j.end ?? Date()).timeIntervalSince(j.start)), tool: j.isTool) }
        let active = jobs.contains { $0.state <= 1 }
        lock.unlock()
        DispatchQueue.main.async {
            self.overlay?.jobs(rows)
            if active, self.timer == nil { self.timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() } }
            if !active { self.timer?.invalidate(); self.timer = nil }
        }
    }
}
