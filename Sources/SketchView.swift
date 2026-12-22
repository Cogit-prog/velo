import AppKit

/// Diagram canvas: takes the "what to add or change" ops from the brain and draws them as boxes, arrows, and text notes.
/// Layout (a flow to the right or a tree growing downward) and arrow routing are done here.
struct SketchNode {
    var id: String; var text: String
    var sub = "", kind = "box", color = "", icon = "", near = ""
    var born = Date()
}
struct SketchEdge { var from: String; var to: String; var text = ""; var born = Date() }

final class SketchView: NSView {
    private(set) var title = ""
    private(set) var nodes: [SketchNode] = []
    private(set) var edges: [SketchEdge] = []
    private(set) var down = false                                 // true = tree growing top to bottom, false = flow left to right
    var caption = ""      { didSet { needsDisplay = true } }      // what was just heard
    var busy = false      { didSet { needsDisplay = true; if busy { animate() } } }
    var live = false      { didSet { needsDisplay = true } }      // whether diagram mode is on
    private var target: [String: CGPoint] = [:]                   // laid-out center points (drawing coordinates)
    private var shown: [String: CGPoint] = [:]                    // positions being drawn right now (they glide toward target)
    private var sizes: [String: CGSize] = [:]
    private var back: Set<Int> = []                               // arrows that go backward
    private var elbows: Set<Int> = []                             // arrows into vertically stacked branches, entering from the side
    private var fit: (s: CGFloat, ox: CGFloat, oy: CGFloat) = (1, 0, 0)
    private var fitReady = false
    private var timer: Timer?
    private var exporting = false
    override var isFlipped: Bool { true }

    // ── Colors and fonts ──
    static let ink = NSColor(white: 0.13, alpha: 1)
    static let paper = NSColor(srgbRed: 0.984, green: 0.973, blue: 0.953, alpha: 1)
    private static func hex(_ v: Int) -> NSColor { NSColor(srgbRed: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1) }
    /// Color per group: pale fill + darker border of the same hue
    static let palette: [String: (fill: NSColor, stroke: NSColor)] = [
        "yellow": (hex(0xFFEFB3), hex(0xC4921A)), "blue": (hex(0xD3E8FF), hex(0x2F7BC8)), "pink": (hex(0xFFD6DC), hex(0xCF5468)),
        "green": (hex(0xD2F4D6), hex(0x2F9550)), "purple": (hex(0xE5D9FC), hex(0x7650C6)), "orange": (hex(0xFFE1C4), hex(0xD06A1F)),
        "gray": (hex(0xEDEDED), hex(0x777777)), "red": (hex(0xFFD3CE), hex(0xD0392C))]
    static func tone(_ c: String) -> (fill: NSColor, stroke: NSColor) { palette[c] ?? (NSColor.white, OverlayView.clayBase.withAlphaComponent(1)) }
    /// Rounded font (the regular font if unavailable)
    static func font(_ size: CGFloat, _ w: NSFont.Weight) -> NSFont {
        let f = NSFont.systemFont(ofSize: size, weight: w)
        if let d = f.fontDescriptor.withDesign(.rounded), let r = NSFont(descriptor: d, size: size) { return r }
        return f
    }
    private static var symbols: [String: NSImage?] = [:]
    /// SF Symbols image (nil for an unknown name)
    private static func symbol(_ name: String) -> NSImage? {
        if name.isEmpty { return nil }
        if let hit = symbols[name] { return hit }
        let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        symbols[name] = img
        return img
    }

    var isEmpty: Bool { nodes.isEmpty }
    /// What has been drawn so far, to tell a freshly restarted brain
    var stateText: String {
        "[Diagram drawn so far] title: \(title) / direction: \(down ? "down" : "right")\nnodes: "
            + nodes.map { "\($0.id)=\($0.text)(\($0.kind)\($0.color.isEmpty ? "" : "," + $0.color)\($0.near.isEmpty ? "" : ",near " + $0.near))" }.joined(separator: ", ")
            + "\nedges: " + edges.map { "\($0.from)>\($0.to)" + ($0.text.isEmpty ? "" : ":\($0.text)") }.joined(separator: ", ")
    }

    /// Applies one op from the brain to the drawing
    func apply(_ op: [String: Any]) {
        func s(_ k: String) -> String? { (op[k] as? String) ?? (op[k] as? NSNumber)?.stringValue }
        let kind = s("op") ?? ""
        switch kind {
        case "title": title = s("text") ?? ""
        case "layout": down = ["down", "tree", "vertical", "top"].contains((s("dir") ?? "").lowercased())
        case "node", "set":
            guard let id = s("id") else { return }
            if let i = nodes.firstIndex(where: { $0.id == id }) {
                if let t = s("text") { nodes[i].text = t }
                if let k = s("kind") { nodes[i].kind = k }
                if let c = s("color") { nodes[i].color = c }
                if let b = s("sub") { nodes[i].sub = b }
                if let b = s("icon") { nodes[i].icon = b }
                if let b = s("near") { nodes[i].near = b }
            } else if kind == "node" {
                nodes.append(SketchNode(id: id, text: s("text") ?? id, sub: s("sub") ?? "", kind: s("kind") ?? "box", color: s("color") ?? "", icon: s("icon") ?? "", near: s("near") ?? ""))
            }
        case "edge":
            guard let a = s("from"), let b = s("to"), a != b else { return }
            for id in [a, b] where !nodes.contains(where: { $0.id == id }) { nodes.append(SketchNode(id: id, text: id)) }
            if let i = edges.firstIndex(where: { $0.from == a && $0.to == b }) { if let t = s("text") { edges[i].text = t } }
            else { edges.append(SketchEdge(from: a, to: b, text: s("text") ?? "")) }
        case "del":
            guard let id = s("id") else { return }
            nodes.removeAll { $0.id == id }; edges.removeAll { $0.from == id || $0.to == id }
        case "deledge":
            guard let a = s("from"), let b = s("to") else { return }
            if edges.contains(where: { $0.from == a && $0.to == b }) { edges.removeAll { $0.from == a && $0.to == b } }
            else { edges.removeAll { $0.from == b && $0.to == a } }
        case "clear": nodes = []; edges = []; title = ""; down = false
        default: return
        }
        relayout()
    }

