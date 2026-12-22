import AppKit
import Foundation
import GhosttyTerminal
import IsletKit
import Security

// MARK: - Log, Keychain, host settings

/// App log: Library/Logs/islet/islet.log (inside the container's Library when sandboxed)
enum AppLog {
    static let url: URL = {
        let lib = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        let dir = lib.appendingPathComponent("Logs/islet", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("islet.log")
    }()

    private static let queue = DispatchQueue(label: "islet.log")
    private static let fmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    static func write(_ s: String) {
        let line = "\(fmt.string(from: Date())) \(s)\n"
        queue.async {
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile()
                h.write(Data(line.utf8))
                try? h.close()
            } else {
                try? Data(line.utf8).write(to: url)
            }
        }
    }
}

/// Connection secrets are the app's own Keychain items (generic passwords, account = the host's keyAccount). Two kinds:
/// SSH private key bytes, and the long-lived token of a direct connection over Tailscale (second half of step 5).
/// Service names follow the bundle ID. The release build keeps `local.islet.prototype.ssh-key` from step 1, so items already saved still load, and
/// uses `….direct-token` for tokens. Dev and sandbox test copies use `<bundle ID>.ssh-key` / `.direct-token`: tests never touch the release items
enum KeyStore {
    enum Secret: String {
        case sshKey = "ssh-key"
        case directToken = "direct-token"

        var label: String { self == .sshKey ? L("islet SSH private key") : L("islet direct token") }
    }

    static func serviceName(_ k: Secret) -> String {
        let id = Bundle.main.bundleIdentifier ?? "local.islet.prototype"
        return (id == "local.islet.prototype" ? "local.islet.prototype" : id) + "." + k.rawValue
    }

    /// Service name for SSH private keys (the sandbox self-check compares it)
    static let service: String = serviceName(.sshKey)

    /// Which kind this host uses
    static func secret(for c: HostConfig) -> Secret { c.kind == .tailscale ? .directToken : .sshKey }

    /// Dev `--dev-ephemeral`: keys and tokens stay in memory, not in Keychain (testing Connect and Delete leaves no Keychain items or key copies)
    static var memory: [String: Data]? = CommandLine.arguments.contains("--dev-ephemeral") ? [:] : nil
    static var ephemeral: Bool { memory != nil }

    @discardableResult
    static func save(_ data: Data, account: String, kind: Secret = .sshKey) -> OSStatus {
        if memory != nil {
            memory?[kind.rawValue + "/" + account] = data
            return errSecSuccess
        }
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName(kind),
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrLabel as String] = L("%@ (%@)", kind.label, account)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil)
    }

    static func load(account: String, kind: Secret = .sshKey) -> Data? {
        if let m = memory { return m[kind.rawValue + "/" + account] }
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName(kind),
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        let st = SecItemCopyMatching(q as CFDictionary, &out)
        if st != errSecSuccess { AppLog.write("钥匙串读取 \(kind.rawValue)/\(account)：OSStatus \(st)") }
        return st == errSecSuccess ? out as? Data : nil
    }

    static func delete(account: String, kind: Secret = .sshKey) {
        if memory != nil {
            memory?[kind.rawValue + "/" + account] = nil
            return
        }
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName(kind),
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(q as CFDictionary)
    }

    /// Read, save and delete by the host's connection method
    static func load(for c: HostConfig) -> Data? { load(account: c.keyAccount, kind: secret(for: c)) }
    @discardableResult
    static func save(_ data: Data, for c: HostConfig) -> OSStatus { save(data, account: c.keyAccount, kind: secret(for: c)) }
    /// Deleting a host deletes both kinds (a host whose method was changed may have both)
    static func deleteAll(for c: HostConfig) {
        delete(account: c.keyAccount, kind: .sshKey)
        delete(account: c.keyAccount, kind: .directToken)
    }
}

/// Host settings are in UserDefaults; the private key is not (it's in Keychain).
/// Since step 5 this is a list (`islet.hosts`) plus the host in use (`islet.activeHost`).
/// The single host saved by step 1 (`islet.host`) moves into the list on first read; the old entry stays, so an older version still works
enum HostStore {
    static let legacyKey = "islet.host"
    static let listKey = "islet.hosts"
    static let activeKey = "islet.activeHost"
    static let selectionKey = "islet.selection"

    /// Dev `--dev-ephemeral`: keep the host list in memory only (`--dev-seed-legacy FILE` first loads a save in step 1's format, to test the move)
    private static var memory: [String: Any]? = {
        guard CommandLine.arguments.contains("--dev-ephemeral") else { return nil }
        var m: [String: Any] = [:]
        if let p = DevArgs.value("--dev-seed-legacy"), let d = FileManager.default.contents(atPath: p) { m[legacyKey] = d }
        return m
    }()

    private static func data(_ k: String) -> Data? { memory != nil ? memory?[k] as? Data : UserDefaults.standard.data(forKey: k) }
    private static func set(_ v: Any?, _ k: String) {
        if memory != nil { memory?[k] = v } else if let v { UserDefaults.standard.set(v, forKey: k) } else { UserDefaults.standard.removeObject(forKey: k) }
    }

    static func all() -> [HostConfig] {
        if let d = data(listKey), let list = try? JSONDecoder().decode([HostConfig].self, from: d) {
            return list
        }
        guard let d = data(legacyKey), let one = try? JSONDecoder().decode(HostConfig.self, from: d) else {
            return []
        }
        // The host from step 1: its Keychain account is the host's name (what keyAccount decodes to), its id is legacy-<name>
        saveAll([one])
        set(one.id, activeKey)
        AppLog.write("主机设置：把第 1 步存的那台（\(one.name)）搬进主机表")
        return [one]
    }

    static func saveAll(_ list: [HostConfig]) {
        if let d = try? JSONEncoder().encode(list) { set(d, listKey) }
    }

    static var activeID: String? {
        get { memory != nil ? memory?[activeKey] as? String : UserDefaults.standard.string(forKey: activeKey) }
        set { set(newValue, activeKey) }
    }

    /// The host to connect to now
    static func load() -> HostConfig? {
        let list = all()
        return list.first { $0.id == activeID } ?? list.first
    }

    /// Adds a host, or replaces the one with the same id
    static func save(_ c: HostConfig) {
        var list = all()
        if let i = list.firstIndex(where: { $0.id == c.id }) { list[i] = c } else { list.append(c) }
        saveAll(list)
    }

    static func remove(_ id: String) {
        saveAll(all().filter { $0.id != id })
        if activeID == id { set(nil, activeKey) }
    }
}

/// Dev only (only builds without the sandbox can read ~/.ssh):
/// `--dev-host H --dev-user U --dev-key PATH [--dev-port P] [--dev-fp FINGERPRINT] [--dev-hc PATH]`
/// Goes straight to real mode without writing UserDefaults or Keychain.
enum DevArgs {
    static func value(_ flag: String) -> String? {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: flag), i + 1 < a.count else { return nil }
        return a[i + 1]
    }

    /// `user@host[:port]`
    static func parseTarget(_ s: String) -> SSHTarget? {
        let p = s.split(separator: "@", maxSplits: 1).map(String.init)
        guard p.count == 2 else { return nil }
        let hp = p[1].split(separator: ":").map(String.init)
        return SSHTarget(host: hp[0], port: hp.count > 1 ? (Int(hp[1]) ?? 22) : 22, user: p[0])
    }

    static func hostConfig() -> (HostConfig, Data)? {
        guard let host = value("--dev-host"), let user = value("--dev-user"), let keyPath = value("--dev-key") else { return nil }
        guard let key = FileManager.default.contents(atPath: (keyPath as NSString).expandingTildeInPath) else {
            AppLog.write("--dev-key 读不到（开沙盒的版本读不了 ~/.ssh）")
            return nil
        }
        let port = value("--dev-port").flatMap(Int.init) ?? 22
        var cfg = HostConfig(name: "mac mini", ssh: SSHTarget(host: host, port: port, user: user),
                             hcPath: value("--dev-hc") ?? "/Users/\(user)/.local/bin/hc", fingerprint: value("--dev-fp"))
        // --dev-jump user@host[:port] [--dev-jump-fp FINGERPRINT]: connect through a jump host
        if let j = value("--dev-jump"), let t = parseTarget(j) {
            cfg.jump = JumpHost(ssh: t, fingerprint: value("--dev-jump-fp"))
        }
        return (cfg, key)
    }
}

// MARK: - The terminal of one session

/// The terminal of one session: libghostty's host-fed session + a screen model (to see drafts) + the current attach + its own terminal view.
/// Since step 2 every session that was opened has one, so switching sessions doesn't attach again or refetch the first frame.
/// The box owns the terminal view (SwiftUI doesn't create it): moving to another pane, splitting, or closing and reopening the window only
/// moves it, with no rebuild and no new attach (DESIGN.md §18). Outside the split area rendering stops (`setSurfaceVisible(false)`) but bytes
/// still arrive and go to the parser (the view exists, so the 1 MiB cache isn't used). Size: only visible boxes send RESIZE, once per layout pass
/// with the last size (`flushResize`); a hidden view isn't resized and sends nothing, then sends one when shown again (taking over the size).
final class TerminalBox: @unchecked Sendable, Identifiable {
    let address: String
    var id: String { address }
    private let lock = NSLock()
    private var _attachment: HCAttachment?
    private var _size: (cols: Int, rows: Int)?
    /// The last size the remote was told (by attach or RESIZE)
    private var _sentSize: (cols: Int, rows: Int)?
    /// Just entered the split area: the next flush sends a RESIZE even if the size is unchanged, to take over the size
    private var _takeover = false
    private var _tracker = DraftTracker()
    private var _passthrough = false
    private var _visible = false
    private var _lastKey = Date.distantPast
    private var _cellPx = (w: 0, h: 0)
    private var _bytes = 0
    private var _resizes = 0
    private var firstPaintSeen = false
    private let screenQ = DispatchQueue(label: "islet.screen")
    private let screen = ScreenModel(cols: 100, rows: 30)
    /// Main thread: the view reported its size (columns, rows, cell width and height in pixels); the attach ended
    var onSize: ((Int, Int, Int, Int) -> Void)?
    var onEnded: ((String) -> Void)?
    /// Main thread: the last content row changed (in a split it decides how far the input bar shifts the screen up); first bytes (times new sessions)
    var onContentRows: ((ContentExtent) -> Void)?
    var onFirstOutput: (() -> Void)?
    /// Main thread: the permission mode read from the screen changed (the line below the input box, DESIGN.md §22.6)
    var onMode: ((ClaudeScreen.ModeReading) -> Void)?
    /// Touched only on screenQ
    private var lastExtent: ContentExtent?
    private var lastMode: ClaudeScreen.ModeReading?
    private var modeScheduled = false
    /// Touched only on the main thread
    private var flushPending = false
    private var flushReasons: [String] = []

