import CoreGraphics
import Foundation

// MARK: - Step 3: new session, ⌘K, shifting up for the input bar (DESIGN.md §19)
// Only rules that don't touch the UI are here, so islet-probe's self-tests can cover them.

/// hc names: 1–32 characters from a-z 0-9 - _ . and unique among live terminals (`hc run --help`)
public enum SessionNaming {
    /// Any string → a valid piece of an hc name: lowercase, other characters become `-`, repeats collapse, leading and trailing `-` `.` are removed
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

    /// Named after the last part of the folder; a second one in the same folder adds the branch, then a number (UI-PLAN-v5 B)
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

/// Arguments for starting Claude Code. Checked against `claude --help` (2.1.353) on the host:
/// `--model`, `--effort low|medium|high|xhigh|max`, `--permission-mode`, `--resume <id>`, `--continue`,
/// `--session-id <uuid>`, `-w/--worktree [name]` (DESIGN.md §19)
public struct ClaudeLaunch: Sendable, Equatable {
    public enum Start: Sendable, Equatable {
        /// New: islet picks the conversation ID, so Resume can use it later
        case fresh(sessionId: String)
        /// Resume an earlier conversation
        case resume(String)
        /// The latest one in this folder (when the conversation ID isn't known)
        case continueLast
    }

    public var claudePath: String
    public var start: Start
    public var model: String?
    public var effort: String?
    public var permissionMode: String?
    public var worktree = false
    /// Allows reading herdr-core's upload folder (attachments are outside the session folder: manual mode asks about every read, DESIGN.md §21).
    /// Uses `--allowedTools Read(//DIR/**)`, not `--add-dir`: that adds an "add directory" prompt per session and also opens up writing and running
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
    /// No bypassPermissions or dontAsk: one skips all checks, the other denies without asking; neither should be one click away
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
        // The argument with an optional value goes last, or the next argument would be taken as its name; resuming never opens a new worktree
        if worktree, case .fresh = start { a.append("--worktree") }
        return a
    }

    /// Absolute paths in Claude Code permission rules start with `//`: `Read(//Users/x/files/**)`
    public static func readRule(_ dir: String) -> String {
        var d = dir
        while d.count > 1, d.hasSuffix("/") { d.removeLast() }
        return "Read(/\(d)/**)"
    }

    /// Resume: keeps the original command's model, effort and permission mode, drops the new / resume arguments and worktree, and resumes `sessionId`
    /// (without a conversation ID it uses `--continue`, the latest one in this folder)
    public static func resumeArgv(from old: [String], sessionId: String?) -> [String] {
        guard let first = old.first else { return [] }
        var out = [first]
        var i = 1
        while i < old.count {
            let a = old[i]
            switch a {
            case "--session-id", "--resume", "-r":
                // Takes a value (`-r` may come without one: don't swallow the next argument if it starts with -)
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

    /// Resume when that conversation has no record (the session ended before anything was said; `claude --resume` would exit with
    /// No conversation found, logs/step3/D1-app.log): start new with the same conversation ID
    public static func freshArgv(fromResume a: [String]) -> [String] {
        guard a.count >= 3, a[1] == "--resume" else { return a }
        var out = a
        out[1] = "--session-id"
        return out
    }

    /// The conversation ID to store in the `islet.sid` label (unknown when continuing the latest one)
    public var sessionId: String? {
        switch start {
        case .fresh(let id), .resume(let id): return id
        case .continueLast: return nil
        }
    }
}

/// Order of the ⌘K list (UI-PLAN-v5 C): needs you (longest wait first), done and unseen, stopped and unseen, working (recently used first), the rest.
/// The current session is never first (it goes last), so ⌘K then ↩ means "go to the most urgent one"
public enum PaletteOrder {
    public enum Urgency: Int, Sendable, Comparable {
        case waiting = 0, doneUnread, stoppedUnread, working, other
        public static func < (a: Urgency, b: Urgency) -> Bool { a.rawValue < b.rawValue }
    }

    public struct Entry: Sendable, Equatable {
        public let id: String
        public let urgency: Urgency
        /// When it entered this state (milliseconds, hc's status_ms)
        public let sinceMs: UInt64
        /// Its place in the recently used list (nil if never used)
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

/// In a split the input (or approval) bar covers the pane's bottom. Always shifting the screen up 46 pt pushed the top row or two under the title strip
/// even when Claude used only the top half. Now it shifts only if content would be covered, just enough, up to `bar` (DESIGN.md §19 item 7). Same grid
public enum BarShift {
    /// - contentRows: the last screen row with content (counted from 1, `ScreenModel.contentRows()`)
    /// - cellHeight: row height (pt); padTop: the terminal's top padding; viewHeight: terminal view height (= the pane's); bar: covered height
    public static func needed(contentRows: Int, cellHeight: CGFloat, padTop: CGFloat, viewHeight: CGFloat, bar: CGFloat) -> CGFloat {
        guard contentRows > 0, cellHeight > 0, viewHeight > 0 else { return 0 }
        let bottom = padTop + CGFloat(contentRows) * cellHeight
        let free = viewHeight - bar
        return min(bar, max(0, (bottom - free).rounded(.up)))
    }
}

/// Arguments for the stats helper on the host contain spaces and Chinese characters (paths), so they are passed as hex
public enum HexArg {
    public static func encode(_ s: String) -> String {
        Data(s.utf8).map { String(format: "%02x", $0) }.joined()
    }
}
