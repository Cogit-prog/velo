import AppKit
import CoreGraphics

/// Real screens for the example window. These pictures are only used in the window on this Mac and are not sent to the model.
///   velo:screen        the whole screen right now
///   velo:desktop       the desktop without windows (wallpaper + icons)
///   velo:window:AppName  that app's front window (even if other windows cover it)
enum Real {
    static func fill(_ given: String) -> String {
        let html = given.contains("velo:") ? given : (rescue(given) ?? given)
        guard html.contains("velo:"), let re = try? NSRegularExpression(pattern: "velo:(screen|desktop|window:[^\"'<>)]+)") else { return html }
        var out = html, done: [String: String] = [:]
        let ns = html as NSString
        for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let token = ns.substring(with: m.range)
            if done[token] == nil { done[token] = uri(token) ?? ""; log("real screen \(token) \(done[token]!.isEmpty ? "failed" : "added")") }
        }
        for t in done.keys.sorted(by: { $0.count > $1.count }) { out = out.replacingOccurrences(of: t, with: done[t]!.isEmpty ? blank : done[t]!) }
        return out
    }
    private static let blank = "data:,"

    /// Safety net: if the brain drew a mock-up of an app or the desktop anyway, drop the drawing and put its text under a real picture
    static func rescue(_ html: String) -> String? {
        var t = html
        for (a, b) in [("(?is)<style.*?</style>", ""), ("(?i)<br\\s*/?>|</(div|p|li|h\\d|tr|button)>", "\n"), ("<[^>]+>", " ")] { t = t.replacingOccurrences(of: a, with: b, options: .regularExpression) }
        let lines = t.components(separatedBy: "\n").map { $0.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let all = lines.joined(separator: " ")
        let mock = html.range(of: "(?i)box-shadow|position:\\s*absolute|traffic|class=.?(win|bar|dock|menu|desk)", options: .regularExpression) != nil
        guard mock else { return nil }
        var token: String?
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        for a in apps {
            let names = [a.localizedName, a.bundleURL?.deletingPathExtension().lastPathComponent].compactMap { $0 }.filter { $0.count >= 3 }
            if let n = names.first(where: { all.localizedCaseInsensitiveContains($0) }) { token = "velo:window:" + n; break }
        }
        if token == nil, all.contains("Chrome") { token = "velo:window:Google Chrome" }
        if token == nil, ["desktop", "wallpaper"].contains(where: { all.localizedCaseInsensitiveContains($0) }) { token = "velo:desktop" }
        if ["menu bar", "your screen", "this screen", "the Dock"].contains(where: { all.localizedCaseInsensitiveContains($0) }) { token = "velo:screen" }
        guard let token else { return nil }        // concept drawings (steps, relations) stay as they are
        log("replaced a mock-up with the real screen  \(token)")
        let esc = lines.prefix(4).map { "<div>\($0)</div>" }.joined()
        return "<img src=\"\(token)\" style=\"width:100%;height:360px;object-fit:contain;object-position:top;display:block;background:#222\"><div style=\"padding:12px 18px;font-size:16px;line-height:1.55\">\(esc)</div>"
    }

    private static func uri(_ token: String) -> String? {
        let cfg = Config.load()
        var jpeg: Data?
        if token == "velo:screen" { jpeg = Screen.capture(cfg: cfg)?.jpeg }
        else if token == "velo:desktop" { jpeg = desktop() }
        else {
            let raw = String(token.dropFirst("velo:window:".count)); let name = (raw.removingPercentEncoding ?? raw).trimmingCharacters(in: .whitespaces)
            jpeg = window(name, hidden: cfg.redactApps)
        }
        // fall back to the current screen
        if jpeg == nil, token != "velo:screen" { jpeg = Screen.capture(cfg: cfg)?.jpeg }
        return jpeg.map { "data:image/jpeg;base64," + $0.base64EncodedString() }
    }

    private static func list(_ o: CGWindowListOption) -> [[String: Any]] { CGWindowListCopyWindowInfo(o, kCGNullWindowID) as? [[String: Any]] ?? [] }
    private static func layer(_ w: [String: Any]) -> Int { w[kCGWindowLayer as String] as? Int ?? 0 }
    private static func owner(_ w: [String: Any]) -> String { w[kCGWindowOwnerName as String] as? String ?? "" }
    private static func rect(_ w: [String: Any]) -> CGRect { (w[kCGWindowBounds as String] as? [String: Any]).flatMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) } ?? .zero }

    /// Captures one window by number (no shadow, complete even when covered)
    private static func shoot(_ w: [String: Any]) -> CGImage? {
        guard let id = w[kCGWindowNumber as String] as? Int else { return nil }
        let tmp = NSTemporaryDirectory() + "velo_w_\(UUID().uuidString).png"
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture"); p.arguments = ["-x", "-o", "-l", String(id), tmp]
        do { try p.run(); p.waitUntilExit() } catch { return nil }
        return NSImage(contentsOfFile: tmp)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
    private static func jpeg(_ layers: [CGImage]) -> Data? {
        guard let a = layers.first else { return nil }
        let w = min(1520, a.width), h = Int((Double(w) * Double(a.height) / Double(a.width)).rounded())
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.interpolationQuality = .high
        c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        for l in layers { c.draw(l, in: CGRect(x: 0, y: 0, width: w, height: h)) }
        return c.makeImage().flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .jpeg, properties: [.compressionFactor: 0.82]) }
    }

    private static func desktop() -> Data? {
        let f = Screen.mainFrame.size
        let full = list([.optionOnScreenOnly]).filter { layer($0) < -2_147_480_000 && rect($0).size == f && rect($0).origin == .zero }
        let paper = full.first { owner($0) == "Dock" || owner($0).contains("Wallpaper") }
        let icons = full.first { owner($0) == "Finder" }
        return paper.flatMap(shoot).flatMap { p in jpeg([p] + [icons.flatMap(shoot)].compactMap { $0 }) }
    }

    private static func window(_ name: String, hidden: [String]) -> Data? {
        let app = NSWorkspace.shared.runningApplications.first { a in
            guard a.activationPolicy == .regular else { return false }
            let names = [a.localizedName, a.bundleURL?.deletingPathExtension().lastPathComponent, a.bundleIdentifier].compactMap { $0 }
            return names.contains { $0.localizedCaseInsensitiveContains(name) }
        }
        guard let app else { return nil }
        let own = app.localizedName ?? name
        if hidden.contains(where: { own.localizedCaseInsensitiveContains($0) || name.localizedCaseInsensitiveContains($0) }) { return nil }     // never capture apps the user chose to hide
        let w = list([.optionOnScreenOnly, .excludeDesktopElements]).first { ($0[kCGWindowOwnerPID as String] as? Int32) == app.processIdentifier && layer($0) == 0 && rect($0).width > 200 && rect($0).height > 150 }
        return w.flatMap(shoot).flatMap { jpeg([$0]) }
    }
}
