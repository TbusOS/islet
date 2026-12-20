import AppKit
import Foundation
import GhosttyTerminal
import IsletKit
import Security

// MARK: - 日志、钥匙串、主机设置

/// App 日志：落在 Library/Logs/islet/islet.log（开沙盒时是容器里的 Library）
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

/// 连接用的秘密存在钥匙串里 App 自己的条目（通用密码，账户 = 主机的 keyAccount）。两种：
/// SSH 的私钥字节、Tailscale 直连的长期令牌（第 5 步后一半）。
/// 服务名按包名分：正式版还是第 1 步的 `local.islet.prototype.ssh-key`（用户已经存着的条目照样读得到），令牌是 `….direct-token`；
/// 开发版、沙盒测试副本用各自的服务名（`<包名>.ssh-key`、`<包名>.direct-token`），测试时存、删钥匙都碰不到正式版的条目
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

    /// SSH 私钥那一类的服务名（沙盒自检核对它）
    static let service: String = serviceName(.sshKey)

    /// 这台主机该用哪一类
    static func secret(for c: HostConfig) -> Secret { c.kind == .tailscale ? .directToken : .sshKey }

    /// 开发用 `--dev-ephemeral`：私钥、令牌只放在内存里，不写钥匙串（测「连接」「删除」时不留下钥匙串条目、不复制私钥）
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

    /// 按主机的方式读、存、删
    static func load(for c: HostConfig) -> Data? { load(account: c.keyAccount, kind: secret(for: c)) }
    @discardableResult
    static func save(_ data: Data, for c: HostConfig) -> OSStatus { save(data, account: c.keyAccount, kind: secret(for: c)) }
    /// 删主机时两类都删（改过方式的主机两类都可能有）
    static func deleteAll(for c: HostConfig) {
        delete(account: c.keyAccount, kind: .sshKey)
        delete(account: c.keyAccount, kind: .directToken)
    }
}

/// 主机设置存 UserDefaults；私钥不在这里（钥匙串）。
/// 第 5 步起是一张表（`islet.hosts`）加「现在连的是哪台」（`islet.activeHost`）。
/// 第 1 步存的单台（`islet.host`）第一次读时搬进表里；老的那一项不删，回到旧版本照样能用
enum HostStore {
    static let legacyKey = "islet.host"
    static let listKey = "islet.hosts"
    static let activeKey = "islet.activeHost"
    static let selectionKey = "islet.selection"

    /// 开发用 `--dev-ephemeral`：主机表只放在内存里（`--dev-seed-legacy 文件` 先放一份第 1 步格式的老存档，测搬家）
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
        // 第 1 步的那台：钥匙串账户是主机名（keyAccount 解出来就是它），id 是 legacy-主机名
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

    /// 现在要连的那台
    static func load() -> HostConfig? {
        let list = all()
        return list.first { $0.id == activeID } ?? list.first
    }

    /// 加一台或改一台（按 id）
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

/// 开发用（不开沙盒的版本才读得到 ~/.ssh）：
/// `--dev-host H --dev-user U --dev-key 路径 [--dev-port P] [--dev-fp 指纹] [--dev-hc 路径]`
/// 直接进真实模式，不写 UserDefaults 和钥匙串。
enum DevArgs {
    static func value(_ flag: String) -> String? {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: flag), i + 1 < a.count else { return nil }
        return a[i + 1]
    }

    /// `用户@地址[:端口]`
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
        // --dev-jump 用户@地址[:端口] [--dev-jump-fp 指纹]：经跳板机连
        if let j = value("--dev-jump"), let t = parseTarget(j) {
            cfg.jump = JumpHost(ssh: t, fingerprint: value("--dev-jump-fp"))
        }
        return (cfg, key)
    }
}

// MARK: - 一个会话的终端

