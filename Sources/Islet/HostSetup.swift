import AppKit
import IsletKit
import NIOSSH
import SwiftUI

// MARK: - 第 5 步：添加、修改、修复主机（UI-PLAN-v5 A；DESIGN.md 第 21 节）
//
// 同一个部件用在四处：空状态的终端岛（添加）、设置里的「添加…」「修改…」、坞和断线页的「修复…」。
// 一页表单，下面五步检查；出错只展开那一步，写清哪几样没问题、哪一样有问题、你能做什么。
// 密码只在内存里用一次：登录成功、点「连接」时，islet 生成自己的密钥装到那台 Mac 上，之后用钥匙登录，密码清掉。
// Tailscale 直连（第 5 步后一半，DESIGN.md 第 22 节）用同一个模型、另一套字段（DirectSetup.swift）：
// 地址、端口、6 位配对码，下面四步（能连通 → 配对 → 服务 → Claude）。

final class HostSetupModel: ObservableObject, Identifiable {
    enum Mode: Equatable {
        case add
        case edit(String)
        case fix(String)
    }

    enum Auth: String { case key, password }

    let id = UUID()
    let mode: Mode
    /// SSH 还是 Tailscale 直连（一个表单只管一种；设置里改方式是开另一种的表单）
    let kind: HostConfig.Kind
    /// 修改、修复时那台主机原来的设置
    let existing: HostConfig?

    @Published var name = "mac mini" { didSet { if name != oldValue { invalidate() } } }
    @Published var host = "" { didSet { if host != oldValue { invalidate(fingerprint: true) } } }
    @Published var port = "22" { didSet { if port != oldValue { invalidate(fingerprint: true) } } }
    @Published var user = "" { didSet { if user != oldValue { invalidate() } } }
    @Published var auth: Auth = .key { didSet { if auth != oldValue { invalidate() } } }
    /// 只在内存里；用完（装好密钥或关掉表单）清空，不写日志、不存盘
    @Published var password = "" { didSet { if password != oldValue { invalidate() } } }
    /// 用户选的私钥文件的字节（不写日志）
    @Published var keyData: Data? { didSet { invalidate() } }
    @Published var keyLabel = ""
    @Published var useJump = false { didSet { if useJump != oldValue { invalidate(fingerprint: true) } } }
    @Published var jumpHost = "" { didSet { if jumpHost != oldValue { invalidate(fingerprint: true) } } }
    @Published var jumpPort = "22" { didSet { if jumpPort != oldValue { invalidate(fingerprint: true) } } }
    @Published var jumpUser = "" { didSet { if jumpUser != oldValue { invalidate() } } }
    @Published var hcPath = "" { didSet { if hcPath != oldValue { invalidate() } } }
    @Published var showAdvanced = false
    /// Tailscale 直连：6 位配对码（只在内存里，配对成功就清掉）
    @Published var code = "" { didSet { if code != oldValue, !quietCode { invalidate() } } }
    /// Tailscale 直连：这次配对拿到的设备号（「已配对」那一行显示）
    @Published var pairedDevice: String?
    /// 刚复制了哪条命令（按钮上显示「已复制」）
    @Published var copiedCommand: String?
    /// 让配对码格子拿焦点（「重新配对」「清空配对码」时）
    @Published var codeFocusTick = 0
    /// Tailscale 直连：这次配对拿到的令牌（点「连接」才存钥匙串；关掉表单没连就请主机吊销它）
    var pairedToken: String?
    /// 修改、修复时钥匙串里原来那个令牌；点了「重新配对」就不用它了
    var existingToken: String?
    var quietCode = false

    @Published var steps: [CheckStep: StepState] = Dictionary(uniqueKeysWithValues: CheckStep.allCases.map { ($0, .pending) })
    @Published var running = false
    @Published var report: HostCheckReport?
    /// 已信任的指纹（「信任」点过，或修改、修复时存着的）
    @Published var fingerprint: String?
    @Published var jumpFingerprint: String?
    /// 「替你装好」的演练结果
    @Published var rehearsal: [String]?
    @Published var busy: String?
    @Published var formError: String?
    /// 刚复制了安装命令
    @Published var copied = false

    var checker: HostChecker?
    var task: Task<Void, Never>?
    let faults = DevFaults.parse(DevArgs.value("--dev-host-fault"))
    weak var model: AppModel?
    /// 关掉表单（sheet）用
    var onClose: (() -> Void)?

    /// 开发脚本找得到「现在这个表单」
    static weak var current: HostSetupModel?

