import AppKit
import WebKit
import AVFoundation

/// Result viewer: plays the videos (and shows the pictures) a Crew job made, side by side, in a floating Velo window.
/// "play it", "play both", "show me the videos" after a job finishes.
enum Preview {
    private static var panel: NSPanel?
    private static var web: WKWebView?
    static let videoTypes = ["mp4", "mov", "m4v"], imageTypes = ["png", "jpg", "jpeg", "gif", "webp"]

    /// Media files directly inside a folder (not in sub-folders), videos first
    static func media(in dir: String) -> [String] {
        let all = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
        let ext: (String) -> String = { ($0 as NSString).pathExtension.lowercased() }
        return all.filter { videoTypes.contains(ext($0)) } + all.filter { imageTypes.contains(ext($0)) }
    }

    /// Where a job's media is: the folder itself, or else its newest sub-folder that holds any (a reusable job writes into results_<time>/)
    static func mediaDir(_ dir: String) -> String? {
        if !media(in: dir).isEmpty { return dir }
        let fm = FileManager.default
        let subs = ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter { !$0.hasPrefix(".") && !["work", "tmp", "temp", "cache"].contains($0.lowercased()) }.map { dir + "/" + $0 }
        let dated = subs.compactMap { p -> (String, Date)? in
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue, !media(in: p).isEmpty, let m = (try? fm.attributesOfItem(atPath: p))?[.modificationDate] as? Date else { return nil }
            return (p, m)
        }
        return dated.max { $0.1 < $1.1 }?.0
    }

    /// A short label from the picture shape: 16:9, 9:16, 1:1 …
    static func shape(_ w: CGFloat, _ h: CGFloat) -> String {
        guard w > 0, h > 0 else { return "" }
        let r = Double(w / h)
        let known: [(String, Double)] = [("16:9", 16.0 / 9.0), ("9:16", 9.0 / 16.0), ("1:1", 1.0), ("4:3", 4.0 / 3.0), ("3:4", 0.75), ("4:5", 0.8)]
        for k in known { if abs(r - k.1) < 0.03 { return k.0 } }
        return r > 1 ? "wide" : "tall"
    }

