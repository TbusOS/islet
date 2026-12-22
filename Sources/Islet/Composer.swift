import AppKit
import SwiftUI

/// Local composer: a Liquid Glass panel. All typing stays local; only ↩ sends the whole message to Claude on the host.
/// Proportional font and a coral caret, no `>`: a different "voice" from the TUI's own input line.
/// While the selected session waits for a permission it becomes a locked row: the only place in islet where shortcuts answer permissions.
/// Grows to at most 10 lines, upwards over the bottom edge of the terminal (RootView places it in an overlay); terminal rows and columns don't change.
struct Composer: View {
    let session: Session
    @ObservedObject var model: AppModel
    /// Split view: the input bar at the bottom of the focused pane (opaque, 40 high, radius 12); sheds parts when narrow (UI-PLAN-split.md §3)
    var compact = false
    /// Width of the input bar (split view only; decides which parts to drop)
    var width: CGFloat = .infinity
    /// Maximum height with several lines (in split view, at most half of this pane's terminal height)
    var maxHeight: CGFloat = .infinity
    /// Height of the text field's content (22 for one line)
    @State private var fieldHeight: CGFloat = 22

    private var baseHeight: CGFloat { compact ? Theme.s(40) : Theme.composerHeight }

    /// Row height = text field + 15 above and below (split view: 9); the locked, question, draft and passthrough rows are fixed at 52 (split view: 40)
    private var rowHeight: CGFloat {
        guard session.permission == nil, !model.passthrough, !asking, prompt == nil, !paletteHere, !session.ended else { return baseHeight }
        return min(max(baseHeight, fieldHeight + Theme.s(compact ? 18 : 30)), max(baseHeight, maxHeight))
    }

    // What the input bar drops as it narrows: send hint → passthrough key moves into the + menu → mode tag keeps only its icon (UI-PLAN-split.md §3)
    private var showsHint: Bool { !compact || width >= 600 }
    private var showsKeyboardKey: Bool { !compact || width >= 520 }
    private var modeIconOnly: Bool { compact && width < 470 }

    /// It needs an answer from you, but not to a permission request: answer in the terminal
    private var asking: Bool { session.question != nil && !model.passthrough }

    /// Draft held back before sending (shown only if it belongs to this session)
    private var prompt: DraftPrompt? {
        model.draftPrompt.flatMap { $0.address == session.id ? $0 : nil }
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: compact ? 12 : Theme.islandRadius, style: .continuous)
    }

    private var locked: Bool { session.permission != nil || asking || prompt != nil }

    /// While ⌘K is open this bar is the query field; the draft stays in the model as it was (Esc brings it back)
    private var paletteHere: Bool { model.palette != nil && session.id == model.selection }

    var body: some View {
        bar
            .overlay(alignment: .bottom) {
                // Lists and the stash tray grow upwards from the composer (terminal rows and columns don't change)
                // Step 4: the attachment strip sits right on the composer, the stash tray above it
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
            // Locked: don't tint the glass (amber on glass turns grey-olive); use an amber outline plus a 14 pt amber fade inside the top edge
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

    // MARK: Input

    private var inputRow: some View {
        let text = model.draft(for: session.id)
        let empty = text.wrappedValue.isEmpty
        // Attachments without text can be sent too
        let hasFiles = !(model.attachments[session.id] ?? []).isEmpty
        let sendState: SendButton.Mode = empty && !hasFiles ? (session.status == .working ? .stop : .idle) : .ready

        // Bottom aligned: with several lines the buttons stay next to the last one. Each control is 32 high; the text field has 5 above and below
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
                // Input bar too narrow: the passthrough key moves into the + menu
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

            // Mode unknown (not created by islet, screen not read yet or not recognised): show nothing, don't guess (DESIGN.md §22.6)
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

    /// The + menu (step 4): choose files, screenshot, paste the clipboard, clipboards of the two computers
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

    // MARK: Passthrough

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

    // MARK: Question (blocked without a kind)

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

    // MARK: Unsent text found in the terminal before sending (rule 2)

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

    // MARK: Permission lock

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
            // Narrow input bar in split view (< 520): keycaps are dropped, the shortcuts still work (the tooltips mention them)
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

/// Mode tag: neutral colour (the purple one in the TUI is Claude's own)
/// Permission mode tag on the right of the composer: read from the bottom line of Claude Code's terminal screen (the one shift+tab switches).
/// Only these are recognised; anything else isn't shown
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

/// Send button: solid, not glass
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

/// Native text view: coral caret, system input methods, ↩ sends, ⇧↩ new line; while an input method is composing, ↩ goes to the input method
struct ComposerField: NSViewRepresentable {
    /// Which session this composer belongs to (in split view every pane has its own input bar, looked up by session; §17.13, item 4)
    let address: String
    @Binding var text: String
    /// Content height, clamped to 1–10 lines; beyond 10 lines it scrolls inside the field
    @Binding var height: CGFloat
    /// ↩ counts even when empty (new session: empty just starts the session)
    var submitsEmpty = false
    /// Step 4: ↩ also sends when empty but with attachments
    var canSubmitEmpty: (() -> Bool)? = nil
    /// Takes focus when created (not the one in the new session form: the caret starts in WHERE)
    var grabsFocus = true
    /// ↑ / ↓ (-1 / +1): returns true if it moved through the history (UI-PLAN-v5 E, item 7)
    var onHistory: ((Int) -> Bool)? = nil
    /// `/` typed in an empty composer: returns true if it was passed to the terminal (this `/` doesn't go into the composer)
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
    /// Session → its composer. If a click focuses the terminal without passthrough, keys go to that pane's composer (RealTerminal.swift IsletTerminalView)
    @MainActor private static var fields: [String: Entry] = [:]
    /// The session in the focused pane (set by AppModel)
    @MainActor static var focusedAddress: () -> String? = { nil }

    @MainActor static func field(for address: String?) -> NSTextView? {
        guard let address else { return nil }
        return fields[address]?.view
    }

    @MainActor static func focusedField() -> NSTextView? { field(for: focusedAddress()) }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        // Step 4: the subclass ComposerTextView (own paste, drag and drop). Calling scrollableTextView() on it makes the text view that subclass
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
            // Don't take focus right after a click on the terminal (to select text there, ⌘C); keys still come back here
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
        // With a single pane the same composer follows the selected session: update its entry too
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

        /// Content height from the layout (including text still being composed by an input method), clamped to 1–10 lines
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
            // A pasted `/` doesn't count as typing one (§19.12, item 3)
            if s == "/", tv.string.isEmpty, !tv.hasMarkedText(), (tv as? ComposerTextView)?.pastingText != true,
               let f = parent.onSlash, f() { return false }
            return true
        }

        func textView(_ tv: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.moveUp(_:)) || selector == #selector(NSResponder.moveDown(_:)) {
                // Browse the history when the composer is empty (or already browsing); with text, only move the caret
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

/// Composer background: glass with a single pane (solid black behind it for several lines, or terminal text would show through onto the draft);
/// in split view it lies on the black terminal and glass would show its text, so it is opaque: black raised by ink α0.07 (UI-PLAN-split.md §3)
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

/// The composer's text view (step 4): ⌘V checks the clipboard: images and files become attachments, text goes in. Dropped files and images too.
/// Reads and writes go through LocalClip (a separate test pasteboard during development)
final class ComposerTextView: NSTextView {
    var address = ""
    /// Pasting: a `/` that comes in now doesn't start passthrough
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