    init(mode: Mode, existing: HostConfig? = nil, kind: HostConfig.Kind = .ssh) {
        self.mode = mode
        self.existing = existing
        self.kind = kind
        if kind == .tailscale {
            port = String(HostdInstall.defaultPort)
            if let e = existing {
                name = e.name
                host = e.directTarget.host
                port = String(e.directTarget.port)
                existingToken = KeyStore.load(account: e.keyAccount, kind: .directToken).map { String(decoding: $0, as: UTF8.self) }
                pairedDevice = existingToken == nil ? nil : e.deviceID
            }
        } else if let e = existing {
            name = e.name
            host = e.ssh.host
            port = e.kind == .tailscale ? "22" : String(e.ssh.port)
            user = e.ssh.user
            fingerprint = e.kind == .tailscale ? nil : e.fingerprint
            hcPath = e.kind == .tailscale ? "" : e.hcPath
            if let j = e.jump {
                useJump = true
                jumpHost = j.ssh.host
                jumpPort = String(j.ssh.port)
                jumpUser = j.ssh.user
                jumpFingerprint = j.fingerprint
            }
            // 从直连改回 SSH 的主机，钥匙串里不一定有私钥
            if KeyStore.load(account: e.keyAccount, kind: .sshKey) != nil {
                keyLabel = e.keySource == .islet ? L("islet's own key (in Keychain)") : L("The existing key (in Keychain)")
            }
        }
        Self.current = self
    }

    deinit {
        checker?.cancel()
    }

    var title: String {
        let how = kind == .tailscale ? L("Tailscale Direct") : "SSH"
        switch mode {
        case .add: return L("Add Host · %@", how)
        case .edit:
            return existing?.kind != kind ? L("Edit Host · %@ · switch to %@", existing?.name ?? "", how) : L("Edit Host · %@", existing?.name ?? "")
        case .fix: return L("Check Connection · %@", existing?.name ?? "")
        }
    }

    /// 这种方式走哪几步
    var checkSteps: [CheckStep] { CheckStep.steps(for: kind) }

    /// 表单一改，之前的检查结果就不作数了（换了地址连指纹也作废）
    func invalidate(fingerprint fp: Bool = false) {
        guard !running else { return }
        if report != nil || steps.values.contains(where: { $0 != .pending }) {
            report = nil
            rehearsal = nil
            steps = Dictionary(uniqueKeysWithValues: CheckStep.allCases.map { ($0, .pending) })
        }
        if fp, existing == nil {
            fingerprint = nil
            jumpFingerprint = nil
        }
        formError = nil
    }

    // MARK: 表单

    /// 用哪把钥匙：新选的文件；修改、修复时没重新选就用钥匙串里原来那把
    private var keyBytes: Data? {
        if let k = keyData { return k }
        if let e = existing { return KeyStore.load(account: e.keyAccount, kind: .sshKey) }
        return nil
    }

    var credentialReady: Bool {
        auth == .password ? !password.isEmpty : keyBytes != nil
    }

    var formReady: Bool {
        if kind == .tailscale { return directFormReady }
        return !host.trimmingCharacters(in: .whitespaces).isEmpty && !user.trimmingCharacters(in: .whitespaces).isEmpty
            && Int(port).map { (1 ... 65535).contains($0) } == true && credentialReady
            && (!useJump || (!jumpHost.isEmpty && !jumpUser.isEmpty && Int(jumpPort) != nil))
            && !(useJump && auth == .password)
    }

    /// 为什么「测试」按不了（按钮旁边的一句灰字）
    var formHint: String? {
        if kind == .tailscale { return directFormHint }
        if host.trimmingCharacters(in: .whitespaces).isEmpty { return L("Enter an address: 100.x, a LAN IP or a host name") }
        if user.trimmingCharacters(in: .whitespaces).isEmpty { return L("Enter the user name on that Mac") }
        if Int(port).map({ (1 ... 65535).contains($0) }) != true { return L("The port must be a number from 1 to 65535") }
        if useJump && auth == .password { return L("With a jump host only a private key file works (the same key for both)") }
        if useJump && (jumpHost.isEmpty || jumpUser.isEmpty) { return L("Enter the jump host's address and user") }
        if !credentialReady { return auth == .password ? L("Enter this user's login password on that Mac") : L("Choose a private key file") }
        return nil
    }

    func pickKey() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.message = L("Choose an SSH private key (for example ~/.ssh/id_ed25519, not the .pub file)")
        panel.prompt = L("Choose This Key")
        if let pw = getpwuid(getuid()) {
            panel.directoryURL = URL(fileURLWithPath: String(cString: pw.pointee.pw_dir)).appendingPathComponent(".ssh")
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        loadKey(url)
    }