    // ── Text and sizes ──
    private func textWidth(_ n: SketchNode) -> CGFloat { n.kind == "text" ? 250 : n.kind == "main" ? 200 : 170 }
    private func attr(_ n: SketchNode) -> NSAttributedString {
        let p = NSMutableParagraphStyle(); p.alignment = .center; p.lineBreakMode = n.text.contains(" ") ? .byWordWrapping : .byCharWrapping
        let t = SketchView.tone(n.color)
        let (size, weight, color): (CGFloat, NSFont.Weight, NSColor) =
            n.kind == "text" ? (13.5, .semibold, n.color.isEmpty ? NSColor(white: 0.32, alpha: 1) : t.stroke.blended(withFraction: 0.25, of: .black) ?? t.stroke)
            : n.kind == "main" ? (17.5, .bold, SketchView.ink) : (15, .semibold, SketchView.ink)
        let a = NSMutableAttributedString(string: n.text, attributes: [.font: SketchView.font(size, weight), .foregroundColor: color, .paragraphStyle: p])
        if !n.sub.isEmpty { a.append(NSAttributedString(string: "\n" + n.sub, attributes: [.font: SketchView.font(11.5, .medium), .foregroundColor: NSColor(white: 0.40, alpha: 1), .paragraphStyle: p])) }
        return a
    }
    private func textSize(_ n: SketchNode) -> CGSize {
        let r = attr(n).boundingRect(with: CGSize(width: textWidth(n), height: 400), options: [.usesLineFragmentOrigin, .usesFontLeading])
        return CGSize(width: ceil(r.width), height: ceil(r.height))
    }
    private func hasIcon(_ n: SketchNode) -> Bool { n.kind != "text" && SketchView.symbol(n.icon) != nil }
    private func measure(_ n: SketchNode) -> CGSize {
        let t = textSize(n)
        if n.kind == "text" { return CGSize(width: t.width + 12, height: t.height + 8) }
        let content = t.width + (hasIcon(n) ? 27 : 0)
        var w = max(78, content + (n.kind == "main" ? 44 : 34)), h = max(n.kind == "main" ? 50 : 42, t.height + (n.kind == "main" ? 28 : 22))
        if n.kind == "diamond" { w += 46; h += 28 }
        if n.kind == "round" { w += 10 }
        return CGSize(width: w, height: h)
    }

    private func relayout() {
        sizes = [:]
        for n in nodes { sizes[n.id] = measure(n) }
        arrange()
        for (id, t) in target where shown[id] == nil { shown[id] = t }       // new nodes appear in place
        for id in Array(shown.keys) where target[id] == nil { shown[id] = nil }
        if !fitReady, !nodes.isEmpty { fit = fitTarget(); fitReady = true }
        if nodes.isEmpty { fitReady = false }
        needsDisplay = true
        animate()
    }

