import AppKit
import IsletKit
import SwiftUI

/// 右边整块：一格（单屏）或几格（分屏，UI-PLAN-split.md、DESIGN.md 第 16、18 节）。从下到上四层：
/// 1. 每格的黑底和标题条（SwiftUI）；
/// 2. 终端（AppKit 的 `TerminalStage`）：按格摆位置、裁切，挪格子、分屏、拖分隔线都不重建视图；
/// 3. 压在终端上的：描边、输入条、批准条、选人列表、草稿渐暗；
/// 4. 分隔线（AppKit，能拖）、拖动时的读数、断线胶囊。
/// 单屏时输入框还是底部那条玻璃（叠在最上面）。
struct StageView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            stage(size)
                .onAppear { model.stageSize = size }
                .onChange(of: size) { _, s in model.stageSize = s }
        }
    }

    private var real: Bool { model.mode == .real }

    private var disconnected: Bool { real && model.offlineSince != nil && model.host?.state != .online }

    private func area(_ size: CGSize, single: Bool) -> CGRect {
        CGRect(x: 0, y: 0, width: size.width, height: max(0, size.height - (single ? Theme.composerHeight + Theme.gap : 0)))
    }

    private func session(_ id: String?) -> Session? {
        guard let id else { return nil }
        return model.sessions.first { $0.id == id }
    }

    /// 草稿非空、且会话不在等权限、不在直通模式时，终端底部渐暗（单屏）
    private func terminalDimmed(_ s: Session) -> Bool {
        let hasDraft = !(model.drafts[s.id] ?? "").isEmpty
        return hasDraft && s.status != .needsYou && !model.passthrough
    }

    @ViewBuilder
    private func stage(_ size: CGSize) -> some View {
        let live = model.displayLayout
        let single = live.isSingle
        let committed = model.layout
        let zoom = model.isZoomed && model.pendingPane == nil
        let liveFrames = live.frames(in: area(size, single: single), gap: Theme.gap, zoom: zoom)
        let commitFrames = committed.frames(in: area(size, single: committed.isSingle), gap: Theme.gap, zoom: zoom)
        let shown = live.order.filter { liveFrames[$0] != nil }
        // 单屏且没有选中的会话：真实模式画「点左边的卡片」，没有主机时画空状态（和原来一样）
        let noSelection = single && model.selected == nil && model.newSession == nil

        ZStack(alignment: .topLeading) {
            // 1. 黑底和标题条
            if noSelection {
                Group {
                    if real { RealStage(model: model) } else { EmptyStage(model: model) }
                }
                .frame(width: size.width, height: size.height)
            } else {
                ForEach(shown, id: \.self) { id in
                    paneBase(id, live: live, rect: liveFrames[id]!, single: single, zoomCount: zoom ? committed.panes.count : nil)
                }
            }

            // 2. 终端
            if real {
                TerminalStage(boxes: model.boxes,
                              slots: slots(live: live, liveFrames: liveFrames, committed: committed, commitFrames: commitFrames, single: single),
                              dimmed: disconnected,
                              onMouseDown: { addr in model.focusSession(addr) })
                    .frame(width: size.width, height: size.height)
            }

            // 3. 压在终端上的
            if !noSelection {
                ForEach(shown, id: \.self) { id in
                    paneTop(id, live: live, rect: liveFrames[id]!, single: single)
                }
            }

            // 4. 分隔线、读数、胶囊
            if !single && !zoom {
                ForEach(live.dividers(in: area(size, single: false), gap: Theme.gap), id: \.path) { d in
                    divider(d)
                }
            }
            if let label = model.dragLabel,
               let d = live.dividers(in: area(size, single: false), gap: Theme.gap).first(where: { $0.path == label.path }) {
                DragReadout(label: label)
                    .position(x: d.rect.midX, y: d.axis == .horizontal ? d.rect.minY + 64 : d.rect.midY)
                    .allowsHitTesting(false)
            }
            if disconnected, let host = model.host, !noSelection {
                let top: CGFloat = single ? Theme.titleStripHeight + 1 + 12 + 14 : 12 + 14
                DisconnectCapsule(host: host, reason: model.hostReason, since: model.offlineSince, retryAt: model.retryAt,
                                  problem: model.hostProblem,
                                  onRetry: { model.backend?.retryNow() }, onFix: { model.openFix() })
                    .position(x: size.width / 2, y: top)
                    .transition(.opacity)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .animation(.easeOut(duration: 0.2), value: disconnected)
        .overlay(alignment: .topTrailing) {
            // 第 4 步：从主机取回的文件
            if model.mode == .real, !model.fetched.isEmpty {
                FetchedPanel(model: model)
                    .padding(.top, Theme.titleStripHeight + 8)
                    .padding(.trailing, 12)
            }
        }
        .overlay(alignment: .bottom) {
            // 单屏：底部那条玻璃输入框（多行时向上叠在终端下沿），和原来一样
            if single, model.newSession != nil {
                NewSessionBar(model: model)
            } else if single, !noSelection, let s = model.selected, model.pendingPane == nil {
                Composer(session: s, model: model)
            }
        }
    }

    // MARK: 第 1 层

    @ViewBuilder
    private func paneBase(_ id: Int, live: PaneLayout, rect: CGRect, single: Bool, zoomCount: Int?) -> some View {
        let pane = live.panes[id]
        // 单屏用 `selected`（演示模式里焦点格的会话不在列表时退回第一个，和原来一样）
        let s = single ? model.selected : session(pane?.session)
        Group {
            if let f = model.newSession, f.pane == id {
                EmptyPane(title: L("New session · %@", model.host?.name ?? L("host")), focused: true, feedback: model.paneFeedback[id],
                          single: single, onClose: { model.closeNewSession("点了 ×") })
            } else if let s {
                TerminalIsland(
                    session: s, dimmed: single && terminalDimmed(s), real: real,
                    hasTerminal: model.boxes.contains { $0.address == s.id },
                    pane: single ? nil : PaneStrip(
                        dot: s.mascotColor, focused: id == live.focus,
                        tight: tightReadout(rect), zoom: zoomCount.map { "1/\($0)" },
                        passthrough: pane?.passthrough == true && id == model.layout.focus,
                        feedback: model.paneFeedback[id]),
                    // 单屏没有格的反馈位：标题条的提示位兼作反馈（第 4 步：复制了几个字、取回了什么）
                    hint: model.escHint[s.id] != nil ? L("Press Esc again to interrupt") : (single ? model.paneFeedback[id] : nil),
                    onClosePane: { model.closePane(id) },
                    onZoomChip: { model.toggleZoom() },
                    drawsStroke: single && !real,
                    reportsAnchor: single)
            } else {
                EmptyPane(title: emptyTitle(id, pane: pane), focused: id == live.focus, feedback: model.paneFeedback[id],
                          single: single, onClose: { model.closePane(id) })
            }
        }
        .frame(width: rect.width, height: rect.height)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { if !single { model.toggleZoom() } }
        .onTapGesture { if !single { model.focusPane(id) } }
        .onHover { inside in
            guard !single, let sid = pane?.session else { return }
            if inside { model.hovered = sid } else if model.hovered == sid { model.hovered = nil }
        }
        .position(x: rect.midX, y: rect.midY)
        // 布局动画不带动格：格和终端一步到位（终端视图本来就不跟 SwiftUI 动画走）
        .transaction { if !single { $0.animation = nil } }
    }

    private func emptyTitle(_ id: Int, pane: PaneLayout.Pane?) -> String {
        if let s = pane?.session {
            let name = model.restoredNames[s] ?? s
            return model.host?.state == .online ? name : L("Connecting · %@", name)
        }
        return id == model.pendingPane ? L("New pane") : L("Empty pane")
    }

    /// 偏挤（60–79 列或 12–15 行）的格在标题条多一个读数；舒适的不显示
    private func tightReadout(_ rect: CGRect) -> String? {
        let m = model.metrics
        guard m.fit(rect.size) != .comfortable else { return nil }
        let g = m.grid(for: rect.size)
        return "\(g.cols)×\(g.rows)"
    }

    // MARK: 第 2 层：终端摆在哪

    /// 外框按临时布局（拖动中、⌘D 没选人时），终端视图的大小按定下来的布局：两者不同 = 只在本机裁切
    private func slots(live: PaneLayout, liveFrames: [Int: CGRect], committed: PaneLayout, commitFrames: [Int: CGRect],
                       single: Bool) -> [String: TerminalSlot] {
        var out: [String: TerminalSlot] = [:]
        let chrome = Theme.titleStripHeight + 1
        for id in live.order {
            guard let lr = liveFrames[id], let addr = committed.panes[id]?.session, live.panes[id]?.session == addr else { continue }
            // 新建会话占着这一格：终端先藏起来（不改尺寸）
            if model.newSession?.pane == id { continue }
            let cr = commitFrames[id] ?? lr
            let s = session(addr)
            let bar = !single && s.map { hasBar($0, focus: id == live.focus) } ?? false
            let viewH = max(0, cr.height - chrome)
            let up = bar ? shift(addr, viewHeight: viewH, blocked: s.map { $0.permission != nil || $0.question != nil } ?? false) : 0
            Self.lastShift[addr] = Int(up.rounded())
            out[addr] = TerminalSlot(
                clip: CGRect(x: lr.minX, y: lr.minY + chrome, width: lr.width, height: max(0, lr.height - chrome)),
                size: CGSize(width: cr.width, height: viewH),
                shift: up,
                passthrough: committed.panes[id]?.passthrough == true && id == committed.focus)
        }
        return out
    }

    /// 输入条 40 + 下边距 6：有输入条或批准条的格，终端画面最多上移这么多（行列数不变，UI-PLAN-split.md 第 3 节修正 1）
    static let barShift: CGFloat = 46
    /// 开发用：`--dev-bar-shift-fixed` 回到第 2 步的做法（一律上移 46），截修改前后的对比图
    static let fixedShift = CommandLine.arguments.contains("--dev-bar-shift-fixed")
    /// 开发脚本 `layout` 打出来看：每个终端上一次画的时候上移了几 pt
    static var lastShift: [String: Int] = [:]

    /// 第 3 步第 7 条：只在内容会被输入条盖住时上移，移到刚好露出来为止（DESIGN.md 第 19 节）。
    /// 「内容」平时是光标所在行（Claude Code 的输入行；它下面的状态行被输入条盖住没关系，islet 的输入条就是来顶替它的）；
    /// 在等批准、在问问题时是最后一行有字的（对话框的选项要全露出来）
    private func shift(_ addr: String, viewHeight: CGFloat, blocked: Bool) -> CGFloat {
        if Self.fixedShift { return Self.barShift }
        guard let e = model.contentRows[addr] else { return 0 }
        return BarShift.needed(contentRows: blocked ? e.last : e.cursor, cellHeight: model.cellSize.height, padTop: 12,
                               viewHeight: viewHeight, bar: Self.barShift)
    }

    // MARK: 第 3 层

    @ViewBuilder
    private func paneTop(_ id: Int, live: PaneLayout, rect: CGRect, single: Bool) -> some View {
        let chrome = Theme.titleStripHeight + 1
        let term = CGRect(x: rect.minX, y: rect.minY + chrome, width: rect.width, height: max(0, rect.height - chrome))
        let pane = live.panes[id]
        let s = single ? model.selected : session(pane?.session)
        let shape = RoundedRectangle(cornerRadius: Theme.islandRadius, style: .continuous)
        let hovered = s != nil && model.hovered == s?.id && !single
        let barW = max(0, rect.width - 12)
        let isFocus = id == live.focus

        // 描边：压在终端视图上面（真实模式）；悬停卡片时这一格的描边变亮
        if real || !single {
            shape.strokeBorder(hovered ? Theme.edgeHover : Theme.edgeSolid, lineWidth: 1)
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .allowsHitTesting(false)
        }

        if single, real, let s {
            // 单屏的草稿渐暗：真实模式要压在终端视图上面
            DraftDim().opacity(terminalDimmed(s) ? 1 : 0)
                .animation(.easeInOut(duration: 0.15), value: terminalDimmed(s))
                .frame(width: term.width, height: 64)
                .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: Theme.islandRadius, bottomTrailingRadius: Theme.islandRadius,
                                                  style: .continuous))
                .position(x: term.midX, y: term.maxY - 32)
                .allowsHitTesting(false)
        }

        if let f = model.newSession, f.pane == id {
            // 新建会话：终端区显示「在哪」，底部那条写第一句话（单屏时那条在窗口底部）
            let panelH = single ? term.height : max(0, term.height - 58)
            NewSessionPanel(model: model, width: term.width)
                .frame(width: term.width - 2, height: panelH)
                .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: single ? Theme.islandRadius : 0,
                                                  bottomTrailingRadius: single ? Theme.islandRadius : 0, style: .continuous))
                .position(x: term.midX, y: term.minY + panelH / 2)
            if !single {
                NewSessionBar(model: model, compact: true, width: barW)
                    .frame(width: barW)
                    .frame(width: term.width, height: term.height, alignment: .bottom)
                    .padding(.bottom, 12)
                    .frame(width: term.width, height: term.height, alignment: .bottom)
                    .position(x: term.midX, y: term.midY + 6)
            }
        } else if !single {
            if s == nil || id == model.pendingPane {
                // 空格、⌘D 新分出来的格：选一个会话放进来
                if pane?.session == nil || id == model.pendingPane || model.host?.state == .online {
                    PanePicker(model: model, pane: id, pending: id == model.pendingPane, note: model.paneNotes[id], width: rect.width)
                        .frame(width: term.width, height: term.height)
                        .position(x: term.midX, y: term.midY)
                }
            } else if let s {
                let barTop = hasBar(s, focus: isFocus)
                    && shift(s.id, viewHeight: term.height, blocked: s.permission != nil || s.question != nil) > 0
                if barTop {
                    // 顶部 12 pt 渐隐：画面上移后最上面被裁掉的那一行不会切得太硬
                    LinearGradient(colors: [Theme.termSurface, Theme.termSurface.opacity(0)], startPoint: .top, endPoint: .bottom)
                        .frame(width: term.width - 2, height: 12)
                        .position(x: term.midX, y: term.minY + 6)
                        .allowsHitTesting(false)
                }
                Group {
                    if isFocus && model.pendingPane == nil {
                        Composer(session: s, model: model, compact: true, width: barW, maxHeight: term.height / 2)
                            .frame(width: barW)
                    } else if s.ended {
                        EndedBar(session: s, model: model)
                            .frame(width: barW)
                    } else if s.permission != nil || s.question != nil {
                        PaneAlertBar(session: s, model: model, width: barW)
                            .frame(width: barW)
                    }
                }
                .frame(width: term.width, height: term.height, alignment: .bottom)
                .padding(.bottom, 12)
                .frame(width: term.width, height: term.height, alignment: .bottom)
                .position(x: term.midX, y: term.midY + 6)
            }
        }
    }

    private func hasBar(_ s: Session, focus: Bool) -> Bool {
        (focus && model.pendingPane == nil) || s.permission != nil || s.question != nil || s.ended
    }

    // MARK: 第 4 层

    private func divider(_ d: PaneLayout.Divider) -> some View {
        // 缝本身 8 pt，两边各多 4 pt 可点（规格清单第 2 条）
        let hit = d.axis == .horizontal ? d.rect.insetBy(dx: -4, dy: 0) : d.rect.insetBy(dx: 0, dy: -4)
        let index = model.displayLayout.dividers(in: model.area(single: false), gap: Theme.gap).firstIndex { $0.path == d.path } ?? 0
        return DividerHandle(axis: d.axis, index: index,
                             onBegin: { model.dividerBegan(d) },
                             onDrag: { model.dividerMoved(by: $0) },
                             onEnd: { model.dividerEnded() },
                             onDoubleClick: { model.dividerDoubleClicked() })
            .frame(width: hit.width, height: hit.height)
            .position(x: hit.midX, y: hit.midY)
    }
}

