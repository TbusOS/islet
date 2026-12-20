import Foundation

/// 一条 7501 记录：程序自己说的状态（`schema/hc.openrpc.json` 的 `Status`）。字是程序原话，不翻译。
public struct HCStatus: Sendable, Equatable {
    /// idle、working、done、blocked、error
    public var state: String
    /// permission、question、auth（只有 blocked 时、并且程序说了才有）
    public var kind: String?
    public var msg: String?
    public var app: String?
    public var title: String?
    public var progress: Int?

    public init(state: String, kind: String? = nil, msg: String? = nil, app: String? = nil, title: String? = nil, progress: Int? = nil) {
        self.state = state
        self.kind = kind
        self.msg = msg
        self.app = app
        self.title = title
        self.progress = progress
    }

    public init?(json: JSONValue) {
        guard let s = json["state"].string else { return nil }
        state = s
        kind = json["kind"].string
        msg = json["msg"].string
        app = json["app"].string
        title = json["title"].string
        progress = json["progress"].int
    }
}

/// 一个终端（`schema/hc.openrpc.json` 的 `Terminal`）。只取 islet 用得到的字段。
public struct HCTerminal: Sendable, Equatable, Identifiable {
    public var address: String
    public var name: String?
    public var cwd: String
    /// live / finished
    public var state: String
    public var status: HCStatus?
    public var statusMs: UInt64?
    public var turn: UInt64
    public var title: String
    public var cols: Int
    public var rows: Int
    public var argv: [String]
    public var reported: Bool
    public var createdMs: UInt64
    public var foregroundName: String?
    /// 终端里起的那个程序的进程号（`hc run … claude` 时就是 claude）；读数助手用它找会话文件
    public var pid: Int?
    /// 前台进程的进程号（程序里又起了别的程序时会变）
    public var foregroundPid: Int?
    public var exitCode: Int?
    public var reason: String?
    /// 标签（free-form `key=value`，hc 不解释）。islet 用 `islet.title`（改过的名字）、`islet.sid`（Claude 的对话号）
    public var labels: [String: String] = [:]

    public var id: String { address }
    public var displayName: String { name ?? address }
    /// 卡片上显示的名字：改过名（`islet.title` 标签）就用它，否则用 hc 的名字
    public var shownName: String {
        if let t = labels[Self.titleLabel], !t.isEmpty { return t }
        return displayName
    }
    /// 新建时记下的 Claude 对话号（`claude --session-id` / `--resume` 用的那个）
    public var claudeSessionId: String? { labels[Self.sidLabel].flatMap { $0.isEmpty ? nil : $0 } }
    public static let titleLabel = "islet.title"
    public static let sidLabel = "islet.sid"
    /// islet 新建、接着聊时用的权限模式（只在明确选了模式时打；选「默认」不打，那时启动模式看主机的设置，islet 不知道）
    public static let modeLabel = "islet.mode"

    /// 启动时的权限模式：islet 建的看 `islet.mode` 标签，别人建的看 argv 里的 `--permission-mode`。
    /// 只是启动时的；之后在终端里按 shift+tab 换过就不对了，所以界面以屏幕上读到的为准，这个只在还没读到屏幕时用
    public var launchMode: String? {
        if let m = labels[Self.modeLabel], !m.isEmpty { return m }
        if let i = argv.firstIndex(of: "--permission-mode"), i + 1 < argv.count { return argv[i + 1] }
        if let a = argv.first(where: { $0.hasPrefix("--permission-mode=") }) { return String(a.dropFirst("--permission-mode=".count)) }
        if argv.contains("--dangerously-skip-permissions") { return "bypassPermissions" }
        return nil
    }
    public var isLive: Bool { state == "live" }

