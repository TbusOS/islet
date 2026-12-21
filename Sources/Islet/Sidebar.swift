import AppKit
import IsletKit
import SwiftUI

/// 侧栏没有自己的面板：卡片直接浮在毛玻璃底板上，额度坞压在列表底部。
/// 卡片顺序固定；选中的卡永远留在列表里，即使当前筛选把它这一类藏起来了。
struct SidebarColumn: View {
    @ObservedObject var model: AppModel
    let topInset: CGFloat

    private var visible: [Session] { model.visibleCards }

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView {
                VStack(spacing: Theme.gap) {
                    let list = visible
                    ForEach(Array(list.enumerated()), id: \.element.id) { i, s in
                        card(s, neighborGlow: neighborGlow(list, i))
                    }
                    if model.newSession != nil {
                        // 新建会话时侧栏末尾一张虚线卡（UI-PLAN-v5 B）
                        PlaceholderCard(text: L("New session · pick a folder, write the first message"))
                    } else if list.isEmpty {
                        PlaceholderCard(text: model.sessions.isEmpty
                            ? (model.mode == .real ? L("No sessions on the host yet") : L("No host yet"))
                            : L("No sessions here"))
                    }
                }
            }
            // 第一张卡顶在 y = topInset + 2（窗口坐标 54），它的上内凹圆角正好接上终端标题条的分隔线
            .contentMargins(.top, topInset + 2 - Theme.gap, for: .scrollContent)
            .contentMargins(.bottom, Theme.dockHeight + Theme.gap * 2 + (model.demoTour ? DemoBanner.height + Theme.gap : 0), for: .scrollContent)
            .scrollIndicators(.never)
            .scrollClipDisabled()
            .scrollEdgeEffectStyle(.soft, for: .top)
            // 用 transform 合并，不能用 anchorPreference：后者会覆盖子视图（选中卡片）上报的位置
            .transformAnchorPreference(key: BridgeAnchors.self, value: .bounds) { value, anchor in
                value["list"] = anchor
            }
            .overlayPreferenceValue(NeedsYouAnchors.self) { anchors in
                OffscreenGlow(anchors: anchors, topInset: topInset)
            }

            VStack(spacing: Theme.gap) {
                // 第 5 步：从空状态点「先看演示」进来的，坞上面一张说明卡（放这里不挡终端的标题条）
                if model.demoTour {
                    DemoBanner(model: model)
                }
                // 额度和主机读数都来自主机：还没有主机时不显示坞
                if let host = model.host {
                    // 真实模式：主机上 `claude -p /usage` 读到的；还没读到时只有主机行
                    QuotaDock(host: host, windows: model.quotaWindows, model: model)
                }
            }
        }
        .frame(width: Theme.sidebarWidth)
    }

    /// 紧挨着的卡在等你：朝向它的那条边借一点琥珀光
    private func neighborGlow(_ list: [Session], _ i: Int) -> Edge? {
        guard list[i].status != .needsYou else { return nil }
        if i > 0, list[i - 1].status == .needsYou { return .top }
        if i + 1 < list.count, list[i + 1].status == .needsYou { return .bottom }
        return nil
    }

    private func card(_ s: Session, neighborGlow: Edge?) -> some View {
        SessionCard(
            session: s,
            selected: s.id == model.highlighted,
            hovered: model.hovered == s.id,
            neighborGlow: neighborGlow,
            onAllow: { model.allow(s.id) },
            onDeny: { model.deny(s.id) },
            onView: { select(s.id) },
            splitMap: model.splitMap(for: s.id),
            hasDraft: !(model.drafts[s.id] ?? "").isEmpty || !(model.tray[s.id] ?? []).isEmpty,
            renaming: model.renaming?.id == s.id ? Binding(get: { model.renaming?.text ?? "" }, set: { model.renaming?.text = $0 }) : nil,
            onRenameBegin: { model.beginRename(s.id) },
            onRenameCommit: { model.commitRename() })
            .anchorPreference(key: BridgeAnchors.self, value: .bounds) {
                s.id == model.highlighted ? ["card": $0] : [:]
            }
            .anchorPreference(key: NeedsYouAnchors.self, value: .bounds) {
                s.status == .needsYou ? [s.id: $0] : [:]
            }
            .onHover { inside in
                if inside {
                    model.hovered = s.id
                } else if model.hovered == s.id {
                    model.hovered = nil
                }
            }
            // ⌘ 点卡片：不在分屏区就加一格，已在分屏区就收起那一格（UI-PLAN-split.md 第 2 节）
            .onTapGesture {
                if NSEvent.modifierFlags.contains(.command) {
                    model.toggleInSplit(s.id)
                } else {
                    select(s.id)
                }
            }
            .contextMenu {
                Button(L("Open on the Right")) { model.openInSplit(s.id, axis: .horizontal) }
                Button(L("Open Below")) { model.openInSplit(s.id, axis: .vertical) }
                if let p = model.layout.pane(showing: s.id), !model.layout.isSingle {
                    Divider()
                    Button(L("Close Pane")) { model.closePane(p) }
                }
                if model.mode == .real {
                    Divider()
                    Button(L("Rename")) { model.beginRename(s.id) }
                    if s.ended {
                        Button(L("Resume")) { model.continueSession(s.id) }
                        Button(L("Archive")) { model.archive(s.id) }
                    } else {
                        Button(L("End Session…")) { model.endSession(s.id, confirm: true) }
                        Button(L("End and Archive…")) { model.archive(s.id) }
                    }
                }
            }
    }

    private func select(_ id: String) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            model.selection = id
        }
    }
}

