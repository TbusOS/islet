import AppKit
import IsletKit
import SwiftUI

/// The sidebar has no panel of its own: the cards float directly on the frosted glass, with the quota dock at the bottom of the list.
/// The order of the cards is fixed; the selected card always stays in the list, even when the current filter hides its kind.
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
                        // While creating a session, a dashed card at the end of the sidebar (UI-PLAN-v5 B)
                        PlaceholderCard(text: L("New session · pick a folder, write the first message"))
                    } else if list.isEmpty {
                        PlaceholderCard(text: model.sessions.isEmpty
                            ? (model.mode == .real ? L("No sessions on the host yet") : L("No host yet"))
                            : L("No sessions here"))
                    }
                }
            }
            // The first card's top is at y = topInset + 2 (window coordinate 54): its upper concave corner meets the divider under the terminal's title strip
            .contentMargins(.top, topInset + 2 - Theme.gap, for: .scrollContent)
            .contentMargins(.bottom, Theme.dockHeight + Theme.gap * 2 + (model.demoTour ? DemoBanner.height + Theme.gap : 0), for: .scrollContent)
            .scrollIndicators(.never)
            .scrollClipDisabled()
            .scrollEdgeEffectStyle(.soft, for: .top)
            // Merge with transform, not anchorPreference: that would overwrite the position reported by a child view (the selected card)
            .transformAnchorPreference(key: BridgeAnchors.self, value: .bounds) { value, anchor in
                value["list"] = anchor
            }
            .overlayPreferenceValue(NeedsYouAnchors.self) { anchors in
                OffscreenGlow(anchors: anchors, topInset: topInset)
            }

            VStack(spacing: Theme.gap) {
                // Step 5: after “See a Demo” on the home page, an info card above the dock (here it doesn't cover the terminal's title strip)
                if model.demoTour {
                    DemoBanner(model: model)
                }
                // Quota and host readings both come from the host: no dock until there is a host
                if let host = model.host {
                    // Real mode: read from `claude -p /usage` on the host; until that arrives there is only the host row
                    QuotaDock(host: host, windows: model.quotaWindows, model: model)
                }
            }
        }
        .frame(width: Theme.sidebarWidth)
    }

    /// The card right next to it needs you: the edge facing it picks up a little amber light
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
            // ⌘-click on a card: adds a pane if it isn't in the split view, closes its pane if it is (UI-PLAN-split.md §2)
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

/// When the list has no cards: an empty dashed card, 82 high, with one sentence. Text never sits directly on the glass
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

// MARK: - NEEDS YOU off screen

struct NeedsYouAnchors: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] = [:]

    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

/// When a card that needs you scrolls out of view, a 96×24 half ellipse glows at the top of the list or above the quota dock: there is another one there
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

// MARK: - Top area: filter bar (also the overall status readout) + new session

struct FilterBar: View {
    @ObservedObject var model: AppModel
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 0) {
            ForEach(shown) { f in
                segment(f)
            }
        }
        .padding(.horizontal, 3)
        .frame(height: Theme.s(28))
        .islandGlass(Capsule(), interactive: true)
    }

    /// Only states that some session is in (and the one being looked at): a row of zeros says nothing
    private var shown: [SessionFilter] {
        SessionFilter.allCases.filter { f in f == .all || f == model.filter || model.sessions.contains(where: f.matches) }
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
            // Blue if any are unseen, hollow if all have been seen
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

// MARK: - Quota dock (per account: 5 hours + weekly)

/// Normally only readouts: `2H24M`, `THU 09:00`. In the Chinese UI, when Chinese shows up in the dock, it is talking to you.
struct QuotaDock: View {
    let host: HostInfo
    let windows: [QuotaWindow]
    var model: AppModel? = nil
    @State private var showDetail = false

    private var latencyColor: Color {
        host.latencyMs < 400 ? Theme.t3 : (host.latencyMs < 800 ? Theme.t1 : Theme.danger)
    }

    /// The specific reason it can't connect (step 5): shown only while not connected
    private var problem: HostProblem? {
        host.state == .online ? nil : model?.hostProblem
    }

    /// Host lamp: solid online, half bright connecting, hollow offline, red for a sign-in or service error. Host problems turn red only here, once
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

    /// Reading on the right: latency when online; the reason if it can't connect and there is one (red if retrying can't help); otherwise a status word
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
            if windows.isEmpty {
                // Nothing read yet: the same two rows, empty, so the dock isn't a blank box and nothing moves when the reading arrives
                ForEach(["5H", "7D"], id: \.self) { label in
                    QuotaPlaceholderRow(label: label, reading: host.state == .online && model?.quotaNote == nil, first: label == "5H")
                }
            } else {
                ForEach(windows, id: \.label) { w in
                    QuotaRow(window: w)
                }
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
        // dock-detail in the development script: opens this popover (to capture the host problem part)
        .onReceive(NotificationCenter.default.publisher(for: DevScript.dockDetail)) { n in showDetail = (n.object as? Bool) ?? true }
        .popover(isPresented: $showDetail, arrowEdge: .trailing) {
            QuotaDetail(host: host, windows: windows, model: model)
        }
        .help(L("Click for usage details"))
    }
}

/// A quota row before there is a reading (same columns as `QuotaRow`): an empty bar, and “READING…” or a dash if it can't be read.
/// The reason is in the popover (`AppModel.quotaStatusLine`)
struct QuotaPlaceholderRow: View {
    let label: String
    let reading: Bool
    /// “READING…” once is enough: only the first row says it
    let first: Bool

    var body: some View {
        HStack(spacing: Theme.s(8)) {
            Text(label)
                .readout(.label)
                .foregroundStyle(Theme.t4)
                .frame(width: Theme.s(22), alignment: .leading)
            Meter(value: 0, width: Theme.s(136), height: 6)
            Text(reading ? (first ? L("READING…") : "") : "—")
                .readout(.word)
                .foregroundStyle(Theme.t3)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(height: Theme.s(14))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("Usage not read yet (read after connecting, every 5 minutes)"))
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
        // Stale reading (nothing read for more than 10 minutes, or disconnected): the whole row is dimmed and the right side says how long ago
        .opacity(window.stale ? 0.45 : 1)
    }

    /// Normally the reset time; if it will run out before the reset at the current rate, `40M 用完` (“40M LEFT”); once used up, `1H12M 恢复` (“BACK 1H12M”)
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

/// Popover from clicking the quota dock: full sentences, exact reset times, the plan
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
                    // With a specific problem, the problem block below already gives the reason, so the raw state isn't repeated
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