    /// Layout: split into layers along the arrows (to the right or downward), and within a layer keep connected nodes close together.
    private func arrange() {
        let n = nodes.count
        target = [:]; back = []; elbows = []
        guard n > 0 else { return }
        var idx: [String: Int] = [:]
        for (i, nd) in nodes.enumerated() { idx[nd.id] = i }
        let sz = nodes.map { sizes[$0.id] ?? CGSize(width: 90, height: 40) }
        // A = size along the direction layers stack, B = size along the direction nodes line up within a layer
        func A(_ u: Int) -> CGFloat { down ? sz[u].height : sz[u].width }
        func B(_ u: Int) -> CGFloat { down ? sz[u].width : sz[u].height }
        var E: [(u: Int, v: Int, k: Int)] = []
        for (k, e) in edges.enumerated() { if let u = idx[e.from], let v = idx[e.to], u != v { E.append((u, v, k)) } }
        if down, let t = tidyTree(idx, sz, E) { for (i, nd) in nodes.enumerated() { target[nd.id] = t[i] }; return }
        // A text note is laid out like a child branch of the node it sits next to (near); no arrow is drawn
        let tied = Set(E.flatMap { [$0.u, $0.v] })
        for (i, nd) in nodes.enumerated() where !nd.near.isEmpty { if let p = idx[nd.near], p != i, !tied.contains(i) { E.append((p, i, -1)) } }
        // Find arrows that loop back (cycles) and mark them separately
        var out = [[(Int, Int)]](repeating: [], count: n)
        for e in E { out[e.u].append((e.v, e.k)) }
        var state = [Int](repeating: 0, count: n)
        var loops: Set<Int> = []
        func dfs(_ u: Int) {
            state[u] = 1
            for (v, k) in out[u] { if state[v] == 1 { if k >= 0 { loops.insert(k) } } else if state[v] == 0 { dfs(v) } }
            state[u] = 2
        }
        for u in 0..<n where state[u] == 0 { dfs(u) }
        back = loops
        let F: [(Int, Int)] = E.map { $0.k >= 0 && loops.contains($0.k) ? ($0.v, $0.u) : ($0.u, $0.v) }
        var layer = [Int](repeating: 0, count: n)
        for _ in 0..<n {
            var changed = false
            for (u, v) in F where layer[v] < layer[u] + 1 { layer[v] = layer[u] + 1; changed = true }
            if !changed { break }
        }
        var preds = [[Int]](repeating: [], count: n), succs = [[Int]](repeating: [], count: n)
        for (u, v) in F { preds[v].append(u); succs[u].append(v) }
        for u in 0..<n where preds[u].isEmpty && !succs[u].isEmpty { layer[u] = (succs[u].map { layer[$0] }.min() ?? 1) - 1 }   // a starting node goes right before what follows it
        let linked = (0..<n).filter { !preds[$0].isEmpty || !succs[$0].isEmpty }
        let lone = (0..<n).filter { preds[$0].isEmpty && succs[$0].isEmpty }
        let L = (linked.map { layer[$0] }.max() ?? -1) + 1
        var cols = [[Int]](repeating: [], count: L)
        for u in linked { cols[layer[u]].append(u) }
        var pos = [Double](repeating: 0, count: n)
        func index() { for c in cols { for (i, u) in c.enumerated() { pos[u] = Double(i) } } }
        func order(_ l: Int, _ adj: [[Int]]) {
            let keyed = cols[l].map { u -> (Int, Double, Double) in
                (u, adj[u].isEmpty ? pos[u] : adj[u].map { pos[$0] }.reduce(0, +) / Double(adj[u].count), pos[u])
            }
            cols[l] = keyed.sorted { $0.1 != $1.1 ? $0.1 < $1.1 : $0.2 < $1.2 }.map { $0.0 }
            index()
        }
        index()
        if L > 1 {
            for _ in 0..<4 {
                for l in 1..<L { order(l, preds) }
                for l in stride(from: L - 2, through: 0, by: -1) { order(l, succs) }
            }
            for l in 1..<L { order(l, preds) }        // last pass in parent order: branches of the same parent do not get mixed
        }
        var la = [CGFloat](repeating: 0, count: n), ob = [CGFloat](repeating: 0, count: n)       // position along the layers, position within the layer
        let labeled = edges.contains { !$0.text.isEmpty }
        let gapB: CGFloat = down ? 30 : 26
        let gapA: CGFloat = down ? (labeled ? 72 : 58) : (labeled ? 86 : 64)
        // A long rightward flow wraps onto a new row instead of stretching into one line (so the text does not shrink)
        let maxA: CGFloat = down ? .greatestFiniteMagnitude : max((bounds.width - 68) / 0.8, 420)
        var rowOf = [Int](repeating: 0, count: L)
        var a: CGFloat = 0, row = 0, widest: CGFloat = 0
        for l in 0..<L {
            let w = cols[l].map { A($0) }.max() ?? 0
            if a > 0, a + w > maxA { row += 1; a = 0 }
            rowOf[l] = row
            var b: CGFloat = 0
            for u in cols[l] { la[u] = a + w / 2; ob[u] = b + B(u) / 2; b += B(u) + gapB }
            let shift = (b - gapB) / 2
            for u in cols[l] { ob[u] -= shift }
            a += w + gapA; widest = max(widest, a - gapA)
        }
        // Align with connected nodes (keeping order and spacing)
        func place(_ l: Int, _ adj: [[Int]]) {
            let c = cols[l]
            guard !c.isEmpty else { return }
            let want = c.map { u -> CGFloat in adj[u].isEmpty ? ob[u] : adj[u].map { ob[$0] }.reduce(0, +) / CGFloat(adj[u].count) }
            var bs = want
            for i in 1..<max(c.count, 1) { bs[i] = max(bs[i], bs[i - 1] + (B(c[i - 1]) + B(c[i])) / 2 + gapB) }
            let off = zip(bs, want).map { $0 - $1 }.reduce(0, +) / CGFloat(c.count)
            for (i, u) in c.enumerated() { ob[u] = bs[i] - off }
        }
        if L > 1 {
            for _ in 0..<3 {
                for l in 1..<L { place(l, preds) }
                for l in stride(from: L - 2, through: 0, by: -1) { place(l, succs) }
            }
            for l in 1..<L { place(l, preds) }
        }
        // Stack the rows in order (the second row runs backward so the wrap-around arrow stays short)
        var rowTop: CGFloat = 0
        for r in 0...max(row, 0) where L > 0 {
            let us = (0..<L).filter { rowOf[$0] == r }.flatMap { cols[$0] }
            guard let lo = us.map({ ob[$0] - B($0) / 2 }).min(), let hi = us.map({ ob[$0] + B($0) / 2 }).max() else { continue }
            for u in us { ob[u] += rowTop - lo; if r % 2 == 1 { la[u] = widest - la[u] } }
            rowTop += hi - lo + 76
        }
        var cx = [CGFloat](repeating: 0, count: n), cy = [CGFloat](repeating: 0, count: n)
        for u in linked { cx[u] = down ? ob[u] : la[u]; cy[u] = down ? la[u] : ob[u] }
        // Nodes not connected to anything yet are lined up in a row at the bottom
        var top = linked.isEmpty ? 0 : (linked.map { cy[$0] + sz[$0].height / 2 }.max() ?? 0) + 44
        let left = linked.map { cx[$0] - sz[$0].width / 2 }.min() ?? 0, right = linked.map { cx[$0] + sz[$0].width / 2 }.max() ?? 0
        var lx: CGFloat = 0, rowH: CGFloat = 0
        let wrap = max(right - left, 620)
        for u in lone {
            if lx > 0, lx + sz[u].width > wrap { lx = 0; top += rowH + 18; rowH = 0 }
            cx[u] = left + lx + sz[u].width / 2; cy[u] = top + sz[u].height / 2
            lx += sz[u].width + 22; rowH = max(rowH, sz[u].height)
        }
        for (i, nd) in nodes.enumerated() { target[nd.id] = CGPoint(x: cx[i], y: cy[i]) }
    }

