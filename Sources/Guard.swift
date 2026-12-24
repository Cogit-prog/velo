import AppKit
import ApplicationServices

/// Guard: whatever the brain says, this is one more barrier
enum Guard {
    enum Verdict: Equatable { case allow, confirm(String), block(String) }

    static let riskyWords = ["send", "pay", "buy", "purchase", "checkout", "delete", "erase", "empty trash", "publish", "post", "tweet",
                             "submit", "agree", "accept", "allow", "approve", "install"]
    static let harmlessApps: Set<String> = ["Calculator"]
    /// US Social Security number (123-45-6789), 13-digit national ID number, 16-digit card number
    static let secretPattern = try! NSRegularExpression(pattern: #"(\b\d{3}-\d{2}-\d{4}\b)|(\d{6}-?[1-4]\d{6})|(\b\d{4}[- ]\d{4}[- ]\d{4}[- ]\d{4}\b)"#)

    static var trusted: Bool { AXIsProcessTrusted() }

    /// Name and role of the element at a screen point
    static func element(at p: CGPoint) -> (role: String, label: String) {
        var el: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &el) == .success, let e = el else { return ("", "") }
        func attr(_ k: String) -> String { var v: CFTypeRef?; AXUIElementCopyAttributeValue(e, k as CFString, &v); return (v as? String) ?? "" }
        let label = [attr(kAXTitleAttribute), attr(kAXDescriptionAttribute), attr(kAXHelpAttribute)].filter { !$0.isEmpty }.joined(separator: " ")
        return (attr(kAXSubroleAttribute).isEmpty ? attr(kAXRoleAttribute) : attr(kAXSubroleAttribute), label)
    }

    /// Whether the field that would receive typing right now is a password field
    static var focusIsSecret: Bool {
        var f: CFTypeRef?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute as CFString, &f) == .success, let e = f else { return false }
        var v: CFTypeRef?
        AXUIElementCopyAttributeValue(e as! AXUIElement, kAXSubroleAttribute as CFString, &v)
        return (v as? String) == (kAXSecureTextFieldSubrole as String)
    }

    // Return has no name that could be checked, but it sends a message or presses a dialog's main button
    static let messengerIDs = ["com.apple.MobileSMS", "com.tinyspeck.slackmacgap", "com.hnc.Discord", "net.whatsapp.WhatsApp", "ru.keepcoder.Telegram", "org.telegram.desktop", "com.microsoft.teams", "com.microsoft.teams2",
                               "com.facebook.archon", "org.whispersystems.signal-desktop", "jp.naver.line.mac", "com.kakao.KakaoTalkMac", "com.skype.skype", "us.zoom.xos", "com.tencent.xinWeChat", "com.anthropic.claudefordesktop", "com.openai.chat"]
    static let mailIDs = ["com.apple.mail", "com.microsoft.Outlook", "com.readdle.smartemail-Mac", "com.superhuman.electron"]
    static let messengerPages = ["slack", "discord", "whatsapp", "telegram", "messenger", "microsoft teams", "google chat", "instagram", "messages for web"], mailPages = ["gmail", "outlook", "proton mail", "icloud mail", "fastmail", "yahoo mail"]
    /// Whether this key press or typed line would send something from this app or web page
    static func sends(_ a: [String: Any], app id: String, title: String) -> Bool {
        let t = title.lowercased(), chat = messengerIDs.contains(id) || messengerPages.contains { t.contains($0) }, mail = mailIDs.contains(id) || mailPages.contains { t.contains($0) }
        if a["type"] as? String == "type" { return chat && (a["text"] as? String ?? "").contains("\n") }
        guard a["type"] as? String == "key" else { return false }
        let k = Set((a["keys"] as? String ?? "").lowercased().split(whereSeparator: { "+- ".contains($0) }).map(String.init)), enter = k.contains("return") || k.contains("enter")
        if enter, k.contains("cmd") || k.contains("command") || k.contains("ctrl") || k.contains("control") { return chat || mail }
        if enter { return chat && !k.contains("shift") && !k.contains("opt") && !k.contains("option") && !k.contains("alt") }
        return mail && k.contains("d") && k.contains("shift") && (k.contains("cmd") || k.contains("command"))
    }
    /// Title of the front window, and the name of the button that Return would press in it
    static func frontWindow() -> (title: String, main: String) {
        guard let app = NSWorkspace.shared.frontmostApplication else { return ("", "") }
        let e = AXUIElementCreateApplication(app.processIdentifier); AXUIElementSetMessagingTimeout(e, 0.5)
        func get(_ x: AXUIElement, _ k: String) -> CFTypeRef? { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(x, k as CFString, &v) == .success ? v : nil }
        guard let w = get(e, kAXFocusedWindowAttribute), CFGetTypeID(w) == AXUIElementGetTypeID() else { return ("", "") }
        let win = w as! AXUIElement; var main = ""
        if let b = get(win, kAXDefaultButtonAttribute), CFGetTypeID(b) == AXUIElementGetTypeID() { main = get(b as! AXUIElement, kAXTitleAttribute) as? String ?? "" }
        return (get(win, kAXTitleAttribute) as? String ?? "", main)
    }

    static func isRisky(_ label: String) -> String? {
        let l = label.lowercased()
        return riskyWords.first { l.contains($0) }
    }

    private static func pressing(_ a: [String: Any], approved: Bool) -> Verdict {
        let text = a["text"] as? String ?? "", keys = (a["keys"] as? String ?? "").lowercased()
        guard !approved, text.contains("\n") || keys.contains("return") || keys.contains("enter") || keys.contains("shift") else { return .allow }
        let w = frontWindow(), id = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        if sends(a, app: id, title: w.title) { return .confirm("About to send this in \(Screen.frontApp). Go ahead?") }
        if keys == "return" || keys == "enter" || text.contains("\n"), !harmlessApps.contains(Screen.frontApp), isRisky(w.main) != nil { return .confirm("About to press '\(w.main)'. Go ahead?") }
        return .allow
    }

    /// Whether one action may be executed. approved = the user already approved it this turn.
    static func check(_ a: [String: Any], point: CGPoint?, approved: Bool) -> Verdict {
        switch a["type"] as? String ?? "" {
        case "type":
            let t = a["text"] as? String ?? ""
            if focusIsSecret { return .block("I don't type into password fields. Please enter it yourself.") }
            if secretPattern.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil { return .block("I don't type numbers that look like an ID or card number.") }
            return pressing(a, approved: approved)
        case "click":
            guard let p = point else { return .allow }
            let el = element(at: p)
            if el.role == (kAXSecureTextFieldSubrole as String) { return .allow }   // selecting the field is fine; typing is what gets blocked
            if harmlessApps.contains(Screen.frontApp) { return .allow }           // buttons in apps with nothing to undo, like Calculator's 'Clear'
            if let w = isRisky(el.label), !approved { return .confirm("About to click '\(el.label)' (\(w)). Go ahead?") }
            return .allow
        case "key":
            let k = (a["keys"] as? String ?? "").lowercased()
            if !approved, ["cmd+delete", "cmd+shift+delete", "cmd+opt+shift+delete"].contains(k.replacingOccurrences(of: " ", with: "")) {
                return .confirm("About to press the delete shortcut (\(k)). Go ahead?")
            }
            return pressing(a, approved: approved)
        default: return .allow
        }
    }
}