    public init(json: JSONValue) {
        address = json["address"].string ?? "?"
        name = json["name"].string
        cwd = json["cwd"].string ?? ""
        state = json["state"].string ?? "live"
        status = HCStatus(json: json["status"])
        statusMs = json["status_ms"].uint64
        turn = json["turn"].uint64 ?? 0
        title = json["title"].string ?? ""
        cols = json["cols"].int ?? 0
        rows = json["rows"].int ?? 0
        argv = (json["argv"].array ?? []).compactMap(\.string)
        reported = json["reported"].bool ?? false
        createdMs = json["created_ms"].uint64 ?? 0
        foregroundName = json["foreground"]["name"].string
        pid = json["pid"].int
        foregroundPid = json["foreground"]["pid"].int
        exitCode = json["exit_code"].int
        reason = json["reason"].string
        labels = Self.parseLabels(json["labels"])
    }

    static func parseLabels(_ v: JSONValue) -> [String: String] {
        var out: [String: String] = [:]
        for (k, x) in v.object ?? [:] { if let s = x.string { out[k] = s } }
        return out
    }

    /// 把一条事件里的变化合进来（`events.rs` / `viewers.rs` 里各 emit 的 data 形状）
    public mutating func apply(type: String, data: JSONValue) {
        switch type {
        case "status":
            status = HCStatus(json: data["status"])
            statusMs = data["status_ms"].uint64
            if let r = data["reported"].bool { reported = r }
        case "turn":
            turn = data["turn"].uint64 ?? turn
        case "title":
            title = data["title"].string ?? title
        case "size":
            cols = data["cols"].int ?? cols
            rows = data["rows"].int ?? rows
        case "finished":
            state = "finished"
            status = nil
            exitCode = data["exit_code"].int
            reason = data["reason"].string
        case "labels":
            if !data["labels"].isNull { labels = Self.parseLabels(data["labels"]) }
        case "lost":
            reason = data["reason"].string
        case "foreground":
            foregroundName = data["name"].string ?? foregroundName
            foregroundPid = data["pid"].int ?? foregroundPid
        default:
            break
        }
    }
}

public struct HCSnapshot: Sendable {
    public var seq: UInt64
    public var terminals: [HCTerminal]

    public init(json: JSONValue) {
        seq = json["seq"].uint64 ?? 0
        terminals = (json["terminals"].array ?? []).map(HCTerminal.init(json:))
    }
}

public struct HCSendResult: Sendable, Equatable {
    /// 几秒内变成 working 没有；程序不报状态时为 nil
    public var started: Bool?
    /// 文字进去那一刻的状态
    public var status: String?
    public var turn: UInt64

    public init(json: JSONValue) {
        started = json["started"].bool
        status = json["status"].string
        turn = json["turn"].uint64 ?? 0
    }
}

/// `events.subscribe` 之后收到的通知
public enum HCEvent: Sendable, Equatable {
    /// 某个终端的事实变了：created、lost、restarted、keep、finished、removed、status、turn、title、labels、size、foreground
    case terminal(type: String, address: String, data: JSONValue, seq: UInt64)
    /// 每 15 秒一次
    case heartbeat(seq: UInt64)
    /// 订阅者落后太多：丢掉积压，给一份新快照
    case missed(HCSnapshot)
    case channelClosed
    case other(method: String, params: JSONValue)

    public init(notification v: JSONValue) {
        let method = v["method"].string ?? ""
        let p = v["params"]
        switch method {
        case "event":
            self = .terminal(type: p["type"].string ?? "", address: p["terminal"].string ?? "", data: p["data"], seq: p["seq"].uint64 ?? 0)
        case "heartbeat":
            self = .heartbeat(seq: p["seq"].uint64 ?? 0)
        case "missed":
            self = .missed(HCSnapshot(json: p))
        default:
            self = .other(method: method, params: p)
        }
    }

    public static func == (a: HCEvent, b: HCEvent) -> Bool {
        switch (a, b) {
        case let (.terminal(t1, a1, d1, s1), .terminal(t2, a2, d2, s2)): return t1 == t2 && a1 == a2 && d1 == d2 && s1 == s2
        case let (.heartbeat(s1), .heartbeat(s2)): return s1 == s2
        case (.missed, .missed): return true
        case (.channelClosed, .channelClosed): return true
        case let (.other(m1, p1), .other(m2, p2)): return m1 == m2 && p1 == p2
        default: return false
        }
    }
}

