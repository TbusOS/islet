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

    /// 只有醒着的会话需要共享时钟（眨眼）
    var isAwake: Bool { self == .needsYou || self == .working }
}

/// 吉祥物正在用的工具（数据以后来自 hook）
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
    /// 等你回答、但不是权限请求（hc 报 blocked 没有 kind）：去终端里答
    var question: String? = nil
    /// 真实模式：模型、上下文这些读数是多久以前读到的；过期（断线或超过 1 分钟没读到）时标题条变暗
    var statsAt: Date? = nil
    var statsStale = false
    /// 真实模式：工作目录、hc 的名字（改名只改显示的 `name`）、进入当前状态的时刻（⌘K 排序）、程序已经退出
    var cwd = ""
    var hcName = ""
    var sinceMs: UInt64 = 0
    var ended = false
    /// Claude Code 现在的权限模式（manual、acceptEdits、auto、plan、bypassPermissions）：
    /// 先看屏幕上输入框下面那一行，没读到屏幕时用启动时的模式；都不知道是 nil，输入框右边就不显示模式（DESIGN.md 22.6）
    var permissionMode: String? = nil

    // 由 AppModel 分配
    var colorIndex: Int = 0
    var sprout: Sprout = .pair

    var tool: ToolKind { ToolKind(activity?.verb) }
    var mascotColor: Color { Theme.mascotPalette[colorIndex % Theme.mascotPalette.count] }

    /// 稳定哈希（Swift 的 hashValue 每次启动都不同）
    var seed: Int {
        id.unicodeScalars.reduce(5381) { ($0 &* 33) &+ Int($1.value) } & 0x7FFF_FFFF
    }
}

struct QuotaWindow {
    let label: String
    let used: Double          // 0...1
    let elapsed: Double       // 窗口已过去的时间比例
    let windowMinutes: Double
    let reset: String         // Formatted reset time (uppercase readout)
    /// 真实模式：读数过期时写「N 分钟前」并变暗（DESIGN.md 11.3 第 3 条）
    var age: String? = nil
    var stale = false
    /// 弹层里的完整说明（原话的重置时间、本机时间）
    var detail: String? = nil

    /// 按当前速度会在重置前用完时，返回大约还剩多少分钟
    var minutesUntilExhausted: Double? {
        guard used >= 0.5, elapsed > 0, used < 1 else { return nil }
        let rate = used / (elapsed * windowMinutes)
        let left = (1 - used) / rate
        let untilReset = (1 - elapsed) * windowMinutes
        return left < untilReset ? left : nil
    }
}

/// 连接方式：用户按主机选（照 Paseo）。App 不内置 Tailscale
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
        // 演示数据里都是 auto 模式（和第 5 步前的截图一样）
        var s = s
        s.permissionMode = "auto"
        return s
    }
}

/// 界面状态
final class AppModel: ObservableObject {
    /// demo：假数据（「先看演示」、--demo、截图）；empty：还没设主机；real：连着真主机
    enum Mode { case demo, empty, real }

    @Published private(set) var mode: Mode = .demo
    /// 格的布局（UI-PLAN-split.md 规格清单第 1 条）；选中 = 焦点格里的会话。
    /// 一变就通知后端（哪些会话要显示、谁接管尺寸、给焦点格发 FOCUS），并在定下来 1 秒后存盘
    @Published var layout = PaneLayout(session: MockData.sessions[0].id) {
        didSet { layoutDidChange(oldValue) }
    }
    /// 最近用过的会话（⌃Tab 按这个顺序走）
    var recent = RecentList()
    /// 按住 ⌃ 连按 Tab 时的候选：卡片和桥跟着它走，松开 ⌃ 才真的去（中途不换终端、不改尺寸）
    @Published var cyclePreview: String?

    /// 选中的会话 = 焦点格里的会话。赋值走「去某个会话」的统一规则
    var selection: String {
        get { layout.focusedSession ?? "" }
        set { go(to: newValue) }
    }

    /// 卡片和桥认的「选中」：⌃Tab 按住时是候选，平时是焦点格里的会话
    var highlighted: String { cyclePreview ?? selection }

