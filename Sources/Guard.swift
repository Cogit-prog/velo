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

    static func isRisky(_ label: String) -> String? {
        let l = label.lowercased()
        return riskyWords.first { l.contains($0) }
    }

    /// Whether one action may be executed. approved = the user already approved it this turn.
    static func check(_ a: [String: Any], point: CGPoint?, approved: Bool) -> Verdict {
        switch a["type"] as? String ?? "" {
        case "type":
            let t = a["text"] as? String ?? ""
            if focusIsSecret { return .block("I don't type into password fields. Please enter it yourself.") }
            if secretPattern.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil { return .block("I don't type numbers that look like an ID or card number.") }
            return .allow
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
            return .allow
        default: return .allow
        }
    }
}