    /// Layout for a pure tree (branches only split; one parent each): the parent sits above the middle of its branches,
    /// and text notes attach right beside their box. If it gets too wide, leaf branches are stacked vertically so the text does not shrink. nil if not a tree.
    private func tidyTree(_ idx: [String: Int], _ sz: [CGSize], _ E: [(u: Int, v: Int, k: Int)]) -> [CGPoint]? {
        let n = nodes.count
        guard !E.isEmpty else { return nil }
        var kids = [[Int]](repeating: [], count: n), into = [Int](repeating: -1, count: n), tied = Set<Int>()
        for e in E { guard into[e.v] < 0 else { return nil }; into[e.v] = e.k; kids[e.u].append(e.v); tied.insert(e.u); tied.insert(e.v) }
        for i in 0..<n { kids[i].sort() }
        let roots = (0..<n).filter { tied.contains($0) && into[$0] < 0 }
        var level = [Int](repeating: -1, count: n), seen = 0
        func walk(_ u: Int, _ d: Int) { level[u] = d; seen += 1; for v in kids[u] { walk(v, d + 1) } }
        for r in roots { walk(r, 0) }
        guard seen == tied.count else { return nil }               // there is a cycle
        var notes = [[Int]](repeating: [], count: n)
        for (i, nd) in nodes.enumerated() where !tied.contains(i) { if let p = idx[nd.near], tied.contains(p) { notes[p].append(i) } }
        let gap: CGFloat = 26, noteGap: CGFloat = 16, indent: CGFloat = 26
        func noteW(_ u: Int) -> CGFloat { notes[u].map { sz[$0].width }.max() ?? 0 }
        func noteH(_ u: Int) -> CGFloat { notes[u].map { sz[$0].height + 4 }.reduce(0, +) }

        func build(_ stack: Bool) -> (pts: [CGPoint], width: CGFloat, bottom: CGFloat) {
            var pts = [CGPoint](repeating: .zero, count: n)
            func stacked(_ u: Int) -> Bool { stack && kids[u].count > 1 && kids[u].allSatisfy { kids[$0].isEmpty } }
            let labeled = edges.contains { !$0.text.isEmpty }
            var tall = [CGFloat](repeating: 0, count: (level.max() ?? 0) + 1), tops = tall
            for u in tied { tall[level[u]] = max(tall[level[u]], sz[u].height) }
            for d in 1..<max(tall.count, 1) { tops[d] = tops[d - 1] + tall[d - 1] + (labeled ? 70 : 54) }
            // how far it extends left and right of center
            func reach(_ u: Int) -> (l: CGFloat, r: CGFloat, at: [CGFloat]) {
                let half = sz[u].width / 2, leaf = kids[u].isEmpty
                var l = half, r = half, at: [CGFloat] = []
                if !notes[u].isEmpty { if leaf { l = max(l, noteW(u) / 2); r = max(r, noteW(u) / 2) } else { r += noteGap + noteW(u) } }
                if stacked(u) {
                    r = max(r, indent + (kids[u].map { max(sz[$0].width, noteW($0)) }.max() ?? 0))
                } else if !leaf {
                    var x: CGFloat = 0
                    let rs = kids[u].map { reach($0) }
                    for (i, k) in rs.enumerated() { if i > 0 { x += gap }; at.append(x + k.l); x += k.l + k.r }
                    let mid = (at.first! + at.last!) / 2
                    at = at.map { $0 - mid }
                    l = max(l, mid); r = max(r, x - mid)
                }
                return (l, r, at)
            }
            var bottom: CGFloat = 0
            func put(_ u: Int, _ x: CGFloat, _ y: CGFloat) {
                pts[u] = CGPoint(x: x, y: y)
                let leaf = kids[u].isEmpty
                var ny = leaf ? y + sz[u].height / 2 + 6 : y - noteH(u) / 2
                for m in notes[u] {
                    pts[m] = CGPoint(x: leaf ? x : x + sz[u].width / 2 + noteGap + sz[m].width / 2, y: ny + sz[m].height / 2)
                    ny += sz[m].height + 4
                }
                bottom = max(bottom, y + sz[u].height / 2, notes[u].isEmpty ? 0 : ny)
                if stacked(u) {
                    var cy = tops[level[u] + 1]
                    for v in kids[u] {
                        put(v, x + indent + sz[v].width / 2, cy + sz[v].height / 2)
                        for m in notes[v] { pts[m].x = x + indent + sz[m].width / 2 }
                        cy += sz[v].height + 14 + (notes[v].isEmpty ? 0 : noteH(v) + 6)
                        elbows.insert(into[v])
                    }
                } else if !leaf {
                    let at = reach(u).at
                    for (i, v) in kids[u].enumerated() { put(v, x + at[i], tops[level[v]] + tall[level[v]] / 2) }
                }
            }
            var x: CGFloat = 0
            for r in roots { let k = reach(r); put(r, x + k.l, tall[0] / 2); x += k.l + k.r + 44 }
            return (pts, x - 44, bottom)
        }
        elbows = []
        var best = build(false)
        if best.width > max((bounds.width - 128) / 0.9, 420) { elbows = []; best = build(true) }
        // nodes not connected yet go in a row at the bottom
        let placed = tied.union(notes.flatMap { $0 })
        var x: CGFloat = 0, y = best.bottom + 40, h: CGFloat = 0
        for i in 0..<n where !placed.contains(i) {
            if x > 0, x + sz[i].width > max(best.width, 620) { x = 0; y += h + 18; h = 0 }
            best.pts[i] = CGPoint(x: x + sz[i].width / 2, y: y + sz[i].height / 2)
            x += sz[i].width + 22; h = max(h, sz[i].height)
        }
        return best.pts
    }

