import AppKit
import IsletKit
import SwiftUI

enum SessionStatus: Equatable {
    case needsYou, working, done, stopped

    var label: String {
        switch self {
        case .needsYou: return "NEEDS YOU"
        case .working: return "WORKING"
        case .done: return "DONE"
        case .stopped: return "STOPPED"
        }
    }

    /// Only awake sessions need the shared clock (blinking)
    var isAwake: Bool { self == .needsYou || self == .working }
}

/// The tool the islander is using (this will come from hooks later)
enum ToolKind: Equatable {
    case read, edit, bash, thinking

    init(_ name: String?) {
        switch name {
        case "Read", "Grep", "Glob": self = .read
        case "Edit", "Write", "MultiEdit": self = .edit
        case "Bash", "Task": self = .bash
        default: self = .thinking
        }
    }
}

/// What grows on the islander's head. Same character, four sprout shapes; together with the body colour
/// this tells sessions apart (6 colours × 4 sprouts, no repeated combination on screen)
enum Sprout: CaseIterable {
    case pair, single, triple, bud
}

struct PermissionRequest: Equatable {
    let tool: String
    let title: String
    let command: String
    let detail: String
}

struct Activity: Equatable {
    let verb: String
    let target: String
}

struct Session: Identifiable, Equatable {
    let id: String
    let name: String
    let branch: String
    var status: SessionStatus
    var elapsed: String
    let prompt: String
    var activity: Activity? = nil
    var summary: String? = nil
    var permission: PermissionRequest? = nil
    var context: Double = 0
    var contextTokens: String = ""
    var model: String = "Opus 5.5"
    var effort: String = "high"
    var unread: Bool = false
    var pr: Int? = nil
    /// It needs an answer from you, but not to a permission request (hc reports blocked without a kind): answer in the terminal
    var question: String? = nil
    /// Real mode: when the model, context and other stats were read. Stale (disconnected, or no reading for over 1 minute) dims them in the title bar
    var statsAt: Date? = nil
    var statsStale = false
    /// Real mode: working directory, hc's name (renaming only changes the displayed `name`), start of this status (for ⌘K order), program has exited
    var cwd = ""
    var hcName = ""
    var sinceMs: UInt64 = 0
    var ended = false
    /// Claude Code's current permission mode (manual, acceptEdits, auto, plan, bypassPermissions):
    /// from the line under its input box on screen, or the launch mode until that is read; nil if neither is known (nothing shown, DESIGN.md §22.6)
    var permissionMode: String? = nil

    // Assigned by AppModel
    var colorIndex: Int = 0
    var sprout: Sprout = .pair

    var tool: ToolKind { ToolKind(activity?.verb) }
    var mascotColor: Color { Theme.mascotPalette[colorIndex % Theme.mascotPalette.count] }

    /// Stable hash (Swift's hashValue is different on every launch)
    var seed: Int {
        id.unicodeScalars.reduce(5381) { ($0 &* 33) &+ Int($1.value) } & 0x7FFF_FFFF
    }
}

struct QuotaWindow {
    let label: String
    let used: Double          // 0...1
    let elapsed: Double       // fraction of the window that has passed
    let windowMinutes: Double
    let reset: String         // Formatted reset time (uppercase readout)
    /// Real mode: a stale reading says “Nm ago” and is dimmed (DESIGN.md §11.3, item 3)
    var age: String? = nil
    var stale = false
    /// Full text for the popover (reset time in the original words, and in local time)
    var detail: String? = nil

    /// If the quota would run out before the reset at the current rate: roughly how many minutes are left
    var minutesUntilExhausted: Double? {
        guard used >= 0.5, elapsed > 0, used < 1 else { return nil }
        let rate = used / (elapsed * windowMinutes)
        let left = (1 - used) / rate
        let untilReset = (1 - elapsed) * windowMinutes
        return left < untilReset ? left : nil
    }
}

/// How to connect, chosen per host (like Paseo). The app doesn't bundle Tailscale
enum Transport {
    case ssh, tailscale
    /// Readout after the host name in the dock
    var tag: String { self == .ssh ? "SSH" : "DIRECT" }
    var label: String { self == .ssh ? "SSH" : L("Tailscale Direct") }
}

enum HostState: String {
    case online, connecting, offline, failed
}

struct HostInfo {
    let name: String
    let address: String
    var latencyMs: Int
    var transport: Transport = .ssh
    var state: HostState = .online
}

enum SessionFilter: String, CaseIterable, Identifiable {
    case all, needsYou, working, done, stopped

    var id: String { rawValue }

    func matches(_ s: Session) -> Bool {
        switch self {
        case .all: return true
        case .needsYou: return s.status == .needsYou
        case .working: return s.status == .working
        case .done: return s.status == .done
        case .stopped: return s.status == .stopped
        }
    }
}

enum MockData {
    static let host = HostInfo(name: "mac mini", address: "mac-mini.local", latencyMs: 290, transport: .ssh)

    static let fiveHour = QuotaWindow(label: "5H", used: 0.62, elapsed: 0.38, windowMinutes: 300, reset: "3H06M")
    static let weekly = QuotaWindow(label: "7D", used: 0.58, elapsed: 0.71, windowMinutes: 10_080, reset: "THU 09:00")

    static let apiPermission = PermissionRequest(
        tool: "Bash", title: L("Bash wants to run a command"),
        command: "npm run test -- --coverage", detail: L("Run the tests and generate a coverage report"))

    static let sessions: [Session] = [
        Session(
            id: "api", name: "api-server", branch: "feat/rate-limit", status: .needsYou, elapsed: "4M",
            prompt: L("Add rate limiting to /search: 60 requests per IP per minute"),
            permission: apiPermission,
            context: 0.27, contextTokens: "270K/1M", pr: 128),
        Session(
            id: "web", name: "web-app", branch: "feat/dashboard", status: .working, elapsed: "12M",
            prompt: L("Add date range and status filters to the dashboard"),
            activity: Activity(verb: "Edit", target: "src/components/Dashboard.tsx"),
            context: 0.41, contextTokens: "410K/1M"),
        Session(
            id: "fw", name: "esp32-fw", branch: "fix/wifi-reconnect", status: .working, elapsed: "26M",
            prompt: L("Find out why Wi-Fi doesn't reconnect after dropping"),
            activity: Activity(verb: "Bash", target: "pio run -t upload"),
            context: 0.66, contextTokens: "660K/1M", effort: "xhigh"),
        Session(
            id: "docs", name: "docs-site", branch: "main", status: .done, elapsed: "1H",
            prompt: L("Document the filter API"),
            summary: L("Updated 6 pages and fixed 3 broken links"),
            context: 0.18, contextTokens: "180K/1M", model: "Sonnet 5.5", effort: "medium", unread: true),
        Session(
            id: "billing", name: "billing-worker", branch: "fix/retry", status: .stopped, elapsed: "2H",
            prompt: L("Retry failed payment callbacks automatically"),
            summary: L("Hit the rate limit; stopped"),
            context: 0.88, contextTokens: "880K/1M"),
    ].map { s in
        // Everything in the demo data is in auto mode (same as the screenshots from before step 5)
        var s = s
        s.permissionMode = "auto"
        return s
    }
}

/// UI state
final class AppModel: ObservableObject {
    /// demo: fake data (“Try the Demo First”, --demo, screenshots); empty: no host set up yet; real: connected to a real host
    enum Mode { case demo, empty, real }