// MARK: - 状态映射（第 1 步第 6 项，DESIGN.md 13.2 规则 3）

/// islet 关心的会话阶段。由 hc 报的状态推出来，卡片和输入框都看它。
public enum SessionPhase: Sendable, Equatable {
    /// `blocked kind=permission`：等你批准（msg 形如 `approve Bash: touch x.txt`、`trust this folder`）
    case needsApproval(String)
    /// `blocked` 没有 kind，或 kind 是 question / auth：「有个问题要你回答」（认不得的提问，去终端回答）
    case question(String)
    case working(String?)
    /// 启动完成在等输入，或者拒绝之后
    case idle
    /// 一轮做完。不是终态：后台命令跑完会自己变回 working（E10 第 4 节）
    case done
    case error(String)
    /// 程序退出了
    case finished(String)
    /// 程序从没报过状态，或状态被清掉并且持续了一段时间
    case unknown

    public static func from(_ t: HCTerminal) -> SessionPhase? {
        if !t.isLive { return .finished(t.reason ?? "exited") }
        guard let s = t.status else { return nil }
        return from(s)
    }

    public static func from(_ s: HCStatus) -> SessionPhase {
        switch s.state {
        case "blocked":
            if s.kind == "permission" { return .needsApproval(s.msg ?? "") }
            return .question(s.msg ?? "")
        case "working": return .working(s.msg)
        case "idle": return .idle
        case "done": return .done
        case "error": return .error(s.msg ?? "")
        default: return .unknown
        }
    }

    public var isBlocked: Bool {
        switch self {
        case .needsApproval, .question: return true
        default: return false
        }
    }

    /// 给日志和测试看的短名
    public var tag: String {
        switch self {
        case .needsApproval: return "needsApproval"
        case .question: return "question"
        case .working: return "working"
        case .idle: return "idle"
        case .done: return "done"
        case .error: return "error"
        case .finished: return "finished"
        case .unknown: return "unknown"
        }
    }
}

/// 去抖：状态变成 null 时先保留上一个阶段，过 `holdMs` 还是 null 才报 `.unknown`。
/// 依据：E10 实测信任框关掉后有 86–399 ms 的 null（DESIGN.md 13.2 规则 3），默认等 600 ms。
/// 只在传进来的队列上用。
public final class StatusDebouncer: @unchecked Sendable {
    public let holdMs: Int
    private let queue: DispatchQueue
    private let onSettled: (String, SessionPhase) -> Void
    private var shown: [String: SessionPhase] = [:]
    private var generation: [String: Int] = [:]

    public init(holdMs: Int = 600, queue: DispatchQueue, onSettled: @escaping (String, SessionPhase) -> Void) {
        self.holdMs = holdMs
        self.queue = queue
        self.onSettled = onSettled
    }

    /// `phase` 为 nil 表示 hc 报了 null
    public func update(_ address: String, _ phase: SessionPhase?) {
        generation[address, default: 0] += 1
        let gen = generation[address]!
        if let phase {
            if shown[address] != phase {
                shown[address] = phase
                onSettled(address, phase)
            }
            return
        }
        guard shown[address] != nil else {
            shown[address] = .unknown
            onSettled(address, .unknown)
            return
        }
        queue.asyncAfter(deadline: .now() + .milliseconds(holdMs)) { [weak self] in
            guard let self, self.generation[address] == gen, self.shown[address] != .unknown else { return }
            self.shown[address] = .unknown
            self.onSettled(address, .unknown)
        }
    }

    public func current(_ address: String) -> SessionPhase? { shown[address] }

    public func forget(_ address: String) {
        shown[address] = nil
        generation[address, default: 0] += 1
    }
}