/// 列表里一张卡都没有时：82 高的虚线空卡，一句话。字不直接写在玻璃底板上
struct PlaceholderCard: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Theme.ui(12))
            .foregroundStyle(Theme.t3)
            .frame(maxWidth: .infinity)
            .frame(height: Theme.cardHeight)
            .background(
                RoundedRectangle(cornerRadius: Theme.islandRadius, style: .continuous)
                    .fill(Theme.smoke))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.islandRadius, style: .continuous)
                    .strokeBorder(Theme.ink(0.22), style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
    }
}

// MARK: - 屏幕外的 NEEDS YOU

struct NeedsYouAnchors: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] = [:]

    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

/// 等你的卡滚出视野时，在列表上沿或额度坞上沿亮一个 96×24 的半椭圆光，告诉你"那边还有一个"
struct OffscreenGlow: View {
    let anchors: [String: Anchor<CGRect>]
    let topInset: CGFloat

    var body: some View {
        GeometryReader { proxy in
            let rects = anchors.values.map { proxy[$0] }
            let top = topInset - Theme.gap
            let bottom = proxy.size.height - Theme.dockHeight - Theme.gap
            let above = rects.contains { $0.maxY < top + 24 }
            let below = rects.contains { $0.minY > bottom - 24 }
            ZStack {
                halfEllipse(up: false)
                    .position(x: proxy.size.width / 2, y: top)
                    .opacity(above ? 1 : 0)
                halfEllipse(up: true)
                    .position(x: proxy.size.width / 2, y: bottom)
                    .opacity(below ? 1 : 0)
            }
            .animation(.easeOut(duration: 0.25), value: above)
            .animation(.easeOut(duration: 0.25), value: below)
        }
        .allowsHitTesting(false)
    }

    private func halfEllipse(up: Bool) -> some View {
        Ellipse()
            .fill(RadialGradient(
                colors: [Theme.amber.opacity(0.55), Theme.amber.opacity(0)],
                center: .center, startRadius: 0, endRadius: 48))
            .frame(width: 96, height: 48)
            .frame(width: 96, height: 24, alignment: up ? .top : .bottom)
            .clipped()
            .offset(y: up ? -12 : 12)
            // plusLighter washes out to white on a light background
            .blendMode(Theme.native ? .normal : .plusLighter)
    }
}

// MARK: - 顶区：筛选条（同时是全局状态读数）+ 新建