    /// 读私钥文件：只在内存里解析一次看格式对不对，内容不记日志
    func loadKey(_ url: URL) {
        do {
            let data = try Data(contentsOf: url)
            _ = try OpenSSHKey.parse(data)
            keyData = data
            keyLabel = L("%@ · format OK", url.lastPathComponent)
            formError = nil
            AppLog.write("添加主机：选了私钥文件 \(url.lastPathComponent)（内容不记日志）")
        } catch let e as OpenSSHKey.ParseError {
            keyData = nil
            keyLabel = ""
            formError = L("%@ can't be used: %@", url.lastPathComponent, e.description)
        } catch {
            keyData = nil
            keyLabel = ""
            formError = L("Can't read %@: %@", url.lastPathComponent, error.localizedDescription)
        }
    }

    /// 开发用：生成一把谁都没授权过的私钥（测「私钥被拒」）
    func useRandomKey() {
        keyData = OpenSSHKey.generateEd25519(comment: "islet-dev-unauthorized").privateFile
        keyLabel = L("A random key (for development; not installed on any host)")
    }

    private func target() -> SSHTarget {
        SSHTarget(host: host.trimmingCharacters(in: .whitespaces), port: Int(port) ?? 22, user: user.trimmingCharacters(in: .whitespaces))
    }

    private func jumpConfig() -> JumpHost? {
        guard useJump else { return nil }
        return JumpHost(ssh: SSHTarget(host: jumpHost.trimmingCharacters(in: .whitespaces), port: Int(jumpPort) ?? 22,
                                       user: jumpUser.trimmingCharacters(in: .whitespaces)),
                        fingerprint: jumpFingerprint)
    }

    // MARK: 检查

    func test() {
        guard formReady, !running else {
            formError = formHint
            return
        }
        if kind == .tailscale {
            testDirect()
            return
        }
        let cred: SSHCredential
        if auth == .password {
            cred = .password(password)
        } else {
            guard let k = keyBytes else { return }
            do { cred = .key(try OpenSSHKey.parse(k)) } catch {
                formError = "\(error)"
                return
            }
        }
        checker?.cancel()
        rehearsal = nil
        report = nil
        formError = nil
        running = true
        var input = HostCheckInput(name: name.isEmpty ? L("Host") : name, target: target(), jump: jumpConfig(),
                                   fingerprint: fingerprint, credential: cred,
                                   hcPath: hcPath.trimmingCharacters(in: .whitespaces).isEmpty ? nil : hcPath.trimmingCharacters(in: .whitespaces))
        input.faults = faults
        let ch = HostChecker(queue: .main) { [weak self] step, st in
            guard let self else { return }
            self.steps[step] = st
            AppLog.write("添加主机：\(step.tag) \(Self.describe(st))")
        }
        checker = ch
        let t0 = Date()
        AppLog.write("添加主机：开始检查 \(input.target.user)@\(input.target.host):\(input.target.port)\(input.jump.map { " 经 \($0.ssh.user)@\($0.ssh.host):\($0.ssh.port)" } ?? "")，登录方式 \(auth == .password ? "密码（不记日志）" : "私钥")\(faults == DevFaults() ? "" : "，开发开关 \(DevArgs.value("--dev-host-fault") ?? "")")")
        task = Task { [weak self] in
            let r = await ch.run(input)
            await MainActor.run {
                guard let self else { return }
                self.running = false
                self.report = r
                AppLog.write(String(format: "添加主机：检查完，%.0f ms，%@", Date().timeIntervalSince(t0) * 1000,
                                    r.canConnect ? "能连（黄色提醒 \(r.warnings.count) 条）" : "停在 \(r.stoppedAt?.tag ?? "?")"))
            }
        }
    }

    // l10n-ignore-begin: state of each check step; log only
    static func describe(_ s: StepState) -> String {
        switch s {
        case .pending: return "等着"
        case .running: return "在查"
        case let .ok(t, tr): return "通过 \(t)\(tr.map { " · \($0)" } ?? "")"
        case let .warn(t, p): return "提醒 \(t)｜\(p.title)｜\(p.fix)"
        case let .needsTrust(fp, alg, j): return "等你确认\(j ? "跳板机" : "")指纹 \(fp)（\(alg)）"
        case .failed(let p): return "失败 \(p.kind.rawValue)｜\(p.title)｜没问题的：\(p.fine)｜你能做的：\(p.fix)｜原始：\(p.detail)"
        }
    }
    // l10n-ignore-end