    @Published private(set) var mode: Mode = .demo
    /// Pane layout (UI-PLAN-split.md, spec list item 1); the selection is the session in the focused pane.
    /// Every change tells the backend (which sessions to show, who takes over the size, FOCUS for the focused pane); saved 1 second after it settles
    @Published var layout = PaneLayout(session: MockData.sessions[0].id) {
        didSet { layoutDidChange(oldValue) }
    }
    /// Recently used sessions (⌃Tab goes in this order)
    var recent = RecentList()
    /// Candidate while ⌃ is held and Tab is pressed repeatedly: card and bridge follow it, only releasing ⌃ goes there (no switch or resize before)
    @Published var cyclePreview: String?

    /// The selected session = the session in the focused pane. Setting it goes through the common “go to a session” rule
    var selection: String {
        get { layout.focusedSession ?? "" }
        set { go(to: newValue) }
    }

    /// What cards and the bridge treat as selected: the candidate while ⌃Tab is held, otherwise the session in the focused pane
    var highlighted: String { cyclePreview ?? selection }

    /// nil until a host has been added (first launch)
    @Published var host: HostInfo? = MockData.host
    /// Reason for the host's connection state (why it disconnected, retry count)
    @Published var hostReason = ""
    @Published var filter: SessionFilter = .all
    @Published var hovered: String? = nil
    @Published var drafts: [String: String] = [:] {
        didSet { if storeEnabled, oldValue != drafts { scheduleStoreSave() } }
    }
    /// Keyboard passthrough is kept per pane; this reads and writes the focused pane's. Moving the focus leaves passthrough
    var passthrough: Bool {
        get { layout.focused.passthrough }
        set {
            layout.setPassthrough(newValue)
            if !newValue, slashOneShot { slashOneShot = false }
        }
    }
    @Published private(set) var sessions: [Session] = [] {
        didSet { updateBadge() }
    }
    /// Real mode: attached terminals (in creation order; views stack in that order, so identity is stable). Only what is in the split area draws
    @Published var boxes: [TerminalBox] = []
    /// Real mode: the quota reading (`claude -p /usage`); nil until it has been read
    @Published var quota: QuotaReading?
    /// Why the quota couldn't be read (not signed in, timed out…), shown in the dock's popover
    @Published var quotaNote: String?
    /// Real mode: when the connection dropped and when the next retry is (for the disconnect capsule)
    @Published var offlineSince: Date?
    @Published var retryAt: Date?
    /// Unsent text was found in the terminal's input box before sending: waiting for “Clear and Send / Append / Stash It / Cancel”
    @Published var draftPrompt: DraftPrompt?
    /// One-line note next to the composer (why a send failed or was held back)
    @Published var notes: [String: String] = [:]

    private var demo: DemoDriver?
    private(set) var backend: RealBackend?

    // Step 5 (HostSetup.swift, Settings.swift, DESIGN.md §21)
    /// A host-level problem (why it can't connect and what to do next). Shown in red only once, in the dock's host row (UI-PLAN-v5 G)
    @Published var hostProblem: HostProblem?
    /// What the host can do, checked after connecting: whether clipboard and file transfer work
    @Published var hostCaps = HostCaps()
    /// The host list from Settings; the connected one is `activeHostID`
    @Published var hosts: [HostConfig] = []
    @Published var activeHostID: String?
    /// Entered with “Try the Demo First” from the empty state: a card at the bottom of the sidebar says the data is fake, with buttons to leave or to add a host
    @Published var demoTour = false
    /// The “fix host” check shown in the main window (“Fix…” in the dock or on the disconnected page)
    @Published var fixSetup: HostSetupModel? {
        didSet { fixSetup?.onClose = { [weak self] in self?.fixSetup = nil } }
    }
    /// Explains the screen recording permission before the first screenshot (screenshot in Step4.swift)
    @Published var screenCaptureGuide: ScreenCaptureGuide?
    /// The Add Host form being filled in on the empty state (the terminal island is its stage, UI-PLAN-v5 A)
    @Published var emptySetup: HostSetupModel?

    // Step 3 (Step3.swift, DESIGN.md §19)
    /// The new session form (takes the focused pane)
    @Published var newSession: NewSessionForm?
    @Published var newSessionData = NewSessionData()
    /// The ⌘K list
    @Published var palette: PaletteState?
    /// The card being renamed
    @Published var renaming: RenameState?
    /// Stash tray (per session)
    @Published var tray: [String: [TrayItem]] = [:]
    /// Which history entry ↑ has stopped at (per session; nil when not browsing)
    @Published var historyIndex: [String: Int] = [:]
    /// Each terminal's last row with content and cursor row: in split view, whether and how far to move the screen up for the input bar (§19, item 7)
    @Published var contentRows: [String: ContentExtent] = [:]
    /// Esc was pressed once while it is working: the title bar says “Press Esc again to interrupt”
    @Published var escHint: [String: Date] = [:]
    /// One-shot keyboard passthrough, entered by typing `/` in an empty composer
    @Published var slashOneShot = false
    /// Sessions that were gone when the app reopened: pane → old address (if its directory and conversation ID were saved, it can “Resume”)
    @Published var goneSessions: [Int: String] = [:]
    var history: [String: [String]] = [:]

    // Step 4 (Step4.swift, DESIGN.md §20)
    /// All attachments (by ID): state, progress, thumbnail. The composer's attachment strip and the stash tray both read from here
    @Published var uploads: [UUID: Attachment] = [:]
    /// Attachments on each composer (by session address; the new session pane is `__new_session__`)
    @Published var attachments: [String: [UUID]] = [:]
    /// Files fetched from the host (newest first)
    @Published var fetched: [FetchedFile] = []
    /// Automatic clipboard sync between the two computers (a switch in Settings, off by default)
    @Published var clipAutoSync = UserDefaults.standard.bool(forKey: AppModel.clipAutoKey)
    let step4 = Step4Center()

    var store = SessionStore()
    var storeEnabled = false
    var storeWork: DispatchWorkItem?
    /// Drafts left out of the last save because they were too long (logged only when this changes)
    var storeSkipped: [String] = []
    var completeWork: DispatchWorkItem?
    var savesLayoutFlag: Bool { savesLayout }

    init() {
        MainActor.assumeIsolated {
            ComposerField.focusedAddress = { [weak self] in self?.layout.focusedSession }
        }
        setupStep4()
        let args = CommandLine.arguments
        // For development: --empty shows the first launch (no host, no sessions); --demo forces the demo data.
        // Screenshots (--snapshot) use the demo data by default; add --real to connect to the real host.
        if args.contains("--empty") {
            enterEmpty()
        } else if args.contains("--demo") || (ReviewMode.isOn && !args.contains("--real")) {
            sessions = Self.assignIdentity(MockData.sessions)
            mode = .demo
        } else if let (cfg, key) = DevArgs.hostConfig() {
            startReal(cfg, key: key, persist: false)
        } else if let cfg = HostStore.load(), let key = KeyStore.load(for: cfg) {
            startReal(cfg, key: key, persist: true)
        } else {
            enterEmpty()
        }
        reloadHosts()
        // For development: run the dev script without a host too (empty state, demo); step 5's Add Host, Settings and demo all happen there
        if mode != .real, let path = DevArgs.value("--dev-script") { DevScript.runUI(path: path, model: self) }
        if let i = args.firstIndex(of: "--select"), i + 1 < args.count {
            go(to: args[i + 1])
        }
        // For development: --draft "text" prefills the selected session's draft (to check the multi-line composer)
        if let i = args.firstIndex(of: "--draft"), i + 1 < args.count {
            drafts[selection] = args[i + 1].replacingOccurrences(of: "\\n", with: "\n")
        }
        // For development: --host-state connecting|offline|failed (changes the demo data only)
        if mode == .demo, let i = args.firstIndex(of: "--host-state"), i + 1 < args.count,
           let st = HostState(rawValue: args[i + 1]) {
            host?.state = st
        }
        if mode == .demo, !ReviewMode.isOn, !args.contains("--no-demo") {
            demo = DemoDriver(model: self)
        }
        if let path = DevArgs.value("--dump-terminal") { backend?.startDump(to: path) }
    }