    let session: InMemoryTerminalSession
    /// This session's terminal view (main thread only). Created when first shown, then kept with the box
    private(set) var termView: IsletTerminalView?
    /// Screen scale (pixels to points). Main thread only
    var termViewScale: CGFloat { MainActor.assumeIsolated { termView?.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 } }

    init(address: String) {
        self.address = address
        let box = WeakRef<TerminalBox>()
        session = InMemoryTerminalSession(
            write: { data in box.value?.fromTerminal(data) },
            resize: { vp in
                box.value?.viewport(cols: Int(vp.columns), rows: Int(vp.rows),
                                    cellW: Int(vp.cellWidthPixels), cellH: Int(vp.cellHeightPixels))
            })
        box.value = self
    }

    @MainActor func ensureView() -> IsletTerminalView {
        if let v = termView { return v }
        let v = IsletTerminalView(frame: .zero)
        v.address = address
        v.controller = GhosttyLook.shared()
        v.configuration = TerminalSurfaceOptions(backend: .inMemory(session))
        v.onKey = { [weak self] in self?.markKey() }
        // Step 4: it handles OSC 52, ⌘-clicked paths and reading the selection itself (RealTerminal.swift). Set before the surface is created
        v.delegate = v
        termView = v
        // Once per box: moving panes, splitting or changing focus must not log this line again (the DESIGN.md §18 check counts it)
        AppLog.write("建终端视图 \(address)")
        return v
    }

    var size: (cols: Int, rows: Int)? { lock.withLock { _size } }
    /// Cell width and height in pixels (reported by libghostty)
    var cellPixels: (w: Int, h: Int) { lock.withLock { _cellPx } }
    var attachment: HCAttachment? { lock.withLock { _attachment.flatMap { $0.isEnded ? nil : $0 } } }
    var trackedDraft: Int { lock.withLock { _tracker.count } }
    var isVisible: Bool { lock.withLock { _visible } }
    var bytesReceived: Int { lock.withLock { _bytes } }
    var resizesSent: Int { lock.withLock { _resizes } }

    func setPassthrough(_ on: Bool) { lock.withLock { _passthrough = on } }
    /// The view got a real key press (in passthrough): bytes from the terminal in the next 0.5 seconds count as typed by a person
    func markKey() { lock.withLock { _lastKey = Date() } }

    /// Enters or leaves the split area. Entering sends one RESIZE to take over the size (hc: a writable viewer that resizes owns it, `viewers.rs` touch)
    func setVisible(_ v: Bool) {
        let entered = lock.withLock { () -> Bool in
            let c = _visible != v
            _visible = v
            if c && v { _takeover = true }
            return c && v
        }
        if entered { scheduleFlush("进分屏区") }
    }

    /// Waits until this layout pass (SwiftUI updates, view resizes) settles, then sends the latest size once (UI-PLAN-split.md §10, latest only)
    private func scheduleFlush(_ why: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if !self.flushReasons.contains(why) { self.flushReasons.append(why) }
            guard !self.flushPending else { return }
            self.flushPending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self else { return }
                self.flushPending = false
                let why = self.flushReasons.joined(separator: "、")  // l10n-ignore: reasons for a merged refresh; log only
                self.flushReasons = []
                self.flushResize(why)
            }
        }
    }

    private func flushResize(_ why: String) {
        let todo = lock.withLock { () -> (HCAttachment, (cols: Int, rows: Int), (cols: Int, rows: Int)?)? in
            guard _visible, let a = _attachment, !a.isEnded, let s = _size else { return nil }
            let old = _sentSize
            guard _takeover || old == nil || old!.cols != s.cols || old!.rows != s.rows else { return nil }
            _takeover = false
            _sentSize = s
            _resizes += 1
            return (a, s, old)
        }
        guard let (att, s, old) = todo else { return }
        att.resize(cols: s.cols, rows: s.rows)
        AppLog.write("RESIZE \(address) \(old.map { "\($0.cols)x\($0.rows)" } ?? "?") → \(s.cols)x\(s.rows)（\(why)）")
    }

    /// Bytes from libghostty for the remote (background thread, rule 6)
    private func fromTerminal(_ data: Data) {
        let (att, passthrough, human) = lock.withLock { () -> (HCAttachment?, Bool, Bool) in
            (_attachment, _passthrough, _passthrough && Date().timeIntervalSince(_lastKey) < 0.5)
        }
        guard let att, !att.isEnded else { return }
        // Mouse reports and focus in/out: forwarded only in passthrough (Claude Code tracks the mouse: the pointer crossing the terminal emits bytes)
        if !passthrough, Self.isMouseOrFocus(data) { return }
        if human || (passthrough && Self.isMouseOrFocus(data)) {
            lock.withLock { _tracker.consume(data) }
            att.send(data, automatic: false)
        } else {
            att.send(data, automatic: true)
        }
    }

    static func isMouseOrFocus(_ d: Data) -> Bool {
        let b = [UInt8](d.prefix(3))
        guard b.count >= 3, b[0] == 0x1B, b[1] == UInt8(ascii: "[") else { return false }
        return b[2] == UInt8(ascii: "<") || b[2] == UInt8(ascii: "M") || b[2] == UInt8(ascii: "I") || b[2] == UInt8(ascii: "O")
    }

    /// Input a person made in islet (clearing a draft, appending to it, typing from dev scripts)
    func sendHuman(_ data: Data) {
        guard let att = attachment else { return }
        lock.withLock { _tracker.consume(data) }
        att.send(data, automatic: false)
    }

    /// The view's grid changed (background thread). Hidden ones don't send: islet's size would override a window in use elsewhere (am.resumed-passive)
    private func viewport(cols: Int, rows: Int, cellW: Int, cellH: Int) {
        guard cols > 0, rows > 0 else { return }
        let (changed, visible) = lock.withLock { () -> (Bool, Bool) in
            let c = _size.map { $0.cols != cols || $0.rows != rows } ?? true
            _size = (cols, rows)
            _cellPx = (cellW, cellH)
            return (c, _visible)
        }
        guard changed else { return }
        if visible { scheduleFlush("格的大小变了") }
        screenQ.async {
            self.screen.resize(cols: cols, rows: rows)
            self.lastExtent = nil
        }
        DispatchQueue.main.async { self.onSize?(cols, rows, cellW, cellH) }
    }

    func install(_ att: HCAttachment) {
        let visible = lock.withLock { () -> Bool in
            _attachment = att
            firstPaintSeen = false
            _sentSize = att.terminal.cols > 0 ? (att.terminal.cols, att.terminal.rows) : nil
            return _visible
        }
        att.setHandlers(onOutput: { [weak self] data, firstPaint in
            self?.output(data, firstPaint: firstPaint)
        }, onEnd: { [weak self] reason in
            DispatchQueue.main.async { self?.onEnded?(reason) }
        })
        // The attach size may be stale (the view was resized during the round trip); hidden ones don't send
        if visible { scheduleFlush("attach 后核对尺寸") }
    }

    /// Focused pane: send FOCUS (hc: it now controls the size; if the program asked for focus reports, hc sends it ESC[I, `viewers.rs` viewer_focus)
    func sendFocus() {
        guard let att = attachment else { return }
        att.focus(true)
        AppLog.write("FOCUS \(address)")
    }

    private func output(_ data: Data, firstPaint: Bool) {
        let first = lock.withLock { () -> Bool in
            defer { _bytes += data.count }
            return _bytes == 0
        }
        if first { DispatchQueue.main.async { self.onFirstOutput?() } }
        // The first frame repaints the whole screen (hc starts with CAN + soft reset + clear): receiveReplay, so its queries aren't answered again (rule 4)
        if firstPaint {
            let reset = lock.withLock { () -> Bool in
                defer { firstPaintSeen = true }
                return !firstPaintSeen
            }
            if reset { screenQ.async { self.screen.reset() } }
            session.receiveReplay(data)
        } else {
            session.receive(data)
        }
        screenQ.async {
            self.screen.feed(data)
            let ext = ContentExtent(last: self.screen.contentRows(), cursor: self.screen.cursorRow + 1)
            if ext != self.lastExtent {
                self.lastExtent = ext
                DispatchQueue.main.async { self.onContentRows?(ext) }
            }
            // Mode line: while there is output, read at most every 0.3 seconds (Claude repaints many times a second while working; no need to read every frame)
            if !self.modeScheduled {
                self.modeScheduled = true
                self.screenQ.asyncAfter(deadline: .now() + 0.3) {
                    self.modeScheduled = false
                    // Unreadable when no input box is on screen (a dialog, a permission prompt): keep the last one
                    guard let m = ClaudeScreen.permissionMode(self.screen), m != self.lastMode else { return }
                    self.lastMode = m
                    DispatchQueue.main.async { self.onMode?(m) }
                }
            }
        }
    }

    /// The draft in the input box on screen (dim placeholders and suggestions don't count)
    func screenDraft() -> String? { screenQ.sync { ClaudeScreen.inputDraft(screen) } }
    /// Step 4, dev only: row and column of this text on screen (to synthesize a ⌘-click on a path)
    func locate(_ s: String) -> (row: Int, col: Int)? { screenQ.sync { screen.locate(s) } }
    func token(row: Int, col: Int) -> String? { screenQ.sync { screen.token(row: row, col: col) } }
    func screenText() -> String { screenQ.sync { screen.text() } }

    func detach() {
        let att = lock.withLock { () -> HCAttachment? in
            defer { _attachment = nil }
            return _attachment
        }
        att?.detach()
    }
}

/// Weak reference (there's no self yet when the session object is created)
final class WeakRef<T: AnyObject>: @unchecked Sendable {
    weak var value: T?
}

// MARK: - Real mode: connect HostLink to the UI