    /// Scale and offset that fit the whole drawing inside the window
    private func fitTarget() -> (s: CGFloat, ox: CGFloat, oy: CGFloat) {
        var box = CGRect.null
        for nd in nodes { if let p = target[nd.id], let s = sizes[nd.id] { box = box.union(CGRect(x: p.x - s.width / 2, y: p.y - s.height / 2, width: s.width, height: s.height)) } }
        guard !box.isNull else { return (1, 0, 0) }
        if !back.isEmpty { box.size.height += 54 }                 // room for arrows that loop around underneath
        box = box.insetBy(dx: -46, dy: 0)                          // room for arrows that loop around the side
        let top: CGFloat = 66, bottom: CGFloat = exporting ? 28 : 44, side: CGFloat = 34
        let aw = max(bounds.width - side * 2, 100), ah = max(bounds.height - top - bottom, 100)
        let s = min(1.2, aw / max(box.width, 1), ah / max(box.height, 1))
        return (s, side + aw / 2 - box.midX * s, top + ah / 2 - box.midY * s)
    }

    private static func at(_ t: CGFloat, _ p0: CGPoint, _ c1: CGPoint, _ c2: CGPoint, _ p3: CGPoint) -> CGPoint {
        let u = 1 - t, w0 = u * u * u, w1 = 3 * u * u * t, w2 = 3 * u * t * t, w3 = t * t * t
        return CGPoint(x: w0 * p0.x + w1 * c1.x + w2 * c2.x + w3 * p3.x, y: w0 * p0.y + w1 * c1.y + w2 * c2.y + w3 * p3.y)
    }
    /// Arrow routing: try a few paths between facing sides and pick the one that crosses the fewest other boxes.
    private func route(_ a: CGPoint, _ sa: CGSize, _ b: CGPoint, _ sb: CGSize, loop: Bool, others: [CGRect]) -> (CGPoint, CGPoint, CGPoint, CGPoint) {
        typealias Curve = (CGPoint, CGPoint, CGPoint, CGPoint)
        let ar = a.x + sa.width / 2, al = a.x - sa.width / 2, at = a.y - sa.height / 2, ab = a.y + sa.height / 2
        let br = b.x + sb.width / 2, bl = b.x - sb.width / 2, bt = b.y - sb.height / 2, bb = b.y + sb.height / 2
        func h(_ p0: CGPoint, _ p3: CGPoint) -> Curve {
            let dx = max(22, abs(p3.x - p0.x) * 0.5) * (p3.x >= p0.x ? 1 : -1)
            return (p0, CGPoint(x: p0.x + dx, y: p0.y), CGPoint(x: p3.x - dx, y: p3.y), p3)
        }
        func v(_ p0: CGPoint, _ p3: CGPoint) -> Curve {
            let dy = max(18, abs(p3.y - p0.y) * 0.55) * (p3.y >= p0.y ? 1 : -1)
            return (p0, CGPoint(x: p0.x, y: p0.y + dy), CGPoint(x: p3.x, y: p3.y - dy), p3)
        }
        let lowY = max(ab, bb) + 46, highY = min(at, bt) - 46
        let under: Curve = (CGPoint(x: a.x, y: ab), CGPoint(x: a.x, y: lowY), CGPoint(x: b.x, y: lowY), CGPoint(x: b.x, y: bb + 4))
        let over: Curve = (CGPoint(x: a.x, y: at), CGPoint(x: a.x, y: highY), CGPoint(x: b.x, y: highY), CGPoint(x: b.x, y: bt - 4))
        var hs: [Curve] = [], vs: [Curve] = [], sides: [Curve] = []
        if bl > ar + 8 { hs.append(h(CGPoint(x: ar, y: a.y), CGPoint(x: bl - 4, y: b.y))) }
        if br < al - 8 { hs.append(h(CGPoint(x: al, y: a.y), CGPoint(x: br + 4, y: b.y))) }
        if bt > ab + 12 {
            vs.append(v(CGPoint(x: a.x, y: ab), CGPoint(x: b.x, y: bt - 4)))
            sides.append((CGPoint(x: a.x, y: ab), CGPoint(x: a.x, y: ab + 34), CGPoint(x: br + 74, y: b.y), CGPoint(x: br + 4, y: b.y)))
            sides.append((CGPoint(x: a.x, y: ab), CGPoint(x: a.x, y: ab + 34), CGPoint(x: bl - 74, y: b.y), CGPoint(x: bl - 4, y: b.y)))
        }
        if bb < at - 12 {
            vs.append(v(CGPoint(x: a.x, y: at), CGPoint(x: b.x, y: bb + 4)))
            sides.append((CGPoint(x: a.x, y: at), CGPoint(x: a.x, y: at - 34), CGPoint(x: br + 74, y: b.y), CGPoint(x: br + 4, y: b.y)))
            sides.append((CGPoint(x: a.x, y: at), CGPoint(x: a.x, y: at - 34), CGPoint(x: bl - 74, y: b.y), CGPoint(x: bl - 4, y: b.y)))
        }
        if bt > ab + 12 || bb < at - 12 {
            // vertically apart with another box in between: leave by the side and enter by the side
            let rx = max(ar, br) + 58, lx = min(al, bl) - 58
            sides.append((CGPoint(x: ar, y: a.y), CGPoint(x: rx, y: a.y), CGPoint(x: rx, y: b.y), CGPoint(x: br + 4, y: b.y)))
            sides.append((CGPoint(x: al, y: a.y), CGPoint(x: lx, y: a.y), CGPoint(x: lx, y: b.y), CGPoint(x: bl - 4, y: b.y)))
        }
        var cands: [Curve] = []
        if loop, down ? (bl < ar && br > al) : (bt < ab && bb > at) { cands += [under, over] }      // an arrow looping back within the same row goes around
        cands += down ? vs + hs : hs + vs                                                           // trees prefer vertical paths, flows prefer horizontal ones
        cands += sides
        if !loop { cands += [under, over] }
        if cands.isEmpty { return under }
        var best = cands[0], bestHits = Int.max
        for c in cands {
            var hits = 0
            for i in 1..<16 { let p = SketchView.at(CGFloat(i) / 16, c.0, c.1, c.2, c.3); if others.contains(where: { $0.contains(p) }) { hits += 1 } }
            if hits < bestHits { best = c; bestHits = hits }
            if hits == 0 { break }
        }
        return best
    }

