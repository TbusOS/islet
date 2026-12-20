import CoreGraphics
import Foundation

// MARK: - 格的布局（分屏，UI-PLAN-split.md 规格清单第 1–6 条；DESIGN.md 第 16、18 节）

/// 布局是一棵二叉树：叶子是格，节点是「左右」或「上下」加比例。单屏是只有一片叶子的树。
/// 选中、键盘直通、⌘1–9、⌃Tab、点通知、分屏的快捷键都走这里；几何（每格多大、分隔线在哪、最小尺寸）也在这里算，
/// 这样不开界面的 islet-probe 也能测。
public struct PaneLayout: Sendable, Equatable, Codable {
    public enum Axis: String, Sendable, Equatable, Codable {
        /// 左右分（两格并排）
        case horizontal
        /// 上下分
        case vertical
    }

    public enum Direction: String, Sendable, Equatable {
        case left, right, up, down
        public var axis: Axis { self == .left || self == .right ? .horizontal : .vertical }
        /// 往右、往下是正方向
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

        /// 去掉一片叶子：它的兄弟顶上来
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

        /// 均分时的权重：沿这个方向并排了几格（Ghostty 的 equalize 也是按格数分）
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

        /// 这棵子树按下限至少要多大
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

        // 存盘格式：{"leaf":1} 或 {"axis":"horizontal","ratio":0.5,"a":…,"b":…}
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

    /// 一格：显示哪个会话、键盘直通开没开（按格记，焦点离开就退出；不存盘）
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
    /// 临时放大（⌘⌥Z）：只显示焦点格，其余格收起、布局记着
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
    /// 从左到右、从上到下
    public var order: [Int] { root.leaves }
    public var isSingle: Bool { panes.count == 1 }
    /// 分屏区里的会话（每个会话最多在一格里）
    public var visibleSessions: [String] { order.compactMap { panes[$0]?.session } }

    public func pane(showing session: String) -> Int? {
        order.first { panes[$0]?.session == session }
    }

    /// 「去某个会话」的统一规则（点卡片、⌘1–9、⌃Tab、点通知都用这一条，UI-PLAN-split.md 第 4 节）：
    /// 它已在分屏区就把焦点移过去；不在就换进焦点格，原来那个会话退回侧栏继续跑。
    /// 返回换下来的会话（没有换就是 nil）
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

    /// 把会话放进某一格（⌘D 新格里选人、空格里选人）。它原来在别的格里就从那格挪过来，那格空出来
    public mutating func put(_ session: String, in id: Int) {
        guard panes[id] != nil else { return }
        if let other = pane(showing: session), other != id { panes[other]?.session = nil }
        panes[id]?.session = session
        panes[id]?.passthrough = false
    }

    /// 焦点移到某格；离开的那格退出键盘直通。放大时换焦点等于还原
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

    /// 把一格分成两格，新格在右边或下面，焦点给新格。返回新格的编号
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

    /// 收起一格。只剩一格时不动（单屏的 ⌘W 照旧收起窗口）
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

    /// 只留这一格（⌥⌘W），回到单屏
    public mutating func keepOnly(_ id: Int) {
        guard var p = panes[id] else { return }
        if id != focus { p.passthrough = false }
        root = .leaf(id)
        panes = [id: p]
        focus = id
        zoomed = false
    }

    /// 会话没了（主机上删掉）：哪格在显示它就空出来，格本身不消失（规格：会话结束那一格不自动消失）
    public mutating func sessionGone(_ session: String) {
        for id in order where panes[id]?.session == session {
            panes[id]?.session = nil
            panes[id]?.passthrough = false
        }
    }

    /// ⌘⌥Z：放大 / 还原。只有一格时没有意义
    public mutating func toggleZoom() {
        zoomed = panes.count > 1 ? !zoomed : false
    }

    /// ⌘] / ⌘[：按从左到右、从上到下的顺序换焦点，到头绕回
    public mutating func cycleFocus(_ step: Int) {
        let o = order
        guard o.count > 1, let i = o.firstIndex(of: focus) else { return }
        setFocus(o[((i + step) % o.count + o.count) % o.count])
    }

    /// 均分（⌃⌘=、双击分隔线）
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

    // MARK: 几何

    /// 尺寸换算：一格字多宽多高（pt）、终端内边距、标题条。下限、舒适线（UI-PLAN-split.md 第 1 节）
    public struct Metrics: Sendable, Equatable {
        public var cell: CGSize
        /// 终端内边距，每边（libghostty window-padding-x / y）
        public var padding: CGSize
        /// 标题条 36 + 分隔线 1
        public var chrome: CGFloat
        public var gap: CGFloat
        public var minCols = 60, minRows = 12, comfyCols = 80, comfyRows = 16