    private func enterEmpty() {
        mode = .empty
        sessions = []
        host = nil
        hostProblem = nil
        hostCaps = HostCaps()
        demoTour = false
        demo = nil
    }

    private func startReal(_ cfg: HostConfig, key: Data, persist: Bool) {
        // Dev switch --dev-ephemeral: the host list is in memory only, and the layout and selection aren't saved either
        let persist = persist && !KeyStore.ephemeral
        mode = .real
        sessions = []
        // Saving the layout: always in the release build; in the dev build only with --dev-save-layout (own bundle ID and settings, never Islet.app's)
        savesLayout = persist || CommandLine.arguments.contains("--dev-save-layout")
        if CommandLine.arguments.contains("--dev-reset-layout") { UserDefaults.standard.removeObject(forKey: Self.layoutKey) }
        if savesLayout, let d = UserDefaults.standard.data(forKey: Self.layoutKey),
           let saved = try? JSONDecoder().decode(SavedLayout.self, from: d) {
            // On reopening, first lay out the panes as saved (name plus “Connecting”); once connected, reattach them one by one (UI-PLAN-split.md §10)
            restoredNames = saved.names
            needsReconcile = true
            lastSaved = d
            layout = saved.layout
            AppLog.write("按存的布局摆格：\(Self.describe(saved.layout)) 名字 \(saved.names)")
        } else {
            // Don't select a session automatically: attach resizes the terminal to islet's size, so only do it after the user clicks one
            let saved = persist ? UserDefaults.standard.string(forKey: HostStore.selectionKey) : nil
            layout = PaneLayout(session: (saved?.isEmpty ?? true) ? nil : saved)
        }
        recent = RecentList()
        loadStore()
        hostProblem = nil
        hostCaps = HostCaps()
        demoTour = false
        demo = nil
        activeHostID = cfg.id
        let b = RealBackend(config: cfg, key: key, persist: persist)
        b.model = self
        backend = b
        host = b.hostInfo
        b.start()
    }