    @discardableResult
    static func present(dir: String, title: String) -> Bool {
        let files = Array(media(in: dir).prefix(4))
        guard !files.isEmpty else { return false }
        var cells = "", ratios: [CGFloat] = []
        for (i, f) in files.enumerated() {
            let url = URL(fileURLWithPath: dir).appendingPathComponent(f), isVideo = videoTypes.contains(url.pathExtension.lowercased())
            var size = CGSize(width: 16, height: 9)
            if isVideo, let t = AVURLAsset(url: url).tracks(withMediaType: .video).first { let s = t.naturalSize.applying(t.preferredTransform); size = CGSize(width: abs(s.width), height: abs(s.height)) }
            else if let img = NSImage(contentsOf: url) { size = img.size }
            ratios.append(size.width / max(1, size.height))
            let name = f.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;"), src = f.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? f
            let body = isVideo ? "<video src='\(src)' autoplay loop playsinline \(i == 0 ? "" : "muted")></video>" : "<img src='\(src)'>"
            cells += "<div class='c' style='aspect-ratio:\(size.width)/\(size.height)'>\(body)<div class='t'><b>\(shape(size.width, size.height))</b>\(name)</div></div>"
        }
        let page = "<!doctype html><html><head><meta charset='utf-8'><meta http-equiv='Content-Security-Policy' content=\"default-src 'none'; style-src 'unsafe-inline'; img-src 'self'; media-src 'self'\"><style>html,body{margin:0;height:100%;background:#0e0f13;font-family:-apple-system,sans-serif;overflow:hidden}.r{display:flex;gap:14px;height:100%;padding:14px;box-sizing:border-box;justify-content:center}.c{position:relative;height:100%;border-radius:14px;overflow:hidden;background:#000;box-shadow:0 0 0 1px rgba(255,255,255,.12)}video,img{width:100%;height:100%;object-fit:cover;display:block}.t{position:absolute;left:10px;top:10px;max-width:calc(100% - 20px);padding:5px 10px;border-radius:999px;background:rgba(0,0,0,.6);color:#fff;font-size:12px;font-weight:500;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}.t b{color:#ff9a6b;margin-right:7px;font-weight:700}</style></head><body><div class='r'>\(cells)</div></body></html>"
        let pageURL = URL(fileURLWithPath: dir).appendingPathComponent(".velo_preview.html")
        guard (try? page.write(to: pageURL, atomically: true, encoding: .utf8)) != nil else { return false }
        DispatchQueue.main.async {
            let f = Screen.mainFrame, h = min(620, f.height * 0.62) , w = min(f.width - 80, ratios.reduce(0) { $0 + $1 * (h - 28) } + CGFloat(ratios.count + 1) * 14)
            if panel == nil {
                let p = NSPanel(contentRect: CGRect(x: 0, y: 0, width: w, height: h), styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel], backing: .buffered, defer: false)
                p.isFloatingPanel = true; p.level = .floating; p.hidesOnDeactivate = false; p.isReleasedWhenClosed = false
                p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
                p.sharingType = ProcessInfo.processInfo.environment["VELO_DEBUG"] == "1" ? .readOnly : .none
                let cfg = WKWebViewConfiguration()
                cfg.defaultWebpagePreferences.allowsContentJavaScript = false
                cfg.mediaTypesRequiringUserActionForPlayback = []
                let v = WKWebView(frame: CGRect(x: 0, y: 0, width: w, height: h), configuration: cfg)
                v.autoresizingMask = [.width, .height]; p.contentView = v
                panel = p; web = v
            }
            panel?.title = "Velo · " + title
            panel?.setFrame(CGRect(x: f.midX - w / 2, y: f.midY - h / 2 - 20, width: w, height: h + 28), display: true)
            web?.loadFileURL(pageURL, allowingReadAccessTo: URL(fileURLWithPath: dir))
            panel?.orderFrontRegardless()
        }
        return true
    }
    /// The newest web page the coder wrote in a folder during the last minutes (index.html first), looking two levels deep
    static func newestPage(in dir: String, within: TimeInterval = 1800) -> String? {
        var best: (String, Date)?
        let fm = FileManager.default
        func scan(_ d: String, _ depth: Int) {
            for f in (try? fm.contentsOfDirectory(atPath: d)) ?? [] where !f.hasPrefix(".") && f != "node_modules" {
                let p = d + "/" + f; var isDir: ObjCBool = false
                guard fm.fileExists(atPath: p, isDirectory: &isDir) else { continue }
                if isDir.boolValue { if depth < 2 { scan(p, depth + 1) }; continue }
                guard f.lowercased().hasSuffix(".html"), let m = (try? fm.attributesOfItem(atPath: p))?[.modificationDate] as? Date, Date().timeIntervalSince(m) < within else { continue }
                if best == nil || m > best!.1 { best = (p, m) }
            }
        }
        scan(dir, 0)
        return best?.0
    }

    /// Runs a web app the coder just built in a Velo window (scripts on, reading only that app's folder)
    private static var appPanel: NSPanel?
    private static var appWeb: WKWebView?
    static func presentApp(page: String) {
        DispatchQueue.main.async {
            let f = Screen.mainFrame, size = CGSize(width: min(1180, f.width - 120), height: min(760, f.height - 160))
            if appPanel == nil {
                let p = NSPanel(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
                p.isFloatingPanel = true; p.level = .floating; p.hidesOnDeactivate = false; p.isReleasedWhenClosed = false
                p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
                let v = WKWebView(frame: CGRect(origin: .zero, size: size), configuration: WKWebViewConfiguration())
                v.autoresizingMask = [.width, .height]; p.contentView = v
                appPanel = p; appWeb = v
            }
            let url = URL(fileURLWithPath: page)
            appPanel?.title = "Velo · " + url.deletingLastPathComponent().lastPathComponent + " / " + url.lastPathComponent
            appPanel?.setFrame(CGRect(x: f.midX - size.width / 2, y: f.midY - size.height / 2 - 10, width: size.width, height: size.height), display: true)
            appWeb?.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
            appPanel?.orderFrontRegardless()
        }
    }

    static func close() { DispatchQueue.main.async { web?.loadHTMLString("", baseURL: nil); panel?.orderOut(nil); appWeb?.loadHTMLString("", baseURL: nil); appPanel?.orderOut(nil) } }
    static var isVisible: Bool { onMain { (panel?.isVisible ?? false) || (appPanel?.isVisible ?? false) } }
}