    /// 第一次连：用户核对后点「信任」，记下指纹再查一遍
    func trust() {
        guard case let .needsTrust(fp, _, atJump)? = steps[.identity] else { return }
        if atJump { jumpFingerprint = fp } else { fingerprint = fp }
        AppLog.write("添加主机：信任\(atJump ? "跳板机" : "主机")指纹 \(fp)")
        test()
    }

    /// 指纹变了：核对过新指纹后改信新的（不是默认按钮，要再确认一次）
    func retrustChanged() {
        guard case let .failed(p)? = steps[.identity], p.kind == .hostKeyChanged else { return }
        let alert = NSAlert()
        alert.messageText = L("Trust the new fingerprint?")
        alert.informativeText = L("Only do this if you're sure that Mac was reinstalled or replaced.\n\n%@", p.fix)
        alert.alertStyle = .critical
        alert.addButton(withTitle: L("Cancel"))
        alert.addButton(withTitle: L("I've Verified It, Trust the New One"))
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        acceptChangedFingerprint(p)
    }

    func acceptChangedFingerprint(_ p: HostProblem) {
        // HostProblem carries the new fingerprint (parsing it out of the Chinese raw error stops working once errors are in English)
        guard let fp = p.newFingerprint else { return }
        if p.atJump { jumpFingerprint = fp } else { fingerprint = fp }
        AppLog.write("添加主机：指纹变了，用户核对后改信 \(fp)")
        test()
    }

    func copyInstallCommand() {
        let pb = LocalClip.board
        pb.clearContents()
        pb.setString(HostScripts.installCommand, forType: .string)
        copied = true
        AppLog.write("添加主机：复制了安装命令（\(LocalClip.label)）")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.copied = false }
    }

    /// 「替你装好」：这一版只演练（查装得上装不上、会装到哪），不下载、不写文件
    func rehearse() {
        guard let ch = checker, busy == nil else { return }
        busy = L("Rehearsing…")
        Task { [weak self] in
            do {
                let lines = try await ch.installRehearsal()
                await MainActor.run {
                    self?.busy = nil
                    self?.rehearsal = lines
                    AppLog.write("添加主机：安装演练 \(lines)")
                }
            } catch {
                await MainActor.run {
                    self?.busy = nil
                    self?.rehearsal = [L("Rehearsal didn't finish: %@", error)]
                }
            }
        }
    }

    // MARK: 连接

    /// 五步过了：存设置、存钥匙、连。密码方式先生成 islet 自己的密钥、装到那台 Mac、用它再登录一次确认
    func connect() {
        guard let r = report, r.canConnect, busy == nil, let model else { return }
        if kind == .tailscale {
            connectDirect(r, model)
            return
        }
        let base = HostConfig(
            id: existing?.id ?? UUID().uuidString,
            name: name.trimmingCharacters(in: .whitespaces).isEmpty ? L("Host") : name.trimmingCharacters(in: .whitespaces),
            ssh: target(), hcPath: r.hcPath ?? hcPath, fingerprint: r.fingerprint ?? fingerprint,
            jump: jumpConfig().map { (j0: JumpHost) -> JumpHost in
                var j = j0
                j.fingerprint = r.jumpFingerprint ?? jumpFingerprint
                return j
            },
            keySource: auth == .password ? .islet : (keyData == nil ? (existing?.keySource ?? .file) : .file),
            keyAccount: existing?.keyAccount, claudePath: r.claude?.path)
        if auth == .key {
            guard let k = keyBytes else { return }
            finish(model, base, k)
            return
        }
        guard let ch = checker else { return }
        busy = L("Creating islet's own key and installing it on %@…", base.name)
        let home = DevArgs.value("--dev-authkeys-home")
        Task { [weak self] in
            let comment = "islet@" + (Host.current().localizedName ?? "mac").replacingOccurrences(of: " ", with: "-")
            let (priv, pub) = OpenSSHKey.generateEd25519(comment: comment)
            do {
                let how = try await ch.installKey(publicLine: pub, homeOverride: home)
                AppLog.write("添加主机：islet 的公钥\(how == "already" ? "已经在" : "加进了")\(home.map { " \($0)/.ssh/authorized_keys（开发：临时目录）" } ?? " ~/.ssh/authorized_keys")")
                if home == nil {
                    // 用新钥匙再登录一次，确认装好了再丢掉密码
                    let t = SSHTransport(target: base.ssh, credential: .key(try OpenSSHKey.parse(priv)),
                                         hostKey: base.fingerprint.map { .pinned($0) } ?? .trustOnFirstUse, serviceCommand: "")
                    try await t.connect()
                    t.close()
                    AppLog.write("添加主机：用 islet 的新钥匙登录成功")
                }
                await MainActor.run {
                    guard let self else { return }
                    self.busy = nil
                    self.password = ""
                    if home != nil {
                        self.formError = L("Developer switch: the public key went into %@, not the real authorized_keys, so not connecting", home!)
                        return
                    }
                    self.finish(model, base, priv)
                }
            } catch {
                await MainActor.run {
                    self?.busy = nil
                    self?.formError = L("Couldn't install islet's key: %@. You can use a private key file instead", error)
                    AppLog.write("添加主机：装密钥失败 \(error)")
                }
            }
        }
    }

    func finish(_ model: AppModel, _ cfg: HostConfig, _ key: Data) {
        checker?.close()
        checker = nil
        password = ""
        // 令牌交给 AppModel 存了，关表单时不再吊销它
        pairedToken = nil
        if !connectsOnSave {
            AppLog.write("添加主机：只保存 \(cfg.name)（\(cfg.displayAddress)），它现在没连着，不换连接")
            model.saveHost(cfg, key: key)
        } else {
            AppLog.write("添加主机：保存并连接 \(cfg.name)（\(cfg.displayAddress)），\(cfg.kind == .tailscale ? "Tailscale 直连，设备 \(cfg.deviceID ?? "?")" : "钥匙 \(cfg.keySource.rawValue)")，hc \(cfg.hcPath)，claude \(cfg.claudePath ?? "?")")
            model.connect(cfg, key: key)
        }
        onClose?()
    }

    /// 修改的是现在没连着的那台：只保存（一次只连一台，不顺手换过去）
    var connectsOnSave: Bool {
        if case let .edit(id) = mode, let m = model, m.activeHostID != id || m.mode != .real { return false }
        return true
    }

    var connectLabel: String {
        switch mode {
        case .add: return L("Connect")
        case .edit: return connectsOnSave ? L("Save and Reconnect") : L("Save")
        case .fix: return L("Save and Reconnect")
        }
    }

    func close() {
        checker?.cancel()
        checker = nil
        password = ""
        abandonPairing()
        onClose?()
    }
}