/// 重连后不重复提醒：同一个终端同一次状态（按 status_ms 认）只提醒一次。
public final class AlertDeduper: @unchecked Sendable {
    private var seen: [String: String] = [:]
    private let lock = NSLock()

    public init() {}

    /// 返回 true 表示这是新的一次「等你 / 做完」，该提醒
    public func shouldAlert(address: String, phase: SessionPhase, statusMs: UInt64?) -> Bool {
        let kind: String
        switch phase {
        case .needsApproval, .question: kind = "blocked"
        case .done: kind = "done"
        default:
            return false
        }
        let key = "\(kind)@\(statusMs ?? 0)"
        return lock.withLock {
            if seen[address] == key { return false }
            seen[address] = key
            return true
        }
    }
}

// MARK: - 草稿（规则 2）

/// 跟踪 islet 自己经 attach 敲进终端、还没发出去的字数。规则照 herdr 的 `Gate::key`
/// （`crates/herdr-core/src/input.rs:111-127`）：回车、ctrl+c、ctrl+u 清零，退格减一，可见字符加一。
/// 只看得到 islet 自己敲的；别的地方（mini 屏幕前）敲的要靠 `ClaudeScreen.inputDraft` 从屏幕上看。
public struct DraftTracker: Sendable {
    public private(set) var count = 0
    private var pasting = false
    private var pendingEsc = Data()

    public init() {}

    public mutating func reset() {
        count = 0
        pasting = false
        pendingEsc = Data()
    }

    public mutating func consume(_ data: Data) {
        var bytes = [UInt8](pendingEsc) + [UInt8](data)
        pendingEsc = Data()
        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            if b == 0x1B {
                // 一块数据最后一个字节是单独的 ESC：当作按了 Esc（herdr input/tests.rs:38）
                if i + 1 == bytes.count { i += 1; continue }
                // 找一个完整的转义序列
                guard let end = Self.escapeEnd(bytes, i) else {
                    pendingEsc = Data(bytes[i...])
                    return
                }
                let seq = Array(bytes[i ..< end])
                handleEscape(seq)
                i = end
                // 老式鼠标上报 ESC [ M 后面跟 3 个字节，不是打字（tests.rs:43）
                if seq == [0x1B, 0x5B, 0x4D] { i = min(bytes.count, i + 3) }
                continue
            }
            if pasting {
                // 粘贴里的回车不算提交，但和别的字一样算一个字（input/tests.rs:44：a\rb 记 3）
                if b >= 0x20 || b == 0x0D || b == 0x0A || b == 0x09 {
                    let (n, len) = Self.utf8Scalar(bytes, i)
                    if n >= 0x20 || n == 0x0D || n == 0x0A || n == 0x09 { count += 1 }
                    i += len
                } else { i += 1 }
                continue
            }
            switch b {
            case 0x0D, 0x03, 0x15: count = 0 // 回车、ctrl+c、ctrl+u
            case 0x08, 0x7F: count = max(0, count - 1)
            case 0x00 ..< 0x20: break
            default:
                let (n, len) = Self.utf8Scalar(bytes, i)
                if n >= 0x20 { count += 1 }
                i += len
                continue
            }
            i += 1
        }
        bytes.removeAll()
    }

    private mutating func handleEscape(_ seq: [UInt8]) {
        let s = String(decoding: seq, as: UTF8.self)
        if s == "\u{1b}[200~" { pasting = true; return }
        if s == "\u{1b}[201~" { pasting = false; return }
        // CSI u：ESC [ code ; mods u
        if s.hasPrefix("\u{1b}["), s.hasSuffix("u") {
            let body = s.dropFirst(2).dropLast()
            let parts = body.split(separator: ";", omittingEmptySubsequences: false)
            let code = Int(parts.first?.split(separator: ":").first ?? "") ?? -1
            let modsField = parts.count > 1 ? parts[1].split(separator: ":") : []
            let mods = Int(modsField.first ?? "1") ?? 1
            let event = modsField.count > 1 ? Int(modsField[1]) ?? 1 : 1
            guard event != 3 else { return } // 松开键不算
            let m = (mods - 1) & ~0xC0
            switch (code, m + 1) {
            case (13, 1), (3, 1), (21, 1), (99, 5), (117, 5): count = 0
            case (8, 1), (127, 1): count = max(0, count - 1)
            case (32 ... 0x10FFFF, 1), (32 ... 0x10FFFF, 2):
                if !(57344 ... 63743).contains(code) { count += 1 }
            default: break
            }
        }
    }

    /// 转义序列结束的位置（不含）；不完整返回 nil
    static func escapeEnd(_ b: [UInt8], _ i: Int) -> Int? {
        guard i + 1 < b.count else { return nil }
        let n = b[i + 1]
        if n == 0x1B { return i + 1 } // ESC ESC：前一个是单独的 Esc（tests.rs:45）
        if n == UInt8(ascii: "[") {
            var j = i + 2
            while j < b.count {
                if (0x40 ... 0x7E).contains(b[j]) { return j + 1 }
                j += 1
            }
            return nil
        }
        if n == UInt8(ascii: "O") { return i + 2 < b.count ? i + 3 : nil }
        if n == UInt8(ascii: "]") || n == UInt8(ascii: "P") || n == UInt8(ascii: "_") {
            var j = i + 2
            while j < b.count {
                if b[j] == 0x07 { return j + 1 }
                if b[j] == 0x1B, j + 1 < b.count, b[j + 1] == UInt8(ascii: "\\") { return j + 2 }
                j += 1
            }
            return nil
        }
        return i + 2 // alt+键：不算打字
    }

    static func utf8Scalar(_ b: [UInt8], _ i: Int) -> (UInt32, Int) {
        let c = b[i]
        let len = c < 0x80 ? 1 : c < 0xE0 ? 2 : c < 0xF0 ? 3 : 4
        guard i + len <= b.count else { return (0, b.count - i) }
        if len == 1 { return (UInt32(c), 1) }
        var v = UInt32(c) & (len == 2 ? 0x1F : len == 3 ? 0x0F : 0x07)
        for k in 1 ..< len { v = v << 6 | UInt32(b[i + k] & 0x3F) }
        return (v, len)
    }
}