/// 一个会话的终端：libghostty 的宿主喂数据会话 + 屏幕模型（看草稿用）+ 当前的 attach + 它自己的终端视图。
/// 第 2 步起每个点开过的会话各有一个，切换会话不重新 attach、不重拉第一帧。
/// 终端视图由盒子自己持有（不是 SwiftUI 建的）：挪到另一格、分屏、关窗再开都只挪位置，不重建视图、不重新 attach（DESIGN.md 第 18 节）。
/// 不在分屏区的停渲染（`setSurfaceVisible(false)`），字节流照收，喂进解析器（视图还在，不走 1 MiB 的缓存）。
/// 尺寸：只有显示着的才发 RESIZE，而且同一轮布局变化只发最后一次（`flushResize`）；藏起来的视图不改尺寸、不发，
/// 等再显示时补一帧（接管尺寸）。
final class TerminalBox: @unchecked Sendable, Identifiable {
    let address: String
    var id: String { address }
    private let lock = NSLock()
    private var _attachment: HCAttachment?
    private var _size: (cols: Int, rows: Int)?
    /// 最后一次告诉远端的尺寸（attach 带的或 RESIZE 发的）
    private var _sentSize: (cols: Int, rows: Int)?
    /// 刚进分屏区：下一次 flush 不管尺寸变没变都发一帧，接管尺寸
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
    /// 主线程：视图报出尺寸（列、行、一格宽高的像素）、attach 结束
    var onSize: ((Int, Int, Int, Int) -> Void)?
    var onEnded: ((String) -> Void)?
    /// 主线程：画面上内容到第几行变了（分屏时输入条按它决定上移多少）、第一次收到字节（量新建会话的耗时）
    var onContentRows: ((ContentExtent) -> Void)?
    var onFirstOutput: (() -> Void)?
    /// 主线程：屏幕上读到的权限模式变了（输入框下面那一行，DESIGN.md 22.6）
    var onMode: ((ClaudeScreen.ModeReading) -> Void)?
    /// 只在 screenQ 上碰
    private var lastExtent: ContentExtent?
    private var lastMode: ClaudeScreen.ModeReading?
    private var modeScheduled = false
    /// 主线程上才碰
    private var flushPending = false
    private var flushReasons: [String] = []

