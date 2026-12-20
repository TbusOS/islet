import AppKit
import IsletKit
import SwiftUI

// MARK: - 第 5 步的几块界面（DESIGN.md 第 21 节）：主机问题、截图权限引导、演示说明条

/// 主机连不上时的一块说明：出了什么事、哪样没问题、你能做什么，加按钮（UI-PLAN-v5 G）。
/// 用在终端岛（没选会话、连不上时）和坞的弹层里；红色只在坞的主机行，这里标题用白字
struct HostProblemBlock: View {
    let problem: HostProblem
    @ObservedObject var model: AppModel
    var compact = false
    @State private var copied = false

    private var method: HostConfig.Kind { model.backend?.config.kind ?? .ssh }

    var body: some View {
        VStack(alignment: compact ? .leading : .center, spacing: 6) {
            if !compact {
                StepStrip(failedAt: problem.step, atJump: problem.atJump, method: method)
                    .padding(.bottom, 4)
            }
            Text(problem.title)
                .font(Theme.ui(compact ? 12.5 : 15, .semibold))
                .foregroundStyle(Theme.t1)
                .multilineTextAlignment(compact ? .leading : .center)
            if !problem.fine.isEmpty {
                Label(problem.fine, systemImage: "checkmark")
                    .font(Theme.ui(12))
                    .foregroundStyle(Theme.t3)
            }
            Text(problem.fix)
                .font(Theme.ui(12))
                .foregroundStyle(Theme.t2)
                .multilineTextAlignment(compact ? .leading : .center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: compact ? 300 : 460, alignment: compact ? .leading : .center)
            if problem.kind == .serviceMissing {
                InstallCommandRow()
            }
            if let cmd = DirectHelp.command(for: problem, kind: method) {
                CommandBox(command: cmd, copied: copied) {
                    let pb = LocalClip.board
                    pb.clearContents()
                    pb.setString(cmd, forType: .string)
                    copied = true
                    AppLog.write("复制了命令 \(cmd)（\(LocalClip.label)）")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                }
                .background(DevMarker(id: "problem-copy-hostd"))
            }
            // The English labels don't fit one row in the dock popover (about 300 pt):
            // there the main button gets its own row. Chinese keeps the single row
            if compact && !Localization.shared.isChinese {
                VStack(alignment: .leading, spacing: 6) {
                    retryButton
                    HStack(spacing: 10) { fixButton; settingsButton }
                }
                .padding(.top, 4)
            } else {
                HStack(spacing: 10) { retryButton; fixButton; settingsButton }
                    .padding(.top, 4)
            }
        }
    }

    @ViewBuilder private var retryButton: some View {
        if problem.retryHelps {
            Button(L("Reconnect Now")) { model.backend?.retryNow() }
                .buttonStyle(SecondaryButtonStyle())
                .background(DevMarker(id: "problem-retry"))
        }
    }

    private var fixButton: some View {
        Button(problem.retryHelps ? L("Check Connection…") : (problem.kind == .tokenRejected ? L("Pair Again…") : L("Fix…"))) { model.openFix() }
            .buttonStyle(problem.retryHelps ? AnyButtonStyle(PlainTextButtonStyle()) : AnyButtonStyle(SecondaryButtonStyle()))
            .background(DevMarker(id: "problem-fix"))
    }

    private var settingsButton: some View {
        Button(L("Settings…")) { SettingsNav.shared.open(.hosts) }
            .buttonStyle(PlainTextButtonStyle())
    }
}

/// UI-PLAN-v5 G「五步检查停在出错那步」：主窗口里一行五个标签，出错那步之前打勾、那步打叉、之后的灰掉。
/// G 的规矩是红色只在坞的主机行，所以这里不用红
struct StepStrip: View {
    let failedAt: CheckStep
    var atJump = false
    /// SSH 五步；Tailscale 直连四步（主机指纹、登录换成配对）
    var method: HostConfig.Kind = .ssh

    var body: some View {
        let steps = CheckStep.steps(for: method)
        HStack(spacing: 10) {
            ForEach(steps, id: \.self) { s in
                HStack(spacing: 3) {
                    Image(systemName: s < failedAt ? "checkmark" : (s == failedAt ? "xmark" : "circle"))
                        .font(.system(size: 8, weight: .bold))
                    Text(s == failedAt && atJump ? L("%@·JUMP", s.tag) : s.tag)
                        .font(Theme.pixel(10))
                }
                .foregroundStyle(s < failedAt ? Theme.t3 : (s == failedAt ? Theme.t1 : Theme.t4))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L(steps.count == 4 ? "4-step check stopped at step %@ %@" : "5-step check stopped at step %@ %@",
                              (steps.firstIndex(of: failedAt) ?? 0) + 1, failedAt.tag))
    }
}

/// herdr-core 的安装命令，加「复制」（主机上没装、或装过又没了的时候）
struct InstallCommandRow: View {
    @State private var copied = false

