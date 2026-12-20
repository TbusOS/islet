import CoreGraphics
import Foundation

// MARK: - 第 3 步：新建会话、⌘K、输入条上移（DESIGN.md 第 19 节）
// 这里只放不碰界面的规则，好让 islet-probe 的自测能测到。

/// hc 的名字：1–32 个 a-z 0-9 - _ .，活着的终端里不能重名（`hc run --help`）
public enum SessionNaming {
    /// 任意字串 → 合法的 hc 名字片段：小写，别的字符换成 `-`，连续的只留一个，去掉首尾的 `-` `.`
    public static func sanitize(_ s: String) -> String {
        var out = ""
        var dash = false
        for ch in s.lowercased().unicodeScalars {
            let ok = ("a" ... "z").contains(ch) || ("0" ... "9").contains(ch) || ch == "-" || ch == "_" || ch == "."
            if ok {
                out.unicodeScalars.append(ch)
                dash = ch == "-"
            } else if !dash, !out.isEmpty {
                out.append("-")
                dash = true
            }
        }
        while let c = out.last, c == "-" || c == "." { out.removeLast() }
        while let c = out.first, c == "-" || c == "." { out.removeFirst() }
        return out
    }

    public static func isValid(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 32 && name.unicodeScalars.allSatisfy {
            ("a" ... "z").contains($0) || ("0" ... "9").contains($0) || $0 == "-" || $0 == "_" || $0 == "."
        }
    }

    /// 目录最后一段起名；同一目录开第二个时先带分支，再带序号（UI-PLAN-v5 B）
    public static func unique(forDirectory path: String, branch: String?, taken: Set<String>) -> String {
        var base = String(sanitize((path as NSString).lastPathComponent).prefix(28))
        if base.isEmpty { base = "claude" }
        if !taken.contains(base) { return base }
        if let br = branch.map(sanitize), !br.isEmpty, br != base {
            let n = String((base + "-" + br).prefix(32))
            if !taken.contains(n), isValid(n) { return n }
        }
        for i in 2 ... 999 {
            let suffix = "-\(i)"
            let n = String(base.prefix(32 - suffix.count)) + suffix
            if !taken.contains(n) { return n }
        }
        return String(base.prefix(23)) + "-" + String(UUID().uuidString.prefix(8)).lowercased()
    }
}

/// 起 Claude Code 的参数。哪些参数有，按 mini 上 `claude --help`（2.1.353）核对过：
/// `--model`、`--effort low|medium|high|xhigh|max`、`--permission-mode`、`--resume <id>`、`--continue`、
/// `--session-id <uuid>`、`-w/--worktree [name]`（DESIGN.md 第 19 节）
public struct ClaudeLaunch: Sendable, Equatable {
    public enum Start: Sendable, Equatable {
        /// 新开：自己定对话号，以后「接着聊」用它
        case fresh(sessionId: String)
        /// 接着以前的对话
        case resume(String)
        /// 这个目录最近的那一段（不知道对话号时）
        case continueLast
    }

    public var claudePath: String
    public var start: Start
    public var model: String?
    public var effort: String?
    public var permissionMode: String?
    public var worktree = false
    /// 放行「读这个目录」：herdr-core 放上传文件的目录（附件在会话目录外，手动授权模式下每读一个都要批准，DESIGN.md 21 节）。
    /// 用 `--allowedTools Read(//目录/**)`，不用 `--add-dir`：后者每个会话开头多一个「添加目录」确认框，还放开了写和执行
    public var allowReadDir: String?

    public init(claudePath: String, start: Start, model: String? = nil, effort: String? = nil,
                permissionMode: String? = nil, worktree: Bool = false) {
        self.claudePath = claudePath
        self.start = start
        self.model = model
        self.effort = effort
        self.permissionMode = permissionMode
        self.worktree = worktree
    }

    public static let efforts = ["low", "medium", "high", "xhigh", "max"]
    /// 不给 bypassPermissions、dontAsk：一个是跳过全部检查，一个是没问就拒，都不该点一下就开
    public static let permissionModes = ["manual", "acceptEdits", "auto", "plan"]

    public var argv: [String] {
        var a = [claudePath]
        switch start {
        case .fresh(let id): a += ["--session-id", id]
        case .resume(let id): a += ["--resume", id]
        case .continueLast: a += ["--continue"]
        }
        if let m = model, !m.isEmpty { a += ["--model", m] }
        if let e = effort, Self.efforts.contains(e) { a += ["--effort", e] }
        if let p = permissionMode, Self.permissionModes.contains(p) { a += ["--permission-mode", p] }
        if let d = allowReadDir, d.hasPrefix("/") { a += ["--allowedTools", Self.readRule(d)] }
        // 可选值的参数放最后，免得把下一个参数当成它的名字；接着以前的对话不开新 worktree
        if worktree, case .fresh = start { a.append("--worktree") }
        return a
    }

    /// Claude Code 权限规则里的绝对路径写成 `//` 开头：`Read(//Users/x/files/**)`
    public static func readRule(_ dir: String) -> String {
        var d = dir
        while d.count > 1, d.hasSuffix("/") { d.removeLast() }
        return "Read(/\(d)/**)"
    }