struct DraftPrompt: Equatable {
    let address: String
    let text: String
    let existing: String
}

/// Main thread only. All HostLink callbacks are dispatched to the main queue (rule 6).
final class RealBackend {
    weak var model: AppModel? {
        didSet { notifier.model = model }
    }
    private(set) var config: HostConfig
    private let key: Data
    private let persist: Bool
    private var link: HostLink?
    private(set) var client: HCClient?
    private let transportBox = LockedBox<HostTransport?>(nil)
    /// Dev `--dev-reconnect-fault noanswer|fp|key|token|hc`: once connected, every later reconnect fails with this error
    /// (tests messages that exist only after a first connection, such as "the host is asleep"; use the drop action to disconnect once)
    private let devFault = LockedBox<TransportError?>(nil)
    private let configBox: LockedBox<HostConfig>
    private var terminals: [String: HCTerminal] = [:]
    private var order: [String] = []
    private var phases: [String: SessionPhase] = [:]
    private var unread = Set<String>()
    private lazy var debouncer = StatusDebouncer(holdMs: 600, queue: .main) { [weak self] addr, phase in
        self?.settled(addr, phase)
    }
    let notifier = Notifier()
    /// Terminals of the sessions that were opened (address → terminal); boxOrder is creation order, boxRecent is most recently viewed first
    private(set) var boxes: [String: TerminalBox] = [:]
    private var boxOrder: [String] = []
    private var boxRecent: [String] = []
    /// How many hidden boxes (outside the split area) to keep. Boxes visible in the split area don't count and are never dropped (DESIGN.md §18)
    static let maxHiddenBoxes = 8
    private var attaching = Set<String>()
    private var lastFocused: String?
    private var pendingAttach: [String: DispatchWorkItem] = [:]
    private var clock: Timer?
    private var devDone = false
    /// Dev guard: attach only to sessions whose name starts with this (so tests don't touch other sessions)
    private let attachAllow = DevArgs.value("--dev-attach-allow")

    // Stats (step 2)
    private var stats: HostStats?
    private var statsStarting = false
    private var statsByPid: [Int: SessionStats] = [:]
    private var lastStatsOK: Date?
    private var statsTimer: Timer?
    private var statsSoon: DispatchWorkItem?
    private var statsInFlight = false
    private var usageTimer: Timer?
    private var usageInFlight = false
    private var usageOnceDone = false
    /// When each session started working on this turn (hc's status_ms), to tell how long the turn took once it's done
    private var workingSince: [String: UInt64] = [:]

    // Step 3
    /// Allow already pressed (address → status_ms then): one key send per dialog (new-session trust answer + approval bar, DESIGN.md §18.10 item 2)
    private var allowSent: [String: UInt64] = [:]
    /// Sessions created with "answer the trust prompt for me": answer it once if it shows up within 60 seconds of creation
    private var autoTrust: [String: Date] = [:]
    /// Timing of new sessions (address → when ⌘N and ↩ were pressed); the log gets the duration of each part
    private var createTiming: [String: (key: Date, submit: Date)] = [:]
    /// Archive: end a running session first, then rm once it's finished
    private var pendingArchive = Set<String>()
    /// Claude conversation ID read by the stats helper (it changes after `/clear`, and this one wins; kept after the session ends, for Resume)
    private var sidSeen: [String: String] = [:]
    /// Permission mode read from the screen (address → last one read). The mode label right of the composer follows it (DESIGN.md §22.6)
    private var screenMode: [String: ClaudeScreen.ModeReading] = [:]
    /// Sessions islet created in this run: until the screen is read, the launch mode is the current mode
    private var createdHere: Set<String> = []

    private(set) var state: HostState = .connecting
    private(set) var stateReason = ""
    private(set) var latencyMs = 0
    /// Has been connected since launch: from then on, "not responding" most likely means the host Mac is asleep
    private var wasOnline = false

    init(config: HostConfig, key: Data, persist: Bool) {
        self.config = config
        self.key = key
        self.persist = persist
        configBox = LockedBox(config)
    }

    var hostInfo: HostInfo {
        HostInfo(name: config.name, address: config.displayAddress, latencyMs: latencyMs,
                 transport: config.kind == .tailscale ? .tailscale : .ssh, state: state)
    }

    /// Terminal of the session in the focused pane
    var focusedBox: TerminalBox? { model.flatMap { boxes[$0.selection] } }

    /// Address used in error messages: for a direct connection, islet-hostd's address and port
    private var shownTarget: SSHTarget { config.kind == .tailscale ? config.directTarget.asSSHTarget : config.ssh }

