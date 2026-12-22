import CoreGraphics
import Foundation

// MARK: - Pane layout (split view, UI-PLAN-split.md spec items 1–6; DESIGN.md §16 and §18)

/// The layout is a binary tree: leaves are panes, nodes are left/right or top/bottom splits with a ratio. A single pane is a tree with one leaf.
/// Selection, passthrough, ⌘1–9, ⌃Tab, clicked notifications and the split view shortcuts all go through here. The geometry (size of each pane,
/// position of the dividers, minimum sizes) is computed here too, so islet-probe can test it without a UI.
public struct PaneLayout: Sendable, Equatable, Codable {
    public enum Axis: String, Sendable, Equatable, Codable {
        /// Left/right split (two panes side by side)
        case horizontal
        /// Top/bottom split
        case vertical
    }

    public enum Direction: String, Sendable, Equatable {
        case left, right, up, down
        public var axis: Axis { self == .left || self == .right ? .horizontal : .vertical }
        /// Right and down are positive
        public var sign: Double { self == .right || self == .down ? 1 : -1 }
    }

    public indirect enum Node: Sendable, Equatable, Codable {
        case leaf(Int)
        case split(Axis, ratio: Double, Node, Node)

        public var leaves: [Int] {
            switch self {
            case .leaf(let id): return [id]
            case let .split(_, _, a, b): return a.leaves + b.leaves
            }
        }

        func replacing(_ id: Int, with n: Node) -> Node {
            switch self {
            case .leaf(let x): return x == id ? n : self
            case let .split(ax, r, a, b): return .split(ax, ratio: r, a.replacing(id, with: n), b.replacing(id, with: n))
            }
        }

        /// Removes a leaf; its sibling moves up into its place
        func removing(_ id: Int) -> Node? {
            switch self {
            case .leaf(let x): return x == id ? nil : self
            case let .split(ax, r, a, b):
                let na = a.removing(id), nb = b.removing(id)
                switch (na, nb) {
                case let (x?, y?): return .split(ax, ratio: r, x, y)
                case let (x?, nil): return x
                case let (nil, y?): return y
                default: return nil
                }
            }
        }

        func node(at path: [Int]) -> Node? {
            guard let first = path.first else { return self }
            guard case let .split(_, _, a, b) = self else { return nil }
            return (first == 0 ? a : b).node(at: Array(path.dropFirst()))
        }

        func setting(ratio: Double, at path: [Int]) -> Node {
            guard case let .split(ax, r, a, b) = self else { return self }
            guard let first = path.first else { return .split(ax, ratio: ratio, a, b) }
            let rest = Array(path.dropFirst())
            return first == 0 ? .split(ax, ratio: r, a.setting(ratio: ratio, at: rest), b)
                : .split(ax, ratio: r, a, b.setting(ratio: ratio, at: rest))
        }

        /// Weight for equalizing: how many panes sit side by side along this axis (Ghostty's equalize also divides by pane count)
        func weight(_ axis: Axis) -> Double {
            switch self {
            case .leaf: return 1
            case let .split(ax, _, a, b):
                return ax == axis ? a.weight(axis) + b.weight(axis) : max(a.weight(axis), b.weight(axis))
            }
        }

        func equalized() -> Node {
            guard case let .split(ax, _, a, b) = self else { return self }
            let wa = a.weight(ax), wb = b.weight(ax)
            return .split(ax, ratio: wa / (wa + wb), a.equalized(), b.equalized())
        }

        /// Smallest size this subtree needs with every pane at its minimum
        func minSize(_ leaf: CGSize, gap: CGFloat) -> CGSize {
            switch self {
            case .leaf: return leaf
            case let .split(ax, _, a, b):
                let x = a.minSize(leaf, gap: gap), y = b.minSize(leaf, gap: gap)
                return ax == .horizontal
                    ? CGSize(width: x.width + gap + y.width, height: max(x.height, y.height))
                    : CGSize(width: max(x.width, y.width), height: x.height + gap + y.height)
            }
        }

        // Saved format: {"leaf":1} or {"axis":"horizontal","ratio":0.5,"a":…,"b":…}
        private enum K: String, CodingKey { case leaf, axis, ratio, a, b }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: K.self)
            if let id = try c.decodeIfPresent(Int.self, forKey: .leaf) {
                self = .leaf(id)
            } else {
                self = .split(try c.decode(Axis.self, forKey: .axis), ratio: try c.decode(Double.self, forKey: .ratio),
                              try c.decode(Node.self, forKey: .a), try c.decode(Node.self, forKey: .b))
            }
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: K.self)
            switch self {
            case .leaf(let id): try c.encode(id, forKey: .leaf)
            case let .split(ax, r, a, b):
                try c.encode(ax, forKey: .axis)
                try c.encode(r, forKey: .ratio)
                try c.encode(a, forKey: .a)
                try c.encode(b, forKey: .b)
            }
        }
    }

    /// One pane: which session it shows and whether passthrough is on (per pane, turns off when focus leaves; not saved)
    public struct Pane: Sendable, Equatable, Identifiable, Codable {
        public let id: Int
        public var session: String?
        public var passthrough = false

        private enum K: String, CodingKey { case id, session }
        public init(id: Int, session: String?) {
            self.id = id
            self.session = session
        }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: K.self)
            id = try c.decode(Int.self, forKey: .id)
            session = try c.decodeIfPresent(String.self, forKey: .session)
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: K.self)
            try c.encode(id, forKey: .id)
            try c.encodeIfPresent(session, forKey: .session)
        }
    }

    public private(set) var root: Node
    public private(set) var panes: [Int: Pane]
    public private(set) var focus: Int
    /// Zoomed for now (⌘⌥Z): only the focused pane shows, the others are hidden and the layout is remembered
    public private(set) var zoomed = false
    private var nextId: Int

    public init(session: String? = nil) {
        root = .leaf(1)
        panes = [1: Pane(id: 1, session: session)]
        focus = 1
        nextId = 2
    }

    public var focused: Pane { panes[focus]! }
    public var focusedSession: String? { focused.session }
    /// Left to right, top to bottom
    public var order: [Int] { root.leaves }
    public var isSingle: Bool { panes.count == 1 }
    /// Sessions in the split view (each session is in one pane at most)
    public var visibleSessions: [String] { order.compactMap { panes[$0]?.session } }

    public func pane(showing session: String) -> Int? {
        order.first { panes[$0]?.session == session }
    }

    /// The one rule for going to a session (clicking a card, ⌘1–9, ⌃Tab and clicking a notification all use it, UI-PLAN-split.md §4):
    /// if it is already in the split view, focus moves there; if not, it replaces the focused pane's session, which goes back to the sidebar and keeps running.
    /// Returns the session that was replaced (nil if none was)
    @discardableResult
    public mutating func go(to session: String) -> String? {
        if let p = pane(showing: session) {
            setFocus(p)
            return nil
        }
        let old = panes[focus]?.session
        panes[focus]?.session = session
        panes[focus]?.passthrough = false
        return old
    }

    /// Puts a session into a pane (picked in the new ⌘D pane or in an empty one). If another pane was showing it, it moves over and leaves that one empty
    public mutating func put(_ session: String, in id: Int) {
        guard panes[id] != nil else { return }
        if let other = pane(showing: session), other != id { panes[other]?.session = nil }
        panes[id]?.session = session
        panes[id]?.passthrough = false
    }

    /// Moves focus to a pane; the pane it leaves turns off passthrough. Changing focus while zoomed also restores the layout
    public mutating func setFocus(_ id: Int) {
        guard panes[id] != nil, id != focus else { return }
        panes[focus]?.passthrough = false
        focus = id
        zoomed = false
    }

    public mutating func setPassthrough(_ on: Bool, pane: Int? = nil) {
        let id = pane ?? focus
        panes[id]?.passthrough = on
    }

    /// Splits a pane in two; the new one goes to the right or below and gets focus. Returns the new pane's ID
    @discardableResult
    public mutating func split(_ id: Int, axis: Axis, session: String? = nil, ratio: Double = 0.5) -> Int? {
        guard panes[id] != nil else { return nil }
        if let s = session, let other = pane(showing: s) { panes[other]?.session = nil }
        let n = nextId
        nextId += 1
        panes[n] = Pane(id: n, session: session)
        root = root.replacing(id, with: .split(axis, ratio: min(0.9, max(0.1, ratio)), .leaf(id), .leaf(n)))
        zoomed = false
        setFocus(n)
        return n
    }

    /// Closes a pane. Does nothing when it is the only one (with a single pane ⌘W still closes the window)
    public mutating func close(_ id: Int) {
        guard panes.count > 1, panes[id] != nil, let r = root.removing(id) else { return }
        let i = order.firstIndex(of: id) ?? 0
        root = r
        panes[id] = nil
        zoomed = false
        if focus == id {
            let o = order
            focus = o[min(i, o.count - 1)]
        }
    }

    /// Keeps only this pane (⌥⌘W), back to a single pane
    public mutating func keepOnly(_ id: Int) {
        guard var p = panes[id] else { return }
        if id != focus { p.passthrough = false }
        root = .leaf(id)
        panes = [id: p]
        focus = id
        zoomed = false
    }

    /// A session is gone (removed on the host): the pane showing it becomes empty but stays (spec: a pane doesn't disappear when its session ends)
    public mutating func sessionGone(_ session: String) {
        for id in order where panes[id]?.session == session {
            panes[id]?.session = nil
            panes[id]?.passthrough = false
        }
    }

    /// ⌘⌥Z: zoom / restore. Has no effect with a single pane
    public mutating func toggleZoom() {
        zoomed = panes.count > 1 ? !zoomed : false
    }

    /// ⌘] / ⌘[: move focus left to right, top to bottom, wrapping around at the end
    public mutating func cycleFocus(_ step: Int) {
        let o = order
        guard o.count > 1, let i = o.firstIndex(of: focus) else { return }
        setFocus(o[((i + step) % o.count + o.count) % o.count])
    }

    /// Equalize (⌃⌘=, or double-click a divider)
    public mutating func equalize() {
        root = root.equalized()
    }

    public func ratio(at path: [Int]) -> Double? {
        if case let .split(_, r, _, _)? = root.node(at: path) { return r }
        return nil
    }

    public mutating func setRatio(_ r: Double, at path: [Int]) {
        root = root.setting(ratio: min(0.95, max(0.05, r)), at: path)
    }

    // MARK: Geometry

    /// Size conversion: width and height of a character cell (pt), terminal padding, title strip. Minimum and comfortable sizes (UI-PLAN-split.md §1)
    public struct Metrics: Sendable, Equatable {
        public var cell: CGSize
        /// Terminal padding on each side (libghostty window-padding-x / y)
        public var padding: CGSize
        /// Title strip 36 + divider line 1
        public var chrome: CGFloat
        public var gap: CGFloat
        public var minCols = 60, minRows = 12, comfyCols = 80, comfyRows = 16

        public init(cell: CGSize, padding: CGSize = CGSize(width: 16, height: 12), chrome: CGFloat = 37, gap: CGFloat = 8) {
            self.cell = cell
            self.padding = padding
            self.chrome = chrome
            self.gap = gap
        }

        /// Columns and rows that fit in a pane (title strip included). Rounded down, like libghostty
        public func grid(for pane: CGSize) -> (cols: Int, rows: Int) {
            let w = pane.width - 2 * padding.width, h = pane.height - chrome - 2 * padding.height
            return (max(0, Int(floor(w / cell.width + 1e-6))), max(0, Int(floor(h / cell.height + 1e-6))))
        }

        /// Smallest pane that fits cols × rows (title strip included)
        public func paneSize(cols: Int, rows: Int) -> CGSize {
            CGSize(width: ceil(CGFloat(cols) * cell.width + 2 * padding.width),
                   height: ceil(CGFloat(rows) * cell.height + 2 * padding.height + chrome))
        }

        public var minPane: CGSize { paneSize(cols: minCols, rows: minRows) }

        public enum Fit: Sendable, Equatable { case comfortable, tight, belowMin }

        public func fit(_ pane: CGSize) -> Fit {
            let g = grid(for: pane)
            if g.cols < minCols || g.rows < minRows { return .belowMin }
            if g.cols < comfyCols || g.rows < comfyRows { return .tight }
            return .comfortable
        }
    }

    /// Divider between two panes: `path` leads from the root to this node (0 left/top, 1 right/bottom)
    public struct Divider: Sendable, Equatable {
        public let path: [Int]
        public let axis: Axis
        /// The gap itself (width = gap)
        public let rect: CGRect
        /// The area this node takes up
        public let parent: CGRect
    }

    /// Area of every node (path → area). Ratios are rounded to whole points so that text and lines don't land on half points
    public func nodeRects(in rect: CGRect, gap: CGFloat) -> [[Int]: CGRect] {
        var out: [[Int]: CGRect] = [:]
        func walk(_ n: Node, _ r: CGRect, _ path: [Int]) {
            out[path] = r
            guard case let .split(ax, ratio, a, b) = n else { return }
            let (ra, rb) = Self.halves(r, ax, ratio, gap)
            walk(a, ra, path + [0])
            walk(b, rb, path + [1])
        }
        walk(root, rect, [])
        return out
    }

    static func halves(_ r: CGRect, _ ax: Axis, _ ratio: Double, _ gap: CGFloat) -> (CGRect, CGRect) {
        if ax == .horizontal {
            let avail = r.width - gap
            let wa = (avail * ratio).rounded()
            return (CGRect(x: r.minX, y: r.minY, width: wa, height: r.height),
                    CGRect(x: r.minX + wa + gap, y: r.minY, width: avail - wa, height: r.height))
        }
        let avail = r.height - gap
        let ha = (avail * ratio).rounded()
        return (CGRect(x: r.minX, y: r.minY, width: r.width, height: ha),
                CGRect(x: r.minX, y: r.minY + ha + gap, width: r.width, height: avail - ha))
    }

    /// Area of every pane (title strip included). When zoomed there is only the focused pane, filling the whole area
    public func frames(in rect: CGRect, gap: CGFloat, zoom: Bool? = nil) -> [Int: CGRect] {
        if zoom ?? zoomed, panes.count > 1 { return [focus: rect] }
        var out: [Int: CGRect] = [:]
        func walk(_ n: Node, _ r: CGRect) {
            switch n {
            case .leaf(let id): out[id] = r
            case let .split(ax, ratio, a, b):
                let (ra, rb) = Self.halves(r, ax, ratio, gap)
                walk(a, ra)
                walk(b, rb)
            }
        }
        walk(root, rect)
        return out
    }

    public func dividers(in rect: CGRect, gap: CGFloat) -> [Divider] {
        let rects = nodeRects(in: rect, gap: gap)
        var out: [Divider] = []
        func walk(_ n: Node, _ path: [Int]) {
            guard case let .split(ax, _, a, b) = n, let r = rects[path], let ra = rects[path + [0]] else { return }
            let d = ax == .horizontal
                ? CGRect(x: ra.maxX, y: r.minY, width: gap, height: r.height)
                : CGRect(x: r.minX, y: ra.maxY, width: r.width, height: gap)
            out.append(Divider(path: path, axis: ax, rect: d, parent: r))
            walk(a, path + [0])
            walk(b, path + [1])
        }
        walk(root, [])
        return out
    }

    /// Smallest size the whole tree needs (the minimum window size comes from this, spec item 4)
    public func minSize(_ m: Metrics) -> CGSize {
        root.minSize(m.minPane, gap: m.gap)
    }

    public func fits(_ size: CGSize, _ m: Metrics) -> Bool {
        let s = minSize(m)
        return size.width + 0.5 >= s.width && size.height + 0.5 >= s.height
    }

    /// Dragging a divider: clamps the ratio so that neither side goes below its minimum. Returns the clamped ratio and whether it was clamped (at the minimum)
    public func clampRatio(_ proposed: Double, at path: [Int], in rect: CGRect, _ m: Metrics) -> (ratio: Double, clamped: Bool) {
        guard case let .split(ax, cur, a, b)? = root.node(at: path), let r = nodeRects(in: rect, gap: m.gap)[path] else {
            return (proposed, false)
        }
        let avail = (ax == .horizontal ? r.width : r.height) - m.gap
        guard avail > 0 else { return (cur, true) }
        let sa = a.minSize(m.minPane, gap: m.gap), sb = b.minSize(m.minPane, gap: m.gap)
        let minA = ax == .horizontal ? sa.width : sa.height
        let minB = ax == .horizontal ? sb.width : sb.height
        if minA + minB > avail { return (cur, true) }
        let first = (avail * proposed).rounded()
        let clampedFirst = min(max(first, minA), avail - minB)
        return (clampedFirst / avail, clampedFirst != first)
    }

    /// ⌃⌘ + arrow: moves the nearest divider around the focused pane with a matching axis by `step` points toward the arrow. Returns whether it moved
    @discardableResult
    public mutating func nudge(_ dir: Direction, step: CGFloat, in rect: CGRect, _ m: Metrics) -> Bool {
        guard var p = Self.path(to: focus, in: root) else { return false }
        // Walk up from the focused pane to the first node with a matching axis
        while !p.isEmpty {
            p.removeLast()
            guard case let .split(ax, _, _, _)? = root.node(at: p), ax == dir.axis,
                  let r = nodeRects(in: rect, gap: m.gap)[p], let cur = ratio(at: p) else { continue }
            let avail = (ax == .horizontal ? r.width : r.height) - m.gap
            guard avail > 0 else { return false }
            let proposed = (avail * cur + step * CGFloat(dir.sign)) / avail
            let (nr, _) = clampRatio(proposed, at: p, in: rect, m)
            guard abs(nr - cur) > 1e-9 else { return false }
            setRatio(nr, at: p)
            return true
        }
        return false
    }

    static func path(to id: Int, in n: Node, _ prefix: [Int] = []) -> [Int]? {
        switch n {
        case .leaf(let x): return x == id ? prefix : nil
        case let .split(_, _, a, b): return path(to: id, in: a, prefix + [0]) ?? path(to: id, in: b, prefix + [1])
        }
    }

    /// ⌘⌥ + arrow: the neighboring pane that way. Only panes entirely on that side that overlap the focused one; nearest first, then largest overlap
    public func neighbor(of id: Int, _ dir: Direction) -> Int? {
        let f = frames(in: CGRect(x: 0, y: 0, width: 1000, height: 1000), gap: 8, zoom: false)
        guard let me = f[id] else { return nil }
        var best: (id: Int, dist: CGFloat, overlap: CGFloat)?
        for k in order where k != id {
            guard let r = f[k] else { continue }
            let dist: CGFloat, overlap: CGFloat
            switch dir {
            case .right: dist = r.minX - me.maxX; overlap = min(r.maxY, me.maxY) - max(r.minY, me.minY)
            case .left: dist = me.minX - r.maxX; overlap = min(r.maxY, me.maxY) - max(r.minY, me.minY)
            case .down: dist = r.minY - me.maxY; overlap = min(r.maxX, me.maxX) - max(r.minX, me.minX)
            case .up: dist = me.minY - r.maxY; overlap = min(r.maxX, me.maxX) - max(r.minX, me.minX)
            }
            guard dist >= -0.5, overlap > 0 else { continue }
            if let b = best {
                if dist < b.dist - 0.5 || (abs(dist - b.dist) <= 0.5 && overlap > b.overlap) { best = (k, dist, overlap) }
            } else {
                best = (k, dist, overlap)
            }
        }
        return best?.id
    }

    /// Whether this pane can be split in half along this axis (both halves at or above the minimum)
    public func canSplit(_ id: Int, _ axis: Axis, in rect: CGRect, _ m: Metrics) -> Bool {
        guard let r = frames(in: rect, gap: m.gap, zoom: false)[id] else { return false }
        let half = axis == .horizontal
            ? CGSize(width: ((r.width - m.gap) / 2).rounded(.down), height: r.height)
            : CGSize(width: r.width, height: ((r.height - m.gap) / 2).rounded(.down))
        return m.fit(half) != .belowMin
    }

    /// Entries without a direction (⌘-click on a card) use the axis that leaves more room: how far each split is from comfortable, the smaller gap wins
    public func roomierAxis(_ id: Int, in rect: CGRect, _ m: Metrics) -> Axis? {
        guard let r = frames(in: rect, gap: m.gap, zoom: false)[id] else { return nil }
        func score(_ s: CGSize) -> Double {
            let g = m.grid(for: s)
            return min(Double(g.cols) / Double(m.comfyCols), Double(g.rows) / Double(m.comfyRows))
        }
        let h = CGSize(width: ((r.width - m.gap) / 2).rounded(.down), height: r.height)
        let v = CGSize(width: r.width, height: ((r.height - m.gap) / 2).rounded(.down))
        let okH = m.fit(h) != .belowMin, okV = m.fit(v) != .belowMin
        switch (okH, okV) {
        case (true, true): return score(h) >= score(v) ? .horizontal : .vertical
        case (true, false): return .horizontal
        case (false, true): return .vertical
        default: return nil
        }
    }

    // Saved: only the splits, ratios, the session in each pane, the focused pane and whether it is zoomed; passthrough isn't saved
    private enum K: String, CodingKey { case root, panes, focus, zoomed, nextId }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        root = try c.decode(Node.self, forKey: .root)
        let list = try c.decode([Pane].self, forKey: .panes)
        panes = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        focus = try c.decode(Int.self, forKey: .focus)
        zoomed = try c.decodeIfPresent(Bool.self, forKey: .zoomed) ?? false
        nextId = try c.decode(Int.self, forKey: .nextId)
        // Bad data: if the panes in the tree and in the table don't match, act as if nothing had been saved
        let leaves = root.leaves
        guard Set(leaves) == Set(panes.keys), leaves.count == panes.count, panes[focus] != nil,
              nextId > (panes.keys.max() ?? 0) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "布局里的格对不上")) // l10n-ignore: decoding failure description; log only
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: K.self)
        try c.encode(root, forKey: .root)
        try c.encode(order.compactMap { panes[$0] }, forKey: .panes)
        try c.encode(focus, forKey: .focus)
        try c.encode(zoomed, forKey: .zoomed)
        try c.encode(nextId, forKey: .nextId)
    }
}

/// Recently used sessions (⌃Tab): newest first, each session appears once
public struct RecentList: Sendable, Equatable {
    public private(set) var items: [String] = []
    public let limit: Int

    public init(limit: Int = 32) {
        self.limit = limit
    }

    public mutating func touch(_ s: String) {
        items.removeAll { $0 == s }
        items.insert(s, at: 0)
        if items.count > limit { items.removeLast(items.count - limit) }
    }

    public mutating func remove(_ s: String) {
        items.removeAll { $0 == s }
    }

    /// Candidate for the nth Tab press (from 1) while ⌃ is held: skips sessions that no longer exist and wraps around
    public func candidate(step: Int, alive: Set<String>) -> String? {
        let list = items.filter(alive.contains)
        guard list.count > 1 else { return nil }
        let i = ((step % list.count) + list.count) % list.count
        return list[i]
    }
}
