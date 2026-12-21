import SwiftUI

/// 会话卡：烟色黑岛；选中变实心黑，并通过 20pt 水道上的"靠岸桥"连到终端岛。
/// 纪律：除了吉祥物，一张卡上只允许一处状态色标记（药丸里的灯，或 NEEDS YOU 的实心琥珀药丸）。
/// 卡片的光（琥珀描边 + 窄光晕）属于灯光，不算标记。
struct SessionCard: View {
    let session: Session
    let selected: Bool
    let hovered: Bool
    /// 紧挨着的那张卡在等你时，朝向它的这条边借一点琥珀光
    var neighborGlow: Edge? = nil
    var onAllow: () -> Void = {}
    var onDeny: () -> Void = {}
    /// 命令在卡上被截断时，「允许一次」换成「查看」：不批准没看全的命令
    var onView: () -> Void = {}
    /// 分屏时它在分屏区里：位置图（整张布局缩成 16×11，自己那格填实）。单屏或不在分屏区为 nil
    var splitMap: SplitMap? = nil
    /// 有草稿（或暂存）：没选中时名字旁边一颗珊瑚色小点（UI-PLAN-v5 E 第 2 条）
    var hasDraft = false
    /// 正在改名：名字换成文本框
    var renaming: Binding<String>? = nil
    var onRenameBegin: () -> Void = {}
    var onRenameCommit: () -> Void = {}

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Theme.islandRadius, style: .continuous)
    }

    private var fill: Color {
        selected ? Theme.cardSelected : (hovered ? Theme.smokeHover : Theme.smoke)
    }

    private var needsYou: Bool { session.status == .needsYou }

    /// 在分屏区里：琥珀和按钮交给那一格的批准条（UI-PLAN-split.md 第 5 节「按钮只出现一次」），卡片只留琥珀药丸
    private var inSplit: Bool { splitMap != nil }

    /// 未选中的等你卡用琥珀描边；选中时描边回到中性（桥会把琥珀线在终端边缘切断），琥珀改由输入框锁定行承担
    private var edge: LinearGradient {
        if needsYou && !selected && !inSplit { return Theme.edgeAmber }
        return selected ? Theme.edgeSelected : (hovered ? Theme.edgeHover : Theme.edgeSmoke)
    }

    /// 没选中的 NEEDS YOU 卡展开权限块（只能用鼠标点）；选中时由输入框锁定行回答，块收起，卡高回到 82
    private var showsPermission: Bool { session.permission != nil && !selected && !inSplit }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                // The context bar sits right under its feet: it is the island the islander sits on
                VStack(spacing: 2) {
                    Islander(session: session, size: 40, mouth: Islander.mouthOnCards)
                    Meter(value: session.context, width: 40, height: 3, color: Theme.contextColorCard(session.context))
                        .help(L("Context %@%%", Int((session.context * 100).rounded())))
                }
                .frame(width: 45)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        if let r = renaming {
                            RenameField(text: r, onCommit: onRenameCommit)
                        } else {
                            Text(session.name)
                                .font(Theme.code(13, 600))
                                .foregroundStyle(Theme.t1)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                // 双击名字改名（单击照常选中卡片）
                                .onTapGesture(count: 2) { onRenameBegin() }
                                .help(L("Double-click to rename"))
                        }
                        if hasDraft && !selected {
                            Circle().fill(Theme.coral).frame(width: 5, height: 5).help(L("Unsent draft"))
                        }
                        Spacer(minLength: 0)
                        if let m = splitMap {
                            PositionMap(map: m)
                                .help(L("Position in the split area"))
                        }
                        StatusPill(status: session.status, elapsed: session.elapsed, unread: session.unread)
                    }
                    .frame(height: Theme.s(18))

                    Text(session.prompt)
                        .font(Theme.ui(12))
                        .foregroundStyle(Theme.t2)
                        .lineLimit(1)
                        .frame(height: Theme.s(16))

                    detailLine.frame(height: Theme.s(16))
                }
            }

            if showsPermission, let p = session.permission {
                PermissionBlock(
                    commandFits: Self.commandFits(p), onAllow: onAllow, onDeny: onDeny, onView: onView)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(fill))
        // 选中时关光：桥会把光在终端边缘切断；琥珀改由输入框锁定行承担
        // Native style: no glow (first-party lists don't glow); the orange outline carries "needs you"
        .background(NeedsYouGlow(active: needsYou && !selected && !inSplit && !Theme.native))
        .overlay(shape.strokeBorder(edge, lineWidth: 1))
        .overlay {
            if let e = neighborGlow {
                shape.strokeBorder(
                    LinearGradient(
                        stops: [
                            .init(color: Theme.amber.opacity(0.22), location: 0),
                            .init(color: Theme.amber.opacity(0), location: 0.4),
                        ],
                        startPoint: e == .top ? .top : .bottom,
                        endPoint: e == .top ? .bottom : .top),
                    lineWidth: 1)
                    .transition(.opacity)
            }
        }
        .contentShape(shape)
        .animation(.easeOut(duration: 0.12), value: hovered)
        .animation(.easeOut(duration: 0.3), value: neighborGlow)
    }

    /// 第 3 行：它在做什么 / 在问什么 / 做完了什么。全部墨色
    @ViewBuilder
    private var detailLine: some View {
        switch session.status {
        case .working:
            if let a = session.activity {
                toolLine(a.verb, a.target, truncation: .middle)
            } else {
                Text(L("Thinking…"))
                    .font(Theme.ui(12))
                    .foregroundStyle(Theme.t3)
            }
        case .needsYou:
            if let p = session.permission {
                toolLine(p.tool, p.command, truncation: .tail)
                    .help(p.command)
            } else if let q = session.question {
                Text(q)
                    .font(Theme.ui(12))
                    .foregroundStyle(Theme.t2)
                    .lineLimit(1)
                    .help(q)
            }
        case .done:
            HStack(spacing: 6) {
                Text("✓")
                    .font(Theme.code(11, 600))
                    .foregroundStyle(Theme.t2)
                Text(session.summary ?? "")
                    .font(Theme.ui(12))
                    .foregroundStyle(Theme.t2)
                    .lineLimit(1)
            }
        case .stopped:
            Text(session.summary ?? "")
                .font(Theme.ui(12))
                .foregroundStyle(Theme.t2)
                .lineLimit(1)
        }
    }

    /// 第 3 行文字列宽：卡宽 − 左右内边距 − 吉祥物列 − 间距
    private static var detailWidth: CGFloat { Theme.sidebarWidth - 24 - 45 - 12 }

    /// 工具名 + 命令在第 3 行能不能完整显示（Commit Mono 11pt，工具名 600；native 是 SF Mono，按当前界面字号量）
    static func commandFits(_ p: PermissionRequest) -> Bool {
        Theme.textWidth(p.tool, size: 11, weight: 600, mono: true) + 7
            + Theme.textWidth(p.command, size: 11, weight: 400, mono: true) <= detailWidth
    }

    private func toolLine(_ tool: String, _ target: String, truncation: Text.TruncationMode) -> some View {
        HStack(spacing: 7) {
            Text(tool)
                .font(Theme.mono(11, 600))
                .foregroundStyle(Theme.t1)
            Text(target)
                .font(Theme.mono(11))
                .foregroundStyle(Theme.t2)
                .lineLimit(1)
                .truncationMode(truncation)
        }
    }
}