struct FilterBar: View {
    @ObservedObject var model: AppModel
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 0) {
            ForEach(SessionFilter.allCases) { f in
                segment(f)
            }
        }
        .padding(.horizontal, 3)
        .frame(height: Theme.s(28))
        .islandGlass(Capsule(), interactive: true)
    }

    @ViewBuilder
    private func lamp(_ f: SessionFilter, count: Int) -> some View {
        let shape = Circle()
        let d = Theme.lampSize
        switch f {
        case .all:
            EmptyView()
        case .needsYou:
            shape.fill(count > 0 ? Theme.amber : Theme.ink(0.2)).frame(width: d, height: d)
        case .working:
            shape.fill(count > 0 ? Theme.working : Theme.ink(0.2)).frame(width: d, height: d)
        case .done:
            // 有未读是蓝，全读过是空心
            if model.sessions.contains(where: { $0.status == .done && $0.unread }) {
                shape.fill(Theme.doneUnread).frame(width: d, height: d)
            } else {
                shape.strokeBorder(Theme.ink(0.5), lineWidth: 1).frame(width: d, height: d)
            }
        case .stopped:
            shape.fill(count > 0 ? Theme.danger : Theme.ink(0.2)).frame(width: d, height: d)
        }
    }

    private func segment(_ f: SessionFilter) -> some View {
        let active = model.filter == f
        let count = model.sessions.filter(f.matches).count
        return Button {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                model.filter = f
            }
        } label: {
            HStack(spacing: 5) {
                if f == .all {
                    Text("ALL")
                }
                lamp(f, count: count)
                Text("\(count)")
                    .foregroundStyle(count == 0 ? Theme.t4 : (active ? Theme.t1 : Theme.t2))
            }
            .readout(.label)
            .foregroundStyle(active ? Theme.t1 : Theme.t2)
            .frame(width: Theme.s(f == .all ? 48 : 38), height: Theme.s(22))
            .background {
                if active {
                    Capsule()
                        .fill(Theme.ink(0.16))
                        .matchedGeometryEffect(id: "segment", in: ns)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(helpText(f))
    }

    private func helpText(_ f: SessionFilter) -> String {
        switch f {
        case .all: return L("All Sessions")
        case .needsYou: return L("Needs You")
        case .working: return L("Working")
        case .done: return L("Done")
        case .stopped: return L("Stopped")
        }
    }
}

struct NewSessionButton: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Button { model.beginNewSession() } label: {
            Image(systemName: "plus")
                .font(.system(size: Theme.s(13), weight: .medium))
                .foregroundStyle(Theme.t1)
                .frame(width: Theme.s(28), height: Theme.s(28))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .islandGlass(Circle(), interactive: true)
        .help(L("New session ⌘N"))
    }
}

// MARK: - 额度坞（账号级：5 小时 + 每周）

/// 平时只有读数：`2H24M`、`THU 09:00`。坞里一出现中文，就是在跟你说话。
struct QuotaDock: View {
    let host: HostInfo
    let windows: [QuotaWindow]
    var model: AppModel? = nil
    @State private var showDetail = false

    private var latencyColor: Color {
        host.latencyMs < 400 ? Theme.t3 : (host.latencyMs < 800 ? Theme.t1 : Theme.danger)
    }

    /// 连不上的具体原因（第 5 步）：只在没连上时显示
    private var problem: HostProblem? {
        host.state == .online ? nil : model?.hostProblem
    }

    /// 主机灯：在线实心、连接中半亮、断线空心、认证或服务出错红。主机级的问题只在这里报一次红
    @ViewBuilder
    private var hostLamp: some View {
        let shape = Circle()
        let d = Theme.lampSize
        if let p = problem, !p.retryHelps {
            shape.fill(Theme.danger).frame(width: d, height: d)
        } else {
            switch host.state {
        case .online: shape.fill(Theme.ink(0.92)).frame(width: d, height: d)
        case .connecting: shape.fill(Theme.ink(0.45)).frame(width: d, height: d)
        case .offline: shape.strokeBorder(Theme.ink(0.6), lineWidth: 1).frame(width: d, height: d)
        case .failed: shape.fill(Theme.danger).frame(width: d, height: d)
        }
        }
    }

