import AppKit
import IsletKit
import SwiftUI

/// The whole right side: one pane (single) or several (split view, UI-PLAN-split.md, DESIGN.md §16 and §18). Four layers, bottom to top:
/// 1. Each pane's black background and title strip (SwiftUI);
/// 2. Terminals (`TerminalStage`, AppKit): placed and clipped per pane; moving panes, splitting and dragging dividers never rebuild a view;
/// 3. Things on top of the terminals: stroke, input bar, approval bar, session picker, draft dimming;
/// 4. Dividers (AppKit, draggable), the readout while dragging, the disconnect capsule.
/// With a single pane the composer is still the glass bar at the bottom (on top of everything).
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

    /// Dims the bottom of the terminal when there's a draft, the session isn't waiting for permission and passthrough is off (single pane)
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
        // Single pane with no session selected: real mode shows "click a card on the left", or the empty state when there's no host (as before)
        let noSelection = single && model.selected == nil && model.newSession == nil

        ZStack(alignment: .topLeading) {
            // 1. Black background and title strip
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

            // 2. Terminals
            if real {
                TerminalStage(boxes: model.boxes,
                              slots: slots(live: live, liveFrames: liveFrames, committed: committed, commitFrames: commitFrames, single: single),
                              dimmed: disconnected,
                              onMouseDown: { addr in model.focusSession(addr) })
                    .frame(width: size.width, height: size.height)
            }

            // 3. On top of the terminals
            if !noSelection {
                ForEach(shown, id: \.self) { id in
                    paneTop(id, live: live, rect: liveFrames[id]!, single: single)
                }
            }

            // 4. Dividers, readout, capsule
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
            // Step 4: files fetched from the host
            if model.mode == .real, !model.fetched.isEmpty {
                FetchedPanel(model: model)
                    .padding(.top, Theme.titleStripHeight + 8)
                    .padding(.trailing, 12)
            }
        }
        .overlay(alignment: .bottom) {
            // Single pane: the glass composer at the bottom (grows upward over the terminal's lower edge when multi-line), as before
            if single, model.newSession != nil {
                NewSessionBar(model: model)
            } else if single, !noSelection, let s = model.selected, model.pendingPane == nil {
                Composer(session: s, model: model)
            }
        }
    }

    // MARK: Layer 1

    @ViewBuilder
    private func paneBase(_ id: Int, live: PaneLayout, rect: CGRect, single: Bool, zoomCount: Int?) -> some View {
        let pane = live.panes[id]
        // A single pane uses `selected` (in demo mode it falls back to the first session if the focused pane's isn't in the list, as before)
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
                    // A single pane has no feedback slot: the title strip's hint slot doubles as one (step 4: characters copied, what was fetched)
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
        // Layout animations don't move panes: pane and terminal jump together (terminal views don't follow SwiftUI animations anyway)
        .transaction { if !single { $0.animation = nil } }
    }

    private func emptyTitle(_ id: Int, pane: PaneLayout.Pane?) -> String {
        if let s = pane?.session {
            let name = model.restoredNames[s] ?? s
            return model.host?.state == .online ? name : L("Connecting · %@", name)
        }
        return id == model.pendingPane ? L("New pane") : L("Empty pane")
    }

    /// Tight panes (60–79 columns or 12–15 rows) get a readout in the title strip; comfortable ones don't
    private func tightReadout(_ rect: CGRect) -> String? {
        let m = model.metrics
        guard m.fit(rect.size) != .comfortable else { return nil }
        let g = m.grid(for: rect.size)
        return "\(g.cols)×\(g.rows)"
    }

    // MARK: Layer 2: where the terminals go

    /// Clip: the live layout (dragging, or ⌘D before picking); view size: the committed layout. If they differ, it's only clipped locally
    private func slots(live: PaneLayout, liveFrames: [Int: CGRect], committed: PaneLayout, commitFrames: [Int: CGRect],
                       single: Bool) -> [String: TerminalSlot] {
        var out: [String: TerminalSlot] = [:]
        let chrome = Theme.titleStripHeight + 1
        for id in live.order {
            guard let lr = liveFrames[id], let addr = committed.panes[id]?.session, live.panes[id]?.session == addr else { continue }
            // A new session is being set up in this pane: hide the terminal (without resizing it)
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

    /// Input bar 40 + bottom margin 6: the most a terminal shifts up in a pane with an input or approval bar (same grid, UI-PLAN-split.md §3 fix 1)
    static let barShift: CGFloat = 46
    /// Dev: `--dev-bar-shift-fixed` goes back to step 2's behavior (always shift by 46), for before/after screenshots
    static let fixedShift = CommandLine.arguments.contains("--dev-bar-shift-fixed")
    /// Printed by `layout` in dev scripts: how many pt each terminal was shifted up when last drawn
    static var lastShift: [String: Int] = [:]

    /// Step 3 item 7: shift up only if the input bar would cover the content, and only until it's just visible (DESIGN.md §19).
    /// "Content" is normally the cursor's row (Claude Code's input line; the bar may cover the status line below it, islet's bar stands in for it);
    /// while waiting for approval or asking a question it's the last row with text (all options of the dialog must be visible)
    private func shift(_ addr: String, viewHeight: CGFloat, blocked: Bool) -> CGFloat {
        if Self.fixedShift { return Self.barShift }
        guard let e = model.contentRows[addr] else { return 0 }
        return BarShift.needed(contentRows: blocked ? e.last : e.cursor, cellHeight: model.cellSize.height, padTop: 12,
                               viewHeight: viewHeight, bar: Self.barShift)
    }

    // MARK: Layer 3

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

        // Stroke: on top of the terminal view (real mode); hovering a card brightens the stroke of its pane
        if real || !single {
            shape.strokeBorder(hovered ? Theme.edgeHover : Theme.edgeSolid, lineWidth: 1)
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .allowsHitTesting(false)
        }

        if single, real, let s {
            // Draft dimming for a single pane: in real mode it has to be on top of the terminal view
            DraftDim().opacity(terminalDimmed(s) ? 1 : 0)
                .animation(.easeInOut(duration: 0.15), value: terminalDimmed(s))
                .frame(width: term.width, height: 64)
                .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: Theme.islandRadius, bottomTrailingRadius: Theme.islandRadius,
                                                  style: .continuous))
                .position(x: term.midX, y: term.maxY - 32)
                .allowsHitTesting(false)
        }

        if let f = model.newSession, f.pane == id {
            // New session: the terminal area shows WHERE, the bottom bar takes the first message (single pane: at the bottom of the window)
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
                // An empty pane, or one just split off with ⌘D: pick a session for it
                if pane?.session == nil || id == model.pendingPane || model.host?.state == .online {
                    PanePicker(model: model, pane: id, pending: id == model.pendingPane, note: model.paneNotes[id], width: rect.width)
                        .frame(width: term.width, height: term.height)
                        .position(x: term.midX, y: term.midY)
                }
            } else if let s {
                let barTop = hasBar(s, focus: isFocus)
                    && shift(s.id, viewHeight: term.height, blocked: s.permission != nil || s.question != nil) > 0
                if barTop {
                    // 12 pt fade at the top: softens the row that's cut off when the screen shifts up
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

    // MARK: Layer 4

    private func divider(_ d: PaneLayout.Divider) -> some View {
        // The gap itself is 8 pt, plus 4 pt clickable on each side (spec list item 2)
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

// MARK: - Empty pane

/// A pane with no session yet: black background, title strip (the dot's place stays empty)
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

// MARK: - Session picker

/// For a pane just split off with ⌘D, or an empty one: sessions not in the split area (most urgent first), then New Session last (done in step 3)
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

// MARK: - Approval bar of an unfocused pane

/// An unfocused pane needs you: an amber approval bar at its bottom, mouse only, no shortcut; a click keeps focus (UI-PLAN-split.md §5, figure E).
/// The original dialog is right above the buttons (the screen is shifted up as far as needed, 46 pt at most) and the command is visible, so it offers Allow Once directly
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

// MARK: - Readout while dragging a divider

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

// MARK: - Divider (AppKit: it changes the pointer, and dragging doesn't go through SwiftUI gestures)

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
    /// Dev scripts find a divider by index (`divider-down 0`)
    static var registry: [Int: WeakView] = [:]

    /// The first click can drag even if the window isn't in front (no need to click the window first)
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
        // Window coordinates start at the bottom left: dragging down makes y smaller
        onDrag(axis == .horizontal ? p.x - s.x : s.y - p.y)
    }

    override func mouseUp(with event: NSEvent) {
        guard start != nil else { return }
        start = nil
        onEnd()
    }
}

// MARK: - Lets dev scripts find buttons

/// Sits behind a button so dev scripts can find it in the window by id and synthesize a real click (`click-marker allow-t15`). Takes no clicks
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