        public init(cell: CGSize, padding: CGSize = CGSize(width: 16, height: 12), chrome: CGFloat = 37, gap: CGFloat = 8) {
            self.cell = cell
            self.padding = padding
            self.chrome = chrome
            self.gap = gap
        }

        /// 一格（含标题条）能放多少列、多少行。和 libghostty 一样向下取整
        public func grid(for pane: CGSize) -> (cols: Int, rows: Int) {
            let w = pane.width - 2 * padding.width, h = pane.height - chrome - 2 * padding.height
            return (max(0, Int(floor(w / cell.width + 1e-6))), max(0, Int(floor(h / cell.height + 1e-6))))
        }

        /// 放得下 cols × rows 的最小格（含标题条）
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

    /// 两格之间的分隔线：`path` 是从根走到这个节点的路（0 左/上，1 右/下）
    public struct Divider: Sendable, Equatable {
        public let path: [Int]
        public let axis: Axis
        /// 缝本身（宽 = gap）
        public let rect: CGRect
        /// 这个节点占的区域
        public let parent: CGRect
    }

    /// 每个节点的区域（路径 → 区域）。比例乘出来后取整到整点，免得字和线落在半个点上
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

    /// 每格的区域（含标题条）。放大时只有焦点格，占满整个区域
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

    /// 整棵树按下限至少要多大（窗口最小尺寸由它算，规格清单第 4 条）
    public func minSize(_ m: Metrics) -> CGSize {
        root.minSize(m.minPane, gap: m.gap)
    }

    public func fits(_ size: CGSize, _ m: Metrics) -> Bool {
        let s = minSize(m)
        return size.width + 0.5 >= s.width && size.height + 0.5 >= s.height
    }

    /// 拖分隔线：把想要的比例夹在两边都不低于下限的范围里。返回夹过的比例、有没有被夹（到下限了）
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

    /// ⌃⌘方向键：动离焦点最近、方向对得上的那条分隔线，往箭头方向挪 `step` 点。返回挪没挪
    @discardableResult
    public mutating func nudge(_ dir: Direction, step: CGFloat, in rect: CGRect, _ m: Metrics) -> Bool {
        guard var p = Self.path(to: focus, in: root) else { return false }
        // 从焦点往上找第一个方向对得上的节点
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

    /// ⌘⌥方向键：那个方向上挨着的格。只看整个落在那一侧、和焦点格有重叠的，取最近的，再取重叠最多的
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

    /// 能不能把这一格按这个方向对半分（两半都不低于下限）
    public func canSplit(_ id: Int, _ axis: Axis, in rect: CGRect, _ m: Metrics) -> Bool {
        guard let r = frames(in: rect, gap: m.gap, zoom: false)[id] else { return false }
        let half = axis == .horizontal
            ? CGSize(width: ((r.width - m.gap) / 2).rounded(.down), height: r.height)
            : CGSize(width: r.width, height: ((r.height - m.gap) / 2).rounded(.down))
        return m.fit(half) != .belowMin
    }

    /// 没带方向的入口（⌘ 点卡片）由 App 选「分完两半更宽裕」的方向：两半各离舒适线还差多少，取差得少的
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

    // 存盘：只存分法、比例、每格的会话、焦点格、是否放大；直通不存
    private enum K: String, CodingKey { case root, panes, focus, zoomed, nextId }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        root = try c.decode(Node.self, forKey: .root)
        let list = try c.decode([Pane].self, forKey: .panes)
        panes = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        focus = try c.decode(Int.self, forKey: .focus)
        zoomed = try c.decodeIfPresent(Bool.self, forKey: .zoomed) ?? false
        nextId = try c.decode(Int.self, forKey: .nextId)
        // 坏数据：树里的格和表里的格对不上，就当没存过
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

/// 最近用过的会话（⌃Tab）：最新的在最前，同一个会话只出现一次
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

    /// 按住 ⌃ 连按 Tab 第 n 下（从 1 开始）的候选：跳过不存在的会话，绕回开头
    public func candidate(step: Int, alive: Set<String>) -> String? {
        let list = items.filter(alive.contains)
        guard list.count > 1 else { return nil }
        let i = ((step % list.count) + list.count) % list.count
        return list[i]
    }
}
