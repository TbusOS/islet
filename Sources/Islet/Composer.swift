import AppKit
import SwiftUI

/// 本机输入框：Liquid Glass 面板。打字全在本机，回车才把整段发给远端的 Claude。
/// 用比例字体和珊瑚色光标，不出现 `>`——和 TUI 自己的输入行是两种"嗓音"。
/// 选中的会话在等权限时进入锁定行：这是 islet 里唯一能用快捷键回答权限的地方。
/// 多行时最多长到 10 行，向上叠在终端下沿（由 RootView 用 overlay 摆放），不改终端的列数和行数。
struct Composer: View {
    let session: Session
    @ObservedObject var model: AppModel
    /// 分屏时：焦点格底部的那一条输入条（不透明、高 40、圆角 12，叠在格内），窄时按顺序收起（UI-PLAN-split.md 第 3 节）
    var compact = false
    /// 输入条的宽度（只在分屏时用，决定收起哪些）
    var width: CGFloat = .infinity
    /// 多行时最多长到多高（分屏时不超过这一格终端高度的一半）
    var maxHeight: CGFloat = .infinity
    /// 文本框内容高度（单行 22）
    @State private var fieldHeight: CGFloat = 22

    private var baseHeight: CGFloat { compact ? Theme.s(40) : Theme.composerHeight }

    /// 输入行高度 = 文本框 + 上下各 15（分屏时各 9）；锁定行、提问行、草稿提示行和直通行固定 52（分屏时 40）
    private var rowHeight: CGFloat {
        guard session.permission == nil, !model.passthrough, !asking, prompt == nil, !paletteHere, !session.ended else { return baseHeight }
        return min(max(baseHeight, fieldHeight + Theme.s(compact ? 18 : 30)), max(baseHeight, maxHeight))
    }

    // 输入条变窄时的收起顺序：发送提示 → 直通键进 + 菜单 → 模式标签只留图标（UI-PLAN-split.md 第 3 节）
    private var showsHint: Bool { !compact || width >= 600 }
    private var showsKeyboardKey: Bool { !compact || width >= 520 }
    private var modeIconOnly: Bool { compact && width < 470 }

    /// 等你回答、但不是权限请求：去终端里答
    private var asking: Bool { session.question != nil && !model.passthrough }