// MARK: - 空格

/// 还没放会话的格：黑底、标题条（色点位置空着）
struct EmptyPane: View {
    let title: String
    let focused: Bool
    let feedback: String?
    let single: Bool
    let onClose: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.islandRadius, style: .continuous)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if !single {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: Theme.s(8), weight: .bold))
                            .foregroundStyle(Theme.t3)
                            .frame(width: Theme.s(12), height: Theme.s(12))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(L("Close pane ⌘W"))
                }
                Text(title)
                    .font(Theme.code(14, 600))
                    .foregroundStyle(focused ? Theme.t1 : Theme.t3)
                    .lineLimit(1)
                Spacer(minLength: 12)
                if let feedback {
                    Text(feedback).readout(.label).foregroundStyle(Theme.t2)
                }
            }
            .padding(.horizontal, 16)
            .frame(height: Theme.titleStripHeight)
            Rectangle().fill(Theme.ink(0.08)).frame(height: 1)
            Color.clear
        }
        .background(shape.fill(Theme.solid))
        .clipShape(shape)
    }
}

// MARK: - 选人列表

/// ⌘D 新分出来的格、空着的格：列出不在分屏区的会话（按急缓排），最后一项是新建（第 3 步做）
struct PanePicker: View {
    @ObservedObject var model: AppModel
    let pane: Int
    let pending: Bool
    let note: String?
    let width: CGFloat

