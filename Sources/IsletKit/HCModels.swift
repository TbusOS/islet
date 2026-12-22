import Foundation

/// One 7501 record: the status a program reports about itself (`Status` in `schema/hc.openrpc.json`). The text is the program's own, not translated.
public struct HCStatus: Sendable, Equatable {
    /// idle, working, done, blocked, error
    public var state: String
    /// permission, question, auth (only when blocked, and only if the program says so)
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

/// One terminal (`Terminal` in `schema/hc.openrpc.json`). Only the fields islet uses.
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
    /// pid of the program started in the terminal (for `hc run … claude` that's claude); the stats helper finds the session files with it
    public var pid: Int?
    /// pid of the foreground process (changes when the program starts another one)
    public var foregroundPid: Int?
    public var exitCode: Int?
    public var reason: String?
    /// Labels (free-form `key=value`, not interpreted by hc). islet uses `islet.title` (the new name), `islet.sid` (Claude conversation ID) and `islet.mode` (permission mode)
    public var labels: [String: String] = [:]

    public var id: String { address }
    public var displayName: String { name ?? address }
    /// Name shown on the card: the new name if it was renamed (`islet.title` label), otherwise hc's name
    public var shownName: String {
        if let t = labels[Self.titleLabel], !t.isEmpty { return t }
        return displayName
    }
    /// Claude conversation ID recorded at creation (the one passed to `claude --session-id` / `--resume`)
    public var claudeSessionId: String? { labels[Self.sidLabel].flatMap { $0.isEmpty ? nil : $0 } }
    public static let titleLabel = "islet.title"
    public static let sidLabel = "islet.sid"
    /// Permission mode of a session islet created or resumed (set only if a mode was chosen: with Default the host's settings decide, unknown to islet)
    public static let modeLabel = "islet.mode"

    /// Permission mode at launch: the `islet.mode` label for sessions islet created, `--permission-mode` in argv for others.
    /// Launch only: shift+tab in the terminal makes it wrong, so the UI goes by what it reads on screen and uses this only until then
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

    /// Merges the change in one event (the data shapes emitted in `events.rs` / `viewers.rs`)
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
    /// Whether it turned to working within a few seconds; nil if the program doesn't report status
    public var started: Bool?
    /// Status at the moment the text went in
    public var status: String?
    public var turn: UInt64

    public init(json: JSONValue) {
        started = json["started"].bool
        status = json["status"].string
        turn = json["turn"].uint64 ?? 0
    }
}

/// Notifications received after `events.subscribe`
public enum HCEvent: Sendable, Equatable {
    /// A fact about a terminal changed: created, lost, restarted, keep, finished, removed, status, turn, title, labels, size, foreground
    case terminal(type: String, address: String, data: JSONValue, seq: UInt64)
    /// Every 15 seconds
    case heartbeat(seq: UInt64)
    /// The subscriber fell too far behind: the backlog is dropped and a new snapshot comes instead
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

// MARK: - Status mapping (step 1 item 6, DESIGN.md §13.2 rule 3)

/// The session phases islet cares about. Derived from the status hc reports; cards and the composer both go by it.
public enum SessionPhase: Sendable, Equatable {
    /// `blocked kind=permission`: waiting for approval (msg looks like `approve Bash: touch x.txt` or `trust this folder`)
    case needsApproval(String)
    /// `blocked` without a kind, or with kind question / auth: "There's a question for you" (a question islet can't parse; answer in the terminal)
    case question(String)
    case working(String?)
    /// Started and waiting for input, or after a denial
    case idle
    /// A turn is done. Not final: it goes back to working by itself when a background command finishes (E10 §4)
    case done
    case error(String)
    /// The program exited
    case finished(String)
    /// The program never reported a status, or the status was cleared and stayed that way for a while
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

    /// Short name for logs and tests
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

/// Debounce: when the status becomes null, keep the last phase and report `.unknown` only if it's still null after `holdMs`.
/// Why: E10 measured 86–399 ms of null after the trust prompt closes (DESIGN.md §13.2 rule 3), so the default wait is 600 ms.
/// Use only on the queue passed in.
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

    /// A nil `phase` means hc reported null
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

/// No repeated alerts after a reconnect: one alert per terminal and status change (identified by status_ms).
public final class AlertDeduper: @unchecked Sendable {
    private var seen: [String: String] = [:]
    private let lock = NSLock()

    public init() {}

