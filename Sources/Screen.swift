import AppKit
import CoreGraphics

/// Eyes: captures the screen, blacks out the windows of redacted apps, then scales it down to a JPEG
struct Shot {
    let jpeg: Data
    let scale: CGFloat        // picture pixels → screen points (multiply to get screen coordinates)
    let size: CGSize          // picture size (pixels)
    let redacted: [String]    // names of redacted apps
}

enum Screen {
    /// Stand-in screen used only in test mode (--ask --shot file). Always nil in the real app.
    static var testShot: String?
    static var mainFrame: CGRect { NSScreen.screens.first?.frame ?? CGRect(x: 0, y: 0, width: 1920, height: 1080) }

    static func capture(cfg: Config) -> Shot? {
        let tmp = NSTemporaryDirectory() + "velo_\(UUID().uuidString).jpg"
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        if testShot == nil {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-x", "-D", "1", "-t", "jpg", tmp]
            do { try p.run(); p.waitUntilExit() } catch { log("screen capture failed: \(error)"); return nil }
        }
        guard let src = NSImage(contentsOfFile: testShot ?? tmp), let cg = src.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let pts = mainFrame.size
        let w = CGFloat(min(cfg.imageWidth, cg.width))
        let h = (w * CGFloat(cg.height) / CGFloat(cg.width)).rounded()
        guard let ctx = CGContext(data: nil, width: Int(w), height: Int(h), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        // redaction: black out where the listed apps' windows are (CG drawing coordinates start at the bottom, so flip)
        let k = w / pts.width
        var hidden: [String] = []
        for r in redactRects(apps: cfg.redactApps) {
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx.fill(CGRect(x: r.rect.minX * k, y: h - r.rect.maxY * k, width: r.rect.width * k, height: r.rect.height * k))
            if !hidden.contains(r.app) { hidden.append(r.app) }
        }
        guard let out = ctx.makeImage() else { return nil }
        let rep = NSBitmapImageRep(cgImage: out)
        guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.7]) else { return nil }
        return Shot(jpeg: jpeg, scale: pts.width / w, size: CGSize(width: w, height: h), redacted: hidden)
    }

    /// Window areas of the apps to redact (screen points, origin at top left)
    static func redactRects(apps: [String]) -> [(app: String, rect: CGRect)] {
        guard !apps.isEmpty, let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        var out: [(String, CGRect)] = []
        for w in list {
            guard let owner = w[kCGWindowOwnerName as String] as? String,
                  apps.contains(where: { owner.localizedCaseInsensitiveContains($0) }),
                  let b = w[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: b as CFDictionary), rect.width > 40, rect.height > 40 else { continue }
            out.append((owner, rect))
        }
        return out
    }

    /// The screen captured very small as grayscale dots (used only to compare for changes)
    static func thumb() -> [UInt8]? {
        let tmp = NSTemporaryDirectory() + "velo_t_\(UUID().uuidString).jpg"
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture"); p.arguments = ["-x", "-D", "1", "-t", "jpg", tmp]
        do { try p.run(); p.waitUntilExit() } catch { return nil }
        guard let src = NSImage(contentsOfFile: tmp), let cg = src.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let w = 96, h = 60
        var buf = [UInt8](repeating: 0, count: w * h)
        let ok = buf.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .low
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h)); return true
        }
        return ok ? buf : nil
    }

    /// Waits only until the screen stops changing (at most max seconds). Used instead of sleeping a fixed time.
    static func settle(max: Double) {
        let end = Date().addingTimeInterval(max)
        guard var prev = thumb() else { Thread.sleep(forTimeInterval: Swift.min(max, 0.6)); return }
        while Date() < end {
            usleep(50000)
            guard let cur = thumb() else { return }
            var diff = 0
            for k in 0..<cur.count { diff += abs(Int(cur[k]) - Int(prev[k])) }
            if Double(diff) / Double(cur.count) < 0.6 { return }      // under 0.6/255 average per dot counts as settled
            prev = cur
        }
    }

    /// Captures just one part of the screen at native resolution (for reading small text). Not captured if it overlaps a redacted app window.
    static func region(_ r: CGRect, cfg: Config) -> Data? {
        for h in redactRects(apps: cfg.redactApps) where h.rect.intersects(r) { return nil }
        let tmp = NSTemporaryDirectory() + "velo_z_\(UUID().uuidString).jpg"
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-R", "\(Int(r.minX)),\(Int(r.minY)),\(Int(r.width)),\(Int(r.height))", "-t", "jpg", tmp]
        do { try p.run(); p.waitUntilExit() } catch { return nil }
        guard let src = NSImage(contentsOfFile: tmp), let cg = src.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let w = CGFloat(min(1600, cg.width)), h = (w * CGFloat(cg.height) / CGFloat(cg.width)).rounded()
        guard let ctx = CGContext(data: nil, width: Int(w), height: Int(h), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let out = ctx.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: out).representation(using: .jpeg, properties: [.compressionFactor: 0.8])
    }
    /// How different two small captures are (average brightness difference per dot)
    static func diff(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 255 }
        var d = 0; for k in 0..<a.count { d += abs(Int(a[k]) - Int(b[k])) }
        return Double(d) / Double(a.count)
    }

    static var frontApp: String { NSWorkspace.shared.frontmostApplication?.localizedName ?? "?" }
}