/// 从 Claude Code 的屏幕文字里看输入行（规则 2 的屏幕侧检查）。
public enum ClaudeScreen {
    /// 输入框里还没发出去的字；空输入行返回 nil。
    /// Claude Code 2.1.x 的输入框是上下两条 `─` 横线夹着、以 `❯` 开头的一行或几行。
    /// 只看屏幕上最后一个这样的框。
    public static func inputDraft(_ screen: String) -> String? {
        let lines = screen.components(separatedBy: "\n")
        func isRule(_ l: String) -> Bool {
            let t = l.trimmingCharacters(in: .whitespaces)
            return t.count >= 10 && t.allSatisfy { $0 == "─" || $0 == "━" }
        }
        guard let bottom = lines.lastIndex(where: isRule), bottom > 0,
              let top = lines[..<bottom].lastIndex(where: isRule), bottom - top >= 2 else { return nil }
        var body = Array(lines[(top + 1) ..< bottom])
        guard var first = body.first else { return nil }
        let trimmed = first.drop { $0 == " " }
        guard trimmed.hasPrefix("❯") || trimmed.hasPrefix(">") else { return nil }
        first = String(trimmed.dropFirst())
        body[0] = first
        let text = body.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// 读屏幕看到的权限模式
    public enum ModeReading: Equatable, Sendable {
        /// 认出来了：manual、acceptEdits、auto、plan、bypassPermissions（和 `--permission-mode` 的取值一样）
        case known(String)
        /// 输入框下面有一行，但不是认得的模式（版本变了、临时提示盖住了）：这时不显示，免得显示错的
        case unknown
    }

    /// 输入框下面那一行说的权限模式（DESIGN.md 22.6）。屏幕上没有输入框（对话框、权限请求）时返回 nil，调用方保留上次读到的。
    /// Claude Code 2.1.353 实测（logs/step5b/mode/）：
    ///   `⏸ manual mode on · ? for shortcuts`、`⏵⏵ accept edits on (shift+tab to cycle)`、
    ///   `⏵⏵ auto mode on (shift+tab to cycle) · /plan to plan first`。
    /// plan、bypass 两种的写法没实测，按同样的格式猜的；对不上就落到 `.unknown`（不显示），不会显示错
    public static func permissionMode(_ screen: String) -> ModeReading? {
        let lines = screen.components(separatedBy: "\n")
        func isRule(_ l: String) -> Bool {
            let t = l.trimmingCharacters(in: .whitespaces)
            return t.count >= 10 && t.allSatisfy { $0 == "─" || $0 == "━" }
        }
        guard let bottom = lines.lastIndex(where: isRule), bottom > 0,
              let top = lines[..<bottom].lastIndex(where: isRule), bottom - top >= 2,
              lines[top + 1].drop(while: { $0 == " " }).hasPrefix("❯") || lines[top + 1].drop(while: { $0 == " " }).hasPrefix(">")
        else { return nil }
        guard let foot = lines[(bottom + 1)...].first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else { return .unknown }
        let t = foot.trimmingCharacters(in: .whitespaces)
        for (prefix, mode) in modeFooters where t.hasPrefix(prefix) { return .known(mode) }
        return .unknown
    }

    static let modeFooters: [(String, String)] = [
        ("⏸ manual mode on", "manual"),
        ("⏵⏵ accept edits on", "acceptEdits"),
        ("⏵⏵ auto mode on", "auto"),
        ("⏸ plan mode on", "plan"),
        ("⏵⏵ bypass permissions on", "bypassPermissions"),
    ]

    /// 「允许」要按的键：在屏幕上的选项列表里，从 `❯` 所在行移到第一个含 "Yes" 的选项再回车。
    /// 不能一律按回车：Claude Code 2.1.353 的「Trust this folder?」默认选中的是「No, exit」，
    /// 按回车 Claude 就退出了（第 1 步 e2e 第一次运行实测，logs/probe/e2e.log）。
    /// 找不到选项列表或没有 Yes 时返回 nil，界面改为让用户去终端里答。
    public static func approveKeys(_ screen: String) -> [String]? {
        let lines = screen.components(separatedBy: "\n")
        func isOption(_ l: String) -> Bool {
            let t = l.drop { $0 == " " }
            return !t.isEmpty && l.hasPrefix(" ") && !t.hasPrefix("─")
        }
        guard let cursor = lines.lastIndex(where: { $0.drop { $0 == " " }.hasPrefix("❯ ") && $0.hasPrefix(" ") }) else { return nil }
        var top = cursor
        while top > 0, isOption(lines[top - 1]) { top -= 1 }
        var bottom = cursor
        while bottom + 1 < lines.count, isOption(lines[bottom + 1]) { bottom += 1 }
        guard let yes = (top ... bottom).first(where: { lines[$0].contains("Yes") }) else { return nil }
        // 选项之间可能夹着折行的说明；只数像选项的行（数字编号，或和光标行同样缩进）
        let indent = lines[cursor].prefix { $0 == " " }.count
        func optionRow(_ i: Int) -> Bool {
            let l = lines[i]
            let t = l.drop { $0 == " " }
            if t.hasPrefix("❯ ") { return true }
            let ind = l.prefix { $0 == " " }.count
            return ind == indent + 2 || ind == indent || (t.first?.isNumber ?? false)
        }
        let rows = (top ... bottom).filter(optionRow)
        guard let ci = rows.firstIndex(of: cursor), let yi = rows.firstIndex(of: yes) else { return nil }
        let d = yi - ci
        return Array(repeating: d > 0 ? "down" : "up", count: abs(d)) + ["enter"]
    }
}