    /// “Connect” after the Add Host check: private key (direct connection: token) to the Keychain, settings to the host list, then connect
    func connect(_ cfg: HostConfig, key: Data) {
        let st = KeyStore.save(key, for: cfg)
        let what = cfg.kind == .tailscale ? "令牌" : "私钥"  // l10n-ignore: log only
        AppLog.write("\(what)存入\(KeyStore.ephemeral ? "内存（--dev-ephemeral，不写钥匙串）" : "钥匙串")（\(KeyStore.serviceName(KeyStore.secret(for: cfg))) / \(cfg.keyAccount)）：OSStatus \(st)")
        HostStore.save(cfg)
        HostStore.activeID = cfg.id
        reloadHosts()
        disconnect()
        emptySetup = nil
        withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
            startReal(cfg, key: key, persist: true)
        }
    }

    /// A new form for adding, editing or fixing a host (keeps AppModel, needed when “Connect” is clicked)
    func makeSetup(_ mode: HostSetupModel.Mode, existing: HostConfig? = nil, kind: HostConfig.Kind? = nil) -> HostSetupModel {
        let s = HostSetupModel(mode: mode, existing: existing, kind: kind ?? existing?.kind ?? .ssh)
        s.model = self
        return s
    }

    /// Edit a host that isn't connected: saves its settings and key, doesn't change the connection
    func saveHost(_ cfg: HostConfig, key: Data) {
        let st = KeyStore.save(key, for: cfg)
        AppLog.write("改了主机 \(cfg.name)：\(cfg.kind == .tailscale ? "令牌" : "私钥")存入\(KeyStore.ephemeral ? "内存" : "钥匙串") OSStatus \(st)，不换连接")
        HostStore.save(cfg)
        reloadHosts()
    }

    /// Changes only the settings (name, hc path), not the key: if this is the connected host, reconnect once
    func updateHost(_ cfg: HostConfig) {
        HostStore.save(cfg)
        reloadHosts()
        if activeHostID == cfg.id, mode == .real, let key = KeyStore.load(for: cfg) {
            disconnect()
            startReal(cfg, key: key, persist: true)
        }
    }

    func reloadHosts() {
        hosts = HostStore.all()
        if mode == .real, activeHostID == nil { activeHostID = HostStore.activeID }
    }

    /// Connect to another host instead (one at a time, DESIGN.md §21)
    func switchHost(_ id: String) {
        guard let cfg = hosts.first(where: { $0.id == id }) else { return }
        guard let key = KeyStore.load(for: cfg) else {
            hostProblem = cfg.kind == .tailscale
                ? HostProblem(kind: .tokenRejected, step: .pair, title: T("No token for %@ in Keychain", cfg.name),
                              fix: T("In Settings → Hosts, click “Edit…” and pair again with the code printed by `%@` on that Mac", HostdInstall.pairCommand))
                : HostProblem(kind: .keyUnreadable, step: .signIn, title: T("No private key for %@ in Keychain", cfg.name),
                              fix: T("In Settings → Hosts, click “Edit…” and choose the private key again, or sign in once with a password"))
            return
        }
        HostStore.activeID = id
        disconnect()
        withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) { startReal(cfg, key: key, persist: true) }
    }

    /// Remove a host: its settings and its private key in the Keychain. If it is the connected one, disconnect and go back to the first-launch state
    func removeHost(_ id: String) {
        guard let cfg = hosts.first(where: { $0.id == id }) else { return }
        // Direct connection: also ask that Mac to revoke this computer's token (skipped if unreachable; `islet-hostd revoke` there deletes it too)
        if cfg.kind == .tailscale, let tok = KeyStore.load(for: cfg).map({ String(decoding: $0, as: UTF8.self) }) {
            let t = cfg.directTarget
            Task.detached {
                do {
                    try await DirectPair.unpair(t, token: tok)
                    AppLog.write("删主机：已请 \(t.display) 吊销这台电脑的令牌")
                } catch {
                    AppLog.write("删主机：没能请 \(t.display) 吊销令牌（\(error)），那边可以用 islet-hostd revoke 删")
                }
            }
        }
        KeyStore.deleteAll(for: cfg)
        HostStore.remove(id)
        AppLog.write("删了主机 \(cfg.name)（设置和\(KeyStore.ephemeral ? "内存" : "钥匙串")里的\(cfg.kind == .tailscale ? "令牌" : "私钥")）")
        if activeHostID == id {
            disconnect()
            activeHostID = nil
            withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) { enterEmpty() }
        }
        reloadHosts()
    }

    /// Close the current connection (settings stay)
    private func disconnect() {
        backend?.stop()
        backend = nil
        boxes = []
        quota = nil
        draftPrompt = nil
    }

    /// Left over from step 1: remove the current host, back to the first-launch state (the UI has “Fix…” and “Settings…” since the settings window)
    func resetHost() {
        if let id = activeHostID ?? backend?.config.id { removeHost(id) } else { disconnect(); enterEmpty() }
    }

    /// Real mode: the cards as the backend prepared them (by creation time, not reordered by status)
    func setRealSessions(_ list: [Session]) {
        // Step 4: once connected and the sessions are there, continue uploading the queued attachments
        if step4.uploading == nil, !step4.order.isEmpty { pumpUploads() }
        let next = Self.assignIdentity(list)
        guard next != sessions else { return }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { sessions = next }
    }

    /// Body colour: "the first one not in use" (by hash, 5 sessions clash with 91% probability). Sprout: by hash, but no repeated combination on screen
    static func assignIdentity(_ input: [Session]) -> [Session] {
        var used = Set<Int>()
        var combos = Set<String>()
        return input.map { s in
            var s = s
            let color = (0..<Theme.mascotPalette.count).first { !used.contains($0) } ?? (s.seed % Theme.mascotPalette.count)
            used.insert(color)
            s.colorIndex = color
            let all = Sprout.allCases
            var k = s.seed % all.count
            // Bounded: once a colour has all four sprouts on screen (possible from the 10th session on) an unbounded loop hangs
            var tries = 0
            while combos.contains("\(color)-\(k)"), tries < all.count { k = (k + 1) % all.count; tries += 1 }
            combos.insert("\(color)-\(k)")
            s.sprout = all[k]
            return s
        }
    }

    // Card order is fixed (new sessions go last), not by status: in real use the status changes several times a minute, and
    // reordering would move cards away under the mouse and break ⌘1–9. "Which one is urgent" is up to the amber light, off-screen glow and ⌘K.

    /// The common rule for “go to a session” (clicking a card, ⌘1–9, ⌃Tab, clicking a notification, the menu bar; UI-PLAN-split.md §4):
    /// in the split area: move the focus there; if not, it takes the focused pane and the old session returns to the sidebar (attached, not drawn)
    func go(to id: String) {
        guard !id.isEmpty else { return }
        cyclePreview = nil
        if newSession != nil { closeNewSession("去别的会话") }
        if let before = layout.focusedSession {
            if before == id { return }
            recent.touch(before)
        }
        cancelPending()
        layout.go(to: id)
        recent.touch(id)
        draftPrompt = nil
    }

    /// The session is gone on the host: the pane showing it becomes empty
    func sessionGone(_ id: String) {
        if var live = liveLayout { live.sessionGone(id); liveLayout = live }
        layout.sessionGone(id)
        recent.remove(id)
        if cyclePreview == id { cyclePreview = nil }
    }

    /// Cards you can see in the sidebar (⌘1–9 counts these): the ones matching the filter, plus the selected one
    var visibleCards: [Session] {
        sessions.filter { filter.matches($0) || $0.id == selection }
    }

    /// ⌘1–9 / the “Card N” menu items
    func goToCard(_ n: Int) {
        let cards = visibleCards
        guard n >= 1, n <= cards.count else { return }
        go(to: cards[n - 1].id)
    }

    /// The “Last Used Session” menu item (one-shot, same as pressing ⌃Tab once and letting go)
    func goToRecent() {
        if let c = recent.candidate(step: 1, alive: Set(sessions.map(\.id))) { go(to: c) }
    }

    /// Keyboard: ⌘1–9, ⌃Tab, ⌘⇧A during passthrough, the split view keys
    lazy var keyRouter = KeyRouter(model: self)

    // MARK: Split view (UI-PLAN-split.md, DESIGN.md §16 and §18)

    /// Layout while a divider is dragged, ⌃⌘arrows haven't settled or ⌘D has no session yet: frames follow it, terminal sizes still follow `layout`
    /// (clipped locally; rows and columns don't change, no RESIZE is sent). Once settled it replaces `layout` as a whole
    @Published private(set) var liveLayout: PaneLayout?
    /// The pane just split off with ⌘D, still without a session
    @Published private(set) var pendingPane: Int?
    /// Which item the keyboard is on in the session picker
    @Published var pickIndex = 0
    /// Size of the whole right side (the split area); with a single pane this includes the composer row at the bottom
    @Published var stageSize: CGSize = .zero {
        didSet { if oldValue != stageSize { stageSizeChanged() } }
    }
    /// Terminal cell size (pt), from the pixels libghostty reports; until then 7 × 14.5, derived from the 133x48 measured in the first half of step 2
    @Published private(set) var cellSize = CGSize(width: 7, height: 14.5)
    /// One-time messages in the title bar's feedback slot (NO ROOM…), by pane
    @Published var paneFeedback: [Int: String] = [:]
    /// Readout next to the divider while it is dragged
    @Published private(set) var dragLabel: DragLabel?
    /// Names of the panes' sessions at save time: after reopening, shown as “Connecting · name” until connected
    @Published private(set) var restoredNames: [String: String] = [:]
    /// The pane's old session can't be found on the host (after reopening the app)
    @Published var paneNotes: [Int: String] = [:]

    struct DragLabel: Equatable {
        let path: [Int]
        let text: String
        let tight: Bool
        let atMin: Bool
    }

    struct SavedLayout: Codable {
        var layout: PaneLayout
        var names: [String: String]
    }

    static let layoutKey = "islet.layout"
    private var savesLayout = false
    private var needsReconcile = false
    private var lastSaved: Data?
    private var saveWork: DispatchWorkItem?
    private var nudgeWork: DispatchWorkItem?
    private var lastAutoZoom = false
    private var drag: (path: [Int], start: Double, avail: CGFloat, axis: PaneLayout.Axis, leafA: Bool, leafB: Bool)?

    var displayLayout: PaneLayout { liveLayout ?? layout }
    var metrics: PaneLayout.Metrics { PaneLayout.Metrics(cell: cellSize, gap: Theme.gap) }
    var isSplit: Bool { !displayLayout.isSingle }

    /// The area for panes: with a single pane, without the composer row at the bottom; in split view that row is part of it (spec list item 3)
    func area(single: Bool) -> CGRect {
        CGRect(x: 0, y: 0, width: stageSize.width,
               height: max(0, stageSize.height - (single ? Theme.composerHeight + Theme.gap : 0)))
    }

    /// The window shrank (left full screen, changed display) and can't fit the layout: only the focused pane, until it's big enough again
    var autoZoom: Bool { !layout.isSingle && stageSize.width > 0 && !layout.fits(area(single: false).size, metrics) }
    var isZoomed: Bool { !layout.isSingle && (layout.zoomed || autoZoom) }

    /// Sessions on screen (when zoomed, only the focused pane's)
    var shownSessions: [String] { isZoomed ? [layout.focusedSession].compactMap { $0 } : layout.visibleSessions }

    /// Minimum window size = this tree computed with the minimum pane size (spec list item 4), not below the original 1040×640
    var minWindowSize: CGSize {
        let tree = layout.minSize(metrics)
        let single = layout.isSingle
        let w = Theme.gap * 2 + Theme.sidebarWidth + Theme.channel + tree.width
        let h = Theme.gap * 2 + tree.height + (single ? Theme.composerHeight + Theme.gap : 0)
        return CGSize(width: max(1040, w.rounded(.up)), height: max(640, h.rounded(.up)))
    }

    private func layoutDidChange(_ old: PaneLayout) {
        if mode == .real { backend?.layoutChanged() }
        if old.focus != layout.focus { pickIndex = 0 }
        scheduleSave()
    }

    private func stageSizeChanged() {
        let z = autoZoom
        if z != lastAutoZoom {
            lastAutoZoom = z
            AppLog.write(z ? "窗口放不下当前布局（\(Int(stageSize.width))x\(Int(stageSize.height))），只显示焦点格" : "窗口够大了，布局还原")
            if mode == .real { backend?.layoutChanged() }
        }
    }

    /// Converts the cell size libghostty reports (pixels) to points; updates only on a change (minimums and the narrow check follow the cell width)
    func noteCellSize(widthPx: Int, heightPx: Int, scale: CGFloat) {
        guard widthPx > 0, heightPx > 0, scale > 0 else { return }
        let c = CGSize(width: CGFloat(widthPx) / scale, height: CGFloat(heightPx) / scale)
        guard c != cellSize else { return }
        AppLog.write("终端一格 \(widthPx)x\(heightPx) 像素（缩放 \(scale)）= \(c.width)x\(c.height) pt")
        cellSize = c
    }

    private func mutate(_ f: (inout PaneLayout) -> Void) {
        var l = layout
        f(&l)
        if l != layout { layout = l }
    }

    /// Show a message in the title bar's feedback slot, gone after 2 seconds
    func flash(_ pane: Int, _ text: String, seconds: Double = 2) {
        paneFeedback[pane] = text
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            if self?.paneFeedback[pane] == text { self?.paneFeedback[pane] = nil }
        }
    }

    /// A split was refused: say what to do instead. If the other direction fits, name its shortcut; otherwise the window
    /// has to grow or (with several panes) one has to go. `axis` nil: both directions were tried. Longer than other messages, so 4 seconds
    private func refuseSplit(_ pane: Int, _ axis: PaneLayout.Axis?) {
        let text: String
        if let axis, layout.canSplit(pane, axis == .horizontal ? .vertical : .horizontal, in: area(single: false), metrics) {
            text = axis == .horizontal ? L("TOO NARROW · ⌘⇧D SPLITS BELOW") : L("TOO SHORT · ⌘D SPLITS RIGHT")
        } else {
            text = layout.isSingle ? L("NO ROOM · MAKE THE WINDOW BIGGER") : L("NO ROOM · CLOSE A PANE OR ENLARGE THE WINDOW")
        }
        flash(pane, text, seconds: 4)
    }

    /// ⌘D / ⌘⇧D: split the focused pane (new pane on the right / below); the new pane first lists the sessions not in the split area to choose from.
    /// Until one is picked, the pane that was split is only clipped locally and the host isn't told (no traffic at all if cancelled with Esc)
    func splitFocused(_ axis: PaneLayout.Axis) {
        guard pendingPane == nil else { return }
        let id = layout.focus
        guard layout.canSplit(id, axis, in: area(single: false), metrics) else {
            refuseSplit(id, axis)
            AppLog.write("分不下去：格 \(id) 对半分后低于 \(metrics.minCols)×\(metrics.minRows)")
            return
        }
        var live = layout
        guard let n = live.split(id, axis: axis, session: nil) else { return }
        paneFeedback[id] = nil    // “too narrow” from the other direction, answered now
        liveLayout = live
        pendingPane = n
        pickIndex = 0
        AppLog.write("分屏：格 \(id) 向\(axis == .horizontal ? "右" : "下")分出格 \(n)，等选会话（还没给主机发任何东西）")
    }

    /// The session picker: sessions not in the split area, most urgent first (needs you → working → done → stopped), then in card order
    var pickChoices: [Session] {
        let inSplit = Set(layout.visibleSessions)
        let rank: (SessionStatus) -> Int = { [.needsYou: 0, .working: 1, .done: 2, .stopped: 3][$0] ?? 4 }
        return sessions.enumerated()
            .filter { !inSplit.contains($0.element.id) }
            .sorted { (rank($0.element.status), $0.offset) < (rank($1.element.status), $1.offset) }
            .map(\.element)
    }

    /// Which pane has the session picker the keyboard controls: the one just split off with ⌘D, or the focused pane if it is empty
    var activePickerPane: Int? {
        if let p = pendingPane { return p }
        return !layout.isSingle && layout.focusedSession == nil ? layout.focus : nil
    }

    /// A session was picked in a new or empty pane
    func pick(_ id: String, into pane: Int) {
        if pendingPane == pane, var live = liveLayout {
            live.put(id, in: pane)
            liveLayout = nil
            pendingPane = nil
            recent.touch(id)
            layout = live
            AppLog.write("分屏：格 \(pane) 选了 \(id)，布局 \(Self.describe(layout))")
        } else {
            paneNotes[pane] = nil
            mutate {
                $0.put(id, in: pane)
                $0.setFocus(pane)
            }
            recent.touch(id)
            AppLog.write("空格 \(pane) 放进 \(id)")
        }
    }

    /// Esc: drop the pane split off with ⌘D that has no session yet
    func cancelPending() {
        guard pendingPane != nil else { return }
        AppLog.write("分屏取消：格 \(pendingPane!) 没选人，收回（没给主机发任何东西）")
        liveLayout = nil
        pendingPane = nil
    }

    /// ⌘W / × in the title bar: close a pane, the session keeps running. Does nothing for the last pane (⌘W then closes the window as usual)
    func closePane(_ id: Int? = nil) {
        let target = id ?? displayLayout.focus
        if target == pendingPane { return cancelPending() }
        guard !layout.isSingle else { return }
        cancelPending()
        mutate { $0.close(target) }
        AppLog.write("收起格 \(target)，布局 \(Self.describe(layout))")
    }

    /// ⌥⌘W: keep only the focused pane
    func keepOnlyFocused() {
        cancelPending()
        mutate { $0.keepOnly($0.focus) }
    }

    /// ⌘⌥Z, double-click on the title bar: zoom / restore
    func toggleZoom() {
        guard !layout.isSingle else { return }
        cancelPending()
        if autoZoom {
            flash(layout.focus, L("WINDOW TOO SMALL FOR ALL PANES"))
            return
        }
        mutate { $0.toggleZoom() }
        AppLog.write(layout.zoomed ? "放大格 \(layout.focus)" : "还原")
    }

    /// ⌃⌘=, double-click on a divider: even split
    func equalize() {
        guard !layout.isSingle else { return }
        cancelPending()
        mutate { $0.equalize() }
        AppLog.write("均分，布局 \(Self.describe(layout))")
    }

    /// ⌘⌥ arrow keys
    func moveFocus(_ d: PaneLayout.Direction) {
        guard pendingPane == nil, !layout.isSingle, let n = layout.neighbor(of: layout.focus, d) else { return }
        mutate { $0.setFocus(n) }
        AppLog.write("焦点往\(d.rawValue)移到格 \(n)（\(layout.focusedSession ?? "空")）")
    }

    /// ⌘] / ⌘[
    func cycleFocus(_ step: Int) {
        guard pendingPane == nil, !layout.isSingle else { return }
        mutate { $0.cycleFocus(step) }
        AppLog.write("焦点轮换到格 \(layout.focus)（\(layout.focusedSession ?? "空")）")
    }

    /// Click on a pane (title bar, terminal area): the focus moves there
    func focusPane(_ id: Int) {
        guard layout.focus != id, layout.panes[id] != nil else { return }
        if pendingPane != nil, id != pendingPane { cancelPending() }
        mutate { $0.setFocus(id) }
        AppLog.write("焦点移到格 \(id)（\(layout.focusedSession ?? "空")）")
    }

    /// Mouse down on a terminal (libghostty takes first responder itself; the model's focused pane follows)
    func focusSession(_ addr: String) {
        if let p = layout.pane(showing: addr) { focusPane(p) }
    }

    /// ⌃⌘ arrow keys: 2 columns or 1 row at a time; the host is told only after 300 ms without a key press
    func nudge(_ d: PaneLayout.Direction) {
        guard pendingPane == nil, !layout.isSingle, !isZoomed else { return }
        var live = liveLayout ?? layout
        let step = d.axis == .horizontal ? 2 * cellSize.width : cellSize.height
        guard live.nudge(d, step: step, in: area(single: false), metrics) else {
            flash(layout.focus, "MIN \(metrics.minCols)×\(metrics.minRows)")
            return
        }
        liveLayout = live
        nudgeWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, let l = self.liveLayout, self.pendingPane == nil else { return }
            self.liveLayout = nil
            self.layout = l
            AppLog.write("⌃⌘方向键停手 300 ms，定下来：\(Self.describe(l))")
        }
        nudgeWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: w)
    }

    // Dragging a divider in four steps (UI-PLAN-split.md §10): nothing goes to the host from mouse down; dragging changes frames; release settles it

    func dividerBegan(_ d: PaneLayout.Divider) {
        guard pendingPane == nil, let r = layout.ratio(at: d.path) else { return }
        let avail = (d.axis == .horizontal ? d.parent.width : d.parent.height) - Theme.gap
        let leafA = Self.isLeaf(layout.root, d.path + [0])
        let leafB = Self.isLeaf(layout.root, d.path + [1])
        drag = (d.path, r, avail, d.axis, leafA, leafB)
        AppLog.write(String(format: "拖分隔线 按下 %@ 比例 %.3f", "\(d.path)", r))
    }

    func dividerMoved(by delta: CGFloat) {
        guard let g = drag else { return }
        var first = g.start * g.avail + delta
        // Slight snapping: at the even split, and where a side is exactly 80 columns (only for a side that is a single pane)
        let snap: CGFloat = 6
        if abs(first - g.avail / 2) < snap { first = (g.avail / 2).rounded() }
        if g.axis == .horizontal {
            let w80 = metrics.paneSize(cols: metrics.comfyCols, rows: metrics.minRows).width
            if g.leafA, abs(first - w80) < snap { first = w80 }
            if g.leafB, abs((g.avail - first) - w80) < snap { first = g.avail - w80 }
        }
        let (r, clamped) = layout.clampRatio(first / g.avail, at: g.path, in: area(single: false), metrics)
        var live = layout
        live.setRatio(r, at: g.path)
        liveLayout = live
        dragLabel = makeDragLabel(live, path: g.path, clamped: clamped)
    }

    func dividerEnded() {
        guard drag != nil else { return }
        drag = nil
        let label = dragLabel?.text ?? ""
        dragLabel = nil
        guard let live = liveLayout else { return }
        liveLayout = nil
        layout = live
        AppLog.write("拖分隔线 松手：\(label)，布局 \(Self.describe(layout))")
    }

    /// Double-click on a divider: even split
    func dividerDoubleClicked() { equalize() }

    static func isLeaf(_ n: PaneLayout.Node, _ path: [Int]) -> Bool {
        var cur = n
        for i in path {
            guard case let .split(_, _, a, b) = cur else { return false }
            cur = i == 0 ? a : b
        }
        if case .leaf = cur { return true }
        return false
    }

    /// Readout next to the divider: columns (top/bottom: rows) of the narrowest adjacent pane on each side, “NARROW” when tight, MIN at the minimum
    private func makeDragLabel(_ l: PaneLayout, path: [Int], clamped: Bool) -> DragLabel? {
        let a = area(single: false)
        guard let d = l.dividers(in: a, gap: Theme.gap).first(where: { $0.path == path }) else { return nil }
        let f = l.frames(in: a, gap: Theme.gap, zoom: false)
        let m = metrics
        var sideA: [CGRect] = [], sideB: [CGRect] = []
        for r in f.values {
            if d.axis == .horizontal {
                guard min(r.maxY, d.rect.maxY) - max(r.minY, d.rect.minY) > 0 else { continue }
                if abs(r.maxX - d.rect.minX) < 1 { sideA.append(r) }
                if abs(r.minX - d.rect.maxX) < 1 { sideB.append(r) }
            } else {
                guard min(r.maxX, d.rect.maxX) - max(r.minX, d.rect.minX) > 0 else { continue }
                if abs(r.maxY - d.rect.minY) < 1 { sideA.append(r) }
                if abs(r.minY - d.rect.maxY) < 1 { sideB.append(r) }
            }
        }
        func value(_ rs: [CGRect]) -> Int {
            rs.map { d.axis == .horizontal ? m.grid(for: $0.size).cols : m.grid(for: $0.size).rows }.min() ?? 0
        }
        let tight = (sideA + sideB).contains { m.fit($0.size) == .tight }
        var text = "\(value(sideA)) | \(value(sideB))"
        if tight { text += L("  NARROW") }
        if clamped { text += "  MIN \(d.axis == .horizontal ? m.minCols : m.minRows)" }
        return DragLabel(path: path, text: text, tight: tight, atMin: clamped)
    }

    /// “Open on the Right / Open Below” in a card's context menu: splits the focused pane and puts the session there
    func openInSplit(_ id: String, axis: PaneLayout.Axis) {
        cancelPending()
        if let p = layout.pane(showing: id), !layout.isSingle { return focusPane(p) }
        let f = layout.focus
        guard layout.canSplit(f, axis, in: area(single: false), metrics) else {
            refuseSplit(f, axis)
            AppLog.write("卡片 \(id) 打不开：格 \(f) 往\(axis == .horizontal ? "右" : "下")对半分后低于 \(metrics.minCols)×\(metrics.minRows)")
            return
        }
        mutate { $0.split(f, axis: axis, session: id) }
        paneFeedback[f] = nil
        recent.touch(id)
        AppLog.write("卡片 \(id) 在\(axis == .horizontal ? "右边" : "下面")打开，布局 \(Self.describe(layout))")
    }

    /// ⌘-click on a card: not in the split area, add a pane (the app picks the direction that leaves more room); already there, close its pane
    func toggleInSplit(_ id: String) {
        cancelPending()
        if let p = layout.pane(showing: id), !layout.isSingle {
            closePane(p)
            return
        }
        guard layout.focusedSession != nil else { return go(to: id) }
        let f = layout.focus
        guard let axis = layout.roomierAxis(f, in: area(single: false), metrics) else {
            refuseSplit(f, nil)
            AppLog.write("⌘ 点卡片 \(id) 分不下去：格 \(f) 两个方向对半分都低于 \(metrics.minCols)×\(metrics.minRows)")
            return
        }
        mutate { $0.split(f, axis: axis, session: id) }
        paneFeedback[f] = nil
        recent.touch(id)
        AppLog.write("⌘ 点卡片 \(id)：格 \(f) 向\(axis == .horizontal ? "右" : "下")分，布局 \(Self.describe(layout))")
    }

    /// Position map on a card in the split area: the whole layout scaled down to 16×11, the card's own pane filled
    func splitMap(for id: String) -> SplitMap? {
        guard !layout.isSingle, let p = layout.pane(showing: id) else { return nil }
        let f = layout.frames(in: CGRect(x: 0, y: 0, width: 16, height: 11), gap: 1, zoom: false)
        let order = layout.order
        return SplitMap(rects: order.compactMap { f[$0] }, mine: order.firstIndex(of: p) ?? 0)
    }

    /// First connect after reopening: match up the panes' sessions. Address still there: keep; gone: try the saved name; neither: empty, with a note
    func reconcileRestoredLayout(live: [(String, String)], finished: Set<String> = []) {
        guard needsReconcile else { return }
        needsReconcile = false
        // Ended but still in hc's list (not archived) counts as there: that pane shows “Resume / Archive”
        let addrs = Set(live.map(\.0)).union(finished)
        var l = layout
        var notes: [Int: String] = [:]
        for id in l.order {
            guard let s = l.panes[id]?.session, !addrs.contains(s) else { continue }
            let name = restoredNames[s] ?? store.known[s]?.name
            if let name, let m = live.first(where: { $0.1 == name && l.pane(showing: $0.0) == nil }) {
                l.put(m.0, in: id)
                migrate(from: s, to: m.0)
                AppLog.write("重开：格 \(id) 原来的 \(s) 不在了，按名字 \(name) 对上 \(m.0)")
            } else {
                l.sessionGone(s)
                let k = store.known[s]
                if k != nil { goneSessions[id] = s }
                notes[id] = L("The earlier session %@ is no longer on the host", name ?? s) + (k?.sessionId != nil ? L(" (the conversation is still there; you can resume it)") : "")
                AppLog.write("重开：格 \(id) 原来的 \(s)（\(name ?? "?")）不在了，空出来\(k.map { "；存着它的目录 \($0.cwd) 和对话号 \($0.sessionId ?? "无")" } ?? "")")
            }
        }
        paneNotes.merge(notes) { $1 }
        if l != layout { layout = l }
        AppLog.write("重开后的布局：\(Self.describe(layout))")
        pruneStore(keep: addrs.union(goneSessions.values))
    }

    private func scheduleSave() {
        guard savesLayout, mode == .real else { return }
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.saveLayoutNow() }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: w)
    }

    /// Saves the splits and ratios, each pane's session, the focused pane and the zoom (spec: 1 second after each layout change settles)
    func saveLayoutNow() {
        guard savesLayout, mode == .real else { return }
        var names: [String: String] = [:]
        for s in layout.visibleSessions {
            if let x = sessions.first(where: { $0.id == s }) {
                names[s] = x.hcName.isEmpty ? x.name : x.hcName
            } else if let n = restoredNames[s] {
                names[s] = n
            }
        }
        guard let d = try? JSONEncoder().encode(SavedLayout(layout: layout, names: names)), d != lastSaved else { return }
        UserDefaults.standard.set(d, forKey: Self.layoutKey)
        lastSaved = d
        AppLog.write("布局存盘：\(Self.describe(layout))")
    }

    /// For the log: `[1:t13 |0.50 2:t14] 焦点 2` (`焦点` = focus)
    // l10n-ignore-begin: layout description; log only
    static func describe(_ l: PaneLayout) -> String {
        func node(_ n: PaneLayout.Node) -> String {
            switch n {
            case .leaf(let id): return "\(id):\(l.panes[id]?.session ?? "空")"
            case let .split(ax, r, a, b):
                return "[\(node(a)) \(ax == .horizontal ? "|" : "/")\(String(format: "%.2f", r)) \(node(b))]"
            }
        }
        return node(l.root) + " 焦点 \(l.focus)" + (l.zoomed ? " 放大" : "")
    }
    // l10n-ignore-end

    /// Dev script `quota-demo`: demo-mode usage rows for one of the dock's states (normal, ahead, critical, used up, stale)
    @Published var demoQuota: [QuotaWindow]? = nil

    /// The two rows in the quota dock. Fake data in demo mode; in real mode from `claude -p /usage` on the host
    var quotaWindows: [QuotaWindow] {
        guard mode == .real else { return demoQuota ?? [MockData.fiveHour, MockData.weekly] }
        guard let q = quota else { return [] }
        let now = Date()
        let ageMin = now.timeIntervalSince(q.fetchedAt) / 60
        let stale = ageMin > 10 || host?.state != .online
        let age = ageMin < 1 ? L("just now") : L("%@m ago", Int(ageMin))
        var out: [QuotaWindow] = []
        if let w = q.session {
            let left = w.resetsAt.map { max(1, $0.timeIntervalSince(now) / 60) }
            out.append(QuotaWindow(
                label: "5H", used: w.usedPercent / 100, elapsed: w.elapsedFraction(now: now) ?? 0, windowMinutes: w.windowMinutes,
                reset: left.map(formatMinutes) ?? "?", age: age, stale: stale,
                detail: L("%@ (host says: %@)", left.map { L("resets in %@", formatMinutes($0)) } ?? L("reset time unknown"), w.resetsText ?? "-")))
        }
        if let w = q.week {
            out.append(QuotaWindow(
                label: "7D", used: w.usedPercent / 100, elapsed: w.elapsedFraction(now: now) ?? 0, windowMinutes: w.windowMinutes,
                reset: w.resetsAt.map(Self.weekdayTime) ?? "?", age: age, stale: stale,
                detail: L("Resets %@ local time (host says: %@)", w.resetsAt.map(Self.weekdayTime) ?? "?", w.resetsText ?? "-")))
        }
        return out
    }

    /// One line in the dock's popover: how old the reading is, why it couldn't be read
    var quotaStatusLine: String {
        if let q = quota {
            let m = Int(Date().timeIntervalSince(q.fetchedAt) / 60)
            let others = q.windows.filter { !$0.isSession && !$0.isAllModelsWeek }
                .map { "\($0.title.replacingOccurrences(of: "Current week ", with: L("Current week "))) \(Int($0.usedPercent))%" }
            return L("Usage read %@ (every 5 minutes)", m < 1 ? L("just now") : L("%@ min ago", m))
                + (others.isEmpty ? "" : " · " + others.joined(separator: " · "))
                + (quotaNote.map { L(" · last failed: %@", $0) } ?? "")
        }
        return quotaNote.map { L("Can't read usage: %@", $0) } ?? L("Usage not read yet (read after connecting, every 5 minutes)")
    }

    /// Reset time of the 7-day window: “SUN 09:00” in the local time zone
    static func weekdayTime(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE HH:mm"
        return f.string(from: d).uppercased()
    }

    /// The Dock badge counts only the sessions that need you (UI-PLAN-v5 D)
    private func updateBadge() {
        guard !ReviewMode.isSnapshot else { return }
        let n = needsYouCount
        let label: String? = n > 0 && NotifyPrefs.badge ? "\(n)" : nil
        if NSApp?.dockTile.badgeLabel != label { NSApp?.dockTile.badgeLabel = label }
    }

    /// nil when there are no sessions (first launch); the UI then shows the empty state.
    /// Real mode only accepts the one the user clicked, never falls back to the first (that would attach someone else's session and resize it)
    var selected: Session? {
        if mode == .real { return sessions.first { $0.id == selection } }
        return sessions.first { $0.id == selection } ?? sessions.first
    }

    /// “Try the Demo First” in the empty state: loads the demo sessions (for people without a host yet and for App Review, UI-PLAN-v5 H1).
    /// Connects to no host: sessions, split view, approval bar and quota are fake, one status changes every 7 s; a card in the sidebar can exit or add a host
    func loadDemo() {
        withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
            mode = .demo
            sessions = Self.assignIdentity(MockData.sessions)
            layout = PaneLayout(session: sessions.first?.id)
            host = MockData.host
            demoTour = true
        }
        if demo == nil, !CommandLine.arguments.contains("--no-demo") { demo = DemoDriver(model: self) }
        AppLog.write("演示模式：从空状态进入")
    }

    /// Leave the demo and go back to the first-launch state (or connect to the saved host, if there is one)
    func exitDemo() {
        demo = nil
        drafts = [:]
        if let cfg = HostStore.load(), let key = KeyStore.load(for: cfg) {
            withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) { startReal(cfg, key: key, persist: true) }
        } else {
            layout = PaneLayout(session: nil)
            withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) { enterEmpty() }
        }
        AppLog.write("演示模式：退出")
    }

    /// “Add Host” in the demo: leave the demo and open the SSH form right away
    func exitDemoToAddHost() {
        exitDemo()
        if mode == .empty { emptySetup = makeSetup(.add) }
    }

    var needsYouCount: Int { sessions.filter { $0.status == .needsYou }.count }
    var anyAwake: Bool { sessions.contains { $0.status.isAwake } }

    func draft(for id: String) -> Binding<String> {
        Binding(
            get: { self.drafts[id] ?? "" },
            set: {
                self.drafts[id] = $0
                if self.notes[id] != nil { self.notes[id] = nil }
            })
    }

    /// Approve. Real mode presses the key for the option on screen; in demo mode it goes back to work and runs the command just approved
    func allow(_ id: String) {
        if mode == .real {
            backend?.allow(id)
            return
        }
        update(id) {
            guard let p = $0.permission else { return }
            $0.status = .working
            $0.activity = Activity(verb: p.tool, target: p.command)
            $0.permission = nil
        }
    }

    /// Deny. Real mode presses Esc; in demo mode Claude tries another way and thinks first
    func deny(_ id: String) {
        if mode == .real {
            backend?.keys(id, ["esc"])
            return
        }
        update(id) {
            $0.status = .working
            $0.activity = nil
            $0.permission = nil
        }
    }

    /// Interrupt (the send button turns into stop while it is working)
    func interrupt(_ id: String) {
        if mode == .real { backend?.keys(id, ["esc"]) }
    }

    /// Send the draft. Real mode uses terminal.send (checks status and unsent text first); in demo mode a DONE / STOPPED session wakes up
    func send(_ id: String) {
        // Step 4: attachments take another path (all uploaded: send with their paths after the text; not finished: into the stash)
        if mode == .real, !(attachments[id] ?? []).isEmpty {
            sendWithAttachments(id)
            return
        }
        guard !(drafts[id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if mode == .real {
            backend?.send(id, drafts[id] ?? "")
            return
        }
        drafts[id] = ""
        update(id) {
            if $0.status == .done || $0.status == .stopped {
                $0.status = .working
                $0.activity = nil
                $0.unread = false
                $0.elapsed = "0M"
            }
        }
    }

    func update(_ id: String, _ change: (inout Session) -> Void) {
        guard let i = sessions.firstIndex(where: { $0.id == id }) else { return }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
            change(&sessions[i])
        }
    }
}

