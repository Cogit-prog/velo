import AppKit

/// Reference image window: a sample image kept on the side while working (a part of the screen, a file, or an image from the web).
/// It floats small at the top right of the screen, with the to-do list placed below it.
enum Ref {
    private static var panel: NSPanel?
    private static var view: NSImageView?

    static func present(title: String, image: NSImage) {
        DispatchQueue.main.async {
            if panel == nil {
                let p = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 320, height: 240), styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel], backing: .buffered, defer: false)
                p.isFloatingPanel = true; p.level = .floating; p.hidesOnDeactivate = false; p.isReleasedWhenClosed = false
                p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
                p.sharingType = ProcessInfo.processInfo.environment["VELO_DEBUG"] == "1" ? .readOnly : .none     // not captured in the screenshots Velo takes
                let v = NSImageView(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
                v.imageScaling = .scaleProportionallyUpOrDown; v.autoresizingMask = [.width, .height]
                p.contentView = v
                panel = p; view = v
            }
            // fit within 360x300, keeping the aspect ratio
            let s = image.size, k = min(360 / max(s.width, 1), 300 / max(s.height, 1), 1.5)
            let w = max(160, (s.width * k).rounded()), h = max(100, (s.height * k).rounded())
            let f = Screen.mainFrame
            view?.image = image
            panel?.title = "Velo reference · " + title
            panel?.setContentSize(CGSize(width: w, height: h))
            if let fr = panel?.frame { panel?.setFrameOrigin(CGPoint(x: f.maxX - fr.width - 24, y: f.maxY - 96 - fr.height)) }
            panel?.orderFrontRegardless()
        }
    }

    static func close() { DispatchQueue.main.async { panel?.orderOut(nil) } }
    static var isVisible: Bool { onMain { panel?.isVisible ?? false } }

    /// The reference window's frame in the overlay window's coordinates (top is 0). Nil when it is not showing. (Main thread only.)
    static func frame(in win: NSWindow?) -> CGRect? {
        guard let p = panel, p.isVisible, let win = win else { return nil }
        return CGRect(x: p.frame.minX - win.frame.minX, y: win.frame.maxY - p.frame.maxY, width: p.frame.width, height: p.frame.height)
    }

    /// Fetch an image from the web (nil if it is not an image, is over 10MB, or does not arrive within 8 seconds)
    static func fetch(_ address: String) -> NSImage? {
        guard let u = URL(string: address), ["http", "https"].contains(u.scheme ?? "") else { return nil }
        var req = URLRequest(url: u, timeoutInterval: 8); req.setValue("image/*", forHTTPHeaderField: "Accept")
        let sem = DispatchSemaphore(value: 0); var img: NSImage?
        URLSession.shared.dataTask(with: req) { d, _, _ in
            if let d = d, d.count < 10_000_000 { img = NSImage(data: d) }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 9)
        return img
    }
}
