import Foundation

/// Settings: ~/.velo/config.json (created with defaults if missing)
struct Config: Codable {
    var model: String = "opus"  
    var claudePath: String = ""              // empty = found automatically
    var maxSteps: Int = 12
    var silenceSec: Double = 0.5             // this much quiet starts the work right away (speaking on adds a follow-up)
    var actionSpeed: String = "fast"         // deliberate | balanced | fast
    var previewSec: Double = 0.5             // how long the plan is shown on screen before clicking or typing (0 = off). Time already spent while the answer arrived is subtracted
    var quick: Bool = true                   // do obvious requests (open an app, search, volume) right away without asking Claude
    var effort: String = "low"       // the brain's thinking depth (low is fastest)
    var prewarm: Bool = true      // send the screen ahead while the user is still speaking
    var learnRoutes: Bool = true             // remember the steps of work done once (routes)
    var keepShots: Bool = true               // keep the screen seen at each step (after redaction) in the journal
    var codeModel: String = "opus"           // model the coder uses
    var codeDir: String = "~/Desktop/velo_work"   // where code goes when no folder was named
    var codeTools: String = "Read,Edit,Write,Glob,Grep,Bash"   // tools the coder may use (Bash = runs the code it wrote and fixes it)
    var codeDeny: [String] = ["Bash(sudo:*)", "Bash(rm -rf:*)", "Bash(rm -fr:*)", "Bash(git push:*)", "Bash(shutdown:*)", "Bash(reboot:*)", "Bash(diskutil:*)", "Bash(mkfs:*)", "Bash(dd:*)", "Bash(killall:*)"]   // commands blocked regardless
    var speak: Bool = false                  // also read answers aloud
    var wakeWord: String = ""                // empty = everything heard is taken as a request
    var imageWidth: Int = 1280
    var redactApps: [String] = ["1Password", "Keychain Access", "Passwords"]
    var locale: String = "en-US"             // speech recognition language, e.g. en-US, ja-JP, de-DE
    var sketchModel: String = ""             // brain that draws live diagrams (empty = same as model)

    /// Settings and memory. VELO_HOME points a development copy at its own folder.
    static var broken = false            // the settings file exists but is not valid JSON
    static let dir = ProcessInfo.processInfo.environment["VELO_HOME"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".velo")
    static let file = dir.appendingPathComponent("config.json")

    /// Brains to choose from (spoken name → model).
    static let models: [(name: String, id: String, words: [String])] = [
        ("Fable 5.2", "claude-fable-5-2", ["fable"]),
        ("Opus 5.5", "claude-opus-5-5", ["opus 5.5", "opus5.5", "opus five point five"]),      // only when the earlier version is named specifically
        ("Opus 5.6", "opus", ["opus", "5.6", "five point six"]),                                // "opus" is always the newest Opus (5.6 now)
        ("Sonnet 5.5", "sonnet", ["sonnet"]),
        ("Haiku 5.5", "haiku", ["haiku"])]
    static func modelName(_ id: String) -> String { models.first { $0.id == id }?.name ?? id }
    /// Rewrites only the model value in the settings file
    static func saveModel(_ id: String) {
        guard let d = try? Data(contentsOf: file), var j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return }
        j["model"] = id
        if let o = try? JSONSerialization.data(withJSONObject: j, options: [.prettyPrinted, .withoutEscapingSlashes]) { try? o.write(to: file) }
    }

    static func load() -> Config {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        let c = Config()
        if let d = try? Data(contentsOf: file) {
            if let got = try? JSONDecoder().decode(Config.self, from: d) { return got }
            // If the file lacks a newly added setting, read it with just that field filled from defaults (the user's file is not overwritten)
            if let user = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let bd = try? enc.encode(c),
               var all = (try? JSONSerialization.jsonObject(with: bd)) as? [String: Any] {
                for (k, v) in user { all[k] = v }
                if let md = try? JSONSerialization.data(withJSONObject: all), let got = try? JSONDecoder().decode(Config.self, from: md) { return got }
            }
            broken = true; log("could not read the settings file; starting with defaults"); return c
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let d = try? enc.encode(c) { try? d.write(to: file) }
        return c
    }

    func resolveClaude() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let cands = [claudePath, "\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude", "\(home)/.claude/local/claude"]
        let fm = FileManager.default
        if let c = cands.first(where: { !$0.isEmpty && fm.isExecutableFile(atPath: $0) }) { return c }
        // Installed through a version manager: look in its folders (asking the user's shell instead could hang on a slow profile)
        let plain = [".npm-global/bin", ".volta/bin", ".bun/bin", "Library/pnpm", ".local/share/pnpm", ".asdf/shims", ".local/share/mise/shims", "n/bin", ".npm/bin"].map { "\(home)/\($0)/claude" }
        if let c = plain.first(where: { fm.isExecutableFile(atPath: $0) }) { return c }
        for (root, tail) in [(".nvm/versions/node", "bin"), (".local/share/fnm/node-versions", "installation/bin"), ("Library/Application Support/fnm/node-versions", "installation/bin")] {
            let all = (try? fm.contentsOfDirectory(atPath: "\(home)/\(root)")) ?? []
            for v in all.sorted(by: { $0.compare($1, options: .numeric) == .orderedDescending }) { let c = "\(home)/\(root)/\(v)/\(tail)/claude"; if fm.isExecutableFile(atPath: c) { return c } }
        }
        return nil
    }
    /// Environment for the Claude Code processes: its own folder comes first in PATH, because an npm install finds `node` there
    static func env(for claude: String) -> [String: String] {
        var e = ProcessInfo.processInfo.environment
        e["PATH"] = (claude as NSString).deletingLastPathComponent + ":" + (e["PATH"] ?? "") + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        return e
    }
}

func log(_ s: String) {
    let line = "[\(ISO8601DateFormatter().string(from: Date()))] \(s)\n"
    FileHandle.standardError.write(line.data(using: .utf8)!)
    let f = Config.dir.appendingPathComponent("log.txt")
    if let h = try? FileHandle(forWritingTo: f) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close() }
    else { try? FileManager.default.createDirectory(at: Config.dir, withIntermediateDirectories: true); try? line.data(using: .utf8)!.write(to: f) }
}

/// The log holds what Velo heard, so it does not pile up: lines older than a week are dropped at launch, and only this Mac account can read the folder.
enum LogFile {
    static func recent(_ text: String, now: Date = Date(), days: Double = 7) -> String {
        let f = ISO8601DateFormatter(); var keep = false                      // a line without its own time belongs to the line above it
        return text.split(separator: "\n", omittingEmptySubsequences: false).filter { l in
            if l.first == "[", let e = l.firstIndex(of: "]"), let d = f.date(from: String(l[l.index(after: l.startIndex)..<e])) { keep = now.timeIntervalSince(d) < days * 86400 }
            return keep
        }.joined(separator: "\n")
    }
    static func tidy() {
        let fm = FileManager.default, u = Config.dir.appendingPathComponent("log.txt")
        if fm.fileExists(atPath: Config.dir.path) { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: Config.dir.path) }
        guard let d = try? Data(contentsOf: u) else { return }
        let old = String(decoding: d, as: UTF8.self), new = recent(old)
        if new != old { try? new.data(using: .utf8)!.write(to: u, options: .atomic) }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: u.path)
    }
}