/// Prototype demo: changes one session's status every few seconds, to look at the flip-board text, glow and islander moves. --no-demo turns it off.
final class DemoDriver {
    private weak var model: AppModel?
    private var timer: Timer?
    private var step = 0

    init(model: AppModel) {
        self.model = model
        timer = Timer.scheduledTimer(withTimeInterval: 7, repeats: true) { [weak self] _ in
            self?.advance()
        }
    }

    /// Leaving the demo sets demo to nil: stop the timer with it (or it would keep changing the emptied session list)
    deinit { timer?.invalidate() }

    private func advance() {
        guard let model, model.mode == .demo else { return }
        switch step % 4 {
        case 0:
            model.update("web") {
                $0.status = .done
                $0.unread = true
                $0.summary = L("Filter bar done; tests pass")
                $0.elapsed = "0M"
            }
        case 1:
            model.update("fw") { $0.activity = Activity(verb: "Read", target: "src/wifi/reconnect.c") }
        case 2:
            model.update("web") {
                $0.status = .needsYou
                $0.permission = PermissionRequest(
                    tool: "Bash", title: L("Bash wants to run a command"),
                    // A long command on purpose: the card can't show all of it, so the button becomes “View”
                    command: "git push --force-with-lease origin feat/dashboard-date-range-filter",
                    detail: L("Push the branch to the remote"))
            }
        default:
            model.update("web") {
                $0.status = .working
                $0.permission = nil
                $0.unread = false
                $0.activity = Activity(verb: "Edit", target: "src/components/Dashboard.tsx")
                $0.elapsed = "13M"
            }
            model.update("fw") { $0.activity = Activity(verb: "Bash", target: "pio run -t upload") }
        }
        step += 1
    }
}

