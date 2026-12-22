import AppKit
import IsletKit
import SwiftUI

// MARK: - Step 5 views (DESIGN.md §21): host problems, screenshot permission guide, demo banner

/// Explanation shown when the host can't be reached: what happened, what is fine, what you can do, plus buttons (UI-PLAN-v5 G).
/// Used in the terminal island (no session selected, not connected) and the dock's popover; red is only for the dock's host row, so the title is white
struct HostProblemBlock: View {
    let problem: HostProblem
    @ObservedObject var model: AppModel
    var compact = false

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
                HelpCommandBox(command: cmd)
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

/// UI-PLAN-v5 G, 5-step check stopped at the failed step: five labels in a row, check marks before the failed step, a cross on it, grey after it.
/// G's rule is that red is only for the dock's host row, so no red here
struct StepStrip: View {
    let failedAt: CheckStep
    var atJump = false
    /// Five steps for SSH; four for a direct connection (pairing replaces host fingerprint and sign-in)
    var method: HostConfig.Kind = .ssh

    var body: some View {
        let steps = CheckStep.steps(for: method)
        HStack(spacing: 10) {
            ForEach(steps, id: \.self) { s in
                HStack(spacing: 3) {
                    Image(systemName: s < failedAt ? "checkmark" : (s == failedAt ? "xmark" : "circle"))
                        .font(.system(size: Theme.s(8), weight: .bold))
                    Text(s == failedAt && atJump ? L("%@·JUMP", s.tag) : s.tag)
                        .readout(.label)
                }
                .foregroundStyle(s < failedAt ? Theme.t3 : (s == failedAt ? Theme.t1 : Theme.t4))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L(steps.count == 4 ? "4-step check stopped at step %@ %@" : "5-step check stopped at step %@ %@",
                              (steps.firstIndex(of: failedAt) ?? 0) + 1, failedAt.tag))
    }
}

/// The herdr-core install command with a “Copy” button (when it isn't on the host, or was installed and is gone)
struct InstallCommandRow: View {
    @State private var copied = false

    var body: some View {
        HStack(spacing: 8) {
            Text(HostScripts.installCommand)
                .font(Theme.mono(11.5))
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

/// Picks one of two button styles
struct AnyButtonStyle: ButtonStyle {
    private let make: (Configuration) -> AnyView
    init<S: ButtonStyle>(_ s: S) { make = { AnyView(s.makeBody(configuration: $0)) } }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}

extension AppModel {
    /// “Fix…” in the dock, the terminal island and the disconnect capsule: runs the 5-step check on the current host, stops at the failed step
    func openFix() {
        guard let id = activeHostID, let cfg = hosts.first(where: { $0.id == id }) ?? backend?.config else {
            SettingsNav.shared.open(.hosts)
            return
        }
        fixSetup = makeSetup(.fix(cfg.id), existing: cfg)
        AppLog.write("打开修复：\(cfg.name)")
    }
}

// MARK: - Screenshot permission guide

/// Explanation before the first screenshot without Screen Recording permission (a system permission guide outside UI-PLAN-v5 A, DESIGN.md §21)
struct ScreenCaptureGuide: Identifiable, Equatable {
    let id = UUID()
    /// Which composer the captured image is attached to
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
                    // macOS asks only once; after that this just returns false, and an area can still be captured (other apps just don't show in it)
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
        .frame(width: Theme.s(520), alignment: .leading)
        .background(Theme.solid)
        .modifier(IsletDarkScheme())
    }

    static func openSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
        NSWorkspace.shared.open(url)
        AppLog.write("截图权限：打开系统设置的录屏权限页")
    }
}

// MARK: - Demo banner

/// After “Try the Demo First” in the empty state: a card low in the sidebar, above the dock. The data is fake; add a host or exit (UI-PLAN-v5 H1).
/// It was first on the right of the toolbar, where it covered the terminal island's title strip (session name, branch), so it moved to the sidebar
struct DemoBanner: View {
    @ObservedObject var model: AppModel
    static let height: CGFloat = 92

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Text("DEMO")
                    .readout(.tag)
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