// MARK: - 视图

/// 表单 + 五步检查。`embedded`：放在空状态的终端岛里（没有自己的底色）；否则是弹出的一页
struct HostSetupView: View {
    @ObservedObject var setup: HostSetupModel
    var embedded = false
    var onBack: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(Theme.ink(0.08))
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Group {
                        if setup.kind == .tailscale {
                            DirectFormFields(setup: setup)
                        } else {
                            HostFormFields(setup: setup)
                        }
                    }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 14)
                    Divider().overlay(Theme.ink(0.08))
                    VStack(spacing: 0) {
                        ForEach(setup.checkSteps, id: \.self) { s in
                            StepRow(step: s, state: setup.steps[s] ?? .pending, setup: setup)
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
            Divider().overlay(Theme.ink(0.08))
            footer
        }
        .frame(width: Theme.s(640))
        // As a sheet: tall enough for the form plus every check step without scrolling (the last step used to be
        // cut off at 520). Embedded in the empty stage it keeps 520 so it fits the 640-high minimum window
        .frame(minHeight: Theme.s(embedded ? 520 : 640), maxHeight: Theme.s(embedded ? 700 : 760))
        .background(embedded ? AnyShapeStyle(Color.clear) : AnyShapeStyle(Theme.solid))
        .modifier(IsletDarkScheme())
        .onAppear {
            if case .fix = setup.mode, setup.report == nil, !setup.running { setup.test() }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            if let onBack {
                Button { onBack() } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(PlainTextButtonStyle())
                    .help(L("Back"))
            }
            Text(setup.title)
                .font(Theme.ui(15, .semibold))
                .foregroundStyle(Theme.t1)
            Spacer()
            Button(L("Close")) {
                if let onBack { onBack() } else { setup.close() }
            }
                .buttonStyle(PlainTextButtonStyle())
                .keyboardShortcut(.escape, modifiers: [])
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if let e = setup.formError {
                Text(e).font(Theme.ui(12)).foregroundStyle(Theme.danger).lineLimit(2)
            } else if let b = setup.busy {
                ProgressView().controlSize(.small)
                Text(b).font(Theme.ui(12)).foregroundStyle(Theme.t2)
            } else if let h = setup.formHint {
                Text(h).font(Theme.ui(12)).foregroundStyle(Theme.t3)
            } else if setup.report?.canConnect == true {
                Text(setup.report?.warnings.isEmpty == false ? L("Can connect, with warnings: %@ (the yellow step)", setup.report!.warnings.count) : (setup.kind == .tailscale ? L("All four steps passed") : L("All five steps passed")))
                    .font(Theme.ui(12)).foregroundStyle(Theme.t2)
            }
            Spacer()
            Button(setup.running ? L("Checking…") : L("Test")) { setup.test() }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(!setup.formReady || setup.running)
                .background(DevMarker(id: "host-test"))
            Button {
                setup.connect()
            } label: {
                HStack(spacing: 6) {
                    Text(setup.connectLabel)
                    Keycap(keys: "⌘↩", color: Theme.onFill(0.5))
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(setup.report?.canConnect != true || setup.busy != nil)
            .keyboardShortcut(.return, modifiers: .command)
            .background(DevMarker(id: "host-connect"))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }
}

/// 表单的字段（UI-PLAN-v5 A 的上半）
struct HostFormFields: View {
    @ObservedObject var setup: HostSetupModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 9) {
                field("NAME", L("Name"), $setup.name, "mac mini", width: 240)
                GridRow {
                    label("ADDRESS", L("Address"))
                    HStack(spacing: 10) {
                        input($setup.host, L("100.64.x.x, LAN IP or host name"), width: 300)
                        label("PORT", L("Port"))
                        input($setup.port, "22", width: 60)
                    }
                }
                field("USER", L("User"), $setup.user, L("User name on that Mac"), width: 240)
                GridRow(alignment: .top) {
                    label("SIGN IN", L("Sign In"))
                    signIn
                }
            }
            disclosure(L("Jump host (optional)"), isOn: $setup.useJump) { jumpFields }
            disclosure(L("Advanced"), isOn: $setup.showAdvanced) {
                HStack(spacing: 10) {
                    Text(L("hc path")).font(Theme.ui(12)).foregroundStyle(Theme.t2)
                    input($setup.hcPath, L("Leave empty to search (~/.local/bin/hc and others)"), width: 380)
                }
            }
        }
    }

    private var signIn: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("", selection: $setup.auth) {
                Text(L("Private key file")).tag(HostSetupModel.Auth.key)
                Text(L("Password, used once")).tag(HostSetupModel.Auth.password)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 260)
            if setup.auth == .key {
                HStack(spacing: 10) {
                    Button(L("Choose Private Key…")) { setup.pickKey() }
                        .buttonStyle(SecondaryButtonStyle())
                    Text(setup.keyLabel.isEmpty ? L("None yet (ed25519 or ecdsa, without a passphrase)") : setup.keyLabel)
                        .font(Theme.ui(12))
                        .foregroundStyle(setup.keyLabel.isEmpty ? Theme.t3 : Theme.t1)
                        .lineLimit(1)
                }
                Text(L("The private key is stored only in this Mac's Keychain (islet's own item) and isn't copied anywhere else."))
                    .font(Theme.ui(11)).foregroundStyle(Theme.t4)
            } else {
                SecureField(L("This user's login password on that Mac"), text: $setup.password)
                    .textFieldStyle(.roundedBorder)
                    .font(Theme.ui(13))
                    .frame(width: 300)
                Text(L("The password is used once for this sign-in and isn't saved. While connecting, islet creates its own key, adds the public key to ~/.ssh/authorized_keys on that Mac (one line), and signs in with it from then on."))
                    .font(Theme.ui(11)).foregroundStyle(Theme.t4)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: 440, alignment: .leading)
            }
        }
    }

    private var jumpFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text(L("Address")).font(Theme.ui(12)).foregroundStyle(Theme.t2)
                input($setup.jumpHost, L("Jump host address"), width: 200)
                Text(L("Port")).font(Theme.ui(12)).foregroundStyle(Theme.t2)
                input($setup.jumpPort, "22", width: 56)
                Text(L("User")).font(Theme.ui(12)).foregroundStyle(Theme.t2)
                input($setup.jumpUser, L("User"), width: 110)
            }
            Text(L("Signs in to the jump host first, then reaches the host through it (enter a host address the jump host can reach). The jump host and the host use the same private key."))
                .font(Theme.ui(11)).foregroundStyle(Theme.t4)
        }
    }

    private func disclosure<C: View>(_ title: String, isOn: Binding<Bool>, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                isOn.wrappedValue.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isOn.wrappedValue ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                    Text(title).font(Theme.ui(12))
                }
                .foregroundStyle(Theme.t2)
            }
            .buttonStyle(.plain)
            if isOn.wrappedValue {
                content().padding(.leading, 16)
            }
        }
    }

    private func label(_ tag: String, _ zh: String) -> some View {
        Text(zh)
            .font(Theme.ui(12))
            .foregroundStyle(Theme.t2)
            // English labels ("Address", "Sign In") need more room than the two-character Chinese ones
            .frame(width: Localization.shared.isChinese ? 44 : 60, alignment: .leading)
            .help(tag)
    }

    private func input(_ text: Binding<String>, _ placeholder: String, width: CGFloat) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.roundedBorder)
            .font(Theme.ui(13))
            .frame(width: width)
    }

    private func field(_ tag: String, _ zh: String, _ text: Binding<String>, _ placeholder: String, width: CGFloat) -> some View {
        GridRow {
            label(tag, zh)
            input(text, placeholder, width: width)
        }
    }
}