    /// 发送前拦下的草稿（只在它属于这个会话时显示）
    private var prompt: DraftPrompt? {
        model.draftPrompt.flatMap { $0.address == session.id ? $0 : nil }
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: compact ? 12 : Theme.islandRadius, style: .continuous)
    }

    private var locked: Bool { session.permission != nil || asking || prompt != nil }

    /// ⌘K 打开时：这一条变成查询框，草稿原样留在模型里（Esc 还回）
    private var paletteHere: Bool { model.palette != nil && session.id == model.selection }

    var body: some View {
        bar
            .overlay(alignment: .bottom) {
                // 列表、暂存托盘从输入框往上长（不改终端的行列数）
                // 第 4 步：附件条贴着输入框，暂存托盘在它上面
                VStack(spacing: 6) {
                    if paletteHere {
                        PaletteList(model: model)
                    } else if !session.ended {
                        if !(model.tray[session.id] ?? []).isEmpty {
                            TrayList(model: model, address: session.id)
                        }
                        if !(model.attachments[session.id] ?? []).isEmpty {
                            AttachmentStrip(model: model, address: session.id)
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(height: rowHeight, alignment: .bottom)
                .offset(y: -(rowHeight + 6))
            }
    }

    private var bar: some View {
        Group {
            if session.ended {
                EndedBar(session: session, model: model, compact: compact)
            } else if paletteHere {
                PaletteQueryRow(model: model)
            } else if let p = session.permission {
                lockedRow(p)
            } else if let q = session.question, !model.passthrough {
                questionRow(q)
            } else if let d = prompt {
                draftRow(d)
            } else if model.passthrough {
                passthroughRow
            } else {
                inputRow
            }
        }
        .frame(height: rowHeight)
        .modifier(ComposerSurface(shape: shape, compact: compact, multiline: rowHeight > baseHeight))
        .overlay {
            // 锁定时不给玻璃染色（琥珀在玻璃上会变成灰橄榄），改成琥珀描边 + 顶部内侧 14pt 的琥珀渐隐
            if locked {
                LinearGradient(
                    stops: [.init(color: Theme.amber.opacity(0.10), location: 0),
                            .init(color: Theme.amber.opacity(0), location: 14 / baseHeight)],
                    startPoint: .top, endPoint: .bottom)
                    .clipShape(shape)
                    .allowsHitTesting(false)
            }
        }
        .overlay(shape.strokeBorder(locked ? Theme.edgeAmber : Theme.edge(0.18, 0.06), lineWidth: 1))
        .animation(.easeOut(duration: 0.18), value: locked)
        .animation(.easeOut(duration: 0.12), value: rowHeight)
    }

    // MARK: 输入

    private var inputRow: some View {
        let text = model.draft(for: session.id)
        let empty = text.wrappedValue.isEmpty
        // 只有附件没有字也能发
        let hasFiles = !(model.attachments[session.id] ?? []).isEmpty
        let sendState: SendButton.Mode = empty && !hasFiles ? (session.status == .working ? .stop : .idle) : .ready

        // 底对齐：多行时按钮留在最后一行旁边。每个控件占 32 高，文本框上下各留 5
        return HStack(alignment: .bottom, spacing: 8) {
            if showsKeyboardKey {
                Menu {
                    attachMenu
                } label: { plusIcon }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .frame(height: Theme.s(32))
                    .help(L("Files / Screenshot / Clipboard"))
            } else {
                // 输入条太窄：直通键收进 + 菜单
                Menu {
                    attachMenu
                    Divider()
                    Button(L("Keyboard Passthrough (⌘⇧A)")) { withAnimation(.easeOut(duration: 0.15)) { model.passthrough = true } }
                } label: { plusIcon }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .frame(height: Theme.s(32))
                    .help(L("Files / Screenshot / Clipboard Image / Keyboard Passthrough"))
            }

            ZStack(alignment: .topLeading) {
                if empty {
                    Text(L("Message %@", session.name))
                        .font(Theme.ui(14))
                        .foregroundStyle(Theme.t3)
                        .padding(.top, 2)
                        .allowsHitTesting(false)
                }
                ComposerField(address: session.id, text: text, height: $fieldHeight,
                              canSubmitEmpty: { [model, id = session.id] in !(model.attachments[id] ?? []).isEmpty },
                              onHistory: { model.historyStep(session.id, $0) },
                              onSlash: {
                                  guard model.mode == .real, session.permission == nil, session.question == nil else { return false }
                                  model.slashPassthrough(session.id)
                                  return true
                              }) {
                    model.send(session.id)
                }
                .frame(height: fieldHeight)
            }
            .padding(.vertical, 5)

            if let note = model.notes[session.id], !note.isEmpty {
                Text(note)
                    .font(Theme.ui(12))
                    .foregroundStyle(Theme.amber)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: Theme.s(260), alignment: .trailing)
                    .frame(height: Theme.s(32))
                    .help(note)
            } else if let i = model.historyIndex[session.id] {
                Text("↑ \(i + 1)/\((model.history[session.id] ?? []).count)")
                    .readout(.label)
                    .foregroundStyle(Theme.t3)
                    .fixedSize()
                    .frame(height: Theme.s(32))
                    .help(L("Browse sent prompts: ↑ older, ↓ newer"))
            } else if !empty && showsHint {
                HStack(spacing: 4) {
                    Keycap(keys: "↩")
                    Text(L("Send")).font(Theme.ui(12, .medium)).foregroundStyle(Theme.ink(0.55))
                    Text("·").font(Theme.ui(12)).foregroundStyle(Theme.t4)
                    Keycap(keys: "⇧↩")
                    Text(L("New Line")).font(Theme.ui(12, .medium)).foregroundStyle(Theme.ink(0.55))
                }
                .fixedSize()
                .frame(height: Theme.s(32))
                .transition(.opacity)
            }

            // 模式不知道（不是 islet 建的、屏幕上还没读到或认不出）就不显示，不猜（DESIGN.md 22.6）
            if let tag = ModeTag(mode: session.permissionMode, iconOnly: modeIconOnly) {
                tag.frame(height: Theme.s(32))
            }

            Button {
                withAnimation(.easeOut(duration: 0.15)) { model.passthrough = true }
            } label: {
                Symbol.keyboard.image(Theme.t2)
                    .frame(width: Theme.s(28), height: Theme.s(28))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(width: showsKeyboardKey ? nil : 0, height: Theme.s(32))
            .opacity(showsKeyboardKey ? 1 : 0)
            .keyboardShortcut("a", modifiers: [.command, .shift])
            .help(L("Keyboard passthrough ⌘⇧A: keys go straight to the terminal (for the / command menu, @ completion, arrow keys)"))

            SendButton(mode: sendState) {
                if sendState == .stop { model.interrupt(session.id) } else { model.send(session.id) }
            }
        }
        .padding(.leading, compact ? 6 : 12)
        .padding(.trailing, compact ? 4 : 10)
        .padding(.vertical, compact ? 4 : 10)
        .animation(.easeOut(duration: 0.15), value: empty)
    }

    /// + 菜单（第 4 步）：选文件、截图、粘贴剪贴板、两台电脑的剪贴板
    @ViewBuilder
    private var attachMenu: some View {
        Button(L("Choose Files…")) { model.chooseFiles(for: session.id) }
        Button(L("Screenshot…")) { model.screenshot(for: session.id) }
        Button(L("Paste Image or Files from Clipboard (⌘V)")) {
            MainActor.assumeIsolated {
                if let tv = ComposerField.field(for: session.id) as? ComposerTextView { model.pasteInComposer(session.id, tv) }
            }
        }
        Divider()
        Button(L("Push This Mac's Clipboard to %@ (⌘⇧C)", model.hostLabel)) { model.pushClipboard() }
            .disabled(model.hostCaps.clipboardBlock != nil)
        Button(L("Pull Clipboard from %@ (⌘⇧V)", model.hostLabel)) { model.pullClipboard() }
            .disabled(model.hostCaps.clipboardBlock != nil)
        if let why = model.hostCaps.clipboardBlock {
            Text(why)
        }
        Button(L("Copy Last Reply (⌥⌘C)")) { model.copyLastReply(session.id) }
    }

    private var plusIcon: some View {
        Image(systemName: "plus")
            .font(.system(size: Theme.s(13), weight: .medium))
            .foregroundStyle(Theme.t2)
            .frame(width: Theme.s(28), height: Theme.s(28))
            .background(Circle().fill(Theme.lift))
    }

    // MARK: 直通

    private var passthroughRow: some View {
        HStack(spacing: 10) {
            Symbol.keyboard.image(Theme.t1)
            Text(L("Keyboard passthrough"))
                .font(Theme.ui(13, .semibold))
                .foregroundStyle(Theme.t1)
            Text(L("Keys go straight to the terminal: use the / command menu, @ completion and arrow keys"))
                .font(Theme.ui(12))
                .foregroundStyle(Theme.t3)
                .lineLimit(1)
                .layoutPriority(-1)
            Spacer(minLength: 12)
            Button {
                withAnimation(.easeOut(duration: 0.15)) { model.passthrough = false }
            } label: {
                HStack(spacing: 6) {
                    Text(L("Back to Input"))
                    Keycap(keys: "⌘⇧A", color: Theme.ink(0.6))
                }
            }
            .buttonStyle(SecondaryButtonStyle())
            .keyboardShortcut("a", modifiers: [.command, .shift])
        }
        .padding(.leading, 16)
        .padding(.trailing, 12)
    }

    // MARK: 提问（blocked 没有 kind）

    private func questionRow(_ q: String) -> some View {
        HStack(spacing: 10) {
            Symbol.hand.image(Theme.amber)
            Text(L("Claude is asking you"))
                .font(Theme.ui(13, .semibold))
                .foregroundStyle(Theme.t1)
            Text(q)
                .font(Theme.code(12))
                .foregroundStyle(Theme.t2)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(q)
            Spacer(minLength: 12)
            Button {
                withAnimation(.easeOut(duration: 0.15)) { model.passthrough = true }
            } label: {
                HStack(spacing: 6) {
                    Text(L("Answer in Terminal"))
                    Keycap(keys: "⌘⇧A", color: Theme.onFill(0.5))
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .keyboardShortcut("a", modifiers: [.command, .shift])
        }
        .padding(.leading, 16)
        .padding(.trailing, 12)
    }

    // MARK: 发送前发现终端里有半句草稿（规则 2）

    private func draftRow(_ d: DraftPrompt) -> some View {
        HStack(spacing: 10) {
            Symbol.keyboard.image(Theme.amber)
            Text(L("There's unsent text in the terminal"))
                .font(Theme.ui(13, .semibold))
                .foregroundStyle(Theme.t1)
            Text(d.existing)
                .font(Theme.code(12))
                .foregroundStyle(Theme.t2)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(d.existing)
            Spacer(minLength: 12)
            Button(L("Cancel")) { model.backend?.resolveDraft(.cancel) }
                .buttonStyle(PlainTextButtonStyle())
                .keyboardShortcut(.escape, modifiers: [])
            Button(L("Stash It")) { model.backend?.resolveDraft(.stash) }
                .buttonStyle(PlainTextButtonStyle())
                .help(L("Put this message in the stash tray; deal with the text in the terminal yourself"))
            Button(L("Append")) { model.backend?.resolveDraft(.append) }
                .buttonStyle(SecondaryButtonStyle())
            Button {
                model.backend?.resolveDraft(.clear)
            } label: {
                HStack(spacing: 6) {
                    Text(L("Clear and Send"))
                    Keycap(keys: "⌘↩", color: Theme.onFill(0.5))
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .keyboardShortcut(.return, modifiers: .command)
        }
        .padding(.leading, 16)
        .padding(.trailing, 12)
    }

    // MARK: 权限锁定

    private func lockedRow(_ p: PermissionRequest) -> some View {
        HStack(spacing: 10) {
            Symbol.hand.image(Theme.amber)
            Text(L("Waiting for approval"))
                .font(Theme.ui(13, .semibold))
                .foregroundStyle(Theme.t1)
            HStack(spacing: 7) {
                Text(p.tool).font(Theme.mono(12, 600)).foregroundStyle(Theme.t1)
                Text(p.command).font(Theme.mono(12)).foregroundStyle(Theme.t2)
            }
            .lineLimit(1)
            .truncationMode(.tail)
            .help(p.command)
            .layoutPriority(-1)
            Spacer(minLength: 12)
            if !compact || width >= 560 {
                Button(L("Deny with Reason…")) {}.buttonStyle(PlainTextButtonStyle())
            }
            // 分屏的窄输入条（< 520）：键帽收起，快捷键照样有效（悬停提示里写着）
            Button {
                model.deny(session.id)
            } label: {
                HStack(spacing: 6) {
                    Text(L("Deny"))
                    if !compact || width >= 520 { Keycap(keys: "⌘.", color: Theme.ink(0.5)) }
                }
                .fixedSize()
            }
            .buttonStyle(SecondaryButtonStyle(minWidth: compact ? 52 : 64))
            .keyboardShortcut(".", modifiers: .command)
            .help(L("Deny ⌘."))
            Button {
                model.allow(session.id)
            } label: {
                HStack(spacing: 6) {
                    Text(L("Allow Once"))
                    if !compact || width >= 520 { Keycap(keys: "⌘↩", color: Theme.onFill(0.5)) }
                }
                .fixedSize()
            }
            .buttonStyle(PrimaryButtonStyle(minWidth: compact ? 72 : 84))
            .keyboardShortcut(.return, modifiers: .command)
            .help(L("Allow Once ⌘↩"))
        }
        .padding(.leading, 16)
        .padding(.trailing, 12)
    }
}

/// 模式标签：中性色（TUI 里那个紫色的才是 Claude 自己的）
/// 输入框右边的权限模式标签：读自 Claude Code 终端画面底部那一行（shift+tab 切换的那个）。
/// 只认得这几种；认不出的不显示
struct ModeTag: View {
    /// SF Symbol standing in for the TUI's ⏸ / ⏵⏵ (neither glyph is in SF Pro or Commit Mono, DESIGN.md §25)
    let icon: String
    let text: String
    var iconOnly = false

    init?(mode: String?, iconOnly: Bool = false) {
        switch mode {
        case "manual"?: (icon, text) = ("pause.fill", "MANUAL")
        case "acceptEdits"?: (icon, text) = ("forward.fill", "EDITS")
        case "auto"?: (icon, text) = ("forward.fill", "AUTO")
        case "plan"?: (icon, text) = ("pause.fill", "PLAN")
        case "bypassPermissions"?: (icon, text) = ("forward.fill", "BYPASS")
        default: return nil
        }
        self.iconOnly = iconOnly
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: Theme.s(9), weight: .medium))
            if !iconOnly {
                Text(text).readout(.label)
            }
        }
            .foregroundStyle(Theme.t2)
            .padding(.horizontal, 7)
            .frame(height: Theme.s(22))
            .background(Capsule().fill(Theme.lift))
            .fixedSize()
            .help(L("Claude Code's current permission mode (read from the bottom of the terminal; press shift+tab in the terminal to change it)"))
            .background(DevMarker(id: "mode-tag"))
    }
}

/// 发送钮：实心，不是玻璃
struct SendButton: View {
    enum Mode { case idle, ready, stop }
    let mode: Mode
    var action: () -> Void = {}

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(mode == .ready ? Theme.coral : Theme.ink(0.10))
                switch mode {
                case .stop:
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(Theme.t1)
                        .frame(width: Theme.s(10), height: Theme.s(10))
                case .ready:
                    Image(systemName: "arrow.up")
                        .font(.system(size: Theme.s(13), weight: .medium))
                        .foregroundStyle(Theme.onFill(0.9))
                case .idle:
                    Image(systemName: "arrow.up")
                        .font(.system(size: Theme.s(13), weight: .medium))
                        .foregroundStyle(Theme.t4)
                }
            }
            .frame(width: Theme.s(32), height: Theme.s(32))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(mode == .idle)
        .help(mode == .stop ? L("Interrupt (Esc)") : L("Send"))
    }
}

/// 原生文本框：珊瑚色光标、系统输入法、↩ 发送、⇧↩ 换行；输入法组字时回车交给输入法
struct ComposerField: NSViewRepresentable {
    /// 这个输入框属于哪个会话（分屏后每格的输入条各是各的，按会话找，17.13 第 4 条）
    let address: String
    @Binding var text: String
    /// 内容高度，夹在 1 行到 10 行之间；超过 10 行在框内滚动
    @Binding var height: CGFloat
    /// 空着按 ↩ 也算（新建会话：空着只开会话）
    var submitsEmpty = false
    /// 第 4 步：空着但有附件时 ↩ 也发
    var canSubmitEmpty: (() -> Bool)? = nil
    /// 建出来时抢焦点（新建会话的那一条不抢：光标先在 WHERE）
    var grabsFocus = true
    /// ↑ / ↓（-1 / +1）：返回 true 表示翻了历史（UI-PLAN-v5 E 第 7 条）
    var onHistory: ((Int) -> Bool)? = nil
    /// 空输入框打 `/`：返回 true 表示转给了终端（这个 `/` 不进输入框）
    var onSlash: (() -> Bool)? = nil
    var onSubmit: () -> Void

    static let maxLines: CGFloat = 10

    /// 14 pt at the standard interface text size
    static var fontSize: CGFloat { (14 * Theme.k).rounded() }
    /// Font, text colour and caret: islet ivory with a coral caret; native label colour with the accent caret
    @MainActor static func style(_ tv: NSTextView) {
        tv.font = .systemFont(ofSize: fontSize)
        tv.textColor = Theme.native ? .labelColor : NSColor(Theme.t1)
        tv.insertionPointColor = Theme.native ? .controlAccentColor : NSColor(Theme.coral)
    }

    private final class Entry {
        weak var view: NSTextView?
        init(_ v: NSTextView) { view = v }
    }
    /// 会话 → 它的输入框。终端不在直通却拿到了焦点（点了一下终端）时，敲的字交回这一格的输入框（RealTerminal.swift IsletTerminalView）
    @MainActor private static var fields: [String: Entry] = [:]
    /// 焦点格里的会话（AppModel 设）
    @MainActor static var focusedAddress: () -> String? = { nil }

    @MainActor static func field(for address: String?) -> NSTextView? {
        guard let address else { return nil }
        return fields[address]?.view
    }

    @MainActor static func focusedField() -> NSTextView? { field(for: focusedAddress()) }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        // 第 4 步：用子类 ComposerTextView（自己接粘贴、拖放）。在子类上调 scrollableTextView()，建出来的文本视图就是子类
        let scroll = ComposerTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.borderType = .noBorder
        guard let tv = scroll.documentView as? NSTextView else { return scroll }
        if let ctv = tv as? ComposerTextView {
            ctv.address = address
        } else {
            AppLog.write("输入框 \(address)：scrollableTextView 建出来的不是 ComposerTextView（\(type(of: tv))），粘贴图片、拖文件进输入框不可用")
        }
        tv.delegate = context.coordinator
        tv.drawsBackground = false
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        ComposerField.style(tv)
        tv.textContainerInset = NSSize(width: 0, height: 2)
        tv.textContainer?.lineFragmentPadding = 0
        tv.string = text
        Self.fields[address] = Entry(tv)
        if !ReviewMode.isOn, grabsFocus {
            // 刚点了终端（要在终端里选字、⌘C）时不抢焦点；敲的字照样会交回这里
            DispatchQueue.main.async {
                guard let w = tv.window else { return }
                if w.firstResponder is IsletTerminalView, Date().timeIntervalSince(IsletTerminalView.lastClick) < 1 { return }
                w.makeFirstResponder(tv)
            }
        }
        DispatchQueue.main.async { context.coordinator.measure(tv) }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? NSTextView else { return }
        // 单屏时同一个输入框跟着选中的会话换：登记跟着换
        if Self.fields[address]?.view !== tv { Self.fields[address] = Entry(tv) }
        (tv as? ComposerTextView)?.address = address
        // Style or text size changed since the view was built (the parent redraws on either)
        if tv.font?.pointSize != ComposerField.fontSize || (tv.textColor == .labelColor) != Theme.native {
            ComposerField.style(tv)
            DispatchQueue.main.async { context.coordinator.measure(tv) }
        }
        if tv.string != text && !tv.hasMarkedText() {
            tv.string = text
            DispatchQueue.main.async { context.coordinator.measure(tv) }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerField
        init(_ parent: ComposerField) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.text = tv.string
            measure(tv)
        }

        /// 按排版结果算内容高度（含输入法组字中的文字），夹在 1–10 行
        func measure(_ tv: NSTextView) {
            guard let lm = tv.layoutManager, let tc = tv.textContainer else { return }
            lm.ensureLayout(for: tc)
            let inset = tv.textContainerInset.height * 2
            let line = lm.defaultLineHeight(for: tv.font ?? .systemFont(ofSize: 14))
            let used = lm.usedRect(for: tc).height + inset
            let h = min(max(used, (22 * Theme.k).rounded()), (line * ComposerField.maxLines + inset).rounded(.up))
            if abs(parent.height - h) > 0.5 {
                parent.height = h
            }
        }

        func textView(_ tv: NSTextView, shouldChangeTextIn range: NSRange, replacementString s: String?) -> Bool {
            // 粘贴进来的 `/` 不算打了一个 `/`（第 19.12 节第 3 条）
            if s == "/", tv.string.isEmpty, !tv.hasMarkedText(), (tv as? ComposerTextView)?.pastingText != true,
               let f = parent.onSlash, f() { return false }
            return true
        }

        func textView(_ tv: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.moveUp(_:)) || selector == #selector(NSResponder.moveDown(_:)) {
                // 输入框为空（或正在翻）时翻历史；有字时只移动光标
                guard let h = parent.onHistory, !tv.hasMarkedText() else { return false }
                let handled = h(selector == #selector(NSResponder.moveUp(_:)) ? -1 : 1)
                if handled {
                    DispatchQueue.main.async { tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0)) }
                }
                return handled
            }
            guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                tv.insertNewlineIgnoringFieldEditor(nil)
                return true
            }
            if tv.hasMarkedText() { return false }
            if parent.submitsEmpty || !tv.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || parent.canSubmitEmpty?() == true {
                parent.onSubmit()
            }
            return true
        }
    }
}