    /// 还没添加主机时为 nil（第一次打开）
    @Published var host: HostInfo? = MockData.host
    /// 主机连接状态的原因（断线原因、重试次数）
    @Published var hostReason = ""
    @Published var filter: SessionFilter = .all
    @Published var hovered: String? = nil
    @Published var drafts: [String: String] = [:] {
        didSet { if storeEnabled, oldValue != drafts { scheduleStoreSave() } }
    }
    /// 键盘直通按格记：这里读写的是焦点格的；换焦点就退出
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
    /// 真实模式：挂着的终端（按创建顺序，视图按这个顺序叠放，身份稳定）。只有分屏区里的那个在画
    @Published var boxes: [TerminalBox] = []
    /// 真实模式：额度读数（`claude -p /usage`），没读到时 nil
    @Published var quota: QuotaReading?
    /// 额度读不到的原因（没登录、超时……），坞的弹层里显示
    @Published var quotaNote: String?
    /// 真实模式：断线的时刻和下次重试的时刻（断线胶囊用）
    @Published var offlineSince: Date?
    @Published var retryAt: Date?
    /// 发送前发现终端输入框里有半句草稿：等用户选「清掉 / 接在后面 / 取消」
    @Published var draftPrompt: DraftPrompt?
    /// 输入框旁边的一句提示（发送失败、被拦下的原因）
    @Published var notes: [String: String] = [:]

    private var demo: DemoDriver?
    private(set) var backend: RealBackend?

    // 第 5 步（HostSetup.swift、Settings.swift、DESIGN.md 第 21 节）
    /// 主机级的问题（连不上的原因和下一步）。只在坞的主机行报一次红（UI-PLAN-v5 G）
    @Published var hostProblem: HostProblem?
    /// 连上后查到的主机能力：剪贴板、传文件能不能用
    @Published var hostCaps = HostCaps()
    /// 设置里的主机表；现在连的是 `activeHostID`
    @Published var hosts: [HostConfig] = []
    @Published var activeHostID: String?
    /// 从空状态点「先看演示」进来的：顶上一条「演示：数据是假的」，能退出、能直接去添加主机
    @Published var demoTour = false
    /// 主窗口里弹的「修复主机」检查（坞或断线页点「修复…」）
    @Published var fixSetup: HostSetupModel? {
        didSet { fixSetup?.onClose = { [weak self] in self?.fixSetup = nil } }
    }
    /// 第一次截图前的录屏权限说明（Step4.swift 的 screenshot）
    @Published var screenCaptureGuide: ScreenCaptureGuide?
    /// 空状态里正在填的添加主机表单（终端岛当舞台，UI-PLAN-v5 A）
    @Published var emptySetup: HostSetupModel?

    // 第 3 步（Step3.swift、DESIGN.md 第 19 节）
    /// 新建会话的表单（占焦点格）
    @Published var newSession: NewSessionForm?
    @Published var newSessionData = NewSessionData()
    /// ⌘K 列表
    @Published var palette: PaletteState?
    /// 卡片上正在改名的那个
    @Published var renaming: RenameState?
    /// 暂存托盘（按会话）
    @Published var tray: [String: [TrayItem]] = [:]
    /// ↑ 翻历史时停在第几条（按会话；没在翻为 nil）
    @Published var historyIndex: [String: Int] = [:]
    /// 每个终端画面上内容到第几行、光标在第几行：分屏时输入条要不要把画面上移、移多少（第 19 节第 7 条）
    @Published var contentRows: [String: ContentExtent] = [:]
    /// 在干活时按了一下 Esc：标题条提示「再按一次 Esc 中断」
    @Published var escHint: [String: Date] = [:]
    /// 空输入框打 `/` 进的一次性键盘直通
    @Published var slashOneShot = false
    /// 重开后格里原来的会话没了：格 → 原来的地址（存着它的目录和对话号时能「接着聊」）
    @Published var goneSessions: [Int: String] = [:]
    var history: [String: [String]] = [:]

    // 第 4 步（Step4.swift、DESIGN.md 第 20 节）
    /// 所有附件（按 id）：状态、进度、缩略图。输入框上的附件条和暂存托盘都从这里读
    @Published var uploads: [UUID: Attachment] = [:]
    /// 每个输入框上挂着的附件（按会话地址；新建界面那一格是 `__new_session__`）
    @Published var attachments: [String: [UUID]] = [:]
    /// 从主机取回的文件（新的在前）
    @Published var fetched: [FetchedFile] = []
    /// 两台电脑的剪贴板自动同步（设置里的开关，默认关）
    @Published var clipAutoSync = UserDefaults.standard.bool(forKey: AppModel.clipAutoKey)
    let step4 = Step4Center()

