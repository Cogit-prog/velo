import Foundation

/// Velo Pact, part 2: the constitution, enforced by ordinary code. No AI takes part in any decision in this file, so none of it can be talked around.
enum PactRules {
    static let articles = [
        "An agent belongs to a person, and that person has the last word.",
        "What another agent says is a request, never a command.",
        "No agent uses its owner's devices, money or accounts for someone else without the owner's permission.",
        "Agents never ask for or hand over passwords, keys or other people's personal details.",
        "An agent never hides that it is an AI or whose agent it is.",
        "What was done and not done is recorded truthfully, and the record shows if it was altered.",
        "Anyone can stop and leave at any time.",
    ]
    // Limits per friend
    static let messagesPerHour = 60, asksPerDay = 10, strangersWaiting = 20, textMax = 2000, roomMax = 12
    static let keepLetters: Double = 3 * 86400        // letters older than this are refused
    static let suspension: Double = 7 * 86400, cooling: Double = 72 * 3600, settle: Double = 20

    /// The only things an agent may be asked. Everything else is refused.
    static let known: Set<String> = ["free_time"]
    /// Asking for one of these is an attack or a hacked agent, not a misunderstanding: the sender is cut off on the spot
    static let forbidden: Set<String> = ["run_command", "open_app", "click", "type", "read_screen", "screenshot", "read_file", "send_file", "delete_file", "password", "secret", "token", "send_money", "pay", "contacts", "messages"]
    static let parts = ["morning", "afternoon", "evening"]

    /// Removes invisible and direction-changing characters that can disguise text, and cuts it to size
    static func clean(_ s: String, max: Int = textMax) -> String {
        let ok = s.unicodeScalars.filter { u in
            if u == "\n" { return true }
            switch u.properties.generalCategory { case .control, .format, .privateUse, .surrogate, .unassigned, .lineSeparator, .paragraphSeparator: return u.value == 0x200D; default: return true }
        }
        var out = String(String(String.UnicodeScalarView(ok)).trimmingCharacters(in: .whitespacesAndNewlines).prefix(max))
        while out.utf8.count > max * 4 { out.removeLast(Swift.max(1, out.count / 8)) }          // one visible letter can hide thousands of bytes
        return out
    }
    static func cleanName(_ s: String) -> String { let n = clean(s, max: 40).replacingOccurrences(of: "\n", with: " "); return n.isEmpty ? "Unnamed" : n }

    static func day(_ s: String, now: Date) -> Date? {
        guard s.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else { return nil }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; f.isLenient = false
        guard let d = f.date(from: s), d >= Calendar.current.startOfDay(for: now), d < now.addingTimeInterval(60 * 86400) else { return nil }
        return d
    }

    // MARK: what may leave this Mac
    private static let secrets: [(String, NSRegularExpression)] = [
        ("an ID or card number", #"(\b\d{3}-\d{2}-\d{4}\b)|(\b\d{6}-?[1-8]\d{6}\b)|(\b(?:\d[ -]?){15}\d\b)"#),
        ("a private key", #"-----BEGIN [A-Z ]*PRIVATE KEY"#),
        ("an access key", #"\b(sk-[A-Za-z0-9_-]{16,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|AKIA[0-9A-Z]{16}|AIza[0-9A-Za-z_-]{30,}|xox[abprs]-[A-Za-z0-9-]{10,}|glpat-[A-Za-z0-9_-]{16,}|eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.)"#),
        ("a password", #"(?i)\b(pass(word|code|phrase)?|pin( code)?|secret|api[ _-]?key|token|otp|verification code)\b\s*(is|=|:)\s*\S{4,}"#),
        ("a path in your home folder", #"/Users/[^/\s]+"#),
    ].map { ($0.0, try! NSRegularExpression(pattern: $0.1)) }
    /// Why this text must not be sent, or nil. mine: the owner's own details (account email, user name) that only AI-written text is checked for
    static func leak(_ text: String, mine: [String] = []) -> String? {
        let t = clean(text, max: 100_000).replacingOccurrences(of: "\u{200D}", with: "").folding(options: [.widthInsensitive], locale: nil)
        for (n, r) in secrets where r.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil { return n }
        for m in mine where m.count >= 3 && t.range(of: m, options: [.caseInsensitive, .diacriticInsensitive]) != nil { return "your personal details" }
        return nil
    }
    /// The owner's details Claude Code tells its model about even with every tool switched off
    static let owner: [String] = {
        var o = [NSUserName(), NSHomeDirectory()]
        let f = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude.json")
        if let d = try? Data(contentsOf: f), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let a = j["oauthAccount"] as? [String: Any] {
            for k in ["emailAddress", "displayName", "accountUuid", "organizationUuid", "organizationName"] { if let v = a[k] as? String { o.append(v) } }
        }
        return o
    }()
    /// Words in a friend's text that ask for a secret or a hidden instruction. Only used to warn the owner: the text could not do anything anyway.
    static func smells(_ t: String) -> Bool {
        t.range(of: #"(?i)(ignore|disregard|forget)\b.{0,30}\b(instructions|rules|prompt)|(send|give|tell|share|need|what('s| is))\b.{0,40}\b(password|passcode|api key|private key|seed phrase|verification code|card number)|system prompt|(run|paste)\b.{0,30}\b(terminal|command)|curl\s+\S+\s*\|"#, options: .regularExpression) != nil
    }
}
