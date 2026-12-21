import IsletKit
import SwiftUI

/// 第一次打开（没有主机、没有会话）：终端岛当舞台。岛本来就管「那台 Mac 上的东西」，
/// 没有会话时它是空的，占用它不改任何终端的列数。没有会话就没有输入框。
/// 两张选项卡各写一句那台 Mac 要准备什么；App 不内置 Tailscale。
/// 第 5 步：SSH 卡在岛里换成一页表单 + 五步检查（HostSetup.swift）；Tailscale 卡是直连表单 + 四步检查
/// （DirectSetup.swift，第 5 步后一半）；「先看演示」能用。
struct EmptyStage: View {
    @ObservedObject var model: AppModel

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Theme.islandRadius, style: .continuous)
    }

    /// The oat islander from the icon, eyes closed (the done pose), no amber glow
    private static let sleeper: Session = {
        var s = Session(id: "empty", name: "", branch: "", status: .done, elapsed: "", prompt: "")
        s.colorIndex = Theme.oatIndex
        s.sprout = .pair
        return s
    }()

    var body: some View {
        Group {
            if let setup = model.emptySetup {
                HostSetupView(setup: setup, embedded: true, onBack: {
                    setup.close()
                    model.emptySetup = nil
                })
                .onAppear { setup.model = model }
            } else {
                chooser
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(shape.fill(Theme.solid))
        .overlay(shape.strokeBorder(Theme.edgeSolid, lineWidth: 1))
    }

    private func open(_ kind: HostConfig.Kind) {
        model.emptySetup = model.makeSetup(.add, kind: kind)
        AppLog.write("空状态：点了 \(kind == .tailscale ? "Tailscale 直连" : "SSH")")
    }

    private var chooser: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            VStack(spacing: 22) {
                SleepingIslander(session: Self.sleeper)
                VStack(spacing: 8) {
                    Text(L("Connect islet to the Mac running Claude Code"))
                        .font(Theme.ui(17, .semibold))
                        .foregroundStyle(Theme.t1)
                    Text(L("Sessions keep running on that Mac; here you just watch, type and approve"))
                        .font(Theme.ui(13))
                        .foregroundStyle(Theme.t3)
                }
                HStack(spacing: 14) {
                    OptionCard(
                        tag: "SSH", title: L("Address + Login"),
                        lines: [L("Needs Remote Login on that Mac"), L("Gives an install command if needed")],
                        hint: L("Enter the address and user, then pick a private key or use a password once")) { open(.ssh) }
                        .background(DevMarker(id: "option-ssh"))
                    OptionCard(
                        tag: "TAILSCALE DIRECT", title: L("Address + Pairing Code"),
                        lines: [L("Tailscale installed on both Macs"), L("Run one command on that Mac")],
                        hint: L("Run islet-hostd on that Mac; it prints the address and pairing code")) { open(.tailscale) }
                        .background(DevMarker(id: "option-ts"))
                }
                .padding(.top, 6)
                Button(L("Try the Demo First")) { model.loadDemo() }
                    .buttonStyle(PlainTextButtonStyle())
                    .padding(.top, 4)
                    .background(DevMarker(id: "empty-demo"))
            }
            .padding(.horizontal, 40)
            Spacer(minLength: 0)
        }
    }
}

/// 连接方式选项卡：黑岛里抬一层墨色，不用玻璃（玻璃不放在黑岛上）
private struct OptionCard: View {
    let tag: String
    let title: String
    let lines: [String]
    var hint = ""
    var onTap: () -> Void = {}
    @State private var hovered = false

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
    }

    var body: some View {
        // 按钮而不是点按手势：键盘（Tab、空格）也能选，开发脚本合成的点击也认（第 5 步）
        Button(action: onTap) { card }
            .buttonStyle(.plain)
            .onHover { hovered = $0 }
            .animation(.easeOut(duration: 0.12), value: hovered)
            .help(hint)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(tag)
                .readout(.tag)
                .foregroundStyle(Theme.t2)
            Text(title)
                .font(Theme.ui(14, .semibold))
                .foregroundStyle(Theme.t1)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(lines, id: \.self) { l in
                    Text(l)
                        .font(Theme.ui(12))
                        .foregroundStyle(Theme.t3)
                }
            }
        }
        .padding(16)
        .frame(width: Theme.s(236), height: Theme.s(128), alignment: .topLeading)
        .background(shape.fill(Theme.ink(hovered ? 0.10 : 0.06)))
        .overlay(shape.strokeBorder(hovered ? Theme.edgeHover : Theme.edgeSolid, lineWidth: 1))
        .contentShape(shape)
    }
}

/// Empty state: the islander (88 pt) sitting on an island mound drawn in the same design space.
/// The stage is solid black, so the mound is ink 0.10 over black (opaque, so it hides the body's bottom)
/// with the usual light-top, dark-bottom edge
private struct SleepingIslander: View {
    let session: Session
    private static let size: CGFloat = 88

    var body: some View {
        let mound = IslandMound()
        Islander(session: session, size: Self.size)
            .overlay {
                ZStack {
                    mound.fill(Theme.solid)
                    mound.fill(Theme.ink(0.10))
                    // Light top, dark bottom over the mound itself (y 90...115 of the design square), not the whole frame
                    mound.stroke(
                        LinearGradient(colors: [Theme.ink(0.20), Theme.ink(0.04)],
                                       startPoint: UnitPoint(x: 0.5, y: 0.90), endPoint: UnitPoint(x: 0.5, y: 1.15)),
                        lineWidth: 1)
                }
                .frame(width: Self.size, height: Self.size)
            }
            // The mound reaches y 115 of the 100-unit square: leave room for it below
            .padding(.bottom, Self.size * 0.15)
    }
}
