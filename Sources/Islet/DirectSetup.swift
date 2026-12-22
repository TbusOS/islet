import AppKit
import IsletKit
import SwiftUI

// MARK: - Adding, editing and fixing a Tailscale direct connection (second half of step 5, second figure in UI-PLAN-v5 A; DESIGN.md §22)
//
//   1 Run `curl … | sh` once on the host Mac (with Copy): installs the background service and prints the address, port and 6-digit pairing code
//   2 Name, address, port
//   3 Pairing code: six boxes
//   ─────────
//   REACH · PAIR · SERVICE · CLAUDE (shares StepRow and ProblemDetail with SSH)
//
// The token goes into the Keychain only on “Connect” (service name `….direct-token`, KeyStore). If the form is closed after pairing without connecting,
// the host Mac is asked to revoke the token, so its device list doesn't keep one that nobody uses.

extension HostSetupModel {
    var directTarget: DirectTarget {
        DirectTarget(host: host.trimmingCharacters(in: .whitespaces), port: Int(port) ?? HostdInstall.defaultPort)
    }

    /// The token we have now: the one from this pairing first, then the one already in the Keychain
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
            // This computer's name as reported to the host (the one `islet-hostd devices` lists there)
            let device = Host.current().localizedName ?? "Mac"
            var input = DirectCheckInput(name: nm, target: target, token: token, code: codeNow, deviceName: device)
            input.faults = f
            let r = await ch.runDirect(input)
            let fresh = ch.pairedToken
            await MainActor.run {
                guard let self else { return }
                self.running = false
                if let t = fresh {
                    // Paired a second time in the same form: the first token was never used, ask the host to revoke it
                    if let old = self.pairedToken, old != t { Self.unpairQuietly(target, old, why: "同一个表单里重新配对") }
                    self.pairedToken = t
                    self.pairedDevice = r.deviceID
                    // The code is used up: clear the boxes, but don't let “the form changed” clear the check results that just came in
                    self.quietCode = true
                    self.code = ""
                    self.quietCode = false
                }
                self.report = r
                // Token rejected: this one is no use, stop showing “Paired” and focus the code boxes (the Keychain item changes only once a new token connects)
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
            // Keep the SSH fields (a host switched over from SSH can be switched back); for a new host use the user name islet-hostd reports
            ssh: e?.kind == .ssh ? e!.ssh : SSHTarget(host: target.host, port: 22, user: r.user ?? e?.ssh.user ?? NSUserName()),
            hcPath: r.hcPath ?? e?.hcPath ?? "",
            fingerprint: e?.fingerprint, jump: e?.jump, keySource: e?.keySource ?? .islet,
            keyAccount: e?.keyAccount, claudePath: r.claude?.path,
            direct: target, deviceID: r.deviceID ?? pairedDevice ?? e?.deviceID)
        // Paired again: the old token is no longer needed, ask the host to revoke it (it usually is already, and then nothing happens)
        if let old = existingToken, old != tok { Self.unpairQuietly(target, old, why: "换了新令牌") }
        finish(model, cfg, Data(tok.utf8))
    }

    /// “Pair Again”: stop using the old token and wait for a new pairing code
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

    /// The form is closed without “Connect”: ask the host to revoke the token from this pairing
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

/// Which command to offer when a direct connection has a problem (shown with “Copy” in the problem block)
enum DirectHelp {
    static func command(for p: HostProblem, kind: HostConfig.Kind) -> String? {
        guard kind == .tailscale else { return nil }
        switch p.kind {
        // Not installed, stopped, or too old: installing again fixes all three and keeps the paired devices
        case .refused, .hostdSilent, .protocolOld: return HostdInstall.installCommand
        case .notIslet: return HostdInstall.statusCommand
        case .tokenRejected, .codeExpired, .codeDead, .noCode: return HostdInstall.pairCommand
        default: return nil
        }
    }
}

// MARK: - Views

/// Direct connection form (“TAILSCALE DIRECT” in UI-PLAN-v5 A): three numbered sections
struct DirectFormFields: View {
    @ObservedObject var setup: HostSetupModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            section(1, L("Run Once on That Mac")) {
                VStack(alignment: .leading, spacing: 6) {
                    CommandBox(command: HostdInstall.installCommand, copied: setup.copiedCommand == HostdInstall.installCommand) {
                        setup.copy(HostdInstall.installCommand)
                    }
                    .background(DevMarker(id: "ts-copy-up"))
                    Text(L("It installs a small service that starts at login, then prints the address, port and a 6-digit pairing code. Already installed? ~/.local/bin/islet-hostd pair prints a new code."))
                        .font(Theme.ui(11.5)).foregroundStyle(Theme.t3)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(L("Both Macs need Tailscale on."))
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
                .readout(.label)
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

/// 6-digit pairing code: six boxes (in threes) under an invisible text field that takes typing and pasting (“481 902” and “481-902” both work).
/// Clicks “Test” by itself once all 6 digits are in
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
            // Clear text too: at 2% the digits still showed through behind the boxes
            .foregroundStyle(.clear)
            .opacity(0.02)
            .accessibilityLabel(L("Pairing Code"))
        )
        .background(DevMarker(id: "ts-code"))
        .onChange(of: setup.codeFocusTick) { _, _ in focused = true }
        .onAppear {
            // Fixing or adding a host: without a token, put the focus straight into the boxes
            if setup.directToken == nil, !setup.host.isEmpty { focused = true }
        }
    }

    private func box(_ ch: String, active: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return Text(ch)
            .font(Theme.mono(19, 500))
            .foregroundStyle(Theme.t1)
            .frame(width: 32, height: 40)
            .background(shape.fill(Theme.ink(ch.isEmpty ? 0.04 : 0.08)))
            .overlay(shape.strokeBorder(active ? AnyShapeStyle(Theme.coral.opacity(0.8)) : AnyShapeStyle(Theme.edgeSolid), lineWidth: 1))
    }
}

/// A command to run on the host Mac, with “Copy”
struct CommandBox: View {
    let command: String
    var copied = false
    var onCopy: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(command)
                .font(Theme.mono(11.5))
                .foregroundStyle(Theme.t1)
                .textSelection(.enabled)
                // The install command wraps: people should see all of what they paste into a terminal
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.ink(0.06)))
            Button(copied ? L("Copied") : L("Copy")) { onCopy() }
                .buttonStyle(SecondaryButtonStyle())
        }
    }
}

/// A command box that copies by itself, for places without a setup form
struct HelpCommandBox: View {
    let command: String
    @State private var copied = false

    var body: some View {
        CommandBox(command: command, copied: copied) {
            let pb = LocalClip.board
            pb.clearContents()
            pb.setString(command, forType: .string)
            copied = true
            AppLog.write("复制了命令 \(command)（\(LocalClip.label)）")  // l10n-ignore: log only
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
        }
    }
}