    func start() {
        // SSH: private key bytes. Direct connection (Tailscale): the long-lived token (second half of step 5)
        let keyBytes = key
        if config.kind == .tailscale {
            guard !keyBytes.isEmpty else {
                model?.hostProblem = HostProblem.from(TransportError.tokenRejected(L("The token in Keychain is empty")), step: .pair, name: config.name,
                                                      target: shownTarget, method: .tailscale)
                setState(.failed, reason: L("No token"))
                return
            }
        } else {
            do { _ = try OpenSSHKey.parse(keyBytes) } catch {
                model?.hostProblem = HostProblem.from(error, step: .signIn, name: config.name, target: config.ssh)
                setState(.failed, reason: "\(error)")
                return
            }
        }
        notifier.start()
        var hooks = HostLink.Hooks()
        hooks.onState = { [weak self] s in self?.linkState(s) }
        hooks.onConnected = { [weak self] c, snap in self?.connected(c, snap) }
        hooks.onEvent = { [weak self] e in self?.event(e) }
        hooks.onLatency = { [weak self] ms in
            self?.latencyMs = Int(ms.rounded())
            self?.publishHost()
        }
        hooks.onLog = { AppLog.write("连接：\($0)") }
        let cfgBox = configBox, trBox = transportBox, faultBox = devFault
        hooks.onError = { [weak self] e in self?.connectionError(e) }
        link = HostLink(queue: .main, makeTransport: {
            if let f = faultBox.get() { throw f }
            let c = cfgBox.get()
            let tr: HostTransport
            if c.kind == .tailscale {
                tr = DirectTransport(target: c.directTarget, token: String(decoding: keyBytes, as: UTF8.self))
            } else {
                tr = SSHTransport(target: c.ssh, credential: .key(try OpenSSHKey.parse(keyBytes)), hostKey: c.hostKeyPolicy,
                                  serviceCommand: c.serviceCommand, jump: c.jump.map { ($0.ssh, $0.hostKeyPolicy) })
            }
            trBox.set(tr)
            return tr
        }, hooks: hooks)
        // Dev: --dev-backoff SECONDS, a fixed wait before each reconnect (to capture the disconnect capsule and test the alert after 60 s offline)
        if let b = DevArgs.value("--dev-backoff").flatMap(Double.init) { link?.backoff = [b] }
        link?.start()
        // Dev: --dev-drop-after SECONDS, then act as if the connection dropped (same reconnect path as when the liveness check gives up)
        if let s = DevArgs.value("--dev-drop-after").flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self] in
                AppLog.write("开发脚本：模拟断线")
                self?.link?.simulateLoss("开发脚本模拟断线")
            }
        }
        // Dev: --dev-allow-after SECONDS, then press Allow for the selected session (same path as the button in the locked row)
        if let s = DevArgs.value("--dev-allow-after").flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self] in
                guard let m = self?.model else { return }
                AppLog.write("开发脚本：点允许 \(m.selection)")
                m.allow(m.selection)
            }
        }
        // Dev: --dev-deny-after / --dev-interrupt-after SECONDS: press Deny / the composer's Stop (both send esc)
        if let s = DevArgs.value("--dev-deny-after").flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self] in
                guard let m = self?.model else { return }
                AppLog.write("开发脚本：点拒绝 \(m.selection)")
                m.deny(m.selection)
            }
        }
        if let s = DevArgs.value("--dev-interrupt-after").flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self] in
                guard let m = self?.model else { return }
                AppLog.write("开发脚本：点停止 \(m.selection)")
                m.interrupt(m.selection)
            }
        }
        // Dev: --dev-script FILE, timed from launch (see DevScript)
        if let path = DevArgs.value("--dev-script") { DevScript.run(path: path, model: model, backend: self) }
        clock = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.publish() }
        statsTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.pollStats() }
        // Dev: --dev-usage-once reads the quota once after connecting, without the 5-minute timer (run 4 of E13 was allowed only one read)
        if DevArgs.value("--dev-quota-file") == nil, !CommandLine.arguments.contains("--dev-no-usage"),
           !CommandLine.arguments.contains("--dev-usage-once") {
            usageTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in self?.refreshUsage() }
        }
        if config.kind == .tailscale {
            AppLog.write("真实模式启动：Tailscale 直连 \(config.directTarget.display) 设备 \(config.deviceID ?? "?")")
        } else {
            AppLog.write("真实模式启动：\(config.ssh.user)@\(config.ssh.host):\(config.ssh.port) 指纹 \(config.fingerprint ?? "（首次信任）")")
        }
    }

    func stop() {
        link?.stop()
        link = nil
        for b in boxes.values { b.detach() }
        boxes = [:]
        boxOrder = []
        stats?.close()
        stats = nil
        clock?.invalidate()
        statsTimer?.invalidate()
        usageTimer?.invalidate()
    }

    func retryNow() { link?.retryNow() }

    // MARK: Connection state

    private func linkState(_ s: HostLink.State) {
        switch s {
        case .idle: setState(.offline, reason: L("Stopped"))
        case .connecting(let n): setState(.connecting, reason: n > 1 ? L("Retry %@", n) : "")
        case .online:
            wasOnline = true
            model?.hostProblem = nil
            setState(.online, reason: "")
        case let .offline(reason, retryIn):
            setState(.offline, reason: L("%@; reconnecting in %@s", reason, Int(retryIn)))
            model?.retryAt = Date().addingTimeInterval(retryIn)
        case .failed(let reason): setState(.failed, reason: reason)
        }
    }

    private func setState(_ s: HostState, reason: String) {
        let was = state
        state = s
        stateReason = reason
        if s != .online {
            client = nil
            // The stats channel goes away with the connection; the stats stay, marked stale
            stats?.close()
            stats = nil
            statsStarting = false
        }
        if let m = model {
            if s == .online {
                m.offlineSince = nil
                m.retryAt = nil
            } else if was == .online || (m.offlineSince == nil && s == .offline) {
                m.offlineSince = m.offlineSince ?? Date()
            }
        }
        notifier.hostState(s, since: model?.offlineSince, hostName: config.name)
        AppLog.write("主机状态：\(s.rawValue) \(reason)")
        publishHost()
        publish()
    }

    /// Connection error → one line plus a next step on the dock and the disconnect capsule (UI-PLAN-v5 G)
    private func connectionError(_ e: Error) {
        let p = HostProblem.from(e, step: .reach, name: config.name, target: shownTarget, jump: config.kind == .ssh ? config.jump?.ssh : nil,
                                 wasOnline: wasOnline, method: config.kind)
        model?.hostProblem = p
        AppLog.write("连接问题：\(p.kind.rawValue) \(p.title)｜\(p.detail)")
    }

    /// Checks what the host can do, once per connection: version and features from hello, OS, GUI login, where uploads go (DESIGN.md §21)
    private func checkCaps(_ c: HCClient) {
        var caps = HostCaps()
        caps.hostdVersion = (transportBox.get() as? DirectTransport)?.hostdVersion
        var info = ServiceInfo(hello: c.hello)
        info.apply(DevFaults.parse(DevArgs.value("--dev-host-fault")))
        caps.service = info
        caps.gui = info.gui
        guard info.canExec else {
            caps.applyDev(DevArgs.value("--dev-caps"))
            model?.hostCaps = caps
            AppLog.write("主机能力：herdr-core \(info.version) 没有 machine.exec，剪贴板 \(caps.clipboardBlock ?? "能用")")
            return
        }
        Task { [weak self] in
            let r = try? await c.exec(["/bin/sh", "-c", HostScripts.caps], timeout: 15)
            await MainActor.run {
                guard let self else { return }
                if let r { caps.apply(fields: CommandResult(code: r.code, out: r.stdoutText, err: "").fields) }
                caps.applyDev(DevArgs.value("--dev-caps"))
                self.model?.hostCaps = caps
                AppLog.write("主机能力：系统 \(caps.os ?? "?")，图形界面 \(caps.gui.map { $0 ? "有人登录" : "没人登录" } ?? "没报")，herdr-core \(caps.service?.version ?? "?")，上传 \(caps.uploadBlock ?? "能用")，剪贴板 \(caps.clipboardBlock ?? "能用")，附件目录 \(caps.filesDir ?? "?")")
            }
        }
    }

    private func publishHost() {
        model?.host = hostInfo
        model?.hostReason = stateReason
    }

    private func connected(_ c: HCClient, _ snap: HCSnapshot) {
        client = c
        checkCaps(c)
        if let k = DevArgs.value("--dev-reconnect-fault"), devFault.get() == nil {
            let e: TransportError
            switch k {
            case "token": e = .tokenRejected("令牌被拒（开发开关）")  // l10n-ignore: dev fault switch for tests; HostProblem must still recognize the text
            case "fp": e = .hostKeyMismatch(expected: config.fingerprint ?? "?", got: "SHA256:islet6DevChangedFingerprintXXXXXXXXXXXXXXXXXX")
            case "key": e = .authFailed("服务器不接受这把私钥（开发开关）")  // l10n-ignore: dev fault switch for tests; HostProblem must still recognize the text
            case "hc": e = .serviceMissing("（开发开关）找不到 herdr-core（127）")  // l10n-ignore: dev fault switch for tests; HostProblem must still recognize the text
            default: e = .noAnswer("（开发开关）连接 10 秒没有回应")  // l10n-ignore: dev fault switch for tests; HostProblem must still recognize the text
            }
            devFault.set(e)
            AppLog.write("开发开关：之后的重连都按「\(e)」失败")
        }
        if config.kind == .ssh, config.fingerprint == nil, let fp = (transportBox.get() as? SSHTransport)?.seenFingerprint {
            config.fingerprint = fp
            configBox.set(config)
            if persist { HostStore.save(config) }
            AppLog.write("首次信任主机指纹 \(fp)，以后只认它")
        }
        apply(snapshot: snap)
        // After a relaunch the panes follow the saved layout: on first connect, match their sessions (new address: by name; not found: empty pane)
        model?.reconcileRestoredLayout(live: terminals.values.filter(\.isLive).map { ($0.address, $0.name ?? "") },
                                       finished: Set(terminals.values.filter { !$0.isLive }.map(\.address)))
        if let devName = DevArgs.value("--dev-select"), !devDone,
           let t = snap.terminals.first(where: { $0.name == devName && $0.isLive }) {
            model?.go(to: t.address)
        }
        // Reconnect: every mounted terminal gets a new attach (visible ones take over the size, hidden ones join passively)
        for (addr, b) in boxes {
            if terminals[addr]?.isLive == true {
                attachIfReady(b)
            } else if terminals[addr] == nil {
                drop(addr)
            }
        }
        layoutChanged()
        startStats()
        // Stashed while disconnected: sent if we're back within 2 minutes and the session's state is unchanged (UI-PLAN-v5 E item 5)
        if let m = model {
            for (addr, items) in m.tray where items.contains(where: { $0.reason == .offline }) {
                m.trayAutoSend(addr, when: [.offline], statusMs: terminals[addr]?.statusMs)
            }
        }
    }

    private func apply(snapshot snap: HCSnapshot) {
        let seen = Set(snap.terminals.map(\.address))
        for gone in terminals.keys where !seen.contains(gone) { forget(gone) }
        for t in snap.terminals {
            if terminals[t.address] == nil { order.append(t.address) }
            terminals[t.address] = t
            debouncer.update(t.address, SessionPhase.from(t))
        }
        order.sort { (terminals[$0]?.createdMs ?? 0) < (terminals[$1]?.createdMs ?? 0) }
        publish()
    }

    private func forget(_ addr: String) {
        terminals[addr] = nil
        screenMode[addr] = nil
        createdHere.remove(addr)
        phases[addr] = nil
        unread.remove(addr)
        workingSince[addr] = nil
        order.removeAll { $0 == addr }
        debouncer.forget(addr)
        notifier.withdraw(addr)
        drop(addr)
        model?.contentRows[addr] = nil
        model?.sessionGone(addr)
    }

    private func drop(_ addr: String) {
        guard let b = boxes.removeValue(forKey: addr) else { return }
        b.detach()
        boxOrder.removeAll { $0 == addr }
        boxRecent.removeAll { $0 == addr }
        pendingAttach.removeValue(forKey: addr)?.cancel()
        publishBoxes()
    }

    private func event(_ e: HCEvent) {
        switch e {
        case let .terminal(type, addr, data, _):
            switch type {
            case "created", "restarted":
                let t = HCTerminal(json: data)
                if terminals[addr] == nil { order.append(addr) }
                terminals[addr] = t
                debouncer.update(addr, SessionPhase.from(t))
                statsSoon(1.5)
            case "removed":
                forget(addr)
            default:
                guard terminals[addr] != nil else { return }
                terminals[addr]?.apply(type: type, data: data)
                if type == "status" || type == "finished", let t = terminals[addr] {
                    debouncer.update(addr, SessionPhase.from(t))
                }
                if type == "status" || type == "turn" { statsSoon(0.4) }
                if type == "finished" {
                    // Keep the terminal box (it has the last frame); that pane offers Resume / Archive. The attach ends by itself
                    AppLog.write("会话结束：\(addr) \(terminals[addr]?.reason ?? "")")
                    if pendingArchive.remove(addr) != nil { rmTerminal(addr) }
                }
                if type == "labels" { AppLog.write("标签变了：\(addr) \(terminals[addr]?.labels ?? [:])") }
            }
            publish()
        case let .missed(snap):
            AppLog.write("事件漏了，按新快照重建（seq=\(snap.seq)）")
            apply(snapshot: snap)
        default:
            break
        }
    }

    /// Status after debouncing (a brief null never gets here)
    private func settled(_ addr: String, _ phase: SessionPhase) {
        let prev = phases[addr]
        phases[addr] = phase
        let ms = terminals[addr]?.statusMs
        if let tm = createTiming[addr] {
            AppLog.write(String(format: "新建会话计时：%@ 第一次报状态 %@，离 ↩ %.0f ms，离 ⌘N %.0f ms", addr, phase.tag,
                                Date().timeIntervalSince(tm.submit) * 1000, Date().timeIntervalSince(tm.key) * 1000))
            if case .idle = phase { createTiming[addr] = nil }
        }
        // The new-session flow answers the trust prompt: only within 60 seconds of creation, only once, sharing Allow's dedup with the approval bar
        var autoAnswered = false
        if case .needsApproval(let msg) = phase, msg.lowercased().contains("trust"), let t = autoTrust[addr] {
            autoTrust[addr] = nil
            if Date().timeIntervalSince(t) < 60 {
                AppLog.write("信任框：\(addr) 新建时选了替你回答，按「允许」（原话：\(msg)）")
                allow(addr, auto: true)
                autoAnswered = true
            }
        }
        // First idle: send the new session's first message (stashed as "not ready yet")
        if case .idle = phase, model?.tray[addr]?.contains(where: { $0.reason == .notReady }) == true {
            model?.trayAutoSend(addr, when: [.notReady], statusMs: ms)
        }
        if case .working = phase {
            if case .working = prev {} else { workingSince[addr] = ms }
            unread.remove(addr)
        }
        if !phase.isBlocked { notifier.withdraw(addr) }
        // Step 4 item 5: no alert for a trust prompt answered for you (step 3: a banner, a sound, a Dock bounce; logs/step3/A-app.log lines 50–51)
        if autoAnswered {
            AppLog.write("提醒：\(addr) 的信任框是替你答的，不弹横幅、不出声、Dock 不跳")
        } else if notifier.shouldAlert(address: addr, phase: phase, statusMs: ms) {
            if phase == .done, model?.layout.pane(showing: addr) == nil { unread.insert(addr) }
            let t = terminals[addr]
            var turnSeconds: Double?
            if phase == .done, let a = workingSince[addr], let b = ms, b > a { turnSeconds = Double(b - a) / 1000 }
            AppLog.write("提醒：\(t?.displayName ?? addr) \(phase.tag)\(turnSeconds.map { String(format: " 这一轮 %.0f 秒", $0) } ?? "")")
            notifier.alert(address: addr, name: t?.displayName ?? addr, phase: phase, statusMs: ms, turnSeconds: turnSeconds,
                           detail: Self.alertDetail(phase))
        }
        publish()
    }

    /// Notification body: tool and command for a permission request (hc's own words), the question, or the reason for an error
    static func alertDetail(_ phase: SessionPhase) -> String {
        switch phase {
        case .needsApproval(let msg):
            let p = permission(from: msg)
            return p.tool == "Claude" ? p.command : L("%@: %@", p.tool, p.command)
        case .question(let msg): return msg.isEmpty ? L("There's a question for you") : msg
        case .done: return L("This turn is done")
        case .error(let msg): return msg.isEmpty ? L("Something went wrong") : msg
        case .finished(let r): return L("Exited (%@)", r)
        default: return ""
        }
    }

    // MARK: Cards

    private func publish() {
        guard let model else { return }
        let list = order.compactMap { addr -> Session? in
            guard let t = terminals[addr] else { return nil }
            return session(t)
        }
        model.setRealSessions(list)
    }

    /// How old the stats are: time of the last successful read; stale when disconnected or after 60 seconds without one
    private var statsStale: Bool {
        guard state == .online, let t = lastStatsOK else { return true }
        return Date().timeIntervalSince(t) > 60
    }

    private func session(_ t: HCTerminal) -> Session {
        let phase = phases[t.address] ?? (t.isLive ? .unknown : .finished(t.reason ?? "exited"))
        let st = t.pid.flatMap { statsByPid[$0] }.flatMap { $0.error == nil ? $0 : nil }
        var status: SessionStatus = .done
        var permission: PermissionRequest?
        var question: String?
        var summary: String?
        var activity: Activity?
        switch phase {
        case .needsApproval(let msg):
            status = .needsYou
            permission = Self.permission(from: msg)
        case .question(let msg):
            status = .needsYou
            question = msg.isEmpty ? L("Claude is waiting for your answer") : msg
        case .working(let msg):
            status = .working
            if let msg, !msg.isEmpty {
                activity = Activity(verb: "", target: msg)
            } else if let st, st.last == "tool", let tool = st.tool, !tool.isEmpty {
                // hc's working status has no text: use the latest tool call in the conversation record
                activity = Activity(verb: tool, target: st.target ?? "")
            }
        case .idle:
            status = .done
            summary = st?.last == "text" ? st?.text : L("Waiting for your next message")
        case .done:
            status = .done
            summary = t.status?.msg ?? (st?.last == "text" ? st?.text : nil) ?? L("This turn is done")
        case .error(let msg):
            status = .stopped
            summary = msg.isEmpty ? L("Something went wrong") : msg
        case .finished(let reason):
            status = .stopped
            summary = L("Exited (%@)", reason + (t.exitCode.map { " \($0)" } ?? ""))
        case .unknown:
            status = .done
            summary = L("No status reported")
        }
        var ctx = 0.0, ctxTokens = "", model = "", effort = ""
        if let st {
            ctx = st.contextFraction ?? 0
            if let i = st.inputTokens {
                ctxTokens = SessionStats.tokens(i) + (st.contextWindow.map { "/" + SessionStats.tokens($0) } ?? "")
            }
            model = st.displayModel ?? ""
            effort = st.effort ?? ""
        }
        var s = Session(id: t.address, name: t.shownName, branch: st?.branch ?? "", status: status,
                        elapsed: Self.elapsed(since: t.statusMs ?? t.createdMs),
                        prompt: Self.promptLine(t), activity: activity, summary: summary, permission: permission,
                        context: ctx, contextTokens: ctxTokens, model: model, effort: effort,
                        unread: unread.contains(t.address))
        s.question = question
        s.cwd = t.cwd
        s.hcName = t.name ?? ""
        s.sinceMs = t.statusMs ?? t.createdMs
        s.ended = !t.isLive
        // Permission mode: the screen wins; if its mode line isn't recognized, show nothing. Before the screen is read, only sessions islet created in
        // this run show their launch mode (just started, unchanged). Others may have been changed with shift+tab since: don't guess, show nothing yet
        switch screenMode[t.address] {
        case .known(let m)?: s.permissionMode = m
        case .unknown?: s.permissionMode = nil
        case nil: s.permissionMode = createdHere.contains(t.address) ? t.launchMode : nil
        }
        if st != nil {
            s.statsAt = lastStatsOK
            s.statsStale = statsStale
        }
        return s
    }

    static func permission(from msg: String) -> PermissionRequest {
        // hc's msg looks like `approve Bash: touch ok.txt` or `trust this folder`
        var body = msg
        if body.hasPrefix("approve ") { body = String(body.dropFirst(8)) }
        if let r = body.range(of: ": ") {
            let tool = String(body[..<r.lowerBound])
            return PermissionRequest(tool: tool, title: L("%@ wants to run", tool), command: String(body[r.upperBound...]), detail: msg)
        }
        return PermissionRequest(tool: "Claude", title: L("Claude is asking"), command: body, detail: msg)
    }

    static func promptLine(_ t: HCTerminal) -> String {
        // Claude Code sets the terminal title to "✳ task name"; without one, show the folder
        let title = t.title.trimmingCharacters(in: .whitespaces)
        let cleaned = title.drop { !$0.isLetter && !$0.isNumber && !"/~.".contains($0) }
        if !cleaned.isEmpty, cleaned != "Claude Code" { return String(cleaned) }
        return t.cwd
    }

    static func elapsed(since ms: UInt64) -> String {
        guard ms > 0 else { return "" }
        let s = max(0, Date().timeIntervalSince1970 - Double(ms) / 1000)
        if s < 3600 { return "\(Int(s / 60))M" }
        if s < 86400 { return "\(Int(s / 3600))H" }
        return "\(Int(s / 86400))D"
    }

    // MARK: Stats: model, context, latest line (from the stats helper on the host)

    private func startStats() {
        guard stats == nil, !statsStarting, state == .online, let tr = transportBox.get() as? ExecTransport else { return }
        statsStarting = true
        let hc = config.hcPath
        let claude = claudePath
        let t0 = Date()
        Task { [weak self] in
            do {
                let h = try await HostStats.start(on: tr, claudePath: claude, hcPath: hc)
                await MainActor.run {
                    guard let self else { return h.close() }
                    self.statsStarting = false
                    guard self.state == .online else { return h.close() }
                    self.stats = h
                    AppLog.write(String(format: "读数助手起来了 %.0f ms", Date().timeIntervalSince(t0) * 1000))
                    self.pollStats(all: true)
                    self.refreshUsage()
                }
            } catch {
                await MainActor.run {
                    self?.statsStarting = false
                    AppLog.write("读数助手起不来：\(error)")
                }
            }
        }
    }

    /// Status or turn changed: read once a little later (several events close together cause one read)
    private func statsSoon(_ delay: Double) {
        guard statsSoon == nil else { return }
        let w = DispatchWorkItem { [weak self] in
            self?.statsSoon = nil
            self?.pollStats()
        }
        statsSoon = w
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
    }

    /// Every 5 seconds: the helper returns only sessions that changed; with no changes a round trip is about 60 bytes (logs/step2/stats-*.log)
    private func pollStats(all: Bool = false) {
        guard let h = stats, !h.isClosed, !statsInFlight else {
            if stats == nil { startStats() }
            return
        }
        let pids = terminals.values.filter(\.isLive).compactMap(\.pid)
        guard !pids.isEmpty else {
            lastStatsOK = Date()
            return
        }
        statsInFlight = true
        Task { [weak self] in
            do {
                let items = try await h.stat(pids: pids, all: all)
                await MainActor.run {
                    guard let self else { return }
                    self.statsInFlight = false
                    for it in items { self.statsByPid[it.pid] = it }
                    self.lastStatsOK = Date()
                    for t in self.terminals.values {
                        guard let pid = t.pid, let sid = self.statsByPid[pid]?.sessionId, !sid.isEmpty, self.sidSeen[t.address] != sid else { continue }
                        self.sidSeen[t.address] = sid
                        if var k = self.model?.store.known[t.address], k.sessionId != sid {
                            k.sessionId = sid
                            self.model?.remember(t.address, k)
                        }
                    }
                    self.publish()
                }
            } catch {
                await MainActor.run {
                    self?.statsInFlight = false
                    AppLog.write("读数失败：\(error)")
                }
            }
        }
    }

    /// Quota: runs `claude -p /usage` through the stats helper (E13: this uses no quota), every 5 minutes.
    /// In development `--dev-no-usage` skips it, and `--dev-quota-file PATH` takes the lines of a file as the result (no host contact, for UI tests)
    func refreshUsage() {
        if let path = DevArgs.value("--dev-quota-file") {
            let lines = ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "").components(separatedBy: "\n")
            let ageMin = DevArgs.value("--dev-quota-age").flatMap(Double.init) ?? 0
            var q = QuotaReading.parse(lines: lines, now: Date())
            q.fetchedAt = Date().addingTimeInterval(-ageMin * 60)
            model?.quota = q
            AppLog.write("开发脚本：额度用文件 \(path)，\(q.windows.count) 个窗口")
            return
        }
        guard !CommandLine.arguments.contains("--dev-no-usage"), let h = stats, !usageInFlight else { return }
        if CommandLine.arguments.contains("--dev-usage-once") {
            guard !usageOnceDone else { return }
            usageOnceDone = true
        }
        usageInFlight = true
        let t0 = Date()
        Task { [weak self] in
            do {
                let (q, _) = try await h.usage()
                await MainActor.run {
                    self?.usageInFlight = false
                    self?.model?.quota = q
                    self?.model?.quotaNote = nil
                    self?.notifier.quota(q)
                    AppLog.write(String(format: "额度：%@，主机上 %d ms，App 里来回 %.0f ms", "\(q.windows.map { "\($0.title) \(Int($0.usedPercent))%" })",
                                        q.ms ?? -1, Date().timeIntervalSince(t0) * 1000))
                }
            } catch {
                await MainActor.run {
                    self?.usageInFlight = false
                    self?.model?.quotaNote = "\(error)"
                    AppLog.write("额度读不到：\(error)")
                }
            }
        }
    }

    // MARK: Panes and terminals

    /// Layout changed (session, split, focused pane): sessions in the split area need a terminal; shown ones take the size, hidden ones stop rendering
    func layoutChanged() {
        guard let model else { return }
        let visible = model.shownSessions
        for addr in visible { ensureBox(addr) }
        for (addr, b) in boxes { b.setVisible(visible.contains(addr)) }
        if let f = model.layout.focusedSession {
            unread.remove(f)
            notifier.withdraw(f, onlyDone: true)
            boxRecent.removeAll { $0 == f }
            boxRecent.insert(f, at: 0)
            if persist { UserDefaults.standard.set(f, forKey: HostStore.selectionKey) }
            // The focused pane changed: send it a FOCUS frame (UI-PLAN-split.md §10)
            if f != lastFocused, visible.count > 1, let b = boxes[f], b.attachment != nil {
                b.sendFocus()
            }
            lastFocused = f
        }
        for addr in visible where !boxRecent.contains(addr) { boxRecent.append(addr) }
        // Keep at most 8 hidden ones, dropping the least recently viewed first; never drop one that's visible in the split area
        var hidden = boxRecent.filter { !visible.contains($0) && boxes[$0] != nil }
        while hidden.count > Self.maxHiddenBoxes, let victim = hidden.last {
            AppLog.write("藏着的终端太多，放掉最久没看的 \(victim)")
            drop(victim)
            hidden.removeLast()
        }
        publishBoxes()
        publish()
    }

    private func publishBoxes() {
        let list = boxOrder.compactMap { boxes[$0] }
        if model?.boxes.map(\.address) != list.map(\.address) { model?.boxes = list }
    }

    private func ensureBox(_ addr: String) {
        guard boxes[addr] == nil, let t = terminals[addr], t.isLive else { return }
        if let allow = attachAllow, !(t.name ?? "").hasPrefix(allow) {
            AppLog.write("开发保护：\(t.displayName) 不以 \(allow) 开头，不 attach")
            return
        }
        let b = TerminalBox(address: addr)
        b.onSize = { [weak self, weak b] cols, rows, cw, ch in
            guard let self, let b else { return }
            self.model?.noteCellSize(widthPx: cw, heightPx: ch, scale: b.termViewScale)
            // When a view first appears its size changes a few times (measured: 46x19, then 81x38), so wait for 0.3 quiet seconds before attaching
            guard b.attachment == nil else { return }
            self.pendingAttach[b.address]?.cancel()
            let w = DispatchWorkItem { [weak self, weak b] in
                guard let self, let b else { return }
                self.attachIfReady(b)
            }
            self.pendingAttach[b.address] = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: w)
        }
        b.onEnded = { [weak self, weak b] reason in
            guard let b else { return }
            AppLog.write("attach \(b.address) 结束：\(reason)")
            self?.attachIfReady(b)
        }
        b.onContentRows = { [weak self] ext in
            guard let m = self?.model, m.contentRows[addr] != ext else { return }
            m.contentRows[addr] = ext
        }
        b.onMode = { [weak self] mode in
            guard let self else { return }
            self.screenMode[addr] = mode
            AppLog.write("模式：\(addr) 屏幕上读到 \(mode)")
            self.publish()
        }
        b.onFirstOutput = { [weak self] in
            guard let tm = self?.createTiming[addr] else { return }
            AppLog.write(String(format: "新建会话计时：%@ 第一次出字，离 ↩ %.0f ms，离 ⌘N %.0f ms", addr,
                                Date().timeIntervalSince(tm.submit) * 1000, Date().timeIntervalSince(tm.key) * 1000))
        }
        boxes[addr] = b
        boxOrder.append(addr)
    }

    /// Attach only when the view has reported a size and the host is connected: hc resizes the terminal to the size in the attach.
    /// Visible ones use a plain attach (takes over the size); hidden ones (on reconnect) use resumed, which keeps the size if it's in use elsewhere
    private func attachIfReady(_ b: TerminalBox) {
        guard boxes[b.address] === b, let c = client, !c.isClosed, let size = b.size, b.attachment == nil,
              !attaching.contains(b.address), terminals[b.address]?.isLive == true else { return }
        attaching.insert(b.address)
        let t0 = Date()
        let resumed = !b.isVisible
        Task { [weak self] in
            do {
                let att = try await c.attach(b.address, cols: size.cols, rows: size.rows, resumed: resumed)
                await MainActor.run {
                    guard let self else { return }
                    self.attaching.remove(b.address)
                    guard self.boxes[b.address] === b else {
                        att.detach()
                        return
                    }
                    b.install(att)
                    AppLog.write(String(format: "attach %@ %dx%d%@，%.0f ms", b.address, size.cols, size.rows,
                                        resumed ? "（resumed，藏着）" : "", Date().timeIntervalSince(t0) * 1000))
                    if let tm = self.createTiming[b.address] {
                        let t = self.terminals[b.address]
                        AppLog.write(String(format: "新建会话计时：%@ attach 好了，离 ↩ %.0f ms；run 带的尺寸 %dx%d，attach 用 %dx%d%@", b.address,
                                            Date().timeIntervalSince(tm.submit) * 1000, t?.cols ?? 0, t?.rows ?? 0, size.cols, size.rows,
                                            (t?.cols == size.cols && t?.rows == size.rows) ? "（一样，不用改尺寸）" : "（不一样，hc 会改成 attach 的）"))
                    }
                    // In a split, the focused pane just attached: it wasn't connected yet when it got focus, so send FOCUS here
                    if let m = self.model, m.layout.focusedSession == b.address, m.shownSessions.count > 1, !resumed {
                        b.sendFocus()
                    }
                    self.runDevScript()
                }
            } catch {
                await MainActor.run {
                    self?.attaching.remove(b.address)
                    AppLog.write("attach \(b.address) 失败：\(error)")
                }
            }
        }
    }

    // MARK: Sending and approving

    /// Return in the composer. false means not sent (the text stays in the composer)
    @discardableResult
    func send(_ addr: String, _ text: String) -> Bool {
        if terminals[addr]?.isLive == false {
            model?.notes[addr] = L("The session has ended; “Resume” it first")
            return false
        }
        guard let c = client else {
            // Disconnected: stash it, and send it automatically if we're back within 2 minutes with the state unchanged (UI-PLAN-v5 E items 4 and 5)
            model?.stash(addr, text, reason: .offline, autoFor: 120)
            model?.notes[addr] = L("Not connected to the host: stashed, and sent once connected")
            return false
        }
        if phases[addr]?.isBlocked == true {
            model?.stash(addr, text, reason: .approval)
            model?.notes[addr] = L("It's waiting for your answer: stashed, and sent after you answer")
            return false
        }
        // Rule 2: stop here if the terminal's input box has a half-typed draft (hc would wait 60 seconds, then add this message after the draft)
        if let b = boxes[addr] {
            let screenDraft = b.screenDraft()
            let tracked = b.trackedDraft
            if screenDraft != nil || tracked > 0 {
                model?.draftPrompt = DraftPrompt(address: addr, text: text, existing: screenDraft ?? L("(%@ characters typed in keyboard passthrough)", tracked))
                AppLog.write("发送前发现草稿：\(screenDraft ?? "本机计数 \(tracked)")")
                return false
            }
        }
        deliver(c, addr, text)
        return true
    }

    private func deliver(_ c: HCClient, _ addr: String, _ text: String) {
        if model?.drafts[addr] == text { model?.drafts[addr] = "" }
        model?.notes[addr] = nil
        model?.recordHistory(addr, text)
        let t0 = Date()
        Task { [weak self] in
            do {
                let r = try await c.send(addr, text: text)
                AppLog.write(String(format: "send %@ %.0f ms started=%@", addr, Date().timeIntervalSince(t0) * 1000, String(describing: r.started)))
            } catch {
                await MainActor.run {
                    guard let model = self?.model else { return }
                    if (model.drafts[addr] ?? "").isEmpty { model.drafts[addr] = text }
                    model.notes[addr] = L("Not sent: %@", error)
                    AppLog.write("send \(addr) 失败：\(error)")
                }
            }
        }
    }

    enum DraftChoice: String { case clear, append, cancel, stash }

    func resolveDraft(_ choice: DraftChoice) {
        guard let p = model?.draftPrompt else { return }
        model?.draftPrompt = nil
        AppLog.write("草稿处理：\(choice.rawValue)")
        if choice == .stash {
            model?.stash(p.address, p.text, reason: .terminalDraft)
            return
        }
        guard choice != .cancel, let c = client, let b = boxes[p.address] else { return }
        switch choice {
        case .clear:
            // ctrl+u clears the input line; when hc sees a person press a clear key it waits only 200 ms (not 60 seconds)
            b.sendHuman(Data([0x15]))
            deliver(c, p.address, p.text)
        case .append:
            // Append: paste into the TUI's input line, then Return, so it's submitted together with the draft
            b.sendHuman(Data("\u{1b}[200~\(p.text)\u{1b}[201~".utf8))
            if model?.drafts[p.address] == p.text { model?.drafts[p.address] = "" }
            model?.recordHistory(p.address, p.text)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { b.sendHuman(Data([0x0D])) }
        case .cancel, .stash:
            break
        }
    }

    /// Allow: read the options on screen, move to "Yes", then Return.
    /// The trust-folder prompt has "No, exit" selected by default, and a plain Return makes Claude exit (seen in the first e2e run)
    func allow(_ addr: String, auto: Bool = false) {
        guard let c = client else { return }
        guard terminals[addr]?.isLive == true, phases[addr]?.isBlocked == true else {
            AppLog.write("允许 \(addr)：它现在没在等批准，不发键")
            return
        }
        // Once per dialog (same status_ms): after the new-session flow answered the trust prompt, a click on the approval bar sends no more keys
        let ms = terminals[addr]?.statusMs ?? 0
        if let sent = allowSent[addr], sent == ms {
            AppLog.write("允许 \(addr)：这个对话框（status_ms \(ms)）已经按过了，不再发键\(auto ? "（自动）" : "（批准条）")")
            return
        }
        allowSent[addr] = ms
        Task { [weak self] in
            do {
                let screen = try await c.read(addr)
                if let keys = ClaudeScreen.approveKeys(screen) {
                    _ = try await c.keys(addr, keys)
                    AppLog.write("允许 \(addr)：\(keys)\(auto ? "（新建流程替你答）" : "")")
                } else {
                    await MainActor.run {
                        if self?.allowSent[addr] == ms { self?.allowSent[addr] = nil }
                        self?.model?.notes[addr] = L("Couldn't find the “Yes” option on screen; answer in the terminal directly")
                        if !auto, self?.model?.selection == addr { self?.model?.passthrough = true }
                    }
                }
            } catch {
                await MainActor.run { if self?.allowSent[addr] == ms { self?.allowSent[addr] = nil } }
                AppLog.write("允许 \(addr) 失败：\(error)")
            }
        }
    }

    func keys(_ addr: String, _ k: [String]) {
        guard let c = client else { return }
        AppLog.write("按键 \(addr) \(k)")
        Task {
            do { _ = try await c.keys(addr, k) } catch { AppLog.write("keys \(addr) \(k) 失败：\(error)") }
        }
    }

    // MARK: Step 3: new session, rename, end, archive, resume, send stashed messages

    func statusMs(_ addr: String) -> UInt64? { terminals[addr]?.statusMs }

    /// claude on the host: found by the "Claude" step when adding the host; older settings lack it, so guess next to hc (as step 3 did)
    private var claudePath: String { config.claudePath ?? (config.hcPath as NSString).deletingLastPathComponent + "/claude" }

    /// New session: read recently used folders (only from the records in ~/.claude/projects on the host) and the model list
    func loadNewSessionData() {
        guard let h = stats, !h.isClosed else {
            model?.newSessionData.note = L("The stats helper isn't running yet; recent folders and completion will come later")
            startStats()
            return
        }
        let t0 = Date()
        Task { [weak self] in
            do {
                let dirs = try await h.recentDirs()
                let models = (try? await h.models()) ?? []
                await MainActor.run {
                    guard let m = self?.model else { return }
                    m.newSessionData.dirs = dirs
                    m.newSessionData.dirsLoaded = true
                    m.newSessionData.models = models
                    m.newSessionData.note = nil
                    if let f = m.newSession, f.dir.isEmpty, let d = dirs.first { m.newSessionDirChanged(d.path, typed: false) }
                    AppLog.write(String(format: "新建会话：最近用过的目录 %d 个、模型 %d 个，%.0f ms", dirs.count, models.count,
                                        Date().timeIntervalSince(t0) * 1000))
                }
            } catch {
                await MainActor.run {
                    self?.model?.newSessionData.note = L("Can't read recent folders: %@", error)
                    AppLog.write("新建会话：读最近用过的目录失败 \(error)")
                }
            }
        }
    }

    /// Path completion for WHERE (folders on the host)
    func complete(_ prefix: String) {
        guard let h = stats, !h.isClosed, !prefix.isEmpty else { return }
        let t0 = Date()
        Task { [weak self] in
            let r = try? await h.complete(prefix)
            await MainActor.run {
                guard let m = self?.model, let r, let f = m.newSession,
                      AppModel.trimSlash(f.dir) == AppModel.trimSlash(prefix) else { return }
                m.newSessionData.completion = r
                m.newSessionData.completionFor = prefix
                AppLog.write(String(format: "新建会话：补全 %d 项（另有 %d 项没列）%@，%.0f ms", r.items.count, r.more,
                                    r.dir.map { "，是目录（\($0.isGit ? "git \($0.branch ?? "")" : "不是 git")，\($0.trusted ? "信任过" : "没信任过")）" } ?? "，不是目录",
                                    Date().timeIntervalSince(t0) * 1000))
            }
        }
    }

    /// "Resume earlier": past conversations in this folder
    func loadConversations(_ dir: String) {
        guard let h = stats, !h.isClosed, !dir.isEmpty else { return }
        Task { [weak self] in
            let r = (try? await h.conversations(cwd: dir)) ?? []
            await MainActor.run {
                guard let m = self?.model else { return }
                m.newSessionData.conversations = r
                m.newSessionData.conversationsFor = dir
                if var f = m.newSession, f.resume, f.resumeId == nil, let first = r.first {
                    f.resumeId = first.sessionId
                    f.index = 0
                    m.newSession = f
                }
                AppLog.write("新建会话：\(dir) 下以前的对话 \(r.count) 段")
            }
        }
    }

    /// Creates a session: `terminal.run` (= `hc run --bg --no-parent --name NAME --cwd DIR claude …`) with that pane's columns and rows, so the
    /// attach needn't resize. The first message stays off the command line (hc would record it); terminal.send sends it at the first idle
    func createSession(form f: NewSessionForm, dirInfo: HostDir, message: String, cols: Int, rows: Int) {
        guard let c = client else {
            model?.newSessionFailed(L("Not connected to the host"))
            return
        }
        let dir = AppModel.trimSlash(f.dir)
        let taken = Set(terminals.values.filter(\.isLive).compactMap(\.name))
        let name = SessionNaming.unique(forDirectory: dir, branch: dirInfo.branch, taken: taken)
        let start: ClaudeLaunch.Start = f.resume ? .resume(f.resumeId ?? "") : .fresh(sessionId: UUID().uuidString.lowercased())
        let o = f.options
        var launch = ClaudeLaunch(claudePath: claudePath, start: start, model: o.model.isEmpty ? nil : o.model,
                                  effort: o.effort.isEmpty ? nil : o.effort, permissionMode: o.permission.isEmpty ? nil : o.permission,
                                  worktree: o.worktree && !f.resume && dirInfo.isGit && dirInfo.trusted)
        // Attachments are in herdr-core's files folder, outside the session folder: in manual mode every read needs approval (tested, DESIGN.md §21).
        // So allow just "read this folder" (not --add-dir: it adds another confirmation prompt and also opens up writing and running)
        launch.allowReadDir = model?.hostCaps.filesDir
        var labels: [String: String] = [:]
        if let sid = launch.sessionId { labels[HCTerminal.sidLabel] = sid }
        if let pm = launch.permissionMode { labels[HCTerminal.modeLabel] = pm }
        let submit = Date()
        let pane = f.pane
        let trust = f.autoTrust && !dirInfo.trusted
        AppLog.write(String(format: "新建会话：按 ↩，离 ⌘N %.0f ms；hc run 名字 %@ 目录 %@ 尺寸 %dx%d 参数 %@%@%@",
                            submit.timeIntervalSince(f.keyAt) * 1000, name, dir, cols, rows,
                            launch.argv.dropFirst().joined(separator: " "),
                            dirInfo.trusted ? "，目录信任过" : (trust ? "，目录没信任过、信任框替你答" : "，目录没信任过、信任框交给批准条"),
                            message.isEmpty ? "，不带第一句" : "，第一句 \(message.count) 字等它第一次空闲再发"))
        Task { [weak self] in
            do {
                let t = try await c.run(name: name, cwd: dir, argv: launch.argv, cols: cols, rows: rows, labels: labels)
                await MainActor.run {
                    guard let self else { return }
                    AppLog.write(String(format: "新建会话计时：%@（%@）run 返回，离 ↩ %.0f ms，离 ⌘N %.0f ms", t.address, name,
                                        Date().timeIntervalSince(submit) * 1000, Date().timeIntervalSince(f.keyAt) * 1000))
                    self.createTiming[t.address] = (f.keyAt, submit)
                    self.createdHere.insert(t.address)
                    if trust { self.autoTrust[t.address] = Date() }
                    self.adopt(t)
                    self.model?.remember(t.address, KnownSession(name: name, cwd: dir, sessionId: launch.sessionId, argv: launch.argv))
                    self.model?.newSessionCreated(t.address, pane: pane)
                }
            } catch {
                await MainActor.run {
                    AppLog.write("新建会话失败：\(error)")
                    self?.model?.newSessionFailed(L("Couldn't start: %@", error))
                }
            }
        }
    }

    /// Records the terminal returned by run at once (the created event may not be here yet), so it can go into a pane right away
    private func adopt(_ t: HCTerminal) {
        if terminals[t.address] == nil {
            order.append(t.address)
            terminals[t.address] = t
            debouncer.update(t.address, SessionPhase.from(t))
        }
        publish()
    }

    /// Rename: hc has no rename call, so the name is in the `islet.title` label (hc ls keeps the old one). Back to the original name = remove the label
    func rename(_ addr: String, to title: String) {
        guard let c = client, let t = terminals[addr] else { return }
        let value = title.isEmpty || title == (t.name ?? "") ? "" : String(title.prefix(60))
        Task { [weak self] in
            do {
                try await c.label(addr, [HCTerminal.titleLabel: value])
                await MainActor.run {
                    if value.isEmpty { self?.terminals[addr]?.labels[HCTerminal.titleLabel] = nil } else { self?.terminals[addr]?.labels[HCTerminal.titleLabel] = value }
                    self?.publish()
                }
                AppLog.write("改名：\(addr) → \(value.isEmpty ? "（恢复 hc 的名字 \(t.name ?? "")）" : value)")
            } catch {
                AppLog.write("改名 \(addr) 失败：\(error)")
                await MainActor.run { self?.model?.notes[addr] = L("Rename failed: %@", error) }
            }
        }
    }

    /// Ends it (hc: hang up, then terminate, then kill)
    func end(_ addr: String) {
        guard let c = client else { return }
        AppLog.write("结束会话：\(addr)")
        Task {
            do { try await c.kill(addr) } catch { AppLog.write("结束 \(addr) 失败：\(error)") }
        }
    }

    func archive(_ addr: String) {
        guard let t = terminals[addr] else { return }
        AppLog.write("归档：\(addr)\(t.isLive ? "（还在跑，先结束）" : "")")
        if t.isLive {
            pendingArchive.insert(addr)
            end(addr)
        } else {
            rmTerminal(addr)
        }
    }

    /// Removes it from hc's list (finished ones only). Archive also clears drafts, stash and known session; not for one replaced by Resume (they moved)
    private func rmTerminal(_ addr: String, archived: Bool = true) {
        guard let c = client else { return }
        Task { [weak self] in
            do {
                try await c.rm(addr)
                AppLog.write("hc rm \(addr) 好了\(archived ? "（归档）" : "（接着聊换下来的旧终端）")")
                if archived { await MainActor.run { self?.model?.archived(addr) } }
            } catch {
                AppLog.write("hc rm \(addr) 失败：\(error)")
            }
        }
    }

    /// Resume an ended session: same folder, same name, `claude --resume <conversation ID>` (keeps the original model, effort and permission mode)
    func continueSession(_ addr: String, pane: Int, cols: Int, rows: Int) {
        guard let t = terminals[addr], !t.isLive else { return }
        let sid = sidSeen[addr] ?? t.claudeSessionId ?? model?.store.known[addr]?.sessionId
        let argv = ClaudeLaunch.resumeArgv(from: t.argv.isEmpty ? [claudePath] : t.argv, sessionId: sid)
        var labels = t.labels
        if let sid { labels[HCTerminal.sidLabel] = sid }
        launchContinue(old: addr, name: t.name ?? "", cwd: t.cwd, argv: argv, labels: labels, pane: pane, cols: cols, rows: rows, oldExists: true)
    }

    /// The session is gone from the host after a relaunch: resume from the saved folder, conversation ID and command
    func continueKnown(old: String, known k: KnownSession, pane: Int, cols: Int, rows: Int) {
        let argv = ClaudeLaunch.resumeArgv(from: k.argv.isEmpty ? [claudePath] : k.argv, sessionId: k.sessionId)
        var labels: [String: String] = [:]
        if let sid = k.sessionId { labels[HCTerminal.sidLabel] = sid }
        launchContinue(old: old, name: k.name, cwd: k.cwd, argv: argv, labels: labels, pane: pane, cols: cols, rows: rows, oldExists: false)
    }

    private func launchContinue(old: String, name: String, cwd: String, argv: [String], labels: [String: String], pane: Int,
                                cols: Int, rows: Int, oldExists: Bool) {
        guard let c = client else { return }
        let taken = Set(terminals.values.filter(\.isLive).compactMap(\.name))
        let n = !name.isEmpty && !taken.contains(name) && SessionNaming.isValid(name) ? name
            : SessionNaming.unique(forDirectory: cwd, branch: nil, taken: taken)
        let t0 = Date()
        let h = stats
        Task { [weak self] in
            do {
                var argv = argv
                // That conversation has no record (it ended before anything was said): --resume would fail, so start new with the same conversation ID
                if argv.count >= 3, argv[1] == "--resume", let h, !h.isClosed,
                   let has = try? await h.hasConversation(cwd: cwd, sessionId: argv[2]), !has {
                    argv = ClaudeLaunch.freshArgv(fromResume: argv)
                    AppLog.write("接着聊：\(old) 的对话 \(argv[2]) 在主机上没有记录（一句都没说过），用同一个对话号新开")
                }
                AppLog.write("接着聊：\(old) → 新终端 \(n) 目录 \(cwd) 尺寸 \(cols)x\(rows) 参数 \(argv.dropFirst().joined(separator: " "))")
                let t = try await c.run(name: n, cwd: cwd, argv: argv, cols: cols, rows: rows, labels: labels)
                await MainActor.run {
                    guard let self else { return }
                    AppLog.write(String(format: "接着聊：%@ run 返回 %.0f ms", t.address, Date().timeIntervalSince(t0) * 1000))
                    self.adopt(t)
                    self.model?.remember(t.address, KnownSession(name: n, cwd: cwd, sessionId: labels[HCTerminal.sidLabel], argv: argv))
                    self.model?.continued(old: old, new: t.address, pane: pane)
                    if oldExists { self.rmTerminal(old, archived: false) }
                }
            } catch {
                AppLog.write("接着聊 \(old) 失败：\(error)")
                await MainActor.run { self?.model?.notes[old] = L("Couldn't resume: %@", error) }
            }
        }
    }

    /// [Send] in the stash tray (and automatic sending): check the state first, send only if possible; true means it was sent (the tray drops it)
    func sendFromTray(_ addr: String, _ text: String, auto: Bool) -> Bool {
        guard let c = client else {
            model?.notes[addr] = L("Not connected to the host yet")
            return false
        }
        if terminals[addr]?.isLive != true {
            model?.notes[addr] = L("Session has ended")
            return false
        }
        if phases[addr]?.isBlocked == true {
            model?.notes[addr] = L("It's waiting for your answer; send after you answer")
            return false
        }
        if let b = boxes[addr], b.screenDraft() != nil || b.trackedDraft > 0 {
            model?.notes[addr] = L("There's unsent text in the terminal input; deal with it first")
            return false
        }
        deliver(c, addr, text)
        return true
    }

    // MARK: Step 4: file transfer, clipboard (used by Step4.swift)

    var isOnline: Bool { client != nil && state == .online }
    func isLive(_ addr: String) -> Bool { terminals[addr]?.isLive == true }
    /// A new session's first message can be sent automatically: it has started and waits for input (not working, not waiting for approval)
    func isIdle(_ addr: String) -> Bool {
        switch phases[addr] {
        case .idle?, .done?: return true
        default: return false
        }
    }

    /// "Copy Last Reply": the stats helper (returns the last reply with text, in full) and this session's pid. Get both on the main thread, ask off it
    func lastReplySource(_ addr: String) -> (HostStats, Int)? {
        guard let pid = terminals[addr]?.pid, let h = stats, !h.isClosed else { return nil }
        return (h, pid)
    }

    // MARK: Dev: walk the whole path without a keyboard

    /// `--dev-type TEXT`: after the attach, type this in the terminal as if a person did (makes a draft)
    /// `--dev-send TEXT`: 2 seconds later, send this from the composer (same path as Return)
    /// `--dev-draft-choice clear|append|stash|cancel`: choose this 1 second after the draft prompt appears
    private func runDevScript() {
        guard !devDone, let b = focusedBox else { return }
        devDone = true
        let type = DevArgs.value("--dev-type")
        let text = DevArgs.value("--dev-send")
        guard type != nil || text != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            if let type {
                AppLog.write("开发脚本：在终端里敲「\(type)」")
                b.sendHuman(Data(type.utf8))
            }
            guard let text else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                guard let self, let model = self.model else { return }
                AppLog.write("开发脚本：输入框发送「\(text)」")
                model.drafts[b.address] = text
                model.send(b.address)
                if let choice = DevArgs.value("--dev-draft-choice").flatMap(DraftChoice.init(rawValue:)) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        if model.draftPrompt != nil { self.resolveDraft(choice) }
                    }
                }
            }
        }
    }

    /// "Go to a name" in dev scripts: find the address by name
    func address(named name: String, finished: Bool = false) -> String? {
        if let t = terminals.values.first(where: { $0.name == name && $0.isLive }) { return t.address }
        guard finished else { return nil }
        return terminals.values.filter { $0.name == name }.max { $0.createdMs < $1.createdMs }?.address
    }

    func simulateLoss() { link?.simulateLoss("开发脚本模拟断线") }

    // l10n-ignore-begin: dev status line; log and dump file only
    /// Dev: for each terminal box, visible or hidden, attached or not, bytes received
    func boxesLine() -> String {
        "boxes=\(boxOrder.compactMap { a in boxes[a].map { "\(a):\($0.isVisible ? "显示" : "藏")/attach=\($0.attachment != nil)/收\($0.bytesReceived)B" } })"
    }
    // l10n-ignore-end

    // l10n-ignore-begin: dev status line; log only
    /// Dev: current columns and rows of every terminal; hidden ones are marked
    func sizesLine() -> String {
        boxOrder.compactMap { a in boxes[a].map { "\(a):\($0.size.map { "\($0.cols)x\($0.rows)" } ?? "?")\($0.isVisible ? "" : "(藏)")" } }
            .joined(separator: " ")
    }
    // l10n-ignore-end

    /// Dev: how many times each terminal sent RESIZE
    func resizeCounts() -> String {
        boxOrder.compactMap { a in boxes[a].map { "\(a)=\($0.resizesSent)" } }.joined(separator: " ")
    }

    // l10n-ignore-begin: dev: dumps terminal text for verification
    /// `--dump-terminal PATH`: write the selected terminal's screen text to a file every 2 seconds (for checks when a screenshot misses Metal content)
    func startDump(to path: String) {
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self else { return }
            var out = "time=\(Date()) host=\(self.state.rawValue) reason=\(self.stateReason) latency=\(self.latencyMs)\n"
            out += "selection=\(self.model?.selection ?? "") passthrough=\(self.model?.passthrough ?? false)"
            out += " draftPrompt=\(self.model?.draftPrompt.map { "\($0.existing) + \($0.text)" } ?? "nil")"
            out += " note=\(self.model.flatMap { m in m.notes[m.selection] } ?? "nil")\n"
            out += "sessions=\((self.model?.sessions ?? []).map { "\($0.id):\($0.name):\($0.status.label)\($0.unread ? "*" : "")" })\n"
            out += "badge=\(NSApp.dockTile.badgeLabel ?? "") recent=\(self.model?.recent.items ?? []) preview=\(self.model?.cyclePreview ?? "nil")\n"
            out += self.boxesLine() + "\n"
            // Of the stats, write only model and usage, not the latest line (that's conversation content and only goes to the UI)
            out += "stats=\((self.model?.sessions ?? []).map { "\($0.id):\($0.model)/\($0.effort)/\($0.contextTokens)/\(Int(($0.context * 100).rounded()))%\($0.statsStale ? "/过期" : "")" })\n"
            if let q = self.model?.quota { out += "quota=\(q.windows.map { "\($0.title) \($0.usedPercent)%" }) at=\(q.fetchedAt)\n" }
            out += "offlineSince=\(self.model?.offlineSince.map { "\($0)" } ?? "nil")\n"
            out += self.notifier.debugLine() + "\n"
            if let b = self.focusedBox {
                out += "attach=\(b.attachment != nil) size=\(b.size.map { "\($0.cols)x\($0.rows)" } ?? "?") draft(screen)=\(b.screenDraft() ?? "nil") draft(tracked)=\(b.trackedDraft)\n"
                out += "---- readViewportText ----\n\(b.session.readViewportText() ?? "<nil>")\n"
                if let v = b.termView, let img = MainActor.assumeIsolated({ v.snapshotImage() }),
                   let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                   let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: path + ".png"))
                }
            }
            try? out.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }
    // l10n-ignore-end
}

/// A value shared between threads
final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var v: T
    init(_ v: T) { self.v = v }
    func get() -> T { lock.withLock { v } }
    func set(_ n: T) { lock.withLock { v = n } }
}