/// 输入框的底：单屏是玻璃（多行时垫一层纯黑，免得终端的字从玻璃后面透出来和草稿叠在一起）；
/// 分屏时叠在黑色的终端上，玻璃会透出终端的字，改成不透明：黑上抬一层墨色 α0.07（UI-PLAN-split.md 第 3 节）
struct ComposerSurface<S: Shape>: ViewModifier {
    let shape: S
    let compact: Bool
    let multiline: Bool

    func body(content: Content) -> some View {
        if compact {
            content
                .background(shape.fill(Theme.lift))
                .background(shape.fill(Theme.solid))
        } else {
            content
                .islandGlass(shape)
                .background(shape.fill(Theme.solid.opacity(multiline ? 1 : 0)))
        }
    }
}

/// 输入框的文本视图（第 4 步）：⌘V 先看剪贴板里是什么，图片、文件变成附件，字照常进来；拖进来的文件、图片也变成附件。
/// 读写都经 LocalClip（开发时是单独的测试剪贴板）
final class ComposerTextView: NSTextView {
    var address = ""
    /// 正在粘贴：这时进来的 `/` 不进直通
    private(set) var pastingText = false

    func insertPasted(_ s: String) {
        pastingText = true
        defer { pastingText = false }
        insertText(s, replacementRange: selectedRange())
    }

