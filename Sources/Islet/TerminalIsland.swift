import IsletKit
import SwiftUI

/// The terminal island (one pane): opaque pure black (the only colour with equal values in sRGB and P3, so no seam with libghostty's drawing).
/// Demo mode: a static imitation of the original Claude Code UI inside. Real mode: `TerminalStage` (AppKit) puts the terminal over the black area
/// and this view only draws title strip, black base and placeholder text (DESIGN.md §18: terminal views aren't SwiftUI's, moving panes doesn't rebuild them).
struct TerminalIsland: View {
    let session: Session
    /// With a draft in the composer the terminal's bottom dims and the TUI's own input line recedes (real mode: drawn by the split area's top layer)
    let dimmed: Bool
    var real = false
    /// Real mode: whether this session has a terminal box (without one it says “Attaching to terminal…”)
    var hasTerminal = false
    /// Extra parts of the title strip in split view; nil for a single pane, as before
    var pane: PaneStrip? = nil
    /// A hint on the right of the title strip (after one Esc while it is working: “Press Esc again to interrupt”)
    var hint: String? = nil
    var onClosePane: () -> Void = {}
    var onZoomChip: () -> Void = {}
    /// Outline: in real mode the layer above draws it (it must be over the terminal view)
    var drawsStroke = true
    /// With a single pane, report the position to the docking bridge
    var reportsAnchor = true

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Theme.islandRadius, style: .continuous)
    }

    var body: some View {
        VStack(spacing: 0) {
            TitleStrip(session: session, pane: pane, hint: hint, onClosePane: onClosePane, onZoomChip: onZoomChip)
                .frame(height: Theme.titleStripHeight)
            Rectangle().fill(Theme.ink(0.08)).frame(height: 1)
            terminal
                .transition(.opacity.animation(.easeInOut(duration: 0.12)))
                .overlay(alignment: .bottom) {
                    if !real {
                        DraftDim().opacity(dimmed ? 1 : 0)
                            .animation(.easeInOut(duration: 0.15), value: dimmed)
                    }
                }
        }
        .background(shape.fill(Theme.termSurface))
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.edgeSolid, lineWidth: 1).opacity(drawsStroke ? 1 : 0))
        .transformAnchorPreference(key: BridgeAnchors.self, value: .bounds) { value, anchor in
            if reportsAnchor { value["terminal"] = anchor }
        }
    }
}

extension TerminalIsland {
    @ViewBuilder
    fileprivate var terminal: some View {
        if real {
            ZStack {
                Color.clear
                if !hasTerminal {
                    Text(session.status == .stopped ? L("This session has ended") : L("Attaching to terminal…"))
                        .font(Theme.ui(13))
                        .foregroundStyle(Theme.t3)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            TerminalMock(session: session)
                .id(session.id)
        }
    }
}

/// Disconnect capsule: centered at the top of the terminal island. Says how long it has been down and when it reconnects, with a “Retry Now” button.
/// The once-a-second clock exists only while disconnected; nothing ticks while connected (DESIGN.md §12.5 row 1, UI-PLAN-v5 G)
struct DisconnectCapsule: View {
    let host: HostInfo
    let reason: String
    let since: Date?
    let retryAt: Date?
    var problem: HostProblem? = nil
    let onRetry: () -> Void
    var onFix: () -> Void = {}

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            HStack(spacing: 8) {
                Circle()
                    .strokeBorder(Theme.ink(0.6), lineWidth: 1)
                    .frame(width: Theme.lampSize, height: Theme.lampSize)
                Text(title(ctx.date))
                    .font(Theme.ui(12, .medium))
                    .foregroundStyle(Theme.t1)
                if let r = retryText(ctx.date) {
                    Text(r)
                        .font(Theme.ui(12).monospacedDigit())
                        .foregroundStyle(Theme.t3)
                }
                // Retrying can't help (fingerprint changed, key rejected): offer “Fix…” instead of “Retry Now”
                if let p = problem, !p.retryHelps {
                    Button(L("Fix…"), action: onFix)
                        .buttonStyle(PlainTextButtonStyle())
                } else {
                    Button(L("Retry Now"), action: onRetry)
                        .buttonStyle(PlainTextButtonStyle())
                }
            }
            .padding(.horizontal, 12)
            .frame(height: Theme.s(28))
            .background(Capsule().fill(Theme.veil(0.88)))
            .overlay(Capsule().strokeBorder(Theme.ink(0.18), lineWidth: 1))
            .fixedSize()
            .help(problem.map { L("%@. %@", $0.title, $0.fix) } ?? reason)
        }
    }