    let session: InMemoryTerminalSession
    /// 这个会话的终端视图（只在主线程用）。第一次显示时建，之后一直留着，跟着盒子走
    private(set) var termView: IsletTerminalView?
    /// 屏幕的缩放（像素换点）。只在主线程调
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
        v.controller = GhosttyLook.controller
        v.configuration = TerminalSurfaceOptions(backend: .inMemory(session))
        v.onKey = { [weak self] in self?.markKey() }
        // 第 4 步：OSC 52、⌘ 点路径、读选区都经它自己（RealTerminal.swift）。要在 surface 建出来之前设好
        v.delegate = v
        termView = v
        // 每个盒子只建一次：挪格子、分屏、换焦点都不该再出现这一行（DESIGN.md 第 18 节的验证就数它）
        AppLog.write("建终端视图 \(address)")
        return v
    }

    var size: (cols: Int, rows: Int)? { lock.withLock { _size } }
    /// 一格字的像素宽高（libghostty 报的）
    var cellPixels: (w: Int, h: Int) { lock.withLock { _cellPx } }
    var attachment: HCAttachment? { lock.withLock { _attachment.flatMap { $0.isEnded ? nil : $0 } } }
    var trackedDraft: Int { lock.withLock { _tracker.count } }
    var isVisible: Bool { lock.withLock { _visible } }
    var bytesReceived: Int { lock.withLock { _bytes } }
    var resizesSent: Int { lock.withLock { _resizes } }

    func setPassthrough(_ on: Bool) { lock.withLock { _passthrough = on } }
    /// 视图收到真的按键（键盘直通时）：之后 0.5 秒内从终端出来的字节算人敲的
    func markKey() { lock.withLock { _lastKey = Date() } }

    /// 进出分屏区。进来时补一帧 RESIZE 接管尺寸（hc：可写的 viewer 改尺寸就成为管尺寸的那个，`viewers.rs` touch）
    func setVisible(_ v: Bool) {
        let entered = lock.withLock { () -> Bool in
            let c = _visible != v
            _visible = v
            if c && v { _takeover = true }
            return c && v
        }
        if entered { scheduleFlush("进分屏区") }
    }

    /// 等这一轮布局（SwiftUI 更新、视图改尺寸）都落定再发，同一轮只发一次最新的尺寸（UI-PLAN-split.md 第 10 节「每个会话只发最新的」）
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

    /// 从 libghostty 出来、要发给远端的字节（后台线程，规则 6）
    private func fromTerminal(_ data: Data) {
        let (att, passthrough, human) = lock.withLock { () -> (HCAttachment?, Bool, Bool) in
            (_attachment, _passthrough, _passthrough && Date().timeIntervalSince(_lastKey) < 0.5)
        }
        guard let att, !att.isEnded else { return }
        // 鼠标上报和焦点进出：只在键盘直通时转发（Claude Code 开了鼠标跟踪，光标划过终端就会出字节）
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

    /// 人在 islet 里做的输入（清掉草稿、接在后面、开发脚本里的打字）
    func sendHuman(_ data: Data) {
        guard let att = attachment else { return }
        lock.withLock { _tracker.consume(data) }
        att.send(data, automatic: false)
    }

    /// 视图的网格变了（后台线程）。藏起来的不发：发了就会把远端改成 islet 的尺寸、抢走别处正在用的那个窗口（am.resumed-passive）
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
        // attach 时用的尺寸可能已经过时（attach 往返期间视图改了）；藏起来的不发
        if visible { scheduleFlush("attach 后核对尺寸") }
    }

    /// 焦点格：发一帧 FOCUS（hc：成为管尺寸的那个；程序开了焦点上报时替它发 ESC[I，`viewers.rs` viewer_focus）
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
        // 第一帧是整屏重画（hc 以 CAN + 软复位 + 清屏开头）：用 receiveReplay，不对里面的查询再回一遍（规则 4）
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
            // 模式那一行：一阵输出停下来 0.3 秒后读一次（Claude 干活时每秒重画好多次，不用每帧都读）
            if !self.modeScheduled {
                self.modeScheduled = true
                self.screenQ.asyncAfter(deadline: .now() + 0.3) {
                    self.modeScheduled = false
                    // 屏幕上没有输入框（对话框、权限请求）时读不到，保留上次的
                    guard let m = ClaudeScreen.permissionMode(self.screen), m != self.lastMode else { return }
                    self.lastMode = m
                    DispatchQueue.main.async { self.onMode?(m) }
                }
            }
        }
    }

    /// 屏幕上输入框里的草稿（暗色的占位提示和建议不算）
    func screenDraft() -> String? { screenQ.sync { ClaudeScreen.inputDraft(screen) } }
    /// 第 4 步开发用：这段字在画面上的第几行、第几格（合成 ⌘ 点路径）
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

/// 弱引用（建会话对象时还没有 self）
final class WeakRef<T: AnyObject>: @unchecked Sendable {
    weak var value: T?
}

// MARK: - 真实模式：把 HostLink 接到界面

struct DraftPrompt: Equatable {
    let address: String
    let text: String
    let existing: String
}