    /// true means this is a new "needs you" or "done", so alert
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

// MARK: - Drafts (rule 2)

/// Counts the characters islet itself typed into the terminal through attach and hasn't submitted. Same rules as herdr's `Gate::key`
/// (`crates/herdr-core/src/input.rs:111-127`): Return, ctrl+c and ctrl+u reset to zero, backspace subtracts one, a visible character adds one.
/// It sees only what islet typed; text typed elsewhere (at the host Mac itself) has to be read off the screen by `ClaudeScreen.inputDraft`.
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
                // A lone ESC as the last byte of a chunk counts as pressing Esc (herdr input/tests.rs:38)
                if i + 1 == bytes.count { i += 1; continue }
                // Find one complete escape sequence
                guard let end = Self.escapeEnd(bytes, i) else {
                    pendingEsc = Data(bytes[i...])
                    return
                }
                let seq = Array(bytes[i ..< end])
                handleEscape(seq)
                i = end
                // Old-style mouse report: ESC [ M followed by 3 bytes, not typing (tests.rs:43)
                if seq == [0x1B, 0x5B, 0x4D] { i = min(bytes.count, i + 3) }
                continue
            }
            if pasting {
                // A return inside a paste doesn't submit, but counts as one character like any other (input/tests.rs:44: a\rb counts 3)
                if b >= 0x20 || b == 0x0D || b == 0x0A || b == 0x09 {
                    let (n, len) = Self.utf8Scalar(bytes, i)
                    if n >= 0x20 || n == 0x0D || n == 0x0A || n == 0x09 { count += 1 }
                    i += len
                } else { i += 1 }
                continue
            }
            switch b {
            case 0x0D, 0x03, 0x15: count = 0 // Return, ctrl+c, ctrl+u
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
        // CSI u: ESC [ code ; mods u
        if s.hasPrefix("\u{1b}["), s.hasSuffix("u") {
            let body = s.dropFirst(2).dropLast()
            let parts = body.split(separator: ";", omittingEmptySubsequences: false)
            let code = Int(parts.first?.split(separator: ":").first ?? "") ?? -1
            let modsField = parts.count > 1 ? parts[1].split(separator: ":") : []
            let mods = Int(modsField.first ?? "1") ?? 1
            let event = modsField.count > 1 ? Int(modsField[1]) ?? 1 : 1
            guard event != 3 else { return } // key release doesn't count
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

    /// End of the escape sequence (exclusive); nil if incomplete
    static func escapeEnd(_ b: [UInt8], _ i: Int) -> Int? {
        guard i + 1 < b.count else { return nil }
        let n = b[i + 1]
        if n == 0x1B { return i + 1 } // ESC ESC: the first is a lone Esc (tests.rs:45)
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
        return i + 2 // alt+key: not typing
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

/// Reads the input line from Claude Code's screen text (the screen side of rule 2).
public enum ClaudeScreen {
    /// Unsent text in the input box; nil for an empty input line.
    /// In Claude Code 2.1.x the input box is one or more lines between two horizontal `─` rules, starting with `❯`.
    /// Only the last such box on screen counts.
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

    /// Permission mode as read from the screen
    public enum ModeReading: Equatable, Sendable {
        /// Recognized: manual, acceptEdits, auto, plan, bypassPermissions (same values as `--permission-mode`)
        case known(String)
        /// There's a line below the input box but not a known mode (other version, or a temporary hint covers it): show nothing rather than a wrong one
        case unknown
    }

    /// Permission mode from the line below the input box (DESIGN.md §22.6). nil if there's no input box (dialog, permission prompt): keep the last one.
    /// Seen in Claude Code 2.1.353 (logs/step5b/mode/):
    ///   `⏸ manual mode on · ? for shortcuts`, `⏵⏵ accept edits on (shift+tab to cycle)`,
    ///   `⏵⏵ auto mode on (shift+tab to cycle) · /plan to plan first`.
    /// The plan and bypass texts are untested guesses in the same format; if they don't match it's `.unknown` (nothing shown), never a wrong mode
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

    /// Keys for Allow: in the list of options on screen, move from the `❯` line to the first option containing "Yes", then Return.
    /// A plain Return won't do: in Claude Code 2.1.353 "Trust this folder?" has "No, exit" selected by default,
    /// and Return makes Claude exit (seen in the first e2e run of step 1, logs/probe/e2e.log).
    /// nil if there's no list of options or no Yes; the UI then asks the user to answer in the terminal.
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
        // Wrapped descriptions may sit between options; count only rows that look like options (numbered, or indented like the cursor row)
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