    private func title(_ now: Date) -> String {
        let gone = since.map { Self.duration(now.timeIntervalSince($0)) } ?? ""
        if let p = problem, p.kind != .lost {
            return L("%@ · disconnected %@ · sessions still running on the host", p.short, gone)
        }
        switch host.state {
        case .connecting: return L("Reconnecting to %@ · disconnected %@", host.name, gone)
        case .failed: return L("Can't reach %@ · disconnected %@", host.name, gone)
        default: return L("Disconnected from %@ for %@ · sessions still running on the host", host.name, gone)
        }
    }

    private func retryText(_ now: Date) -> String? {
        guard host.state == .offline, let r = retryAt else { return nil }
        let s = Int(r.timeIntervalSince(now).rounded(.up))
        return s > 0 ? L("Reconnecting in %@s", s) : nil
    }

    static func duration(_ s: TimeInterval) -> String {
        let n = max(0, Int(s))
        if n < 60 { return L("%@s", n) }
        if n < 3600 { return L("%@ min", n / 60) }
        return L("%@ h %@ min", n / 3600, n % 3600 / 60)
    }
}

/// The bottom 48pt stay at α0.50, the 16pt above fade to 0 (three lines, mode line, input line and divider, are dimmed equally)
struct DraftDim: View {
    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [Theme.termSurface.opacity(0), Theme.termSurface.opacity(0.5)], startPoint: .top, endPoint: .bottom)
                .frame(height: 16)
            Theme.termSurface.opacity(0.5).frame(height: 48)
        }
        .allowsHitTesting(false)
    }
}

/// Extra parts of each pane's title strip in split view (UI-PLAN-split.md §6)
struct PaneStrip: Equatable {
    /// The dot at the far left: the body colour of the session's islander (becomes × on hover; a click closes this pane)
    var dot: Color
    /// The focused pane's name uses t1, the others t3
    var focused: Bool
    /// Size readout when the pane is tight, e.g. `70×16`; nil when there is room
    var tight: String?
    /// `1/3` at the right end of the title strip while zoomed; click it to restore
    var zoom: String?
    var passthrough: Bool
    /// One-time feedback, e.g. `TOO NARROW · ⌘⇧D SPLITS BELOW`
    var feedback: String?
}

/// Title strip: its center lines up with the window buttons (y = 26). Left: which session this is; right: what it runs on and how much is left.
/// No islander and no status pill here: they are on the card, and the selected card is right beside it, joined by the bridge.
/// In a narrow window parts go in this order: PR number → `270K/1M` → effort → branch truncated (measured: it wraps at the minimum width of 1040).
/// Split panes are narrower and go on: branch → model → the context meter (UI-PLAN-split.md §6)
struct TitleStrip: View {
    let session: Session
    var pane: PaneStrip? = nil
    var hint: String? = nil
    var onClosePane: () -> Void = {}
    var onZoomChip: () -> Void = {}
    @State private var hoverDot = false

    var body: some View {
        ViewThatFits(in: .horizontal) {
            strip(pr: true, tokens: true, effort: true)
            strip(pr: false, tokens: true, effort: true)
            strip(pr: false, tokens: false, effort: true)
            strip(pr: false, tokens: false, effort: false)
            if pane != nil {
                strip(pr: false, tokens: false, effort: false, branch: false)
                strip(pr: false, tokens: false, effort: false, branch: false, model: false)
                strip(pr: false, tokens: false, effort: false, branch: false, model: false, gauge: false)
            }
        }
        .padding(.horizontal, 16)
    }