    var store = SessionStore()
    var storeEnabled = false
    var storeWork: DispatchWorkItem?
    /// 上次存盘时因为太长没存的草稿（只在变化时写日志）
    var storeSkipped: [String] = []
    var completeWork: DispatchWorkItem?
    var savesLayoutFlag: Bool { savesLayout }

    init() {
        MainActor.assumeIsolated {
            ComposerField.focusedAddress = { [weak self] in self?.layout.focusedSession }
        }
        setupStep4()
        let args = CommandLine.arguments
        // 开发用：--empty 看第一次打开（没有主机、没有会话）的样子；--demo 强制看演示数据。
        // 截图（--snapshot）默认看演示数据，加 --real 才连真主机。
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
        // 开发用：没连主机（空状态、演示）时也跑开发脚本（第 5 步的添加主机、设置、演示都在这时候）
        if mode != .real, let path = DevArgs.value("--dev-script") { DevScript.runUI(path: path, model: self) }
        if let i = args.firstIndex(of: "--select"), i + 1 < args.count {
            go(to: args[i + 1])
        }
        // 开发用：--draft "文字" 给选中的会话预填草稿（检查多行输入框）
        if let i = args.firstIndex(of: "--draft"), i + 1 < args.count {
            drafts[selection] = args[i + 1].replacingOccurrences(of: "\\n", with: "\n")
        }
        // 开发用：--host-state connecting|offline|failed（只改演示数据）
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
        // 开发开关 --dev-ephemeral：主机表在内存里，布局、选中也不存
        let persist = persist && !KeyStore.ephemeral
        mode = .real
        sessions = []
        // 布局存盘：正式版一直存；开发版加 --dev-save-layout 才存（开发版的包名不同，存在自己的设置里，碰不到 Islet.app 的）
        savesLayout = persist || CommandLine.arguments.contains("--dev-save-layout")
        if CommandLine.arguments.contains("--dev-reset-layout") { UserDefaults.standard.removeObject(forKey: Self.layoutKey) }
        if savesLayout, let d = UserDefaults.standard.data(forKey: Self.layoutKey),
           let saved = try? JSONDecoder().decode(SavedLayout.self, from: d) {
            // 重开时先按存的形状摆出格（名字加「连接中」），连上后逐格挂回（UI-PLAN-split.md 第 10 节）
            restoredNames = saved.names
            needsReconcile = true
            lastSaved = d
            layout = saved.layout
            AppLog.write("按存的布局摆格：\(Self.describe(saved.layout)) 名字 \(saved.names)")
        } else {
            // 不自动选会话：attach 会把终端改成 islet 的尺寸，只在用户点了以后才做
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

    /// 添加主机检查过了点「连接」：私钥（直连是令牌）存钥匙串，设置存进主机表，然后连这台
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

    /// 新的添加、修改、修复表单（记着 AppModel，点「连接」时用）
    func makeSetup(_ mode: HostSetupModel.Mode, existing: HostConfig? = nil, kind: HostConfig.Kind? = nil) -> HostSetupModel {
        let s = HostSetupModel(mode: mode, existing: existing, kind: kind ?? existing?.kind ?? .ssh)
        s.model = self
        return s
    }

    /// 修改一台没连着的主机：只存设置和钥匙，不换连接
    func saveHost(_ cfg: HostConfig, key: Data) {
        let st = KeyStore.save(key, for: cfg)
        AppLog.write("改了主机 \(cfg.name)：\(cfg.kind == .tailscale ? "令牌" : "私钥")存入\(KeyStore.ephemeral ? "内存" : "钥匙串") OSStatus \(st)，不换连接")
        HostStore.save(cfg)
        reloadHosts()
    }

    /// 只改设置（名字、hc 路径），不换钥匙：现在连着的就是这台时重连一次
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

    /// 改连另一台（一次只连一台，DESIGN.md 21 节）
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

    /// 删掉一台：设置和钥匙串里的私钥都删。删的是现在连着的那台，就断开、回到第一次打开的样子
    func removeHost(_ id: String) {
        guard let cfg = hosts.first(where: { $0.id == id }) else { return }
        // 直连的主机：顺手请那台 Mac 吊销这台电脑的令牌（连不上就算了；那边 `islet-hostd revoke` 也能删）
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

    /// 断开现在的连接（不删设置）
    private func disconnect() {
        backend?.stop()
        backend = nil
        boxes = []
        quota = nil
        draftPrompt = nil
    }

    /// 第 1 步留下的入口：删掉现在这台、回到第一次打开的样子（设置窗口有了以后，界面上改成「修复…」「设置…」）
    func resetHost() {
        if let id = activeHostID ?? backend?.config.id { removeHost(id) } else { disconnect(); enterEmpty() }
    }

    /// 真实模式：后端整理好的卡片（顺序按创建时间，不按状态重排）
    func setRealSessions(_ list: [Session]) {
        // 第 4 步：连上、会话出现后，排着队的附件接着传
        if step4.uploading == nil, !step4.order.isEmpty { pumpUploads() }
        let next = Self.assignIdentity(list)
        guard next != sessions else { return }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { sessions = next }
    }

    /// 体色按"取第一个没人用的"分配（哈希取色 5 个会话撞色概率 91%）；芽型按哈希，且保证同屏组合不重复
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

    // 卡片顺序固定（新会话排末尾），不按状态重排：真实使用中状态一分钟变几次，
    // 重排会让卡片在鼠标下移走，⌘1–9 也对不上。「哪个急」交给琥珀光、屏幕外光和 ⌘K。

    /// 「去某个会话」的统一规则（点卡片、⌘1–9、⌃Tab、点通知、菜单栏都走这里，UI-PLAN-split.md 第 4 节）：
    /// 已在分屏区就把焦点移过去；不在就换进焦点格，原来那个会话退回侧栏继续跑（终端照挂，只停渲染）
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

    /// 会话在主机上没了：哪格显示它就空出来
    func sessionGone(_ id: String) {
        if var live = liveLayout { live.sessionGone(id); liveLayout = live }
        layout.sessionGone(id)
        recent.remove(id)
        if cyclePreview == id { cyclePreview = nil }
    }

    /// 侧栏里看得见的卡（⌘1–9 数的就是这些）：当前筛选的，加上选中的那张
    var visibleCards: [Session] {
        sessions.filter { filter.matches($0) || $0.id == selection }
    }

    /// ⌘1–9 / 菜单「第 N 张卡」
    func goToCard(_ n: Int) {
        let cards = visibleCards
        guard n >= 1, n <= cards.count else { return }
        go(to: cards[n - 1].id)
    }

    /// 菜单「最近用过的会话」（一次性，等于按一下 ⌃Tab 就松开）
    func goToRecent() {
        if let c = recent.candidate(step: 1, alive: Set(sessions.map(\.id))) { go(to: c) }
    }

    /// 键盘：⌘1–9、⌃Tab、直通时的 ⌘⇧A、分屏的键
    lazy var keyRouter = KeyRouter(model: self)

    // MARK: 分屏（UI-PLAN-split.md、DESIGN.md 第 16、18 节）

    /// 分隔线拖动中、⌃⌘方向键停手前、⌘D 还没选人时的布局：格的外框按它画，终端视图的大小还按 `layout` 算
    /// （本机裁切，不改行列数、不发 RESIZE）。定下来时整个换进 `layout`
    @Published private(set) var liveLayout: PaneLayout?
    /// ⌘D 新分出来、还没选会话的那一格
    @Published private(set) var pendingPane: Int?
    /// 选人列表里键盘停在第几项
    @Published var pickIndex = 0
    /// 右边整块（分屏区）的大小；单屏时含底部输入框那一行
    @Published var stageSize: CGSize = .zero {
        didSet { if oldValue != stageSize { stageSizeChanged() } }
    }
    /// 终端一格多宽多高（pt），按 libghostty 报的像素换算；没报之前用第 2 步前半实测的 133x48 推出来的 7 × 14.5
    @Published private(set) var cellSize = CGSize(width: 7, height: 14.5)
    /// 标题条反馈位的一次性提示（NO ROOM…），按格
    @Published var paneFeedback: [Int: String] = [:]
    /// 拖分隔线时旁边的读数
    @Published private(set) var dragLabel: DragLabel?
    /// 存盘时格里会话的名字：重开后连上之前写「连接中 · 名字」
    @Published private(set) var restoredNames: [String: String] = [:]
    /// 格里原来的会话在主机上找不到了（重开 App 后）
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

    /// 格占的区域：单屏时去掉底部输入框那一行，分屏时那一行并进分屏区（规格清单第 3 条）
    func area(single: Bool) -> CGRect {
        CGRect(x: 0, y: 0, width: stageSize.width,
               height: max(0, stageSize.height - (single ? Theme.composerHeight + Theme.gap : 0)))
    }

    /// 窗口被动变小（退出全屏、换显示器）放不下当前布局：只显示焦点格，等窗口够大后用户还原
    var autoZoom: Bool { !layout.isSingle && stageSize.width > 0 && !layout.fits(area(single: false).size, metrics) }
    var isZoomed: Bool { !layout.isSingle && (layout.zoomed || autoZoom) }

    /// 显示着的会话（放大时只有焦点格的）
    var shownSessions: [String] { isZoomed ? [layout.focusedSession].compactMap { $0 } : layout.visibleSessions }

    /// 窗口最小尺寸 = 当前这棵树按下限算出的大小（规格清单第 4 条），不小于原来的 1040×640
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

    /// libghostty 报的一格大小（像素）换成点；变了才更新（下限、偏挤的判断跟着字宽走）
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

    /// 标题条反馈位闪一句，2 秒后消失
    func flash(_ pane: Int, _ text: String) {
        paneFeedback[pane] = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            if self?.paneFeedback[pane] == text { self?.paneFeedback[pane] = nil }
        }
    }

    /// ⌘D / ⌘⇧D：焦点格分出一格（新格在右边 / 下面），新格先列出不在分屏区的会话让你选。
    /// 选好之前被分的那一格只在本机裁切，不通知 mini（Esc 取消时零流量）
    func splitFocused(_ axis: PaneLayout.Axis) {
        guard pendingPane == nil else { return }
        let id = layout.focus
        guard layout.canSplit(id, axis, in: area(single: false), metrics) else {
            flash(id, "NO ROOM · MIN \(metrics.minCols)×\(metrics.minRows)")
            AppLog.write("分不下去：格 \(id) 对半分后低于 \(metrics.minCols)×\(metrics.minRows)")
            return
        }
        var live = layout
        guard let n = live.split(id, axis: axis, session: nil) else { return }
        liveLayout = live
        pendingPane = n
        pickIndex = 0
        AppLog.write("分屏：格 \(id) 向\(axis == .horizontal ? "右" : "下")分出格 \(n)，等选会话（还没给主机发任何东西）")
    }

    /// 选人列表：不在分屏区的会话，按急缓排（等你 → 在干活 → 做完 → 停了），同一档按卡片顺序
    var pickChoices: [Session] {
        let inSplit = Set(layout.visibleSessions)
        let rank: (SessionStatus) -> Int = { [.needsYou: 0, .working: 1, .done: 2, .stopped: 3][$0] ?? 4 }
        return sessions.enumerated()
            .filter { !inSplit.contains($0.element.id) }
            .sorted { (rank($0.element.status), $0.offset) < (rank($1.element.status), $1.offset) }
            .map(\.element)
    }

    /// 键盘能操作的选人列表在哪一格：⌘D 刚分出来的，或焦点格是空的
    var activePickerPane: Int? {
        if let p = pendingPane { return p }
        return !layout.isSingle && layout.focusedSession == nil ? layout.focus : nil
    }

    /// 新格或空格里选了一个会话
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

    /// Esc：⌘D 分出来还没选人的那一格不要了
    func cancelPending() {
        guard pendingPane != nil else { return }
        AppLog.write("分屏取消：格 \(pendingPane!) 没选人，收回（没给主机发任何东西）")
        liveLayout = nil
        pendingPane = nil
    }

    /// ⌘W / 标题条的 ×：收起一格，会话照常跑。只剩一格时不管（⌘W 照旧收起窗口）
    func closePane(_ id: Int? = nil) {
        let target = id ?? displayLayout.focus
        if target == pendingPane { return cancelPending() }
        guard !layout.isSingle else { return }
        cancelPending()
        mutate { $0.close(target) }
        AppLog.write("收起格 \(target)，布局 \(Self.describe(layout))")
    }

    /// ⌥⌘W：只留焦点格
    func keepOnlyFocused() {
        cancelPending()
        mutate { $0.keepOnly($0.focus) }
    }

    /// ⌘⌥Z、双击标题条：放大 / 还原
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

    /// ⌃⌘=、双击分隔线：均分
    func equalize() {
        guard !layout.isSingle else { return }
        cancelPending()
        mutate { $0.equalize() }
        AppLog.write("均分，布局 \(Self.describe(layout))")
    }

    /// ⌘⌥方向键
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

    /// 点格（标题条、终端区）：焦点移过去
    func focusPane(_ id: Int) {
        guard layout.focus != id, layout.panes[id] != nil else { return }
        if pendingPane != nil, id != pendingPane { cancelPending() }
        mutate { $0.setFocus(id) }
        AppLog.write("焦点移到格 \(id)（\(layout.focusedSession ?? "空")）")
    }

    /// 在终端上按下鼠标（libghostty 自己抢了第一响应者，模型的焦点格跟上）
    func focusSession(_ addr: String) {
        if let p = layout.pane(showing: addr) { focusPane(p) }
    }

    /// ⌃⌘方向键：每次 2 列或 1 行，停手 300 ms 后才通知 mini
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

    // 拖分隔线的四步（UI-PLAN-split.md 第 10 节）：按下起不给 mini 发任何东西；拖动时只改外框；松手才定下来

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
        // 轻微吸附：均分处，和每边正好 80 列处（只对直接是一格的那一边）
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

    /// 双击分隔线：均分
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

    /// 分隔线旁的读数：两边挨着分隔线的格里最窄的那格有几列（上下分时几行），偏挤加「偏窄」，到下限写 MIN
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

    /// 卡片右键「在右边打开 / 在下面打开」：焦点格分出一格放它
    func openInSplit(_ id: String, axis: PaneLayout.Axis) {
        cancelPending()
        if let p = layout.pane(showing: id), !layout.isSingle { return focusPane(p) }
        let f = layout.focus
        guard layout.canSplit(f, axis, in: area(single: false), metrics) else {
            flash(f, "NO ROOM · MIN \(metrics.minCols)×\(metrics.minRows)")
            AppLog.write("卡片 \(id) 打不开：格 \(f) 往\(axis == .horizontal ? "右" : "下")对半分后低于 \(metrics.minCols)×\(metrics.minRows)")
            return
        }
        mutate { $0.split(f, axis: axis, session: id) }
        recent.touch(id)
        AppLog.write("卡片 \(id) 在\(axis == .horizontal ? "右边" : "下面")打开，布局 \(Self.describe(layout))")
    }

    /// ⌘ 点卡片：不在分屏区就加一格（方向由 App 选分完更宽裕的），已在分屏区就收起那一格
    func toggleInSplit(_ id: String) {
        cancelPending()
        if let p = layout.pane(showing: id), !layout.isSingle {
            closePane(p)
            return
        }
        guard layout.focusedSession != nil else { return go(to: id) }
        let f = layout.focus
        guard let axis = layout.roomierAxis(f, in: area(single: false), metrics) else {
            flash(f, "NO ROOM · MIN \(metrics.minCols)×\(metrics.minRows)")
            AppLog.write("⌘ 点卡片 \(id) 分不下去：格 \(f) 两个方向对半分都低于 \(metrics.minCols)×\(metrics.minRows)")
            return
        }
        mutate { $0.split(f, axis: axis, session: id) }
        recent.touch(id)
        AppLog.write("⌘ 点卡片 \(id)：格 \(f) 向\(axis == .horizontal ? "右" : "下")分，布局 \(Self.describe(layout))")
    }

    /// 卡片上的位置图：它在分屏区里时，整张布局缩成 16×11，自己那格填实
    func splitMap(for id: String) -> SplitMap? {
        guard !layout.isSingle, let p = layout.pane(showing: id) else { return nil }
        let f = layout.frames(in: CGRect(x: 0, y: 0, width: 16, height: 11), gap: 1, zoom: false)
        let order = layout.order
        return SplitMap(rects: order.compactMap { f[$0] }, mine: order.firstIndex(of: p) ?? 0)
    }

    /// 重开 App：第一次连上时把格里的会话对上。地址还在就不动；地址没了按存的名字找；都找不到那一格空出来，写一句
    func reconcileRestoredLayout(live: [(String, String)], finished: Set<String> = []) {
        guard needsReconcile else { return }
        needsReconcile = false
        // 结束了但还在 hc 列表里的（没归档）也算在：那一格显示「接着聊 / 归档」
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

    /// 存：分法和比例、每格的会话、焦点格、是否放大（规格：每次布局定下来后 1 秒存）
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

    /// 日志用：`[1:t13 | 2:t14] 焦点 2`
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

    /// 额度坞的两行。演示模式是假数据；真实模式来自主机上的 `claude -p /usage`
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

    /// 坞弹层里的一句：读数多久以前、读不到的原因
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

    /// 7 天窗口的重置时间：本机时区的「SUN 09:00」
    static func weekdayTime(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE HH:mm"
        return f.string(from: d).uppercased()
    }

    /// Dock 角标只数「等你」的会话（UI-PLAN-v5 D）
    private func updateBadge() {
        guard !ReviewMode.isSnapshot else { return }
        let n = needsYouCount
        let label: String? = n > 0 && NotifyPrefs.badge ? "\(n)" : nil
        if NSApp?.dockTile.badgeLabel != label { NSApp?.dockTile.badgeLabel = label }
    }

    /// 没有会话时为 nil（第一次打开），界面走空状态。
    /// 真实模式只认用户点过的那个，不退回第一个（退回会 attach 别人的会话、改它的尺寸）
    var selected: Session? {
        if mode == .real { return sessions.first { $0.id == selection } }
        return sessions.first { $0.id == selection } ?? sessions.first
    }

    /// 空状态里的「先看演示」：装入演示会话（给还没主机的人和审核员看，UI-PLAN-v5 H1）。
    /// 不连任何主机：多会话、分屏、批准条、额度都是假数据，状态每 7 秒变一次；顶上一条说明能随时退出、去添加主机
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

    /// 退出演示，回到第一次打开的样子（有存着的主机就连它）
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

    /// 演示里点「添加主机」：退出演示，直接打开 SSH 表单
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

    /// 批准。真实模式按屏幕上的选项按键；演示模式：批准后它接着干活，执行的就是刚批准的那条命令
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

    /// 拒绝。真实模式按 Esc；演示模式：拒绝后 Claude 换个办法，先想一想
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

    /// 中断（发送钮在工作中变成停止）
    func interrupt(_ id: String) {
        if mode == .real { backend?.keys(id, ["esc"]) }
    }

    /// 发出草稿。真实模式走 terminal.send（先查状态和草稿）；演示模式：DONE / STOPPED 的会话被叫醒
    func send(_ id: String) {
        // 第 4 步：带附件的走另一条路（都传好了把路径接在正文后面发，没传完进暂存）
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

/// 原型演示：每隔几秒改变一个会话的状态，用来看翻牌、底光、吉祥物动作。--no-demo 关闭。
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

    /// 退出演示时 demo 置空：计时器跟着停（不然它还在改空了的会话表）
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
                    // 故意用长命令：卡片上看不全，按钮会变成「查看」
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
            // 只看主窗口（带标题栏的），弹层、提示窗不算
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
        let shouldRun = wantsRunning && windowVisible
        if shouldRun, timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                self?.tick()
            }
        } else if !shouldRun, let t = timer {
            t.invalidate()
            timer = nil
        }
    }

    /// 每只醒着的吉祥物隔 6–9 秒眨一次眼，闭眼 120ms（挂在共享时钟上，不另开定时器）
    func register(awake ids: [(String, Int)]) {
        let now = Date()
        for (id, seed) in ids where nextBlink[id] == nil {
            nextBlink[id] = now.addingTimeInterval(Double(6 + seed % 4))
        }
    }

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

/// 卡片上的位置图：整张布局缩成 16×11 的小格子，自己那格填实（UI-PLAN-split.md 第 4 节）
struct SplitMap: Equatable {
    let rects: [CGRect]
    let mine: Int
}
