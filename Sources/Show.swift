import AppKit
import WebKit

/// Example window: when the user is confused, shows an example (HTML+CSS, animations included) in a small floating window.
/// The user's own apps and desktop are never imitated: real captures are inserted instead (see Real).
/// Scripts are off and outside resources are blocked (a display-only window).
enum Show {
    private static var panel: NSPanel?
    private static var web: WKWebView?

    static func present(title: String, html raw: String) {
        let html = Real.fill(raw)          // fill velo:screen and friends with pictures taken just now
        DispatchQueue.main.async {
            let size = CGSize(width: 760, height: 500)
            if panel == nil {
                let p = NSPanel(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel], backing: .buffered, defer: false)
                p.isFloatingPanel = true; p.level = .floating; p.hidesOnDeactivate = false; p.isReleasedWhenClosed = false
                p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
                p.sharingType = ProcessInfo.processInfo.environment["VELO_DEBUG"] == "1" ? .readOnly : .none     // not captured in the screenshots Velo takes
                let cfg = WKWebViewConfiguration()
                cfg.defaultWebpagePreferences.allowsContentJavaScript = false
                let w = WKWebView(frame: CGRect(origin: .zero, size: size), configuration: cfg)
                w.autoresizingMask = [.width, .height]
                p.contentView = w
                panel = p; web = w
            }
            let f = Screen.mainFrame
            panel?.title = "Velo example · " + title
            panel?.setFrame(CGRect(x: f.maxX - size.width - 40, y: f.maxY - size.height - 130, width: size.width, height: size.height), display: true)
            // Nothing may reach an outside address: the content security policy blocks all images, fonts and connections and allows only inline styles
            let page = "<!doctype html><html><head><meta charset='utf-8'><meta http-equiv='Content-Security-Policy' content=\"default-src 'none'; style-src 'unsafe-inline'; img-src data:\"><style>html,body{margin:0;height:100%;font-family:-apple-system,'Apple SD Gothic Neo',sans-serif;background:#fbf8f3;color:#222;overflow:hidden}</style></head><body>\(html)</body></html>"
            web?.loadHTMLString(page, baseURL: nil)
            panel?.orderFrontRegardless()
        }
    }
    static func close() { DispatchQueue.main.async { panel?.orderOut(nil) } }
    static var isVisible: Bool { onMain { panel?.isVisible ?? false } }
}