/// 五步里的一行。出错、要确认、有提醒时展开
struct StepRow: View {
    let step: CheckStep
    let state: StepState
    @ObservedObject var setup: HostSetupModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                lamp.frame(width: 14)
                Text(step.tag)
                    .readout(.label)
                    .foregroundStyle(Theme.t3)
                    .frame(width: 66, alignment: .leading)
                Text(step.title)
                    .font(Theme.ui(12, .medium))
                    .foregroundStyle(Theme.t2)
                    // "Reachable" is the longest English title
                    .frame(width: Localization.shared.isChinese ? 58 : 72, alignment: .leading)
                Text(line)
                    .font(Theme.ui(12))
                    .foregroundStyle(lineColor)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                trailing
            }
            .frame(height: 22)
            expanded
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 5)
        .background(DevMarker(id: "step-\(step.tag)"))
    }

    @ViewBuilder
    private var lamp: some View {
        // Round like every other lamp since DESIGN.md §25 (it was a rounded square)
        let shape = Circle()
        switch state {
        case .pending: shape.strokeBorder(Theme.ink(0.3), lineWidth: 1).frame(width: 8, height: 8)
        case .running: ProgressView().controlSize(.mini)
        case .ok: shape.fill(Theme.ink(0.92)).frame(width: 8, height: 8)
        case .warn: shape.fill(Theme.amber).frame(width: 8, height: 8)
        case .needsTrust: shape.fill(Theme.amber).frame(width: 8, height: 8)
        case .failed: shape.fill(Theme.danger).frame(width: 8, height: 8)
        }
    }

    private var line: String {
        switch state {
        case .pending: return step.idle
        case .running: return L("Checking now…")
        case let .ok(t, _): return t.string
        case let .warn(t, _): return t.string
        case let .needsTrust(fp, _, j): return j ? L("Jump host %@ · first time", fp) : L("%@ · first time", fp)
        case .failed(let p): return p.title
        }
    }

    private var lineColor: Color {
        switch state {
        case .pending: return Theme.t4
        case .failed: return Theme.danger
        case .warn, .needsTrust: return Theme.amber
        default: return Theme.t1
        }
    }

    @ViewBuilder
    private var trailing: some View {
        switch state {
        case let .ok(_, t?):
            // "12 MS" or "Trusted" / 已信任: a readout in English, PingFang 12 (via .word) in Chinese
            Text(t.string).readout(Localization.shared.isChinese ? .word : .value).foregroundStyle(Theme.t3)
        case .needsTrust:
            Button(L("Trust")) { setup.trust() }
                .buttonStyle(SecondaryButtonStyle())
                .background(DevMarker(id: "host-trust"))
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private var expanded: some View {
        switch state {
        case .failed(let p):
            ProblemDetail(problem: p, setup: setup)
        case let .warn(_, p):
            ProblemDetail(problem: p, setup: setup)
        case let .needsTrust(fp, alg, j):
            VStack(alignment: .leading, spacing: 4) {
                Text(j ? L("No sign-in details have been sent yet. To check the fingerprint, run this on the jump host")
                       : L("No sign-in details have been sent yet. To check the fingerprint, run this on that Mac"))
                Text("ssh-keygen -lf /etc/ssh/ssh_host_\(alg == "ssh-ed25519" ? "ed25519" : "ecdsa")_key.pub")
                    .font(Theme.mono(11.5)).foregroundStyle(Theme.t2).textSelection(.enabled)
                Text(L("If it matches %@, click “Trust”. If the fingerprint ever changes, islet stops before sending any sign-in details.", fp))
            }
            .font(Theme.ui(11.5))
            .foregroundStyle(Theme.t3)
            .padding(.leading, 24)
            .fixedSize(horizontal: false, vertical: true)
        default:
            EmptyView()
        }
    }
}

/// 出错那一步展开的内容：哪样没问题、哪样有问题、你能做什么，加按钮
struct ProblemDetail: View {
    let problem: HostProblem
    @ObservedObject var setup: HostSetupModel
    @State private var showRaw = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !problem.fine.isEmpty {
                Label(problem.fine, systemImage: "checkmark")
                    .foregroundStyle(Theme.t2)
            }
            Text(problem.fix)
                .foregroundStyle(Theme.t1)
                .fixedSize(horizontal: false, vertical: true)
            if problem.kind == .serviceMissing {
                installBox
            }
            if let cmd = DirectHelp.command(for: problem, kind: setup.kind) {
                CommandBox(command: cmd, copied: setup.copiedCommand == cmd) { setup.copy(cmd) }
            }
            HStack(spacing: 10) {
                buttons
                if !problem.detail.isEmpty {
                    Button(showRaw ? L("Hide Raw Error") : L("Raw Error")) { showRaw.toggle() }
                        .buttonStyle(PlainTextButtonStyle())
                }
            }
            if showRaw {
                Text(problem.detail)
                    .font(Theme.mono(11))
                    .foregroundStyle(Theme.t3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(Theme.ui(12))
        .padding(.leading, 24)
        .padding(.trailing, 8)
        .padding(.bottom, 4)
    }

    @ViewBuilder
    private var buttons: some View {
        switch problem.kind {
        case .hostKeyChanged:
            // 不给默认按钮（UI-PLAN-v5 A）：改信新指纹要核对、要再确认一次
            Button(L("I've Verified It, Trust the New Fingerprint…")) { setup.retrustChanged() }
                .buttonStyle(PlainTextButtonStyle())
        case .passwordWrong:
            Button(L("Try Again")) { setup.password = ""; setup.formError = L("Enter the password again, then click “Test”") }
                .buttonStyle(SecondaryButtonStyle())
            Button(L("Use a Private Key File")) { setup.auth = .key }
                .buttonStyle(PlainTextButtonStyle())
        case .keyRejected, .keyNotAllowed, .keyUnreadable:
            Button(L("Choose Another Key…")) { setup.pickKey() }
                .buttonStyle(SecondaryButtonStyle())
            if !setup.useJump {
                Button(L("Use a Password")) { setup.auth = .password }
                    .buttonStyle(PlainTextButtonStyle())
            }
        case .passwordNotAllowed:
            Button(L("Use a Private Key File")) { setup.auth = .key }
                .buttonStyle(SecondaryButtonStyle())
        case .serviceMissing:
            Button(L("Installed, Retry")) { setup.test() }
                .buttonStyle(SecondaryButtonStyle())
                .background(DevMarker(id: "host-retry"))
        case .handshake, .hostKeyUnknown:
            EmptyView()
        case .tokenRejected:
            Button(L("Pair Again")) { setup.startRepair() }
                .buttonStyle(SecondaryButtonStyle())
                .background(DevMarker(id: "host-repair"))
        case .codeWrong, .codeExpired, .codeDead, .noCode:
            Button(L("Enter Pairing Code Again")) { setup.clearCode() }
                .buttonStyle(SecondaryButtonStyle())
                .background(DevMarker(id: "host-recode"))
        case .notIslet, .protocolOld:
            EmptyView()
        default:
            Button(L("Retry")) { setup.test() }
                .buttonStyle(SecondaryButtonStyle())
                .background(DevMarker(id: "host-retry"))
        }
    }

    private var installBox: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(HostScripts.installCommand)
                    .font(Theme.mono(11.5))
                    .foregroundStyle(Theme.t1)
                    .textSelection(.enabled)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Theme.ink(0.06)))
                Button(setup.copied ? L("Copied") : L("Copy")) { setup.copyInstallCommand() }
                    .buttonStyle(SecondaryButtonStyle())
                    .background(DevMarker(id: "host-copy-install"))
                Button(L("Install for Me (Rehearsal)")) { setup.rehearse() }
                    .buttonStyle(PlainTextButtonStyle())
                    .disabled(setup.busy != nil)
                    .help(L("This version only rehearses: it checks over SSH whether it can install and where, without downloading or writing files"))
                    .background(DevMarker(id: "host-rehearse"))
            }
            if let r = setup.rehearsal {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Rehearsal result (nothing installed):")).foregroundStyle(Theme.t2)
                    ForEach(r, id: \.self) { Text("· " + $0).foregroundStyle(Theme.t3) }
                }
                .font(Theme.ui(11.5))
            }
        }
    }
}