    /// 右侧读数：在线时是延迟；连不上有原因时写原因（重试也好不了的用红字）；其余是中文状态词
    @ViewBuilder
    private var hostReading: some View {
        if let p = problem, host.state != .connecting {
            // In English, uppercase like the other readouts
            Text(Localization.shared.isChinese ? p.short : p.short.uppercased())
                .readout(.word)
                .foregroundStyle(p.retryHelps ? Theme.t2 : Theme.danger)
                .lineLimit(1)
                .fixedSize()
        } else {
        switch host.state {
        case .online:
            Text("\(host.latencyMs)MS").readout(.value).foregroundStyle(latencyColor)
        case .connecting:
            Text(L("CONNECTING")).readout(.word).foregroundStyle(Theme.t2)
        case .offline:
            Text(L("OFFLINE")).readout(.word).foregroundStyle(Theme.t2)
        case .failed:
            Text(L("OFFLINE")).readout(.word).foregroundStyle(Theme.danger)
        }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(windows, id: \.label) { w in
                QuotaRow(window: w)
            }

            HStack(spacing: 6) {
                hostLamp
                Text(host.name.uppercased())
                    .foregroundStyle(Theme.t3)
                    .lineLimit(1)
                Text(host.transport.tag)
                    .foregroundStyle(Theme.t4)
                Spacer()
                hostReading
            }
            .readout(.value)
            .frame(height: Theme.s(14))
        }
        .padding(.horizontal, Theme.s(14))
        .padding(.vertical, Theme.s(13))
        .frame(width: Theme.sidebarWidth, height: Theme.dockHeight, alignment: .top)
        .contentShape(Rectangle())
        .islandGlass(RoundedRectangle(cornerRadius: Theme.islandRadius, style: .continuous))
        .onTapGesture { showDetail.toggle() }
        // 开发脚本的 dock-detail：打开这个弹层（截主机问题那一段）
        .onReceive(NotificationCenter.default.publisher(for: DevScript.dockDetail)) { n in showDetail = (n.object as? Bool) ?? true }
        .popover(isPresented: $showDetail, arrowEdge: .trailing) {
            QuotaDetail(host: host, windows: windows, model: model)
        }
        .help(L("Click for usage details"))
    }
}

struct QuotaRow: View {
    let window: QuotaWindow

    private var critical: Bool { window.used >= 0.95 }

    /// Column widths: label 22, bar 136, percent 34, right column 76, gaps 8 → 292 = the dock's inner width
    /// (sidebar 320 − 2 × 14). The right column grew from 64 to 76 so "26H40M LEFT" fits (DESIGN.md §25)
    var body: some View {
        HStack(spacing: Theme.s(8)) {
            Text(window.label)
                .readout(.label)
                .foregroundStyle(Theme.t3)
                .frame(width: Theme.s(22), alignment: .leading)
                .help(window.age.map { L("Read %@", $0) } ?? "")
            Meter(
                value: window.used, width: Theme.s(136), height: 6,
                color: critical ? Theme.danger : Theme.ink(0.60),
                aheadColor: critical ? Theme.danger : Theme.amber,
                cursor: window.elapsed)
            Text("\(Int((window.used * 100).rounded()))%")
                .readout(.figure)
                .foregroundStyle(critical ? Theme.danger : Theme.t1)
                .frame(width: Theme.s(34), alignment: .trailing)
            resetColumn
                .frame(width: Theme.s(76), alignment: .trailing)
        }
        .frame(height: Theme.s(14))
        // 读数过期（超过 10 分钟没读到、或断线）：整行变暗，右边写多久以前
        .opacity(window.stale ? 0.45 : 1)
    }

