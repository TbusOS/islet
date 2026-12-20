import AppKit
import IsletKit
import SwiftUI

// MARK: - Tailscale 直连的添加、修改、修复（第 5 步后一半，UI-PLAN-v5 A 第二张图；DESIGN.md 第 22 节）
//
//   1 在那台 Mac 上运行一次 `~/.local/bin/islet-hostd up`（复制）：它打出地址、端口和 6 位配对码
//   2 名称、地址、端口
//   3 配对码：六个格子
//   ─────────
//   REACH · PAIR · SERVICE · CLAUDE（和 SSH 共用 StepRow、ProblemDetail）
//
// 令牌只在点「连接」时存进钥匙串（服务名 `….direct-token`，KeyStore）。配对了但没点连接就关掉表单的，
// 请那台 Mac 吊销这个令牌，免得那边的设备表里留一条没人用的。

extension HostSetupModel {
    var directTarget: DirectTarget {
        DirectTarget(host: host.trimmingCharacters(in: .whitespaces), port: Int(port) ?? HostdInstall.defaultPort)
    }

    /// 现在手里的令牌：这次配的优先，其次是钥匙串里原来那个
    var directToken: String? { pairedToken ?? existingToken }

    var directFormReady: Bool {
        !host.trimmingCharacters(in: .whitespaces).isEmpty
            && Int(port).map { (1 ... 65535).contains($0) } == true
            && (HostdWire.normalizeCode(code) != nil || directToken != nil)
    }

    var directFormHint: String? {
        if host.trimmingCharacters(in: .whitespaces).isEmpty { return L("Enter that Mac's Tailscale address: 100.x or a MagicDNS name") }
        if Int(port).map({ (1 ... 65535).contains($0) }) != true { return L("The port must be a number from 1 to 65535 (islet-hostd uses %@ by default)", HostdInstall.defaultPort) }
        if directToken == nil, HostdWire.normalizeCode(code) == nil {
            let n = code.filter(\.isNumber).count
            return n == 0 ? L("Enter the 6-digit pairing code printed by islet-hostd on that Mac") : L("The pairing code has 6 digits; %@ to go", 6 - n)
        }
        return nil
    }

    func testDirect() {
        checker?.cancel()
        rehearsal = nil
        report = nil
        formError = nil
        running = true
        let target = directTarget
        let codeNow = HostdWire.normalizeCode(code)
        let token = directToken
        let nm = name.trimmingCharacters(in: .whitespaces).isEmpty ? L("Host") : name.trimmingCharacters(in: .whitespaces)
        let f = faults
        let ch = HostChecker(queue: .main) { [weak self] step, st in
            guard let self else { return }
            self.steps[step] = st
            AppLog.write("添加主机：\(step.tag) \(Self.describe(st))")
        }
        checker = ch
        let t0 = Date()
        AppLog.write("添加主机：开始检查 Tailscale 直连 \(target.display)，\(codeNow != nil ? "用配对码配对（码不记日志）" : "用存着的令牌")\(f == DevFaults() ? "" : "，开发开关 \(DevArgs.value("--dev-host-fault") ?? "")")")
        task = Task { [weak self] in
            // 报给主机的这台电脑的名字（那边 `islet-hostd devices` 列出来的）
            let device = Host.current().localizedName ?? "Mac"
            var input = DirectCheckInput(name: nm, target: target, token: token, code: codeNow, deviceName: device)
            input.faults = f
            let r = await ch.runDirect(input)
            let fresh = ch.pairedToken
            await MainActor.run {
                guard let self else { return }
                self.running = false
                if let t = fresh {
                    // 同一个表单里配了第二次：前一个没用上，请主机吊销
                    if let old = self.pairedToken, old != t { Self.unpairQuietly(target, old, why: "同一个表单里重新配对") }
                    self.pairedToken = t
                    self.pairedDevice = r.deviceID
                    // 码用掉了：清空格子，但不让「表单改了」把刚跑完的检查结果清掉
                    self.quietCode = true
                    self.code = ""
                    self.quietCode = false
                }
                self.report = r
                // 令牌被拒：手里这个没用了，不再显示「已配对」，焦点放进配对码格子（钥匙串里的那条等连上新令牌时才换）
                if case .failed(let p)? = self.steps[.pair], p.kind == .tokenRejected, fresh == nil {
                    self.pairedToken = nil
                    self.existingToken = nil
                    self.pairedDevice = nil
                    self.codeFocusTick += 1
                }
                AppLog.write(String(format: "添加主机：检查完，%.0f ms，%@", Date().timeIntervalSince(t0) * 1000,
                                    r.canConnect ? "能连（黄色提醒 \(r.warnings.count) 条）" : "停在 \(r.stoppedAt?.tag ?? "?")"))
            }
        }
    }