    private func animate() {
        if timer == nil { timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.step() } }
    }
    private func step() {
        var moving = false
        for (id, t) in target {
            let p = shown[id] ?? t
            let q = CGPoint(x: p.x + (t.x - p.x) * 0.3, y: p.y + (t.y - p.y) * 0.3)
            if abs(t.x - q.x) + abs(t.y - q.y) > 0.5 { moving = true; shown[id] = q } else { shown[id] = t }
        }
        if fitReady {
            let g = fitTarget()
            if abs(g.s - fit.s) > 0.002 || abs(g.ox - fit.ox) + abs(g.oy - fit.oy) > 0.5 {
                moving = true
                fit = (fit.s + (g.s - fit.s) * 0.3, fit.ox + (g.ox - fit.ox) * 0.3, fit.oy + (g.oy - fit.oy) * 0.3)
            } else { fit = g }
        }
        let young = nodes.contains { -$0.born.timeIntervalSinceNow < 1.7 } || edges.contains { -$0.born.timeIntervalSinceNow < 1.7 }
        needsDisplay = true
        if !moving, !young, !busy { timer?.invalidate(); timer = nil }
    }
    override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); if !nodes.isEmpty { relayout() } }

    override func draw(_ dirty: NSRect) {
        let W = bounds.width, H = bounds.height
        SketchView.paper.setFill(); bounds.fill()
        NSColor(white: 0, alpha: 0.05).setFill()
        var gy: CGFloat = 20
        while gy < H { var gx: CGFloat = 20; while gx < W { NSBezierPath(ovalIn: CGRect(x: gx - 1, y: gy - 1, width: 2, height: 2)).fill(); gx += 28 }; gy += 28 }
        if !title.isEmpty {
            OverlayView.clayBase.setFill(); NSBezierPath(roundedRect: CGRect(x: 24, y: 21, width: 5, height: 23), xRadius: 2.5, yRadius: 2.5).fill()
            NSAttributedString(string: title, attributes: [.font: SketchView.font(21, .bold), .foregroundColor: SketchView.ink]).draw(at: CGPoint(x: 38, y: 18))
        }
        if nodes.isEmpty {
            let a = NSAttributedString(string: live ? "Start talking and the diagram will be drawn here." : "The diagram is empty.", attributes: [.font: SketchView.font(17, .medium), .foregroundColor: NSColor(white: 0.55, alpha: 1)])
            a.draw(at: CGPoint(x: (W - a.size().width) / 2, y: H / 2 - 20))
        }
        NSGraphicsContext.saveGraphicsState()
        let f = exporting ? fitTarget() : fit
        let tf = NSAffineTransform(); tf.translateX(by: f.ox, yBy: f.oy); tf.scale(by: f.s); tf.concat()
        let cg = NSGraphicsContext.current?.cgContext
        func spot(_ id: String) -> CGPoint? { exporting ? target[id] : shown[id] }
        // Arrows (their labels go on top after all boxes are drawn)
        var rects: [(String, CGRect)] = []
        for nd in nodes { if let p = spot(nd.id), let z = sizes[nd.id] { rects.append((nd.id, CGRect(x: p.x - z.width / 2 - 5, y: p.y - z.height / 2 - 5, width: z.width + 10, height: z.height + 10))) } }
        var tags: [(CGPoint, String)] = []
        for (k, e) in edges.enumerated() {
            guard let a = spot(e.from), let b = spot(e.to), let sa = sizes[e.from], let sb = sizes[e.to] else { continue }
            let age = exporting ? 9 : -e.born.timeIntervalSinceNow
            let col = age < 1.6 ? OverlayView.clayBase.withAlphaComponent(1) : NSColor(white: 0.40, alpha: 1)
            // An arrow going back between two vertically stacked boxes (or the second of a two-way pair) loops around the left so it does not overlap the straight arrow
            let twin = edges.firstIndex { $0.from == e.to && $0.to == e.from }
            let stackedPair = abs(a.x - b.x) < (sa.width + sb.width) / 2 && abs(a.y - b.y) > (sa.height + sb.height) / 2
            let around = stackedPair && (back.contains(k) || (twin != nil && twin! < k))
            let lx = min(a.x - sa.width / 2, b.x - sb.width / 2) - 52
            let (p0, c1, c2, p3) = around ? (CGPoint(x: a.x - sa.width / 2, y: a.y), CGPoint(x: lx, y: a.y), CGPoint(x: lx, y: b.y), CGPoint(x: b.x - sb.width / 2 - 4, y: b.y)) : elbows.contains(k) ? { let q = CGPoint(x: a.x, y: b.y); return (CGPoint(x: a.x, y: a.y + sa.height / 2), q, q, CGPoint(x: b.x - sb.width / 2 - 4, y: b.y)) }() : route(a, sa, b, sb, loop: back.contains(k), others: rects.filter { $0.0 != e.from && $0.0 != e.to }.map { $0.1 })
            cg?.setAlpha(CGFloat(min(1, age / 0.3)))
            let ang = atan2(p3.y - c2.y, p3.x - c2.x)
            let tip = p3, base = CGPoint(x: p3.x - 7 * cos(ang), y: p3.y - 7 * sin(ang))            // the line stops at the base of the arrowhead
            let path = NSBezierPath(); path.lineWidth = 1.9; path.lineCapStyle = .round
            path.move(to: p0); path.curve(to: base, controlPoint1: c1, controlPoint2: c2)
            col.setStroke(); path.stroke()
            let head = NSBezierPath(); head.move(to: tip)
            head.line(to: CGPoint(x: tip.x - 11.5 * cos(ang - 0.36), y: tip.y - 11.5 * sin(ang - 0.36)))
            head.line(to: CGPoint(x: tip.x - 8 * cos(ang), y: tip.y - 8 * sin(ang)))
            head.line(to: CGPoint(x: tip.x - 11.5 * cos(ang + 0.36), y: tip.y - 11.5 * sin(ang + 0.36)))
            head.close(); col.setFill(); head.fill()
            NSColor.clear.setFill()
            let dot = NSBezierPath(ovalIn: CGRect(x: p0.x - 2.6, y: p0.y - 2.6, width: 5.2, height: 5.2)); col.setFill(); dot.fill()   // small dot where the arrow leaves
            if !e.text.isEmpty { tags.append((SketchView.at(0.5, p0, c1, c2, p3), e.text)) }
            cg?.setAlpha(1)
        }
        // Boxes
        for nd in nodes {
            guard let p = spot(nd.id), let s = sizes[nd.id] else { continue }
            let age = exporting ? 9 : -nd.born.timeIntervalSinceNow, tone = SketchView.tone(nd.color)
            let grow: CGFloat = age < 0.25 ? 0.86 + 0.14 * CGFloat(age / 0.25) : 1
            let r = CGRect(x: p.x - s.width * grow / 2, y: p.y - s.height * grow / 2, width: s.width * grow, height: s.height * grow)
            cg?.setAlpha(CGFloat(min(1, age / 0.25)))
            let a = attr(nd), ts = textSize(nd)
            if nd.kind == "text" {
                // Boxless text note: just a faint paper-colored backing so it stays readable over arrows
                SketchView.paper.withAlphaComponent(0.9).setFill(); NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
                a.draw(with: CGRect(x: r.midX - textWidth(nd) / 2, y: r.midY - ts.height / 2, width: textWidth(nd), height: ts.height), options: [.usesLineFragmentOrigin, .usesFontLeading])
                cg?.setAlpha(1); continue
            }
            let path: NSBezierPath
            switch nd.kind {
            case "diamond":
                path = NSBezierPath(); path.move(to: CGPoint(x: r.midX, y: r.minY)); path.line(to: CGPoint(x: r.maxX, y: r.midY))
                path.line(to: CGPoint(x: r.midX, y: r.maxY)); path.line(to: CGPoint(x: r.minX, y: r.midY)); path.close(); path.lineJoinStyle = .round
            case "round": path = NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2)
            case "note": path = NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4)
            case "main": path = NSBezierPath(roundedRect: r, xRadius: 16, yRadius: 16)
            default: path = NSBezierPath(roundedRect: r, xRadius: 12, yRadius: 12)
            }
            if age < 1.6 { tone.stroke.withAlphaComponent(0.26 * CGFloat(1 - age / 1.6)).setStroke(); path.lineWidth = 11; path.stroke() }     // newly created ones glow briefly
            NSGraphicsContext.saveGraphicsState()
            let sh = NSShadow(); sh.shadowBlurRadius = nd.kind == "main" ? 10 : 6; sh.shadowOffset = CGSize(width: 0, height: nd.kind == "main" ? -3 : -2); sh.shadowColor = NSColor(white: 0, alpha: nd.kind == "main" ? 0.20 : 0.13); sh.set()
            let fill: NSColor = nd.kind == "note" ? NSColor(srgbRed: 1.0, green: 0.94, blue: 0.68, alpha: 1)
                : nd.color.isEmpty ? (NSColor.white.blended(withFraction: nd.kind == "main" ? 0.20 : 0.07, of: tone.stroke) ?? .white) : tone.fill
            fill.setFill(); path.fill()
            NSGraphicsContext.restoreGraphicsState()
            if nd.kind != "note" { tone.stroke.setStroke(); path.lineWidth = nd.kind == "main" ? 2.6 : 1.9; path.stroke() }
            // an icon, if any, goes to the left of the text
            var tx = r.midX - ts.width / 2
            if hasIcon(nd), let img = SketchView.symbol(nd.icon)?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: nd.kind == "main" ? 17 : 15, weight: .semibold).applying(.init(paletteColors: (nd.icon.contains("mark") ? [.white] : []) + [tone.stroke.blended(withFraction: 0.15, of: .black) ?? tone.stroke]))) {
                let total = ts.width + 27
                let ix = r.midX - total / 2
                let iw = min(img.size.width, 24), ih = img.size.height * iw / max(img.size.width, 1)
                img.draw(in: CGRect(x: ix + (21 - iw) / 2, y: r.midY - ih / 2, width: iw, height: ih), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                tx = ix + 27
            }
            a.draw(with: CGRect(x: tx - (textWidth(nd) - ts.width) / 2, y: r.midY - ts.height / 2, width: textWidth(nd), height: ts.height), options: [.usesLineFragmentOrigin, .usesFontLeading])
            cg?.setAlpha(1)
        }
        for (m, text) in tags {
            let t = NSAttributedString(string: text, attributes: [.font: SketchView.font(12, .semibold), .foregroundColor: NSColor(white: 0.28, alpha: 1)])
            let ts = t.size(), r = CGRect(x: m.x - ts.width / 2 - 7, y: m.y - ts.height / 2 - 2.5, width: ts.width + 14, height: ts.height + 5)
            let pill = NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2)
            SketchView.paper.setFill(); pill.fill()
            NSColor(white: 0, alpha: 0.13).setStroke(); pill.lineWidth = 1; pill.stroke()
            t.draw(at: CGPoint(x: r.minX + 7, y: r.minY + 2.5))
        }
        NSGraphicsContext.restoreGraphicsState()
        if exporting { return }
        // Bottom strip: status · what was just heard
        let green = NSColor(calibratedRed: 0.2, green: 0.62, blue: 0.4, alpha: 1)
        let (dot, word): (NSColor, String) = busy ? (OverlayView.orange, "Drawing") : live ? (green, "Listening") : (NSColor(white: 0.6, alpha: 1), "Stopped")
        let pulse: CGFloat = busy ? 0.55 + 0.45 * abs(CGFloat(sin(Date().timeIntervalSinceReferenceDate * 4))) : 1
        dot.withAlphaComponent(pulse).setFill(); NSBezierPath(ovalIn: CGRect(x: 22, y: H - 26, width: 9, height: 9)).fill()
        let st = NSAttributedString(string: word, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor(white: 0.35, alpha: 1)])
        st.draw(at: CGPoint(x: 37, y: H - 30))
        if !caption.isEmpty {
            let ps = NSMutableParagraphStyle(); ps.lineBreakMode = .byTruncatingHead
            NSAttributedString(string: caption, attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor(white: 0.5, alpha: 1), .paragraphStyle: ps])
                .draw(with: CGRect(x: 37 + st.size().width + 12, y: H - 30, width: W - 37 - st.size().width - 36, height: 17), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }

    /// The current drawing as a PNG (without the bottom status strip, and fully settled even if still animating)
    func png() -> Data? {
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        exporting = true; defer { exporting = false; needsDisplay = true }
        cacheDisplay(in: bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }
}
