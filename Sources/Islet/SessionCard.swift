import SwiftUI

/// Session card: a smoke-black island. When selected it turns solid black and joins the terminal island over the docking bridge across the 20pt channel.
/// Rule: apart from the islander, a card may have only one mark in a status color (the lamp in the pill, or the solid amber NEEDS YOU pill).
/// The card's light (amber outline + narrow glow) is lighting and doesn't count as a mark.
struct SessionCard: View {
    let session: Session
    let selected: Bool
    let hovered: Bool
    /// When the card right next to it needs you, the edge facing that card picks up a little amber light
    var neighborGlow: Edge? = nil
    var onAllow: () -> Void = {}
    var onDeny: () -> Void = {}
    /// When the command is cut off on the card, “Allow Once” becomes “View”: never approve a command you haven't seen in full
    var onView: () -> Void = {}
    /// In the split view: position map (the whole layout shrunk to 16×11, its own pane filled in). nil with a single pane or when not in the split view
    var splitMap: SplitMap? = nil
    /// Has a draft (or stashed messages): a small coral dot next to the name while not selected (UI-PLAN-v5 E, item 2)
    var hasDraft = false
    /// Being renamed: the name turns into a text field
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

    /// In the split view that pane's approval bar has the amber and the buttons (UI-PLAN-split.md §5, “buttons appear only once”); the card keeps the amber pill
    private var inSplit: Bool { splitMap != nil }

    /// Needs you: amber outline when not selected, neutral when selected (the bridge would cut the amber line at the terminal's edge; the composer's lock row has it)
    private var edge: LinearGradient {
        if needsYou && !selected && !inSplit { return Theme.edgeAmber }
        return selected ? Theme.edgeSelected : (hovered ? Theme.edgeHover : Theme.edgeSmoke)
    }

    /// A NEEDS YOU card opens its permission block while not selected (mouse only). Selected: answered in the composer's lock row, block closed, card back to 82 high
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
                                // Double-click the name to rename (a single click still selects the card)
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
        // No glow when selected: the bridge would cut it off at the terminal's edge; the composer's lock row carries the amber instead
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

    /// Line 3: what it is doing / asking / has finished. All in ink colors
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

    /// Text width of line 3: card width − left and right padding − islander column − spacing
    private static var detailWidth: CGFloat { Theme.sidebarWidth - 24 - 45 - 12 }

    /// Whether tool name + command fit on line 3 (Commit Mono 11pt, tool name 600; native uses SF Mono; measured at the current interface text size)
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

/// The NEEDS YOU glow: narrow and bright, close to the edge. A wide, faint glow always looks muddy on a colored wallpaper (only 16% chroma in v3 screenshots).
/// At rest the opacity at 0 / 4 / 8 / 14pt from the edge is 0.42 / 0.30 / 0.14 / 0.03, and 0 beyond 16pt; normal blending.
/// Built from 1pt rings instead of a blur filter: no offscreen cost, and screenshots look the same as the real thing.
/// Entering goes 0 → peak (280ms) and settles to rest (900ms), once only; leaving (usually just approved) fades out in 180ms.
struct NeedsYouGlow: View {
    let active: Bool
    @State private var level = 0.0

    /// Rest level relative to the peak
    private static let rest = 0.625
    private static let reach: CGFloat = 16

    /// Falloff at rest (distance pt → α)
    private static let falloff: [(CGFloat, Double)] = [(0, 0.42), (4, 0.30), (8, 0.14), (14, 0.03), (16, 0)]

    private static func alpha(at d: CGFloat) -> Double {
        for i in 1..<falloff.count where d <= falloff[i].0 {
            let (d0, a0) = falloff[i - 1], (d1, a1) = falloff[i]
            return a0 + (a1 - a0) * Double((d - d0) / (d1 - d0))
        }
        return 0
    }

    /// Opacity of each ring at the peak (rest = peak × rest)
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

/// Permission block on a NEEDS YOU card that isn't selected: two buttons (the text was dropped: it doesn't fit the card's width, and half a sentence says nothing).
/// No shortcuts, so that ⌘↩ can't approve a command nobody has read; shortcuts belong to the selected session only (the composer's lock row).
/// If the command is cut off on the line above, “View” replaces “Allow Once” (selects the session, so you can read it all in the lock row before approving).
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

/// Position map: 16×11, draws the panes of the current layout with its own one filled in (UI-PLAN-split.md §4). Panes are scaled down, the gap is 1 pt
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

/// Text field for renaming on the card: ↩ saves, Esc cancels (KeyRouter handles Esc). It changes the displayed name (hc label `islet.title`)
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