/// NEEDS YOU 的光：窄而亮，贴着卡边。宽而淡的光在有色壁纸上必然发浑（v3 截图取样彩度只剩 16%）。
/// 常亮时距卡边 0 / 4 / 8 / 14pt 的透明度是 0.42 / 0.30 / 0.14 / 0.03，16pt 外为 0；普通混合。
/// 用 1pt 一圈的细线叠出来，不用模糊滤镜：没有离屏开销，截图和真机一致。
/// 进入时 0 → 峰值（280ms）再落回常亮（900ms），只演一次；离开（多半是刚批准）180ms 收回。
struct NeedsYouGlow: View {
    let active: Bool
    @State private var level = 0.0

    /// 常亮相对峰值的比例
    private static let rest = 0.625
    private static let reach: CGFloat = 16

    /// 常亮时的衰减曲线（距离 pt → α）
    private static let falloff: [(CGFloat, Double)] = [(0, 0.42), (4, 0.30), (8, 0.14), (14, 0.03), (16, 0)]

    private static func alpha(at d: CGFloat) -> Double {
        for i in 1..<falloff.count where d <= falloff[i].0 {
            let (d0, a0) = falloff[i - 1], (d1, a1) = falloff[i]
            return a0 + (a1 - a0) * Double((d - d0) / (d1 - d0))
        }
        return 0
    }