    override func paste(_ sender: Any?) {
        guard let m = Step4Bridge.model, !address.isEmpty else { return super.paste(sender) }
        m.pasteInComposer(address, self)
    }

    override func pasteAsPlainText(_ sender: Any?) { paste(sender) }

    override func copy(_ sender: Any?) {
        let r = selectedRange()
        guard r.length > 0 else { return }
        LocalClip.setText((string as NSString).substring(with: r))
    }

    override func cut(_ sender: Any?) {
        let r = selectedRange()
        guard r.length > 0 else { return }
        copy(sender)
        insertText("", replacementRange: r)
    }

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        var t = super.acceptableDragTypes
        for x in Step4Drop.types where !t.contains(x) { t.append(x) }
        return t
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if Step4Drop.hasFileOrImage(sender.draggingPasteboard) {
            return Step4Bridge.model?.dragEntered(sender.draggingPasteboard, on: address) ?? .copy
        }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        Step4Drop.hasFileOrImage(sender.draggingPasteboard) ? .copy : super.draggingUpdated(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        Step4Bridge.model?.dragExited(address)
        super.draggingExited(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if Step4Drop.hasFileOrImage(sender.draggingPasteboard), let m = Step4Bridge.model {
            return m.dropped(sender.draggingPasteboard, on: address, passthrough: false)
        }
        return super.performDragOperation(sender)
    }
}