    /// “ · read 3 min ago”: only in real mode when there are readings
    private var statsAge: String {
        guard let t = session.statsAt else { return "" }
        let s = Int(Date().timeIntervalSince(t))
        return L(" · read ") + (s < 60 ? L("%@s ago", s) : L("%@ min ago", s / 60)) + (session.statsStale ? L(" (stale)") : "")
    }

    @ViewBuilder
    private var paneLead: some View {
        if let p = pane {
            ZStack {
                if hoverDot {
                    Button(action: onClosePane) {
                        Image(systemName: "xmark")
                            .font(.system(size: Theme.s(8), weight: .bold))
                            .foregroundStyle(Theme.t2)
                            .frame(width: Theme.s(12), height: Theme.s(12))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(L("Close pane (session keeps running) ⌘W"))
                } else {
                    Circle()
                        .fill(p.dot)
                        .frame(width: Theme.lampSize, height: Theme.lampSize)
                }
            }
            .frame(width: Theme.s(12), height: Theme.s(12))
            .onHover { hoverDot = $0 }
        }
    }

    @ViewBuilder
    private var paneTrail: some View {
        if let p = pane {
            HStack(spacing: 10) {
                if let f = p.feedback {
                    Text(f).readout(.label).foregroundStyle(Theme.t2).fixedSize()
                }
                if p.passthrough {
                    HStack(spacing: 5) {
                        Symbol.keyboard.image(Theme.t1)
                        Text(L("Passthrough")).font(Theme.ui(11, .medium)).foregroundStyle(Theme.t1)
                    }
                    .fixedSize()
                }
                if let t = p.tight {
                    Text(t).readout(.label).foregroundStyle(Theme.t3).fixedSize()
                        .help(L("Narrow: dialogs and diffs will wrap. Minimum 60×12"))
                }
                if let z = p.zoom {
                    Button(action: onZoomChip) {
                        Text(z).readout(.label).foregroundStyle(Theme.t2)
                            .padding(.horizontal, 6).frame(height: Theme.s(18))
                            .background(Capsule().fill(Theme.lift))
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .help(L("Zoomed in; click to restore (⌘⌥Z)"))
                }
            }
        }
    }

    private func strip(pr showPR: Bool, tokens showTokens: Bool, effort showEffort: Bool,
                       branch showBranch: Bool = true, model showModel: Bool = true, gauge showGauge: Bool = true) -> some View {
        let ctxColor = Theme.contextColor(session.context)
        let nearCompact = session.context >= 0.85
        let modelText = showEffort && !session.effort.isEmpty ? "\(session.model) · \(session.effort)" : session.model

        return HStack(spacing: 10) {
            paneLead
            Text(session.name)
                .font(Theme.code(14, 600))
                .foregroundStyle(pane.map { $0.focused ? Theme.t1 : Theme.t3 } ?? Theme.t1)
                .lineLimit(1)
                .fixedSize()
            if showBranch && !session.branch.isEmpty {
                HStack(spacing: 5) {
                    Symbol.branch.image(Theme.t3)
                    Text(session.branch)
                        .font(Theme.mono(11))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .foregroundStyle(Theme.t3)
                .layoutPriority(-1)
            }
            if showPR, let pr = session.pr {
                Text("#\(pr)")
                    .font(Theme.code(11))
                    .foregroundStyle(Theme.t3)
                    .fixedSize()
            }
            Spacer(minLength: 12)
            if let hint {
                Text(hint).font(Theme.ui(11, .medium)).foregroundStyle(Theme.amber).fixedSize()
            }
            paneTrail

            // Hidden until the model is known: in real mode it comes with the first host reading
            if !session.model.isEmpty {
            HStack(spacing: 14) {
                // Model name only: the coral ✻ that used to sit in front is Claude's mark and made islet look official
                if showModel {
                    Text(modelText.uppercased())
                        .foregroundStyle(Theme.t2)
                }

                HStack(spacing: 8) {
                    Text("CTX").foregroundStyle(Theme.t3)
                    if showGauge {
                        // Tick at 85%: where COMPACT SOON starts, so the distance to it is visible
                        Meter(value: session.context, width: 72, height: 6, color: ctxColor, mark: 0.85)
                    }
                    Text("\(Int((session.context * 100).rounded()))%")
                        .readout(.figure)
                        .foregroundStyle(session.context >= 0.6 ? ctxColor : Theme.t1)
                    if nearCompact {
                        Text(L("COMPACT SOON"))
                            .readout(.word)
                            .foregroundStyle(Theme.danger)
                    } else if showTokens {
                        Text(session.contextTokens).foregroundStyle(Theme.t3)
                    }
                }
            }
            .readout(.label)
            .lineLimit(1)
            .fixedSize()
            // Stale readings (disconnected, or none for 1 minute): dimmed, the tooltip says how old they are
            .opacity(session.statsStale ? 0.45 : 1)
            }
        }
        .help(L("%@ · %@ · %@ %@ · context %@%@", session.name, session.branch, session.model, session.effort, session.contextTokens, statsAge))
    }
}

// MARK: - Static terminal content

/// Terminal colours. Background, foreground and cursor match the ghostty palette;
/// the TUI's own colours approximate Claude Code's dark theme (from memory, not checked against the program).
/// Only demo mode and screenshots use this imitation; in a real session Claude Code draws its own colours.
enum TUI {
    // Native style: a light set for light mode (Claude Code's light theme, approximated) and a dark grey one
    private static var n: Bool { Theme.native }
    static var fg: Color { n ? .dynamic(light: 0x1D1D1F, dark: 0xE6E6E6) : Color(hex: 0xE0DDD5) }
    static var dim: Color { n ? .dynamic(light: 0x6E6E73, dark: 0x98989D) : Color(hex: 0x999999) }
    static var claude: Color { n ? .dynamic(light: 0xC15F3C, dark: 0xD77757) : Color(hex: 0xD77757) }
    static var success: Color { n ? .dynamic(light: 0x248A3D, dark: 0x4EBA65) : Color(hex: 0x4EBA65) }
    static var error: Color { n ? .dynamic(light: 0xD70015, dark: 0xFF6B80) : Color(hex: 0xFF6B80) }
    static var permission: Color { n ? .dynamic(light: 0x5856D6, dark: 0xB1B9F9) : Color(hex: 0xB1B9F9) }
    static var autoAccept: Color { n ? .dynamic(light: 0x8944AB, dark: 0xAF87FF) : Color(hex: 0xAF87FF) }
    static var diffAdded: Color { n ? .dynamic(light: 0xD3F5DA, dark: 0x1F4D2A) : Color(hex: 0x225C2B) }
    static var diffRemoved: Color { n ? .dynamic(light: 0xFADBDF, dark: 0x5E2430) : Color(hex: 0x7A2936) }
    static var promptBorder: Color { n ? .dynamic(light: 0xC7C7CC, dark: 0x5A5A5E) : Color(hex: 0x888888) }
    /// Background of the echoed prompt line
    static var promptBg: Color { n ? Color.primary.opacity(0.05) : Color.white.opacity(0.06) }
}

struct TermSeg {
    let text: String
    var color: Color = TUI.fg
    var bold = false
}

struct TermLine {
    var segs: [TermSeg] = []
    var bg: Color? = nil
    var rule = false
}

struct TerminalMock: View {
    let session: Session
    private let fontSize: CGFloat = 13

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    if line.rule {
                        Rectangle()
                            .fill(TUI.promptBorder.opacity(0.55))
                            .frame(height: 1)
                            .padding(.vertical, 6)
                    } else {
                        HStack(spacing: 0) {
                            if line.segs.isEmpty {
                                Text(" ").font(Theme.term(fontSize))
                            }
                            ForEach(Array(line.segs.enumerated()), id: \.offset) { _, seg in
                                Text(seg.text)
                                    .font(Theme.term(fontSize, bold: seg.bold))
                                    .foregroundStyle(seg.color)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, line.bg == nil ? 0 : 1)
                        .background(line.bg ?? .clear)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
        .defaultScrollAnchor(.bottom)
    }

    private func Ln(_ segs: TermSeg..., bg: Color? = nil) -> TermLine {
        TermLine(segs: segs, bg: bg)
    }

    private func S(_ text: String, _ color: Color = TUI.fg, bold: Bool = false) -> TermSeg {
        TermSeg(text: text, color: color, bold: bold)
    }

    private var lines: [TermLine] {
        let c = TUI.claude, f = TUI.dim, g = TUI.success, p = TUI.permission
        let rule = TermLine(rule: true)

        var out: [TermLine] = [
            Ln(S("✻ ", c, bold: true), S("Claude Code", bold: true), S("  v2.1.351", f)),
            Ln(S("  \(session.model) · Claude Ultra", f)),
            Ln(S("  ~/work/\(session.name)", f)),
            Ln(),
            Ln(S("> ", f), S(session.prompt, f), bg: TUI.promptBg),
            Ln(),
            Ln(S("⏺ ", TUI.fg), S(L("Let me look at the existing middleware first."))),
            Ln(),
            Ln(S("⏺ ", g), S("Read", bold: true), S("(src/middleware/index.ts)")),
            Ln(S("  ⎿  ", f), S("Read 48 lines", f)),
            Ln(),
            Ln(S("⏺ ", g), S("Update", bold: true), S("(src/middleware/rateLimit.ts)")),
            Ln(S("  ⎿  ", f), S("Added 31 lines, removed 1 line", f)),
            Ln(S("      12 ", f), S("+export function rateLimit(opts: RateLimitOptions) {"), bg: TUI.diffAdded),
            Ln(S("      13 ", f), S("+  const buckets = new Map<string, Bucket>()"), bg: TUI.diffAdded),
            Ln(S("      14 ", f), S("+  return async (req, res, next) => {"), bg: TUI.diffAdded),
            Ln(S("      15 ", f), S("+    const key = req.ip ?? 'anon'"), bg: TUI.diffAdded),
            Ln(S("      28 ", f), S("-app.use('/search', searchHandler)"), bg: TUI.diffRemoved),
            Ln(S("      28 ", f), S("+app.use('/search', rateLimit({ perMinute: 60 }), searchHandler)"), bg: TUI.diffAdded),
            Ln(),
            Ln(S("⏺ ", TUI.fg), S(L("Now let me run the tests to make sure nothing existing broke."))),
            Ln(),
        ]

        switch session.status {
        case .needsYou:
            if let req = session.permission {
                out += [
                    Ln(S("╭─ ", p), S("\(req.tool) command", p, bold: true)),
                    Ln(S("│  ", p), S("  \(req.command)")),
                    Ln(S("│  ", p), S("  \(req.detail)", f)),
                    Ln(S("│", p)),
                    Ln(S("│  ", p), S("Do you want to proceed?")),
                    Ln(S("│  ", p), S("❯ 1. Yes", p, bold: true)),
                    Ln(S("│  ", p), S("  2. Yes, and don't ask again for this command", f)),
                    Ln(S("│  ", p), S("  3. No, and tell Claude what to do differently (esc)", f)),
                    Ln(S("╰─", p)),
                ]
            }
        case .working:
            out += [
                Ln(S("✻ ", c, bold: true), S("Working… ", c), S("(12s · esc to interrupt)", f)),
                Ln(),
                rule, Ln(S("> ", f)), rule,
            ]
        case .done, .stopped:
            out += [
                Ln(S("⏺ ", session.status == .stopped ? TUI.error : TUI.fg), S(session.summary ?? L("Done."))),
                Ln(),
                rule, Ln(S("> ", f)), rule,
            ]
        }

        out += [
            Ln(S("  ⏵⏵ ", TUI.autoAccept), S("auto mode on", TUI.autoAccept), S(" (shift+tab to cycle)", f)),
        ]
        return out
    }
}