    /// 峰值下每一圈的透明度（常亮 = 峰值 × rest）
    private static let rings: [(distance: CGFloat, alpha: Double)] = stride(from: 0.5, to: reach, by: 1).map {
        (CGFloat($0), alpha(at: CGFloat($0)) / rest)
    }

    var body: some View {
        Canvas { gc, size in
            let card = CGRect(origin: .zero, size: size).insetBy(dx: Self.reach, dy: Self.reach)
            for ring in Self.rings {
                let rect = card.insetBy(dx: -ring.distance, dy: -ring.distance)
                let path = RoundedRectangle(
                    cornerRadius: Theme.islandRadius + ring.distance, style: .continuous
                ).path(in: rect)
                gc.stroke(path, with: .color(Theme.amber.opacity(min(ring.alpha, 1))), lineWidth: 1)
            }
        }
        .padding(-Self.reach)
        .opacity(level)
        .allowsHitTesting(false)
        .onAppear { if active { enter() } }
        .onChange(of: active) { _, on in on ? enter() : exit() }
    }

    private func enter() {
        if Motion.reduced || ReviewMode.isOn {
            withAnimation(.easeOut(duration: ReviewMode.isOn ? 0 : 0.15)) { level = Self.rest }
            return
        }
        withAnimation(.easeOut(duration: 0.28)) { level = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
            guard level > 0.5 else { return }
            withAnimation(.easeInOut(duration: 0.9)) { level = Self.rest }
        }
    }

    private func exit() {
        withAnimation(.easeIn(duration: Motion.reduced ? 0.15 : 0.18)) { level = 0 }
    }
}

/// 没选中的 NEEDS YOU 卡上的权限块：两个按钮（说明文字去掉了：300pt 宽放不下，截断的半句没有信息量）。
/// 没有快捷键——免得用 ⌘↩ 批准一条没看过的命令；快捷键只属于选中的会话（输入框锁定行）。
/// 命令在上一行被截断时，不给「允许一次」，换成「查看」（选中这个会话，在锁定行看全再批）。
struct PermissionBlock: View {
    let commandFits: Bool
    var onAllow: () -> Void
    var onDeny: () -> Void
    var onView: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            Button(L("Deny"), action: onDeny).buttonStyle(SecondaryButtonStyle(minWidth: 52))
            if commandFits {
                Button(L("Allow Once"), action: onAllow).buttonStyle(PrimaryButtonStyle(minWidth: 72))
            } else {
                Button(L("View"), action: onView).buttonStyle(PrimaryButtonStyle(minWidth: 72))
                    .help(L("The command is too long to show on the card. Select this session to see it in full before approving"))
            }
        }
        .padding(.leading, 57)
    }
}

/// 位置图：16×11，画出当前布局的格子，自己那格填实（UI-PLAN-split.md 第 4 节）。格子按比例缩，缝 1 pt
struct PositionMap: View {
    let map: SplitMap

    var body: some View {
        Canvas { gc, _ in
            for (i, r) in map.rects.enumerated() {
                let path = RoundedRectangle(cornerRadius: 1, style: .continuous).path(in: r.insetBy(dx: 0.25, dy: 0.25))
                if i == map.mine {
                    gc.fill(path, with: .color(Theme.t1))
                } else {
                    gc.stroke(path, with: .color(Theme.t3), lineWidth: 0.5)
                }
            }
        }
        .frame(width: 16, height: 11)
    }
}

/// 卡片上改名的文本框：↩ 改好，Esc 不改了（KeyRouter 接 Esc）。改的是显示的名字（hc 标签 `islet.title`）
struct RenameField: View {
    @Binding var text: String
    var onCommit: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.plain)
            .font(Theme.code(13, 600))
            .foregroundStyle(Theme.t1)
            .focused($focused)
            .onSubmit(onCommit)
            .padding(.horizontal, 4)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Theme.ink(0.10)))
            .onAppear { focused = true }
    }
}