/// One shared clock for every islander's blink (it used to drive the pixel sprites' two frames as well; the smooth
/// islander has no frame animation, so only `blinking` is published). Runs only while some session is awake and the
/// window is visible; idle, the main thread does nothing.
final class Ticker: ObservableObject {
    @Published private(set) var blinking: Set<String> = []

    private var timer: Timer?
    private var wantsRunning = false
    private var windowVisible = true
    private var nextBlink: [String: Date] = [:]
    private var occlusionObserver: NSObjectProtocol?

    init() {
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main
        ) { [weak self] note in
            // Only the main window (the one with a title bar), not popovers or tooltips
            guard let self, let w = note.object as? NSWindow, w.styleMask.contains(.titled) else { return }
            self.windowVisible = w.occlusionState.contains(.visible)
            self.reconcile()
        }
    }

    func setActive(_ active: Bool) {
        wantsRunning = active
        reconcile()
    }

    private func reconcile() {
        let shouldRun = wantsRunning && (windowVisible || Self.assumeVisible)
        if shouldRun, timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                self?.tick()
            }
        } else if !shouldRun, let t = timer {
            t.invalidate()
            timer = nil
        }
    }

    /// Each awake islander blinks every 6–9 seconds, eyes closed for 120 ms (on the shared clock, no timer of its own)
    func register(awake ids: [(String, Int)]) {
        let now = Date()
        for (id, seed) in ids where nextBlink[id] == nil {
            nextBlink[id] = now.addingTimeInterval(Double(6 + seed % 4))
        }
    }

    /// Dev `--dev-assume-visible`: run the clock even while macOS says the window is covered (test runs behind a locked screen)
    private static let assumeVisible = CommandLine.arguments.contains("--dev-assume-visible")

    /// Blinks so far (dev script `blink-dump`: shows Reduce Motion stops them)
    static var blinkCount = 0

    private func tick() {
        // Reduce Motion: no blinking at all (the islander checks it too, for a switch while a blink is showing)
        guard !Motion.reduced else { return }
        let now = Date()
        for (id, due) in nextBlink where due <= now {
            Self.blinkCount += 1
            blinking.insert(id)
            nextBlink[id] = now.addingTimeInterval(Double(6 + Int.random(in: 0...3)))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                self?.blinking.remove(id)
            }
        }
    }
}

/// Position map on a card: the whole layout scaled down to small 16×11 cells, the card's own pane filled (UI-PLAN-split.md §4)
struct SplitMap: Equatable {
    let rects: [CGRect]
    let mine: Int
}
