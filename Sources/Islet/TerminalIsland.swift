import IsletKit
import SwiftUI

/// 终端岛（一格）：纯黑不透明（纯黑是唯一在 sRGB 和 P3 里数值相同的颜色，和 libghostty 的画面没有接缝）。
/// 演示模式里面是静态模拟的原版 Claude Code 界面；真实模式的终端由 `TerminalStage`（AppKit）摆在这块黑底的终端区上面，
/// 这里只画标题条、黑底和占位字（DESIGN.md 第 18 节：终端视图不交给 SwiftUI 建，挪格子不重建）。
struct TerminalIsland: View {
    let session: Session
    /// 本机输入框有草稿时，终端底部渐暗，TUI 自己的输入行退到远处（真实模式的渐暗由分屏区的上层画，压在终端上面）
    let dimmed: Bool
    var real = false
    /// 真实模式：这个会话有没有终端盒子（没有时写「正在接入终端…」）
    var hasTerminal = false
    /// 分屏时标题条多出来的东西；单屏为 nil，和原来一样
    var pane: PaneStrip? = nil
    /// 标题条右边的一句提示（在干活时按了一下 Esc：「再按一次 Esc 中断」）
    var hint: String? = nil
    var onClosePane: () -> Void = {}
    var onZoomChip: () -> Void = {}
    /// 描边：真实模式由上层画（要压在终端视图上面）
    var drawsStroke = true
    /// 单屏时报告位置给靠岸桥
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

/// 断线胶囊：终端岛顶上居中。写断了多久、几秒后重连，给一个「现在重试」。
/// 只在断线时挂一个每秒一次的时钟，连着时不走字（DESIGN.md 12.5 第 1 行、UI-PLAN-v5 G）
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
                // 重试也好不了的（指纹变了、私钥被拒）：给「修复…」，不给「现在重试」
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

/// 底部 48pt 保持 α0.50，上面 16pt 过渡到 0（三行字：模式行、输入行、分隔线都被压到同样的暗度）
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

/// 分屏时每格标题条多出来的东西（UI-PLAN-split.md 第 6 节）
struct PaneStrip: Equatable {
    /// 最左 5×5 的色点：会话小人的体色（悬停变成 ×，点了收起这一格）
    var dot: Color
    /// 焦点格的名字用 t1，其余用 t3
    var focused: Bool
    /// 偏挤时的读数，如 `70×16`；舒适时 nil
    var tight: String?
    /// 放大时标题条右端的 `1/3`，点它还原
    var zoom: String?
    var passthrough: Bool
    /// 一次性反馈，如 `NO ROOM · MIN 60×12`
    var feedback: String?
}

/// 标题条：中心与红绿灯对齐（y = 26）。左边是"这是谁"，右边是"它用什么、还剩多少"。
/// 不放吉祥物、不放状态药丸——它们在卡片上，选中的卡就在旁边通过桥连着。
/// 窗口窄时按顺序收起：PR 号 → `270K/1M` → 思考强度 → 分支截断（最小宽度 1040 时实测会折行）。
/// 分屏时格更窄，再接着收：分支 → 模型 → 上下文的格子条（UI-PLAN-split.md 第 6 节）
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

    /// 「· 读数 3 分钟前」：只在真实模式有读数时写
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

            // 真实模式还拿不到模型和上下文（后面的步骤接），先不显示这一组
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
            // 读数过期（断线、或 1 分钟没读到）：变暗，悬停写多久以前
            .opacity(session.statsStale ? 0.45 : 1)
            }
        }
        .help(L("%@ · %@ · %@ %@ · context %@%@", session.name, session.branch, session.model, session.effort, session.contextTokens, statsAge))
    }
}

// MARK: - 静态终端内容

/// 终端配色。背景、前景、光标与 ghostty 调色板一致；
/// TUI 自己的颜色是 Claude Code 深色主题的近似值（凭记忆取，未从程序里核对）。
/// 接入真终端后这一整段模拟会删掉，颜色由 Claude Code 自己画。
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