    var body: some View {
        HStack(spacing: 8) {
            Text(HostScripts.installCommand)
                .font(Theme.code(11.5))
                .foregroundStyle(Theme.t1)
                .textSelection(.enabled)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.ink(0.06)))
            Button(copied ? L("Copied") : L("Copy")) {
                let pb = LocalClip.board
                pb.clearContents()
                pb.setString(HostScripts.installCommand, forType: .string)
                copied = true
                AppLog.write("复制了安装命令（\(LocalClip.label)）")
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
            }
            .buttonStyle(SecondaryButtonStyle())
            .background(DevMarker(id: "problem-copy-install"))
        }
    }
}

/// 两种按钮样式二选一
struct AnyButtonStyle: ButtonStyle {
    private let make: (Configuration) -> AnyView
    init<S: ButtonStyle>(_ s: S) { make = { AnyView(s.makeBody(configuration: $0)) } }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}

extension AppModel {
    /// 坞、终端岛、断线胶囊上的「修复…」：对现在这台跑一遍五步检查，停在出错那步
    func openFix() {
        guard let id = activeHostID, let cfg = hosts.first(where: { $0.id == id }) ?? backend?.config else {
            SettingsNav.shared.open(.hosts)
            return
        }
        fixSetup = makeSetup(.fix(cfg.id), existing: cfg)
        AppLog.write("打开修复：\(cfg.name)")
    }
}

// MARK: - 截图权限引导

/// 第一次点截图、还没有录屏权限时先说明（UI-PLAN-v5 A 之外的系统权限引导，DESIGN.md 21 节）
struct ScreenCaptureGuide: Identifiable, Equatable {
    let id = UUID()
    /// 截好的图挂到哪个输入框
    let target: String
    let region: String?
}

struct ScreenCaptureGuideView: View {
    let guide: ScreenCaptureGuide
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("Screenshots need the “Screen & System Audio Recording” permission"))
                .font(Theme.ui(15, .semibold))
                .foregroundStyle(Theme.t1)
            Text(L("islet uses the macOS screenshot tool (select an area, like ⌘⇧4) and sends the image to Claude as an attachment. Without this permission, the capture only shows the desktop and islet's own windows; other apps come out blank."))
                .foregroundStyle(Theme.t2)
            Text(L("It captures once, only when you click “Screenshot”, and never records in the background. After you grant the permission, macOS may ask you to reopen islet."))
                .foregroundStyle(Theme.t3)
            HStack(spacing: 10) {
                Button(L("Open System Settings")) {
                    ScreenCaptureGuideView.openSettings()
                    model.screenCaptureGuide = nil
                }
                .buttonStyle(PrimaryButtonStyle())
                .background(DevMarker(id: "shot-guide-settings"))
                Button(L("Capture Now, Let macOS Ask")) {
                    model.screenCaptureGuide = nil
                    UserDefaults.standard.set(true, forKey: AppModel.screenGuideKey)
                    // 系统只问一次；问过之后这一句直接返回 false，截图照样能框选（只是看不到别的 App）
                    let granted = CGRequestScreenCaptureAccess()
                    AppLog.write("截图权限：请求系统授权，返回 \(granted)")
                    model.screenshot(for: guide.target, region: guide.region, skipGuide: true)
                }
                .buttonStyle(SecondaryButtonStyle())
                .background(DevMarker(id: "shot-guide-continue"))
                Spacer()
                Button(L("Cancel")) { model.screenCaptureGuide = nil }
                    .buttonStyle(PlainTextButtonStyle())
                    .keyboardShortcut(.escape, modifiers: [])
            }
        }
        .font(Theme.ui(12.5))
        .fixedSize(horizontal: false, vertical: true)
        .padding(24)
        .frame(width: 520, alignment: .leading)
        .background(Theme.solid)
        .environment(\.colorScheme, .dark)
    }

    static func openSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
        NSWorkspace.shared.open(url)
        AppLog.write("截图权限：打开系统设置的录屏权限页")
    }
}

// MARK: - 演示说明条

/// 从空状态点「先看演示」进来时，侧栏底部、坞上面一张卡：数据是假的、能去添加主机、能退出（UI-PLAN-v5 H1）。
/// 一开始放在工具栏右边，会盖住终端岛标题条（会话名、分支），所以挪到侧栏
struct DemoBanner: View {
    @ObservedObject var model: AppModel
    static let height: CGFloat = 92

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Text("DEMO")
                    .font(Theme.pixel(11))
                    .foregroundStyle(Theme.amber)
                Text(L("Demo"))
                    .font(Theme.ui(12.5, .semibold))
                    .foregroundStyle(Theme.t1)
            }
            Text(L("Sessions, terminals and usage are fake; no host is connected"))
                .font(Theme.ui(12))
                .foregroundStyle(Theme.t2)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            HStack(spacing: 10) {
                Button(L("Add Host")) { model.exitDemoToAddHost() }
                    .buttonStyle(SecondaryButtonStyle(minWidth: 0))
                    .background(DevMarker(id: "demo-add-host"))
                Button(L("Exit Demo")) { model.exitDemo() }
                    .buttonStyle(PlainTextButtonStyle())
                    .background(DevMarker(id: "demo-exit"))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(width: Theme.sidebarWidth, height: Self.height, alignment: .topLeading)
        .islandGlass(RoundedRectangle(cornerRadius: Theme.islandRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.islandRadius, style: .continuous)
            .strokeBorder(Theme.amber.opacity(0.28), lineWidth: 1))
    }
}