    var body: some View {
        let choices = model.pickChoices
        let keyboard = model.activePickerPane == pane
        VStack(alignment: .leading, spacing: 4) {
            if let note {
                Text(note).font(Theme.ui(12)).foregroundStyle(Theme.t3).padding(.bottom, 4)
            }
            Text(pending ? L("Which session goes in the new pane") : L("Which session goes in this pane"))
                .font(Theme.ui(13, .semibold))
                .foregroundStyle(Theme.t1)
                .padding(.bottom, 4)
            ForEach(Array(choices.prefix(8).enumerated()), id: \.element.id) { i, s in
                Button {
                    model.pick(s.id, into: pane)
                } label: {
                    HStack(spacing: 8) {
                        Circle().fill(s.mascotColor).frame(width: Theme.lampSize, height: Theme.lampSize)
                        Text(s.name).font(Theme.code(12, 600)).foregroundStyle(Theme.t1).lineLimit(1)
                        Spacer(minLength: 8)
                        Text(s.status.label).readout(.label)
                            .foregroundStyle(s.status == .needsYou ? Theme.amber : Theme.t3)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: Theme.s(28))
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(keyboard && i == model.pickIndex ? Theme.ink(0.10) : Color.clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if choices.isEmpty {
                Text(L("All sessions are already in the split area")).font(Theme.ui(12)).foregroundStyle(Theme.t3)
                    .frame(height: Theme.s(28))
            }
            if model.mode == .real {
                if model.goneSessions[pane] != nil {
                    Button { model.continueGone(pane: pane) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.uturn.right").font(.system(size: Theme.s(10), weight: .medium))
                            Text(L("Resume an Earlier Conversation")).font(Theme.ui(12))
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(Theme.t1)
                        .padding(.horizontal, 10)
                        .frame(height: Theme.s(28))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .background(DevMarker(id: "continue-gone-\(pane)"))
                }
                Button { model.beginNewSession(in: pane) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "plus").font(.system(size: Theme.s(10), weight: .medium))
                        Text(L("New Session")).font(Theme.ui(12))
                        Spacer(minLength: 0)
                        Keycap(keys: "⌘N", color: Theme.t3)
                    }
                    .foregroundStyle(Theme.t2)
                    .padding(.horizontal, 10)
                    .frame(height: Theme.s(28))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            HStack(spacing: 10) {
                Text(pending ? L("↑↓ select · ↩ place · Esc cancel split") : L("↑↓ select · ↩ place")).font(Theme.ui(11)).foregroundStyle(Theme.t3)
                Spacer(minLength: 0)
                if pending {
                    Button(L("Cancel Split")) { model.cancelPending() }.buttonStyle(PlainTextButtonStyle())
                }
            }
            .padding(.top, 4)
        }
        .padding(14)
        .frame(width: min(340, max(0, width - 32)))
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.lift))
    }
}

// MARK: - 非焦点格的批准条

/// 分屏区里不是焦点的格在等你：它底部一条琥珀批准条，只能鼠标点，没有快捷键；点了不移焦点（UI-PLAN-split.md 第 5 节、图 E）。
/// 原版对话框就在按钮正上方（画面上移了 46 pt），命令看得见，所以直接给「允许一次」
struct PaneAlertBar: View {
    let session: Session
    @ObservedObject var model: AppModel
    let width: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        HStack(spacing: 10) {
            Symbol.hand.image(Theme.amber)
            if let p = session.permission {
                Text(L("Waiting for approval")).font(Theme.ui(13, .semibold)).foregroundStyle(Theme.t1).fixedSize()
                HStack(spacing: 7) {
                    Text(p.tool).font(Theme.mono(12, 600)).foregroundStyle(Theme.t1)
                    Text(p.command).font(Theme.mono(12)).foregroundStyle(Theme.t2)
                }
                .lineLimit(1)
                .truncationMode(.tail)
                .help(p.command)
                .layoutPriority(-1)
                Spacer(minLength: 8)
                Button(L("Deny")) {
                    AppLog.write("批准条（非焦点格）：点拒绝 \(session.id)")
                    model.deny(session.id)
                }
                .buttonStyle(SecondaryButtonStyle(minWidth: 52))
                .background(DevMarker(id: "deny-\(session.id)"))
                Button(L("Allow Once")) {
                    AppLog.write("批准条（非焦点格）：点允许 \(session.id)，焦点格还是 \(model.layout.focus)")
                    model.allow(session.id)
                }
                .buttonStyle(PrimaryButtonStyle(minWidth: 72))
                .background(DevMarker(id: "allow-\(session.id)"))
            } else if let q = session.question {
                Text(L("Claude is asking you")).font(Theme.ui(13, .semibold)).foregroundStyle(Theme.t1).fixedSize()
                Text(q).font(Theme.code(12)).foregroundStyle(Theme.t2).lineLimit(1).truncationMode(.tail).help(q)
                    .layoutPriority(-1)
                Spacer(minLength: 8)
                Button(L("Answer in Terminal")) {
                    model.focusSession(session.id)
                    model.passthrough = true
                }
                .buttonStyle(PrimaryButtonStyle())
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .frame(height: Theme.s(40))
        .background(shape.fill(Theme.lift))
        .background(shape.fill(Theme.solid))
        .overlay {
            LinearGradient(stops: [.init(color: Theme.amber.opacity(0.10), location: 0),
                                   .init(color: Theme.amber.opacity(0), location: 14 / 40)],
                           startPoint: .top, endPoint: .bottom)
                .clipShape(shape)
                .allowsHitTesting(false)
        }
        .overlay(shape.strokeBorder(Theme.edgeAmber, lineWidth: 1))
    }
}

// MARK: - 拖分隔线时的读数

struct DragReadout: View {
    let label: AppModel.DragLabel

    var body: some View {
        Text(label.text)
            .readout(.label)
            .foregroundStyle(label.atMin ? Theme.t1 : Theme.t2)
            .padding(.horizontal, 10)
            .frame(height: Theme.s(24))
            .background(Capsule().fill(Theme.veil(0.9)))
            .overlay(Capsule().strokeBorder(Theme.ink(0.18), lineWidth: 1))
            .fixedSize()
    }
}

// MARK: - 分隔线（AppKit：要改鼠标指针、拖动时不经过 SwiftUI 的手势）

struct DividerHandle: NSViewRepresentable {
    let axis: PaneLayout.Axis
    let index: Int
    var onBegin: () -> Void
    var onDrag: (CGFloat) -> Void
    var onEnd: () -> Void
    var onDoubleClick: () -> Void

    func makeNSView(context: Context) -> DividerHandleView { DividerHandleView() }

    func updateNSView(_ v: DividerHandleView, context: Context) {
        v.axis = axis
        v.onBegin = onBegin
        v.onDrag = onDrag
        v.onEnd = onEnd
        v.onDoubleClick = onDoubleClick
        v.window?.invalidateCursorRects(for: v)
        DividerHandleView.registry[index] = WeakView(v)
    }
}

final class WeakView {
    weak var view: NSView?
    init(_ v: NSView) { view = v }
}

final class DividerHandleView: NSView {
    var axis: PaneLayout.Axis = .horizontal
    var onBegin: () -> Void = {}
    var onDrag: (CGFloat) -> Void = { _ in }
    var onEnd: () -> Void = {}
    var onDoubleClick: () -> Void = {}
    private var start: NSPoint?
    /// 开发脚本按编号找分隔线（`divider-down 0`）
    static var registry: [Int: WeakView] = [:]

    /// 窗口不在前台时第一下就能拖（不用先点一下窗口）
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: axis == .horizontal ? .resizeLeftRight : .resizeUpDown)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            start = nil
            onDoubleClick()
            return
        }
        start = event.locationInWindow
        onBegin()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let s = start else { return }
        let p = event.locationInWindow
        // 窗口坐标原点在左下：往下拖 y 变小
        onDrag(axis == .horizontal ? p.x - s.x : s.y - p.y)
    }

    override func mouseUp(with event: NSEvent) {
        guard start != nil else { return }
        start = nil
        onEnd()
    }
}

// MARK: - 开发脚本找按钮用

/// 标在按钮背后，开发脚本按 id 找到它在窗口里的位置，合成一次真的鼠标点击（`click-marker allow-t15`）。不接收点击
struct DevMarker: NSViewRepresentable {
    let id: String

    final class MarkerView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> MarkerView { MarkerView() }

    func updateNSView(_ v: MarkerView, context: Context) {
        DevMarker.registry[id] = WeakView(v)
    }

    static var registry: [String: WeakView] = [:]
}
