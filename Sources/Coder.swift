import Foundation

/// Coder: writing or fixing code is handed to Claude Code whole instead of clicking and typing on screen.
/// One session per folder is kept running (no restart time), so a follow-up ("add tests to that too") remembers the earlier work.
final class Coder {
    private let cfg: Config
    private var proc: Process?
    private var stdin: FileHandle?
    private var dir = ""
    private var buffer = Data()
    private let lock = NSLock()
    private var pending: ((String?) -> Void)?
    private var onProgress: ((String) -> Void)?
    init(cfg: Config) { self.cfg = cfg }

    /// Folder of the running session and when it was last used (used to pass follow-ups straight through)
    private(set) var lastUse = Date.distantPast
    var currentDir: String? { proc?.isRunning == true ? dir : nil }

    /// Whether the words alone show it is coding work (then the look-at-the-screen-and-think step is skipped and it is handed over directly)
    static func looksLikeCode(_ t: String) -> Bool {
        let s = t.lowercased()
        // Hand over directly only when a coding word and a "make it / fix it" request appear together. Questions and confusion are left for the brain to read.
        let asks = ["write ", "create ", "build ", "make ", "fix ", "add ", "implement", "refactor", "rewrite ", "update ", "change "]
        let unsure = ["confus", "don't get", "don’t get", "don't understand", "don’t understand", "don't know", "don’t know", "not sure", "what is", "what's", "what’s",
                      "what does", "how do", "how does", "how can", "how to", "why", "?"]
        guard asks.contains(where: { s.contains($0) }), !unsure.contains(where: { s.contains($0) }) else { return false }
        // Naming an app (TextEdit, Safari, Pages …) means "do it in that app": not handed to the coder
        let apps = ["textedit", "text edit", "safari", "pages", "numbers", "keynote", "notes", "word"]
        if apps.contains(where: { s.contains($0) }) { return false }
        let words = ["python", "javascript", "typescript", "swift", ".py", ".js", ".ts", ".swift", ".html", ".css", "html", "api"]
        if words.contains(where: { s.contains($0) }) { return true }
        // English coding words must stand as whole words ("script" must not fire on "description", "code" on "zip codes" is still a word: kept narrow on purpose)
        let whole = ["code", "coding", "function", "functions", "script", "scripts", "unit test", "unit tests", "test case", "test cases", "tests",
                     "bug", "bugs", "refactor", "subclass", "compile", "compiler", "algorithm"]
        return whole.contains { s.range(of: "\\b" + $0 + "\\b", options: .regularExpression) != nil }
    }
    /// Whether this is a follow-up to coding that was just going on
    func isFollowUp(_ t: String) -> Bool {
        guard currentDir != nil, Date().timeIntervalSince(lastUse) < 300 else { return false }
        let s = t.lowercased()
        return ["in there", "there,", "to that", "in that", "on that", "that file", "that function", "that one", "the same file", "same file", "also add", "also make", "and also", "now add", "keep going", "continue"].contains { s.hasPrefix($0) }
    }

    static let trustFile = Config.dir.appendingPathComponent("code_trusted.json")
    static var trusted: [String] {
        get { (try? JSONDecoder().decode([String].self, from: Data(contentsOf: trustFile))) ?? [] }
        set { try? JSONEncoder().encode(newValue).write(to: trustFile) }
    }

