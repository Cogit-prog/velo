import AppKit
import CoreGraphics

/// Hands: mouse and keyboard. Input we generate carries a marker so it can be told apart from the user's real input
enum Hands {
    static let marker: Int64 = 0x4D414C44
    /// Action speed: 1 = normal, larger = slower
    static var pace: Double = 1
    private static func nap(_ us: Double) { usleep(UInt32(max(0, us * pace))) }
    private static let src = CGEventSource(stateID: .hidSystemState)

    private static func post(_ e: CGEvent?) {
        guard let e = e else { return }
        e.setIntegerValueField(.eventSourceUserData, value: marker)
        e.post(tap: .cghidEventTap)
    }

    static func move(to p: CGPoint) {
        post(CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left))
    }

    /// Moves smoothly so a person can follow it by eye
    static func glide(to p: CGPoint, steps baseSteps: Int = 12) {
        let steps = max(2, Int(Double(baseSteps) * pace))
        let from = CGEvent(source: nil)?.location ?? p
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps), e = t * t * (3 - 2 * t)
            move(to: CGPoint(x: from.x + (p.x - from.x) * e, y: from.y + (p.y - from.y) * e))
            nap(9000)
        }
    }

    static func click(at p: CGPoint, right: Bool = false, count: Int = 1) {
        glide(to: p)
        let (down, up, btn): (CGEventType, CGEventType, CGMouseButton) = right ? (.rightMouseDown, .rightMouseUp, .right) : (.leftMouseDown, .leftMouseUp, .left)
        for i in 1...max(1, count) {
            for t in [down, up] {
                let e = CGEvent(mouseEventSource: src, mouseType: t, mouseCursorPosition: p, mouseButton: btn)
                e?.setIntegerValueField(.mouseEventClickState, value: Int64(i))
                post(e); nap(30000)
            }
        }
    }

    static func drag(from a: CGPoint, to b: CGPoint) {
        glide(to: a)
        post(CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: a, mouseButton: .left)); usleep(80000)
        for i in 1...20 {
            let t = CGFloat(i) / 20
            post(CGEvent(mouseEventSource: src, mouseType: .leftMouseDragged, mouseCursorPosition: CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), mouseButton: .left))
            usleep(12000)
        }
        post(CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: b, mouseButton: .left))
    }

    static func scroll(at p: CGPoint, dy: Int) {
        glide(to: p, steps: 6)
        let n = abs(dy), dir: Int32 = dy < 0 ? -1 : 1
        for _ in 0..<max(1, n) {
            post(CGEvent(scrollWheelEvent2Source: src, units: .line, wheelCount: 1, wheel1: dir * 3, wheel2: 0, wheel3: 0)); usleep(15000)
        }
    }

    /// Entering text: put it on the clipboard briefly, paste with ⌘V, then restore the original clipboard.
    /// (With a non-Latin input method active, per-character key events are ignored in places like save dialogs and the Finder path field: confirmed in testing)
    static func paste(_ text: String) {
        let pb = NSPasteboard.general
        let saved: [[(NSPasteboard.PasteboardType, Data)]] = (pb.pasteboardItems ?? []).map { item in item.types.compactMap { t in item.data(forType: t).map { (t, $0) } } }
        pb.clearContents(); pb.setString(text, forType: .string)
        key("cmd+v")
        nap(250_000)
        pb.clearContents()
        if !saved.isEmpty {
            let items = saved.map { pairs -> NSPasteboardItem in let it = NSPasteboardItem(); for (t, d) in pairs { it.setData(d, forType: t) }; return it }
            pb.writeObjects(items)
        }
    }
    static func type(_ text: String) {
        for ch in text {
            let u = Array(String(ch).utf16)
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down)
                e?.keyboardSetUnicodeString(stringLength: u.count, unicodeString: u)
                post(e)
            }
            nap(7000)
        }
    }

    static let keyCodes: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15,
        "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29,
        "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44,
        "n": 45, "m": 46, ".": 47, "`": 50,
        "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51, "esc": 53, "escape": 53,
        "left": 123, "right": 124, "down": 125, "up": 126, "home": 115, "end": 119, "pageup": 116, "pagedown": 121, "forwarddelete": 117,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111,
    ]

    /// Turns text like "cmd+shift+a" into (key, modifiers). nil for an unknown key.
    static func parseKeys(_ s: String) -> (CGKeyCode, CGEventFlags)? {
        var flags: CGEventFlags = []
        var key: CGKeyCode?
        for part in s.lowercased().split(separator: "+").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            switch part {
            case "cmd", "command", "⌘": flags.insert(.maskCommand)
            case "shift", "⇧": flags.insert(.maskShift)
            case "opt", "option", "alt", "⌥": flags.insert(.maskAlternate)
            case "ctrl", "control", "⌃": flags.insert(.maskControl)
            case "fn": flags.insert(.maskSecondaryFn)
            default: guard let k = keyCodes[part] else { return nil }; key = k
            }
        }
        guard let k = key else { return nil }
        return (k, flags)
    }

    @discardableResult static func key(_ s: String) -> Bool {
        guard let (k, flags) = parseKeys(s) else { return false }
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: k, keyDown: down)
            e?.flags = flags
            post(e); usleep(20000)
        }
        return true
    }

    static func open(app: String) { run("/usr/bin/open", ["-a", app]) }

    /// Top-left corner of the frontmost window (used to remember an unnamed button as "a position inside the window")
    static func windowOrigin() -> CGPoint? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        var w: CFTypeRef?, pv: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ax, kAXFocusedWindowAttribute as CFString, &w) == .success, let win = w,
              AXUIElementCopyAttributeValue(win as! AXUIElement, kAXPositionAttribute as CFString, &pv) == .success else { return nil }
        var p = CGPoint.zero; AXValueGetValue(pv as! AXValue, .cgPoint, &p); return p
    }

    /// Positions of the labels just made (id → screen point)
    static var marks: [String: CGPoint] = [:]
    private static let roleKo: [String: String] = ["AXButton": "button", "AXPopUpButton": "popup", "AXMenuButton": "menu-button", "AXCheckBox": "checkbox", "AXRadioButton": "radio", "AXLink": "link", "AXTextField": "field", "AXTextArea": "field", "AXSearchField": "search-field", "AXMenuItem": "menu-item", "AXMenuBarItem": "menu", "AXTab": "tab", "AXSwitch": "switch", "AXSlider": "slider", "AXStaticText": "text", "AXCell": "cell", "AXRow": "row", "AXImage": "image", "AXComboBox": "popup", "AXDisclosureTriangle": "disclosure"]
    /// Makes short labels for the clickable things in the frontmost app: "e7 button 'Add' @920,547" (coordinates are picture coordinates).
    /// The point is to pick the exact spot by this list's id instead of estimating from the picture. Scans for at most 0.3 seconds.
    static func outline(scale: CGFloat, limit: Int = 90, budget: Double = 0.3) -> String {
        marks = [:]
        guard let app = NSWorkspace.shared.frontmostApplication else { return "" }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.2)
        let t0 = Date(); var lines: [String] = []; var queue: [AXUIElement] = [root]; var seen = 0
        func s(_ el: AXUIElement, _ k: String) -> String { var v: CFTypeRef?; AXUIElementCopyAttributeValue(el, k as CFString, &v); return (v as? String) ?? "" }
        while !queue.isEmpty, lines.count < limit, seen < 2500, Date().timeIntervalSince(t0) < budget {
            let el = queue.removeFirst(); seen += 1
            let role = s(el, kAXRoleAttribute)
            if let ko = roleKo[role] {
                var name = s(el, kAXTitleAttribute); if name.isEmpty { name = s(el, kAXDescriptionAttribute) }
                if name.isEmpty, role == "AXStaticText" || role == "AXTextField" { name = s(el, kAXValueAttribute) }
                let pressable = !["AXStaticText", "AXImage", "AXCell", "AXRow"].contains(role)
                if !name.isEmpty || pressable {
                    var pv: CFTypeRef?, sv: CFTypeRef?
                    if AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &pv) == .success, AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sv) == .success {
                        var p = CGPoint.zero, z = CGSize.zero
                        AXValueGetValue(pv as! AXValue, .cgPoint, &p); AXValueGetValue(sv as! AXValue, .cgSize, &z)
                        if z.width > 3, z.height > 3, z.width < 1200, p.x >= 0, p.y >= 0 {
                            let c = CGPoint(x: p.x + z.width / 2, y: p.y + z.height / 2), id = "e\(lines.count + 1)"
                            marks[id] = c
                            lines.append("\(id) \(ko) '\(String(name.prefix(28)))' @\(Int(c.x / scale)),\(Int(c.y / scale))")
                        }
                    }
                }
            }
            var kids: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &kids) == .success, let arr = kids as? [AXUIElement] { queue.append(contentsOf: arr) }
        }
        return lines.joined(separator: "\n")
    }

    /// Finds a screen element of the frontmost app by name and returns its center (found directly, without sending a picture to ask)
    static func find(_ name: String) -> CGPoint? {
        guard !name.isEmpty, let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.4)
        let want = name.lowercased()
        func center(_ el: AXUIElement) -> CGPoint? {
            var pv: CFTypeRef?, sv: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &pv) == .success, AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sv) == .success else { return nil }
            var p = CGPoint.zero, s = CGSize.zero
            AXValueGetValue(pv as! AXValue, .cgPoint, &p); AXValueGetValue(sv as! AXValue, .cgSize, &s)
            guard s.width > 2, s.height > 2, s.width < 900, p.x >= 0, p.y >= 0 else { return nil }
            return CGPoint(x: p.x + s.width / 2, y: p.y + s.height / 2)
        }
        var queue: [AXUIElement] = [root], seen = 0, partial: CGPoint?
        while !queue.isEmpty, seen < 5000 {
            let el = queue.removeFirst(); seen += 1
            for k in [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXHelpAttribute] {
                var v: CFTypeRef?
                guard AXUIElementCopyAttributeValue(el, k as CFString, &v) == .success, let t = (v as? String)?.lowercased(), !t.isEmpty else { continue }
                if t == want, let c = center(el) { return c }
                if partial == nil, t.count < want.count + 12, t.contains(want), let c = center(el) { partial = c }
            }
            var kids: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &kids) == .success, let arr = kids as? [AXUIElement] { queue.append(contentsOf: arr) }
        }
        return partial
    }

    static func waitFront(_ app: String, max: Double = 2.0) -> Bool {
        let want = app.lowercased().replacingOccurrences(of: ".app", with: "")
        let end = Date().addingTimeInterval(max)
        repeat {
            if let f = NSWorkspace.shared.frontmostApplication {
                let names = [f.localizedName ?? "", f.bundleURL?.deletingPathExtension().lastPathComponent ?? "", f.bundleIdentifier ?? ""].map { $0.lowercased() }
                if names.contains(where: { !$0.isEmpty && ($0 == want || $0.contains(want) || want.contains($0)) }) { return true }
            }
            usleep(40000)
        } while Date() < end
        return false
    }

    /// Volume: raises or lowers by delta; if mute is given, turns mute on or off (needs no permission)
    static func volume(delta: Int, mute: Bool?) {
        if let m = mute { run("/usr/bin/osascript", ["-e", "set volume output muted \(m)"]); return }
        let d = Swift.max(-100, Swift.min(100, delta))
        run("/usr/bin/osascript", ["-e", "set v to (output volume of (get volume settings)) + (\(d))", "-e", "if v < 0 then set v to 0", "-e", "if v > 100 then set v to 100",
                                   "-e", "set volume output muted false", "-e", "set volume output volume v"])
    }
    /// Moves the frontmost window straight to the left half, right half, or full screen (no menu clicks). true on success.
    @discardableResult static func tile(_ side: String) -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication, let scr = NSScreen.screens.first else { return false }
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        var w: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ax, kAXFocusedWindowAttribute as CFString, &w) == .success, let win = w else { return false }
        let v = scr.visibleFrame, top = scr.frame.height - v.maxY
        var origin = CGPoint(x: v.minX + (side == "right" ? v.width / 2 : 0), y: top)
        var size = CGSize(width: side == "full" ? v.width : v.width / 2, height: v.height)
        guard let p = AXValueCreate(.cgPoint, &origin), let s = AXValueCreate(.cgSize, &size) else { return false }
        let el = win as! AXUIElement
        let a = AXUIElementSetAttributeValue(el, kAXPositionAttribute as CFString, p)
        let b = AXUIElementSetAttributeValue(el, kAXSizeAttribute as CFString, s)
        AXUIElementSetAttributeValue(el, kAXPositionAttribute as CFString, p)      // once more after the resize (some apps get pushed off screen)
        return a == .success && b == .success
    }

    static func open(url: String, app: String? = nil, newWindow: Bool = false) {
        guard let u = URL(string: url), let sch = u.scheme?.lowercased(), ["http", "https", "x-apple.systempreferences"].contains(sch) else { return }
        if sch == "x-apple.systempreferences" {      // go straight to that pane of System Settings and wait briefly for the window to come to the front
            run("/usr/bin/open", [u.absoluteString])
            let t0 = Date()
            while Date().timeIntervalSince(t0) < 3, NSWorkspace.shared.frontmostApplication?.bundleIdentifier != "com.apple.systempreferences" { Thread.sleep(forTimeInterval: 0.05) }
            Thread.sleep(forTimeInterval: 0.4); return
        }
        if newWindow {       // only Chromium-family browsers support opening a new window
            let a = app ?? "Google Chrome"
            if a.contains("Chrome") || a.contains("Edge") || a.contains("Brave") || a.contains("Arc") { run("/usr/bin/open", ["-na", a, "--args", "--new-window", u.absoluteString]); return }
        }
        run("/usr/bin/open", (app.map { ["-a", $0] } ?? []) + [u.absoluteString])
    }
    private static func run(_ path: String, _ args: [String]) {
        let p = Process(); p.executableURL = URL(fileURLWithPath: path); p.arguments = args
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try? p.run(); p.waitUntilExit()
    }
}
