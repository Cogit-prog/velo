import AppKit
import ApplicationServices

/// Guard: whatever the brain says, this is one more barrier
enum Guard {
    enum Verdict: Equatable { case allow, confirm(String), block(String) }

    static let riskyWords = ["send", "pay", "buy", "purchase", "checkout", "delete", "erase", "empty trash", "publish", "post", "tweet",
                             "submit", "agree", "accept", "allow", "approve", "install"] + otherLanguages
    /// The same words on a Mac or a page in another language. A false match only costs one question. Languages that are not here are not recognized.
    private static let otherLanguages = [
        "보내기", "전송", "송금", "이체", "결제", "구매", "주문", "삭제", "지우기", "비우기", "게시", "제출", "동의", "허용", "승인", "설치",          // Korean
        "送信", "送る", "支払", "決済", "購入", "注文", "削除", "消去", "ゴミ箱を空", "投稿", "公開", "提出", "同意", "許可", "承認", "インストール",      // Japanese
        "senden", "bezahlen", "zahlen", "kaufen", "bestellen", "löschen", "papierkorb entleeren", "veröffentlichen", "absenden", "zustimmen", "akzeptieren", "erlauben", "genehmigen", "installieren",       // German
        "envoyer", "payer", "acheter", "commander", "supprimer", "effacer", "vider la corbeille", "publier", "soumettre", "accepter", "autoriser", "approuver", "installer",                                  // French
        "enviar", "pagar", "comprar", "eliminar", "borrar", "vaciar", "publicar", "aceptar", "permitir", "aprobar", "instalar",                                                                             // Spanish
        "excluir", "apagar", "esvaziar", "postar", "aceitar", "aprovar"]                                                                                                                                   // Portuguese (with the Spanish ones)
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
    static let browserIDs = ["com.apple.Safari", "com.google.Chrome", "org.mozilla.firefox", "company.thebrowser.Browser", "company.thebrowser.dia", "com.microsoft.edgemac", "com.brave.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "com.kagi.kagimacOS", "app.zen-browser.zen"]
    private static let enterKey: CGKeyCode = 36, spaceKey: CGKeyCode = 49, deleteKey: CGKeyCode = 51, dKey: CGKeyCode = 2
    /// Whether this key press or typed line would send something from this app or web page (page titles count only in browsers)
    static func sends(_ a: [String: Any], app id: String, title: String) -> Bool {
        let t = browserIDs.contains(id) ? title.lowercased() : ""
        let chat = messengerIDs.contains(id) || messengerPages.contains { t.contains($0) }, mail = mailIDs.contains(id) || mailPages.contains { t.contains($0) }
        if a["type"] as? String == "type" { return chat && (a["text"] as? String ?? "").contains("\n") }
        guard a["type"] as? String == "key", let (key, flags) = Hands.parseKeys(a["keys"] as? String ?? "") else { return false }
        let cmd = flags.contains(.maskCommand) || flags.contains(.maskControl), line = flags.contains(.maskShift) || flags.contains(.maskAlternate)
        if key == enterKey { return cmd ? chat || mail : chat && !line }
        return mail && key == dKey && flags.contains(.maskShift) && flags.contains(.maskCommand)
    }
    private static func get(_ x: AXUIElement, _ k: String) -> CFTypeRef? {
        AXUIElementSetMessagingTimeout(x, 0.5)
        var v: CFTypeRef?; return AXUIElementCopyAttributeValue(x, k as CFString, &v) == .success ? v : nil
    }
    private static func child(_ x: AXUIElement, _ k: String) -> AXUIElement? { get(x, k).flatMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil } }
    private static var frontElement: AXUIElement? { NSWorkspace.shared.frontmostApplication.map { AXUIElementCreateApplication($0.processIdentifier) } }
    static var frontTitle: String { frontElement.flatMap { child($0, kAXFocusedWindowAttribute) }.flatMap { get($0, kAXTitleAttribute) as? String } ?? "" }
    /// Names of the buttons that Return or Space would press: the one that has the keyboard, and the window's main one (Return only)
    static func pressed(byReturn: Bool) -> [String] {
        guard let app = frontElement else { return [] }
        var names: [String] = []
        if let f = child(app, kAXFocusedUIElementAttribute), let role = get(f, kAXRoleAttribute) as? String, role == (kAXButtonRole as String) || role == "AXLink" {
            names.append([kAXTitleAttribute, kAXDescriptionAttribute].compactMap { get(f, $0) as? String }.joined(separator: " "))
        }
        if byReturn, let w = child(app, kAXFocusedWindowAttribute), let b = child(w, kAXDefaultButtonAttribute), let t = get(b, kAXTitleAttribute) as? String { names.append(t) }
        return names
    }
    /// The app and window in front, without the numbers that change by themselves ("Inbox (3)")
    static var place: String {
        guard let app = NSWorkspace.shared.frontmostApplication else { return "" }
        return "\(app.processIdentifier) " + frontTitle.filter { !$0.isNumber && $0 != "(" && $0 != ")" }.trimmingCharacters(in: .whitespaces)
    }

    static func isRisky(_ label: String) -> String? {
        let l = label.lowercased()
        return riskyWords.first { l.contains($0) }
    }

    private static func pressing(_ a: [String: Any], approved: Bool) -> Verdict {
        guard !approved else { return .allow }
        let line = (a["text"] as? String ?? "").contains("\n"), k = Hands.parseKeys(a["keys"] as? String ?? "")
        let enter = line || k?.0 == enterKey, space = k?.0 == spaceKey && k?.1.isEmpty == true
        guard enter || space || k?.0 == dKey else { return .allow }
        if !space, sends(a, app: NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "", title: frontTitle) { return .confirm("About to send this in \(Screen.frontApp). Go ahead?") }
        if enter || space, !harmlessApps.contains(Screen.frontApp), let b = pressed(byReturn: enter).first(where: { isRisky($0) != nil }) { return .confirm("About to press '\(b)'. Go ahead?") }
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
            if !approved, let (key, flags) = Hands.parseKeys(k), key == deleteKey, flags.contains(.maskCommand) {
                return .confirm("About to press the delete shortcut (\(k)). Go ahead?")
            }
            return pressing(a, approved: approved)
        default: return .allow
        }
    }
}