    func connectDirect(_ r: HostCheckReport, _ model: AppModel) {
        guard let tok = directToken else {
            formError = L("Not paired yet")
            return
        }
        let target = directTarget
        let e = existing
        let cfg = HostConfig(
            id: e?.id ?? UUID().uuidString,
            name: name.trimmingCharacters(in: .whitespaces).isEmpty ? L("Host") : name.trimmingCharacters(in: .whitespaces),
            kind: .tailscale,
            // SSH 那几项留着（从 SSH 改过来的主机，改回去还能用）；新加的用 islet-hostd 报的用户名
            ssh: e?.kind == .ssh ? e!.ssh : SSHTarget(host: target.host, port: 22, user: r.user ?? e?.ssh.user ?? NSUserName()),
            hcPath: r.hcPath ?? e?.hcPath ?? "",
            fingerprint: e?.fingerprint, jump: e?.jump, keySource: e?.keySource ?? .islet,
            keyAccount: e?.keyAccount, claudePath: r.claude?.path,
            direct: target, deviceID: r.deviceID ?? pairedDevice ?? e?.deviceID)
        // 重新配对过：原来那个令牌没用了，请主机吊销（多半已经吊销了，那就什么都不发生）
        if let old = existingToken, old != tok { Self.unpairQuietly(target, old, why: "换了新令牌") }
        finish(model, cfg, Data(tok.utf8))
    }

    /// 「重新配对」：不再用原来的令牌，等新的配对码
    func startRepair() {
        if let t = pairedToken { Self.unpairQuietly(directTarget, t, why: "重新配对") }
        pairedToken = nil
        existingToken = nil
        pairedDevice = nil
        code = ""
        invalidate()
        codeFocusTick += 1
        AppLog.write("添加主机：重新配对，等新的配对码")
    }

    func clearCode() {
        code = ""
        invalidate()
        codeFocusTick += 1
    }

    /// 关掉表单、没点连接：这次配出来的令牌请主机吊销
    func abandonPairing() {
        guard let t = pairedToken else { return }
        pairedToken = nil
        Self.unpairQuietly(directTarget, t, why: "配对了但没连接就关了表单")
    }

    static func unpairQuietly(_ target: DirectTarget, _ token: String, why: String) {
        Task.detached {
            do {
                try await DirectPair.unpair(target, token: token)
                AppLog.write("直连：已请 \(target.display) 吊销一个令牌（\(why)）")
            } catch {
                AppLog.write("直连：没能请 \(target.display) 吊销令牌（\(why)）：\(error)")
            }
        }
    }

    func copy(_ command: String) {
        let pb = LocalClip.board
        pb.clearContents()
        pb.setString(command, forType: .string)
        copiedCommand = command
        AppLog.write("添加主机：复制了命令 \(command)（\(LocalClip.label)）")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            if self?.copiedCommand == command { self?.copiedCommand = nil }
        }
    }
}

/// 直连出问题时给哪条命令（报错块里带「复制」）
enum DirectHelp {
    static func command(for p: HostProblem, kind: HostConfig.Kind) -> String? {
        guard kind == .tailscale else { return nil }
        switch p.kind {
        case .refused, .hostdSilent, .notIslet: return HostdInstall.upCommand
        case .tokenRejected, .codeExpired, .codeDead, .noCode: return HostdInstall.pairCommand
        default: return nil
        }
    }
}

// MARK: - 视图