/// 只在主线程用。HostLink 的回调都派到主队列（规则 6）。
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
    /// 开发用 `--dev-reconnect-fault noanswer|fp|key|hc`：连上过一次以后，之后的重连都按这种错失败
    /// （测「主机睡着了」这类只在连上过以后才有的说法；配合 drop 动作断一次）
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
    /// 点开过的会话的终端（地址 → 终端）；boxOrder 是创建顺序，boxRecent 最近看过的在前
    private(set) var boxes: [String: TerminalBox] = [:]
    private var boxOrder: [String] = []
    private var boxRecent: [String] = []
    /// 藏着（不在分屏区）的盒子最多留几个。分屏区里显示着的不算在内、一个都不放（DESIGN.md 第 18 节）
    static let maxHiddenBoxes = 8
    private var attaching = Set<String>()
    private var lastFocused: String?
    private var pendingAttach: [String: DispatchWorkItem] = [:]
    private var clock: Timer?
    private var devDone = false
    /// 开发保护：只 attach 名字以这个开头的会话（测试时不碰别人的会话）
    private let attachAllow = DevArgs.value("--dev-attach-allow")

    // 读数（第 2 步）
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
    /// 每个会话这一轮开始干活的时刻（hc 的 status_ms），「做完」时算这一轮多长
    private var workingSince: [String: UInt64] = [:]

    // 第 3 步
    /// 「允许」按过的（地址 → 那时的 status_ms）：同一个对话框只发一次键（新建流程替你答信任框 + 批准条，DESIGN.md 18.10 第 2 条）
    private var allowSent: [String: UInt64] = [:]
    /// 新建时选了「替你回答信任」的会话：建好后 60 秒内碰到信任框就答一次
    private var autoTrust: [String: Date] = [:]
    /// 新建会话的计时（地址 → 按 ⌘N、按 ↩ 的时刻），日志里写每一段多久
    private var createTiming: [String: (key: Date, submit: Date)] = [:]
    /// 归档：在跑的先结束，等 finished 再 rm
    private var pendingArchive = Set<String>()
    /// 读数助手读到的 Claude 对话号（`/clear` 后会变，以它为准；会话结束后还留着，「接着聊」用）
    private var sidSeen: [String: String] = [:]
    /// 屏幕上读到的权限模式（地址 → 最后一次读到的）。输入框右边的模式标签以它为准（DESIGN.md 22.6）
    private var screenMode: [String: ClaudeScreen.ModeReading] = [:]
    /// 这次运行里 islet 自己建的会话：读到屏幕之前，启动时给的模式就是它现在的模式
    private var createdHere: Set<String> = []

    private(set) var state: HostState = .connecting
    private(set) var stateReason = ""
    private(set) var latencyMs = 0
    /// 这次启动里连上过：之后「没有回应」多半是那台 Mac 睡着了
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

    /// 焦点格里那个会话的终端
    var focusedBox: TerminalBox? { model.flatMap { boxes[$0.selection] } }

    /// 报错文案里用的地址：直连是 islet-hostd 的地址和端口
    private var shownTarget: SSHTarget { config.kind == .tailscale ? config.directTarget.asSSHTarget : config.ssh }

    func start() {
        // SSH 是私钥字节；Tailscale 直连是长期令牌（第 5 步后一半）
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
        // 开发用：--dev-backoff 秒数，断线后固定等这么久再重连（截断线胶囊、测断线超过 60 秒的提醒）
        if let b = DevArgs.value("--dev-backoff").flatMap(Double.init) { link?.backoff = [b] }
        link?.start()
        // 开发用：--dev-drop-after 秒数，到时假装连接断了（走和存活检测判死一样的重连路径）
        if let s = DevArgs.value("--dev-drop-after").flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self] in
                AppLog.write("开发脚本：模拟断线")
                self?.link?.simulateLoss("开发脚本模拟断线")
            }
        }
        // 开发用：--dev-allow-after 秒数，到时对选中的会话点「允许」（和锁定行的按钮同一条路径）
        if let s = DevArgs.value("--dev-allow-after").flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self] in
                guard let m = self?.model else { return }
                AppLog.write("开发脚本：点允许 \(m.selection)")
                m.allow(m.selection)
            }
        }
        // 开发用：--dev-deny-after / --dev-interrupt-after 秒数：点「拒绝」/ 输入框的「停止」（都按 esc）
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
        // 开发用：--dev-script 文件，从启动开始计时（见 DevScript）
        if let path = DevArgs.value("--dev-script") { DevScript.run(path: path, model: model, backend: self) }
        clock = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.publish() }
        statsTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.pollStats() }
        // 开发用：--dev-usage-once 连上后只读一次额度，不开 5 分钟的定时器（E13 第 4 次只许跑一次）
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

    // MARK: 连接状态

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
            // 读数通道跟着连接一起没了；读数留着，标成过期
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

    /// 连接层报的错 → 坞和断线胶囊上的一句话加下一步（UI-PLAN-v5 G）
    private func connectionError(_ e: Error) {
        let p = HostProblem.from(e, step: .reach, name: config.name, target: shownTarget, jump: config.kind == .ssh ? config.jump?.ssh : nil,
                                 wasOnline: wasOnline, method: config.kind)
        model?.hostProblem = p
        AppLog.write("连接问题：\(p.kind.rawValue) \(p.title)｜\(p.detail)")
    }

    /// 连上后查一次主机能力：hello 里的版本和功能、系统、有没有人登录图形界面、上传文件放在哪（DESIGN.md 21 节）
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
        // 重开 App 后按存的布局摆好了格：第一次连上时把格里的会话对上（地址变了按名字找，找不到就空出来）
        model?.reconcileRestoredLayout(live: terminals.values.filter(\.isLive).map { ($0.address, $0.name ?? "") },
                                       finished: Set(terminals.values.filter { !$0.isLive }.map(\.address)))
        if let devName = DevArgs.value("--dev-select"), !devDone,
           let t = snap.terminals.first(where: { $0.name == devName && $0.isLive }) {
            model?.go(to: t.address)
        }
        // 重连：每个挂着的终端换一条新的 attach（显示着的接管尺寸，藏着的被动加入）
        for (addr, b) in boxes {
            if terminals[addr]?.isLive == true {
                attachIfReady(b)
            } else if terminals[addr] == nil {
                drop(addr)
            }
        }
        layoutChanged()
        startStats()
        // 断线时暂存的：2 分钟内连上、会话状态没变就补发（UI-PLAN-v5 E 第 5 条）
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
                    // 留着终端盒子（最后一帧还在），那一格给「接着聊 / 归档」；attach 自己会结束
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

    /// 去抖之后的状态（null 短暂出现不会到这里）
    private func settled(_ addr: String, _ phase: SessionPhase) {
        let prev = phases[addr]
        phases[addr] = phase
        let ms = terminals[addr]?.statusMs
        if let tm = createTiming[addr] {
            AppLog.write(String(format: "新建会话计时：%@ 第一次报状态 %@，离 ↩ %.0f ms，离 ⌘N %.0f ms", addr, phase.tag,
                                Date().timeIntervalSince(tm.submit) * 1000, Date().timeIntervalSince(tm.key) * 1000))
            if case .idle = phase { createTiming[addr] = nil }
        }
        // 新建流程替你回答信任框：只在建好后 60 秒内、只答一次，和批准条共用「允许」的去重
        var autoAnswered = false
        if case .needsApproval(let msg) = phase, msg.lowercased().contains("trust"), let t = autoTrust[addr] {
            autoTrust[addr] = nil
            if Date().timeIntervalSince(t) < 60 {
                AppLog.write("信任框：\(addr) 新建时选了替你回答，按「允许」（原话：\(msg)）")
                allow(addr, auto: true)
                autoAnswered = true
            }
        }
        // 第一次空闲：新会话的第一句（暂存「还没开好」）发出去
        if case .idle = phase, model?.tray[addr]?.contains(where: { $0.reason == .notReady }) == true {
            model?.trayAutoSend(addr, when: [.notReady], statusMs: ms)
        }
        if case .working = phase {
            if case .working = prev {} else { workingSince[addr] = ms }
            unread.remove(addr)
        }
        if !phase.isBlocked { notifier.withdraw(addr) }
        // 第 4 步第 5 条：替你答掉的信任框不提醒（第 3 步这里会弹「等你」横幅、出声、Dock 跳，logs/step3/A-app.log 第 50–51 行）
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

    /// 通知正文：权限请求写工具和命令（hc 的原话），提问写问题，出错写原因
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

    // MARK: 卡片

    private func publish() {
        guard let model else { return }
        let list = order.compactMap { addr -> Session? in
            guard let t = terminals[addr] else { return nil }
            return session(t)
        }
        model.setRealSessions(list)
    }

    /// 读数多久以前：最近一次成功读到的时刻；断线或超过 60 秒没读到就算过期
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
                // hc 的 working 不带原话：用对话记录里最近一个工具调用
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
        // 权限模式：屏幕上读到的为准；屏幕上那一行认不出就不显示。还没读到屏幕时，只有这次运行里 islet 自己建的
        // 会话用启动时的模式（刚启动，没人改过）；别的会话启动后可能被人按 shift+tab 改过，不猜，先不显示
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
        // hc 的 msg 形如 `approve Bash: touch ok.txt`、`trust this folder`
        var body = msg
        if body.hasPrefix("approve ") { body = String(body.dropFirst(8)) }
        if let r = body.range(of: ": ") {
            let tool = String(body[..<r.lowerBound])
            return PermissionRequest(tool: tool, title: L("%@ wants to run", tool), command: String(body[r.upperBound...]), detail: msg)
        }
        return PermissionRequest(tool: "Claude", title: L("Claude is asking"), command: body, detail: msg)
    }

    static func promptLine(_ t: HCTerminal) -> String {
        // Claude Code 把终端标题设成「✳ 任务名」；没有就显示目录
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

    // MARK: 读数：模型、上下文、最近一行（主机上的读数助手）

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

    /// 状态或轮次变了：稍后读一次（几条事件挤在一起时只读一次）
    private func statsSoon(_ delay: Double) {
        guard statsSoon == nil else { return }
        let w = DispatchWorkItem { [weak self] in
            self?.statsSoon = nil
            self?.pollStats()
        }
        statsSoon = w
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
    }

    /// 每 5 秒一次：助手只回变了的会话，没变时一次往返约 60 字节（logs/step2/stats-*.log）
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

    /// 额度：经读数助手跑 `claude -p /usage`（E13：不花额度），每 5 分钟一次。
    /// 开发时 `--dev-no-usage` 不跑；`--dev-quota-file 路径` 用文件里的几行当成读到的（不连主机，测界面用）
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

    // MARK: 格和终端

    /// 布局变了（换了会话、分了屏、换了焦点格）：分屏区里的会话要有终端；显示的接管尺寸，藏起来的停渲染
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
            // 换了焦点格：给它发一帧 FOCUS（UI-PLAN-split.md 第 10 节）
            if f != lastFocused, visible.count > 1, let b = boxes[f], b.attachment != nil {
                b.sendFocus()
            }
            lastFocused = f
        }
        for addr in visible where !boxRecent.contains(addr) { boxRecent.append(addr) }
        // 藏着的最多留 8 个：最久没看的先放掉；分屏区里显示着的一个都不放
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
            // 视图刚出现时尺寸会连着变几次（实测先报 46x19 再报 81x38），等它停 0.3 秒再 attach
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

    /// 视图报出尺寸、并且连着主机时才 attach：attach 带的尺寸会被 hc 拿去改终端大小。
    /// 显示着的用普通 attach（接管尺寸）；藏着的（重连时）用 resumed，别处有人在用就不改它的尺寸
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
                    // 分屏时焦点格是刚 attach 上的：换焦点那一刻它还没连上，FOCUS 补在这里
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

    // MARK: 发送、批准

    /// 输入框回车。返回 false 表示没发（输入框里的字留着）
    @discardableResult
    func send(_ addr: String, _ text: String) -> Bool {
        if terminals[addr]?.isLive == false {
            model?.notes[addr] = L("The session has ended; “Resume” it first")
            return false
        }
        guard let c = client else {
            // 断线：放进暂存托盘，2 分钟内连上、状态没变就自动补发（UI-PLAN-v5 E 第 4、5 条）
            model?.stash(addr, text, reason: .offline, autoFor: 120)
            model?.notes[addr] = L("Not connected to the host: stashed, and sent once connected")
            return false
        }
        if phases[addr]?.isBlocked == true {
            model?.stash(addr, text, reason: .approval)
            model?.notes[addr] = L("It's waiting for your answer: stashed, and sent after you answer")
            return false
        }
        // 规则 2：终端输入框里有半句草稿时先拦下来（hc 会等 60 秒再把这句接在草稿后面）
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
            // ctrl+u 清掉输入行；hc 看到人按了清除键，就只等 200 ms（不等 60 秒）
            b.sendHuman(Data([0x15]))
            deliver(c, p.address, p.text)
        case .append:
            // 接在后面：粘贴到 TUI 的输入行里再回车，和草稿一起提交
            b.sendHuman(Data("\u{1b}[200~\(p.text)\u{1b}[201~".utf8))
            if model?.drafts[p.address] == p.text { model?.drafts[p.address] = "" }
            model?.recordHistory(p.address, p.text)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { b.sendHuman(Data([0x0D])) }
        case .cancel, .stash:
            break
        }
    }

    /// 「允许」：先看屏幕上的选项，按到「Yes」那一项再回车。
    /// 信任目录的框默认选的是「No, exit」，直接回车 Claude 会退出（e2e 第一次运行实测）
    func allow(_ addr: String, auto: Bool = false) {
        guard let c = client else { return }
        guard terminals[addr]?.isLive == true, phases[addr]?.isBlocked == true else {
            AppLog.write("允许 \(addr)：它现在没在等批准，不发键")
            return
        }
        // 同一个对话框（同一个 status_ms）只按一次：新建流程替你答了信任框，再点批准条就不再发键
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

    // MARK: 第 3 步：新建会话、改名、结束、归档、接着聊、暂存补发

    func statusMs(_ addr: String) -> UInt64? { terminals[addr]?.statusMs }

    /// mini 上的 claude：添加主机时「Claude」那一步找到的；老设置里没有时按 hc 旁边猜（第 3 步的做法）
    private var claudePath: String { config.claudePath ?? (config.hcPath as NSString).deletingLastPathComponent + "/claude" }

    /// 新建会话：读最近用过的目录（只读主机上 ~/.claude/projects 里的记录）和模型清单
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

    /// WHERE 的路径补全（主机上的目录）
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

    /// 「接着以前的」：这个目录下的历史对话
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

    /// 建会话：`terminal.run`（= `hc run --bg --no-parent --name 名字 --cwd 目录 claude …`），带上那一格的行列数，
    /// attach 时尺寸一样就不用改。第一句话不放进命令行（会留在 hc 的记录里），等第一次空闲时用 terminal.send 发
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
        // 附件在 herdr-core 的 files 目录里，不在会话目录下：手动授权模式下每读一个都要批准（DESIGN.md 21 节实测），
        // 所以只放行「读这个目录」一项（不用 --add-dir：它会多弹一个确认框，还放开了写和执行）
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

    /// run 返回的终端先记下（created 事件可能还没到），好马上放进格里
    private func adopt(_ t: HCTerminal) {
        if terminals[t.address] == nil {
            order.append(t.address)
            terminals[t.address] = t
            debouncer.update(t.address, SessionPhase.from(t))
        }
        publish()
    }

    /// 改名：hc 没有改名的接口，名字记在标签 `islet.title` 里（hc ls 里还是原来的名字）。改回原名 = 删掉标签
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

    /// 结束（hc：先挂断，再终止，再强杀）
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

    /// 从 hc 的列表里移除（只对结束了的有效）。归档时连同草稿、暂存、认识的会话一起清掉；接着聊换下来的旧终端不清（已经搬走了）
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

    /// 会话结束后的「接着聊」：同一目录、同一名字，`claude --resume <对话号>`（沿用原来的模型、思考强度、权限模式）
    func continueSession(_ addr: String, pane: Int, cols: Int, rows: Int) {
        guard let t = terminals[addr], !t.isLive else { return }
        let sid = sidSeen[addr] ?? t.claudeSessionId ?? model?.store.known[addr]?.sessionId
        let argv = ClaudeLaunch.resumeArgv(from: t.argv.isEmpty ? [claudePath] : t.argv, sessionId: sid)
        var labels = t.labels
        if let sid { labels[HCTerminal.sidLabel] = sid }
        launchContinue(old: addr, name: t.name ?? "", cwd: t.cwd, argv: argv, labels: labels, pane: pane, cols: cols, rows: rows, oldExists: true)
    }

    /// 重开后原来的会话在主机上没了：按存着的目录、对话号、命令接着聊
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
                // 那段对话没有记录（一句没说就结束了）：--resume 会报错退出，改成用同一个对话号新开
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

    /// 暂存托盘的 [发送]（和自动补发）：先查一次状态，能发才发；返回 true 表示发出去了（托盘里删掉这条）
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

    // MARK: 第 4 步：传文件、剪贴板（Step4.swift 用）

    var isOnline: Bool { client != nil && state == .online }
    func isLive(_ addr: String) -> Bool { terminals[addr]?.isLive == true }
    /// 能自动发新会话的第一句了：开好、在等输入（不在干活、不在等批准）
    func isIdle(_ addr: String) -> Bool {
        switch phases[addr] {
        case .idle?, .done?: return true
        default: return false
        }
    }

    /// 「复制最后一条回复」：读数助手和这个会话的进程号（助手读对话记录尾部，取最后一条带文字的回复全文）。在主线程取，再拿去后台问
    func lastReplySource(_ addr: String) -> (HostStats, Int)? {
        guard let pid = terminals[addr]?.pid, let h = stats, !h.isClosed else { return nil }
        return (h, pid)
    }

    // MARK: 开发用：不用键盘把整条路径走一遍

    /// `--dev-type 文字`：attach 好以后当成人在终端里敲这些字（造一个草稿）
    /// `--dev-send 文字`：再过 2 秒从输入框发这句（走和回车一样的路径）
    /// `--dev-draft-choice clear|append|cancel`：弹出草稿提示后 1 秒自动选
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

    /// 开发脚本里的「去名字」：按名字找地址
    func address(named name: String, finished: Bool = false) -> String? {
        if let t = terminals.values.first(where: { $0.name == name && $0.isLive }) { return t.address }
        guard finished else { return nil }
        return terminals.values.filter { $0.name == name }.max { $0.createdMs < $1.createdMs }?.address
    }

    func simulateLoss() { link?.simulateLoss("开发脚本模拟断线") }

    // l10n-ignore-begin: dev status line; log and dump file only
    /// 开发用：每个终端盒子显示还是藏、连着没有、收了多少字节
    func boxesLine() -> String {
        "boxes=\(boxOrder.compactMap { a in boxes[a].map { "\(a):\($0.isVisible ? "显示" : "藏")/attach=\($0.attachment != nil)/收\($0.bytesReceived)B" } })"
    }
    // l10n-ignore-end

    // l10n-ignore-begin: dev status line; log only
    /// 开发用：每个显示着的终端现在的行列数
    func sizesLine() -> String {
        boxOrder.compactMap { a in boxes[a].map { "\(a):\($0.size.map { "\($0.cols)x\($0.rows)" } ?? "?")\($0.isVisible ? "" : "(藏)")" } }
            .joined(separator: " ")
    }
    // l10n-ignore-end

    /// 开发用：每个终端发过几次 RESIZE
    func resizeCounts() -> String {
        boxOrder.compactMap { a in boxes[a].map { "\(a)=\($0.resizesSent)" } }.joined(separator: " ")
    }

    // l10n-ignore-begin: dev: dumps terminal text for verification
    /// `--dump-terminal 路径`：每 2 秒把选中终端的画面文字写进文件（验证用，Metal 画面截图截不到时靠它）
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
            // 读数只写模型和用量，不写最近一行（那是对话内容，只进界面）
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

/// 跨线程的一个值
final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var v: T
    init(_ v: T) { self.v = v }
    func get() -> T { lock.withLock { v } }
    func set(_ n: T) { lock.withLock { v = n } }
}