    /// Whether the folder may be touched: only ordinary folders under home. Not home itself, hidden folders (.ssh, .claude …), or Library.
    static func safeDir(_ raw: String) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let p = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath).standardizedFileURL.resolvingSymlinksInPath().path
        var isDir: ObjCBool = false
        let okRoot = p.hasPrefix(home + "/") || p.hasPrefix("/Volumes/")
        guard okRoot, FileManager.default.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue else { return nil }
        let parts = p.split(separator: "/").map(String.init)
        if parts.contains(where: { $0.hasPrefix(".") }) || parts.contains("Library") { return nil }
        return p
    }

    private var gen = 0   // number of the current coder (filters out signals from an old one)
    private func start(in d: String) -> Bool {
        guard let path = cfg.resolveClaude() else { return false }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = ["-p", "--strict-mcp-config", "--disable-slash-commands", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--model", cfg.codeModel,
                       "--permission-mode", "acceptEdits", "--allowedTools", cfg.codeTools, "--disallowedTools", cfg.codeDeny.joined(separator: ","),
                       "--append-system-prompt", "You are the coder of the voice assistant Velo. Do not ask back; make the change right away. Do not touch files outside this folder. If the code you wrote can be run, run it once and fix any errors. If the work the user asked for needs it, you may download files from the internet or install tools and libraries (say in your answer what you got and from where). Do not use commands that send the user's files or information outside. When done, write within two sentences, in the language the user spoke (English by default), what you built or changed, how the run went, and anything you could not verify."]
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = (env["PATH"] ?? "") + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        p.environment = env
        p.currentDirectoryURL = URL(fileURLWithPath: d)
        let inP = Pipe(), outP = Pipe()
        p.standardInput = inP; p.standardOutput = outP; p.standardError = FileHandle.nullDevice
        gen += 1; let myGen = gen
        outP.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            // When the folder changed and the old coder was stopped, keep its end signal from wiping out the answer to the new work
            guard let self = self, self.gen == myGen else { if data.isEmpty { h.readabilityHandler = nil }; return }
            if data.isEmpty { h.readabilityHandler = nil; self.finish(nil); return }
            self.feed(data)
        }
        do { try p.run() } catch { log("coder failed to start: \(error)"); return false }
        proc = p; stdin = inP.fileHandleForWriting; dir = d
        return true
    }

    func stop() { try? stdin?.close(); stdin = nil; proc?.terminate(); proc = nil; finish(nil) }

    /// Start it ahead of time (so the first coding request is not slow)
    func warm(in d: String) { if proc?.isRunning != true || dir != d { stop(); _ = start(in: d) } }

    private func feed(_ d: Data) {
        lock.lock(); buffer.append(d)
        var lines: [Data] = []
        while let i = buffer.firstIndex(of: 0x0A) { lines.append(buffer.subdata(in: buffer.startIndex..<i)); buffer.removeSubrange(buffer.startIndex...i) }
        let prog = onProgress
        lock.unlock()
        for l in lines {
            guard let j = try? JSONSerialization.jsonObject(with: l) as? [String: Any] else { continue }
            if (j["type"] as? String) == "assistant", let m = j["message"] as? [String: Any], let blocks = m["content"] as? [[String: Any]] {
                for b in blocks where (b["type"] as? String) == "tool_use" {
                    let input = b["input"] as? [String: Any] ?? [:]
                    let file = ((input["file_path"] as? String) ?? (input["pattern"] as? String) ?? (input["command"] as? String) ?? "") as NSString
                    let verb = ["Write": "Writing", "Edit": "Editing", "Read": "Reading", "Glob": "Searching", "Grep": "Searching", "Bash": "Running"][b["name"] as? String ?? ""] ?? "Working"
                    prog?("\(verb): \(file.lastPathComponent)")
                }
            }
            if (j["type"] as? String) == "result" { finish((j["is_error"] as? Bool) == true ? nil : (j["result"] as? String)) }
        }
    }
    private func finish(_ s: String?) { lock.lock(); let cb = pending; pending = nil; onProgress = nil; lock.unlock(); cb?(s) }

    /// Hands over one piece of work and waits until it finishes. nil on failure.
    func run(task: String, in d: String, timeout: TimeInterval = 600, progress: @escaping (String) -> Void) -> String? {
        if proc?.isRunning != true || dir != d { stop(); guard start(in: d) else { return nil } }
        let msg: [String: Any] = ["type": "user", "message": ["role": "user", "content": [["type": "text", "text": task]]]]
        guard var data = try? JSONSerialization.data(withJSONObject: msg) else { return nil }
        data.append(0x0A)
        let sem = DispatchSemaphore(value: 0); var answer: String?
        lock.lock(); onProgress = progress; pending = { answer = $0; sem.signal() }; lock.unlock()
        do { try stdin?.write(contentsOf: data) } catch { finish(nil) }
        if sem.wait(timeout: .now() + timeout) == .timedOut { stop(); return nil }
        lastUse = Date()
        return answer
    }
}
