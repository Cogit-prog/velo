import Foundation

/// Quick route: requests with only one possible meaning (open an app, search, volume) are done on the spot without asking Claude.
/// If it is even slightly ambiguous (more words follow, or the app is unknown) it returns nil and the normal route takes over.
enum Quick {
    static let alias: [String: String] = [
        // English (spoken names that differ from the app's real name)
        "chrome": "Google Chrome", "settings": "System Settings", "systempreferences": "System Settings",
    ]
    /// Signs that more than one thing is being asked (checked against the lowercased sentence)
    private static let compound = [" and ", " then ", " after ", " before ", " but ", " instead", "?"]

    // English patterns. They run on the sentence with politeness and end punctuation already removed (see english()).
    private static let enNoun = "(?:the |my )?(?:volume|sound|audio)"
    private static let enAmount = "(?: a bit| a little| a little bit| a lot| some| more)?"
    private static let enUnmute = "(?i)^(?:unmute|un-mute)(?: (?:the |my )?(?:volume|sound|audio|mac|computer|it))?$|^turn " + enNoun + " back on$|^turn " + enNoun + " on$"
    private static let enMute = "(?i)^mute(?: (?:the |my )?(?:volume|sound|audio|mac|computer|it))?$|^turn " + enNoun + " off$|^turn off " + enNoun + "$"
    private static let enVolume = [
        "(?i)^(?:turn |crank |bring |put )?" + enNoun + " (?:way |a bit |a little |a lot )?(?:up|down)" + enAmount + "$",       // "volume up", "turn the volume down a bit"
        "(?i)^(?:turn|crank|bring) (?:way )?(?:up|down) " + enNoun + enAmount + "$",                                              // "turn up the volume"
        "(?i)^(?:raise|increase|lower|decrease|reduce) " + enNoun + enAmount + "$",                                               // "lower the volume"
        "(?i)^(?:make (?:it|the sound|the volume|the audio) )?(?:a bit |a little |a lot |much |way )?(?:louder|quieter|softer)$",   // "make it louder"
    ]
    private static let enEngines: [String: (name: String, url: String)] = [
        "google": ("Google", "https://www.google.com/search?q="),
        "youtube": ("YouTube", "https://www.youtube.com/results?search_query="),
        "bing": ("Bing", "https://www.bing.com/search?q="),
    ]
    /// Things that are not a search query: "google it" needs the screen, "Google Maps" is a product name
    private static let enNotQuery: Set<String> = ["it", "this", "that", "these", "those", "something", "chrome", "maps", "docs", "drive", "sheets", "slides", "calendar",
                                                 "translate", "photos", "meet", "earth", "news", "mail", "play", "home", "lens", "keep", "account", "search"]

    private static func groups(_ pattern: String, _ s: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern), let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" }
    }

    /// Strips "please", "for me" and end punctuation so the English patterns can stay strict
    private static func english(_ s: String) -> String {
        var e = s.trimmingCharacters(in: CharacterSet(charactersIn: " .!~,"))
        for head in ["please "] where e.lowercased().hasPrefix(head) { e = String(e.dropFirst(head.count)) }
        var cut = true
        while cut {
            cut = false
            for end in [" please", " for me", " now"] where e.lowercased().hasSuffix(end) { e = String(e.dropLast(end.count)).trimmingCharacters(in: CharacterSet(charactersIn: " ,")); cut = true }
        }
        return e.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
    }

    private static func search(_ engine: String, _ query: String) -> (actions: [[String: Any]], say: String)? {
        let q = query.trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”‘’"))
        guard let e = enEngines[engine.lowercased()], !q.isEmpty, !enNotQuery.contains(q.lowercased().components(separatedBy: " ")[0]),
              let enc = q.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
        return ([["type": "url", "url": e.url + enc]], "Opened \(e.name) search results for '\(q)'.")
    }

    static func match(_ raw: String) -> (actions: [[String: Any]], say: String)? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let low = s.lowercased()
        guard s.count <= 100, !compound.contains(where: { low.contains($0) }) else { return nil }

        let e = english(s)
        // volume
        if groups(enUnmute, e) != nil { return ([["type": "volume", "mute": false]], "Unmuted.") }
        if groups(enMute, e) != nil { return ([["type": "volume", "mute": true]], "Muted.") }
        if enVolume.contains(where: { groups($0, e) != nil }) {
            let up = groups("(?i)\\b(up|raise|increase|louder)\\b", e) != nil, big = groups("(?i)\\b(a lot|way|much)\\b", e) != nil
            return ([["type": "volume", "delta": (up ? 1 : -1) * (big ? 30 : 12)]], up ? "Turned the volume up." : "Turned the volume down.")
        }
        // search: "search X on Google", "look up X on YouTube", "search Google for X", "google X"
        if let g = groups("(?i)^(?:search|look up|find)(?: for)? (.+?) (?:on|in|with|using) (google|youtube|bing)$", e) { return search(g[2], g[1]) }
        if let g = groups("(?i)^search (google|youtube|bing) for (.+)$", e) { return search(g[1], g[2]) }
        if let g = groups("(?i)^google (?:for )?(.+)$", e), resolveApp(e) == nil { return search("google", g[1]) }
        // open an app: "open Safari", "launch the Notes app" ("open the mail" is left to the brain: it may mean a message on screen)
        let enOpen = "(?i)^(?:open up|open|launch|start up|start|run|bring up|pull up|fire up) "
        if let g = groups(enOpen + "(?:the |my )?(.+?) (?:app|application)$", e) ?? groups(enOpen + "(.+)$", e), let app = resolveApp(g[1]) {
            return ([["type": "open", "app": app]], "Opened \(app).")
        }
        return nil
    }

    private static var installed: [String: String] = {
        var m: [String: String] = [:]
        let fm = FileManager.default
        for dir in ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities", fm.homeDirectoryForCurrentUser.path + "/Applications"] {
            for f in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where f.hasSuffix(".app") {
                let name = String(f.dropLast(4))
                m[norm(name)] = name
                m[norm(fm.displayName(atPath: dir + "/" + f).replacingOccurrences(of: ".app", with: ""))] = name
            }
        }
        return m
    }()
    private static func norm(_ s: String) -> String { s.lowercased().filter { !$0.isWhitespace } }

    /// Returns the app name only when the spoken name exactly matches an installed app.
    /// With loose, a partial match is accepted too (when there is exactly one). Used to correct names like "Chrome" that the brain outputs.
    static func resolveApp(_ spoken: String, loose: Bool = false) -> String? {
        let k = norm(spoken)
        guard !k.isEmpty, k.count <= 24 else { return nil }
        if let a = alias[k], installed[norm(a)] != nil { return a }
        if let a = installed[k] { return a }
        guard loose, k.count >= 3 else { return nil }
        let hits = Set(installed.filter { $0.key.contains(k) }.values)
        return hits.count == 1 ? hits.first : nil
    }
}