/// 直连表单（UI-PLAN-v5 A「TAILSCALE DIRECT」）：三个编号的小节
struct DirectFormFields: View {
    @ObservedObject var setup: HostSetupModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            section(1, L("Run Once on That Mac")) {
                VStack(alignment: .leading, spacing: 6) {
                    CommandBox(command: HostdInstall.upCommand, copied: setup.copiedCommand == HostdInstall.upCommand) {
                        setup.copy(HostdInstall.upCommand)
                    }
                    .background(DevMarker(id: "ts-copy-up"))
                    Text(L("It prints the address, port and a 6-digit pairing code. If the service is already running, run islet-hostd pair for a new code."))
                        .font(Theme.ui(11.5)).foregroundStyle(Theme.t3)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(L("islet-hostd has no download link yet: for now, copy it to ~/.local/bin on that Mac. Both Macs need Tailscale on."))
                        .font(Theme.ui(11)).foregroundStyle(Theme.t4)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            section(2, L("Enter the Address and Port It Prints")) {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 9) {
                    GridRow {
                        label(L("Name"))
                        input($setup.name, "mac mini", width: 240)
                    }
                    GridRow {
                        label(L("Address"))
                        HStack(spacing: 10) {
                            input($setup.host, L("100.x.x.x or mac-mini.your-tailnet.ts.net"), width: 300)
                            label(L("Port"), width: 30)
                            input($setup.port, String(HostdInstall.defaultPort), width: 64)
                        }
                    }
                }
            }
            section(3, L("Pairing Code")) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 14) {
                        CodeBoxes(setup: setup)
                        Text(L("Valid for 10 minutes, single use"))
                            .font(Theme.ui(11.5)).foregroundStyle(Theme.t3)
                    }
                    if setup.directToken != nil {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark").font(.system(size: 9, weight: .bold))
                            Text(setup.pairedDevice.map { L("Paired · device %@: no pairing code needed", $0) } ?? L("Paired: no pairing code needed"))
                            Button(L("Pair Again")) { setup.startRepair() }
                                .buttonStyle(PlainTextButtonStyle())
                                .background(DevMarker(id: "ts-repair"))
                        }
                        .font(Theme.ui(11.5))
                        .foregroundStyle(Theme.t2)
                    }
                }
            }
        }
    }

    private func section<C: View>(_ n: Int, _ title: String, @ViewBuilder content: () -> C) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)")
                .font(Theme.pixel(11))
                .foregroundStyle(Theme.t2)
                .frame(width: 20, height: 20)
                .background(Circle().fill(Theme.ink(0.08)))
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(Theme.ui(12.5, .medium)).foregroundStyle(Theme.t1)
                    .frame(height: 20)
                content()
            }
        }
    }

    private func label(_ zh: String, width: CGFloat? = nil) -> some View {
        Text(zh)
            .font(Theme.ui(12))
            .foregroundStyle(Theme.t2)
            // Same as the SSH form: "Address" needs more room in English
            .frame(width: width ?? (Localization.shared.isChinese ? 44 : 60), alignment: .leading)
    }

    private func input(_ text: Binding<String>, _ placeholder: String, width: CGFloat) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.roundedBorder)
            .font(Theme.ui(13))
            .frame(width: width)
    }
}

/// 6 位配对码：六个格子（三个一组），上面盖一个看不见的输入框收键盘和粘贴（「481 902」「481-902」都行）。
/// 填满 6 位就自动点「测试」
struct CodeBoxes: View {
    @ObservedObject var setup: HostSetupModel
    @FocusState private var focused: Bool

    var body: some View {
        let digits = Array(setup.code)
        HStack(spacing: 6) {
            ForEach(0 ..< 6, id: \.self) { i in
                box(i < digits.count ? String(digits[i]) : "", active: focused && i == min(digits.count, 5))
                if i == 2 {
                    Rectangle().fill(Theme.ink(0.25)).frame(width: 6, height: 1.5).padding(.horizontal, 2)
                }
            }
        }
        .overlay(
            TextField("", text: Binding(get: { setup.code }, set: { v in
                let d = String(v.filter { $0.isASCII && $0.isNumber }.prefix(6))
                guard d != setup.code else { return }
                setup.code = d
                if d.count == 6 {
                    DispatchQueue.main.async { if setup.formReady, !setup.running { setup.test() } }
                }
            }))
            .textFieldStyle(.plain)
            .focused($focused)
            .opacity(0.02)
            .accessibilityLabel(L("Pairing Code"))
        )
        .background(DevMarker(id: "ts-code"))
        .onChange(of: setup.codeFocusTick) { _, _ in focused = true }
        .onAppear {
            // 修复、新加的表单：没有令牌时直接把焦点放进格子
            if setup.directToken == nil, !setup.host.isEmpty { focused = true }
        }
    }

    private func box(_ ch: String, active: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return Text(ch)
            .font(Theme.code(19, 500))
            .foregroundStyle(Theme.t1)
            .frame(width: 32, height: 40)
            .background(shape.fill(Theme.ink(ch.isEmpty ? 0.04 : 0.08)))
            .overlay(shape.strokeBorder(active ? AnyShapeStyle(Theme.coral.opacity(0.8)) : AnyShapeStyle(Theme.edgeSolid), lineWidth: 1))
    }
}

/// 一条要在那台 Mac 上跑的命令，加「复制」
struct CommandBox: View {
    let command: String
    var copied = false
    var onCopy: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(command)
                .font(Theme.code(11.5))
                .foregroundStyle(Theme.t1)
                .textSelection(.enabled)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.ink(0.06)))
            Button(copied ? L("Copied") : L("Copy")) { onCopy() }
                .buttonStyle(SecondaryButtonStyle())
        }
    }
}