    /// 平时是重置时间；按当前速度会在重置前用完时，换成"40M 用完"；用完后是"1H12M 恢复"
    @ViewBuilder
    private var resetColumn: some View {
        if window.stale, let age = window.age {
            Text(Localization.shared.isChinese ? age : age.uppercased())
                .readout(.word)
                .foregroundStyle(Theme.t3)
                .lineLimit(1)
        } else if window.used >= 1 {
            // Chinese reads “1H12M 恢复”, English “BACK 1H12M” (DESIGN.md §23)
            HStack(spacing: 4) {
                if !Localization.shared.isChinese { Text(L("BACK")).readout(.word) }
                Text(window.reset).readout(.time)
                if Localization.shared.isChinese { Text(L("BACK")).readout(.word) }
            }
            .foregroundStyle(Theme.danger)
            .lineLimit(1)
        } else if let m = window.minutesUntilExhausted {
            HStack(spacing: 4) {
                Text(formatMinutes(m)).readout(.time)
                Text(L("LEFT")).readout(.word)
            }
            .foregroundStyle(Theme.amber)
            .lineLimit(1)
        } else {
            Text(window.reset)
                .readout(.time)
                .foregroundStyle(Theme.t3)
                .lineLimit(1)
        }
    }
}

/// 点击额度坞的弹层：完整句子、精确重置时间、套餐
struct QuotaDetail: View {
    let host: HostInfo
    let windows: [QuotaWindow]
    var model: AppModel? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("Claude Usage"))
                .font(Theme.ui(13, .semibold))
                .foregroundStyle(Theme.t1)

            ForEach(windows, id: \.label) { w in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(w.label == "5H" ? L("5-hour window") : L("Weekly window"))
                            .font(Theme.ui(12, .semibold))
                            .foregroundStyle(Theme.t1)
                        Spacer()
                        Text(L("%@%% used", Int((w.used * 100).rounded())))
                            .font(Theme.ui(12).monospacedDigit())
                            .foregroundStyle(Theme.t2)
                    }
                    Text(w.detail ?? L("Resets %@; %@%% of the window has passed", w.reset, Int((w.elapsed * 100).rounded())))
                        .font(Theme.ui(12).monospacedDigit())
                        .foregroundStyle(Theme.t3)
                    if let m = w.minutesUntilExhausted {
                        Text(L("At this rate it runs out in about %@ min, before the reset", Int(m.rounded())))
                            .font(Theme.ui(12, .medium).monospacedDigit())
                            .foregroundStyle(Theme.amber)
                    }
                }
            }

            Divider().overlay(Theme.ink(0.1))

            if let model, model.mode == .real {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.quotaStatusLine)
                    Text(host.state == .online
                         ? L("Host %@ · %@ · %@ · round trip %@ms", host.name, host.transport.label, host.address, host.latencyMs)
                         : L("Host %@ · %@ · %@", host.name, host.transport.label, host.address))
                    // 有具体问题时下面的问题块已经说了原因，原始状态不再重复一遍
                    if host.state == .online || model.hostProblem == nil {
                        Text(model.hostReason.isEmpty ? L("State %@", host.state.rawValue) : L("State %@ · %@", host.state.rawValue, model.hostReason))
                    }
                }
                .font(Theme.ui(12).monospacedDigit())
                .foregroundStyle(Theme.t3)
                if host.state != .online, let p = model.hostProblem {
                    HostProblemBlock(problem: p, model: model, compact: true)
                } else {
                    // Same as HostProblemBlock: in English the main button gets its own row so the row fits the popover
                    let links = HStack {
                        Button(L("Check Connection…")) { model.openFix() }
                            .buttonStyle(PlainTextButtonStyle())
                        Button(L("Host Settings…")) { SettingsNav.shared.open(.hosts) }
                            .buttonStyle(PlainTextButtonStyle())
                    }
                    let layout = Localization.shared.isChinese ? AnyLayout(HStackLayout()) : AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                    layout {
                        if host.state != .online {
                            Button(L("Reconnect Now")) { model.backend?.retryNow() }
                                .buttonStyle(SecondaryButtonStyle())
                        }
                        links
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("Plan Ultra · usage tier Max 20x"))
                    Text(L("Extra usage is off: when the limit runs out you're rate-limited, not charged"))
                    Text(L("Host %@ · %@ · %@ · round trip %@ms", host.name, host.transport.label, host.address, host.latencyMs))
                }
                .font(Theme.ui(12).monospacedDigit())
                .foregroundStyle(Theme.t3)
            }
        }
        .padding(16)
        .frame(width: Theme.s(320))
    }
}