    /// 「接着聊」：沿用原来那条命令的模型、思考强度、权限模式，去掉新开 / 接着的参数和 worktree，改成接着 `sessionId`
    /// （不知道对话号时用 `--continue`，接这个目录最近的一段）
    public static func resumeArgv(from old: [String], sessionId: String?) -> [String] {
        guard let first = old.first else { return [] }
        var out = [first]
        var i = 1
        while i < old.count {
            let a = old[i]
            switch a {
            case "--session-id", "--resume", "-r":
                // 带一个值（`-r` 后面也可能没值：下一个以 - 开头时不吞）
                if i + 1 < old.count, !old[i + 1].hasPrefix("-") { i += 1 }
            case "--continue", "-c", "--fork-session":
                break
            case "--worktree", "-w":
                if i + 1 < old.count, !old[i + 1].hasPrefix("-") { i += 1 }
            default:
                if a.hasPrefix("--session-id=") || a.hasPrefix("--resume=") || a.hasPrefix("--worktree=") { break }
                out.append(a)
            }
            i += 1
        }
        if let id = sessionId, !id.isEmpty { out.insert(contentsOf: ["--resume", id], at: 1) } else { out.insert("--continue", at: 1) }
        return out
    }

    /// 「接着聊」但那段对话没有记录（开了会话一句没说就结束了，`claude --resume` 会报 No conversation found 退出，
    /// logs/step3/D1-app.log）：改成用同一个对话号新开
    public static func freshArgv(fromResume a: [String]) -> [String] {
        guard a.count >= 3, a[1] == "--resume" else { return a }
        var out = a
        out[1] = "--session-id"
        return out
    }

    /// 这次要记在标签 `islet.sid` 里的对话号（继续最近一段时不知道）
    public var sessionId: String? {
        switch start {
        case .fresh(let id), .resume(let id): return id
        case .continueLast: return nil
        }
    }
}

/// ⌘K 列表的顺序（UI-PLAN-v5 C）：等你的（等得最久在前）、做完没看过的、停了没看过的、干活中的（最近用过在前）、其余。
/// 当前会话不排第一（放到最后），所以 ⌘K 再 ↩ 就是「去最急的那个」
public enum PaletteOrder {
    public enum Urgency: Int, Sendable, Comparable {
        case waiting = 0, doneUnread, stoppedUnread, working, other
        public static func < (a: Urgency, b: Urgency) -> Bool { a.rawValue < b.rawValue }
    }

    public struct Entry: Sendable, Equatable {
        public let id: String
        public let urgency: Urgency
        /// 进入这个状态的时刻（毫秒，hc 的 status_ms）
        public let sinceMs: UInt64
        /// 在最近用过的列表里排第几（没用过为 nil）
        public let recentRank: Int?

        public init(id: String, urgency: Urgency, sinceMs: UInt64, recentRank: Int?) {
            self.id = id
            self.urgency = urgency
            self.sinceMs = sinceMs
            self.recentRank = recentRank
        }
    }

    public static func order(_ items: [Entry], current: String?) -> [String] {
        let indexed = Array(items.enumerated())
        let sorted = indexed.sorted { x, y in
            let a = x.element, b = y.element
            if a.urgency != b.urgency { return a.urgency < b.urgency }
            if a.urgency == .waiting, a.sinceMs != b.sinceMs { return a.sinceMs < b.sinceMs }
            let ra = a.recentRank ?? Int.max, rb = b.recentRank ?? Int.max
            if ra != rb { return ra < rb }
            return x.offset < y.offset
        }.map(\.element.id)
        guard let c = current, sorted.count > 1, sorted.first == c else { return sorted }
        return Array(sorted.dropFirst()) + [c]
    }
}

/// 分屏时输入条（或批准条）压在格底部。原来一律把终端画面上移 46 pt，Claude 的画面只占上半截时最上面一两行被白白挤到标题条下面。
/// 改成：内容底边会被盖住才上移，移到刚好露出来为止，最多 `bar`（DESIGN.md 第 19 节 第 7 条）。行列数不变
public enum BarShift {
    /// - contentRows: 画面上内容到第几行（从 1 数，`ScreenModel.contentRows()`）
    /// - cellHeight: 一行多高（pt）；padTop: 终端上内边距；viewHeight: 终端视图高（= 格的终端区高）；bar: 压住的高度
    public static func needed(contentRows: Int, cellHeight: CGFloat, padTop: CGFloat, viewHeight: CGFloat, bar: CGFloat) -> CGFloat {
        guard contentRows > 0, cellHeight > 0, viewHeight > 0 else { return 0 }
        let bottom = padTop + CGFloat(contentRows) * cellHeight
        let free = viewHeight - bar
        return min(bar, max(0, (bottom - free).rounded(.up)))
    }
}

/// 主机上的读数助手收的参数里有空格、中文（路径），按十六进制传
public enum HexArg {
    public static func encode(_ s: String) -> String {
        Data(s.utf8).map { String(format: "%02x", $0) }.joined()
    }
}
