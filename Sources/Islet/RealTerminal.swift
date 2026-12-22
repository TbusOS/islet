import AppKit
import GhosttyKit
import GhosttyTerminal
import IsletKit
import SwiftUI

/// libghostty appearance settings: colours, fonts and padding match the original simulated terminal (TerminalPalette in Theme.swift)
@MainActor
enum GhosttyLook {
    private static func hex(_ v: UInt32) -> String { String(format: "%06X", v) }

    /// Chinese character spacing (DESIGN.md §17): a Chinese character takes two cells. A Commit Mono cell is 0.6 em wide (7.8pt at 13pt,
    /// rounded to 16px on a 2x screen), so two cells = 1.2 em; a PingFang character is 1 em wide with a glyph of about 0.92 em,
    /// which leaves about 4pt after each one: 「只回复」 looks like 「只 回 复」. libghostty's default font (JetBrains Mono, also 0.6) is just as wide,
    /// and font-codepoint-map alone only scales PingFang up about 4% by ic_width (`CodepointResolver.zig:276`, `Metrics.zig:182`), too little to see.
    /// Fix: make the cell 10% narrower (adjust-cell-width): 16px → 14px on a 2x screen, and the gap between characters drops from about 8px to 4px.
    /// The cost is that Latin letters are 10% tighter too. Comparison images are in logs/step2/font/.
    /// Chinese still uses PingFang through font-codepoint-map (Simplified Chinese glyphs).
    /// `--dev-font-variant current|fixed|default` is only for comparison screenshots: current is the step 1 setup, default sets no font.
    static let fontVariant = DevArgs.value("--dev-font-variant") ?? "fixed"
    static let cjkRanges = "U+3000-U+303F,U+3400-U+4DBF,U+4E00-U+9FFF,U+F900-U+FAFF,U+FF00-U+FFEF"

    static let controller: TerminalController = {
        let base = TerminalConfiguration { b in
            switch fontVariant {
            case "current":
                b.withFontFamily("CommitMono")
                b.withFontFamily("PingFang SC")
            case "default":
                break
            default:
                for f in TerminalPalette.fontFamilies { b.withFontFamily(f) }
                b.withCustom("font-codepoint-map", "\(cjkRanges)=\(TerminalPalette.cjkFont)")
                b.withCustom("adjust-cell-width", DevArgs.value("--dev-cell-adjust") ?? TerminalPalette.cellWidthAdjust)
            }
            b.withFontSize(Float(TerminalPalette.fontSize))
            b.withWindowPaddingX(16)
            b.withWindowPaddingY(12)
            b.withCustom("window-padding-balance", "false")
            b.withCursorStyleBlink(false)
            // Step 4: OSC 52 from the remote side (Claude's /copy etc.) doesn't write the system clipboard: libghostty asks IsletTerminalView's
            // delegate and islet writes it (in development a test pasteboard, not the one in use). The default, allow, writes NSPasteboard.general
            b.withCustom("clipboard-write", "ask")
        }
        let c = TerminalController(configuration: base, theme: theme(native: ThemeStore.shared.native))
        if let issue = c.lastConfigurationIssue { AppLog.write("ghostty 配置问题：\(issue)") }
        return c
    }()

    private static func colors(_ p: TerminalPalette.Colors) -> TerminalConfiguration {
        TerminalConfiguration { b in
            b.withBackground(hex(p.background))
            b.withForeground(hex(p.foreground))
            b.withCursorColor(hex(p.cursor))
            b.withCursorText(hex(p.cursorText))
            b.withSelectionBackground(hex(p.selection))
            for (i, c) in p.ansi.enumerated() { b.withPalette(i, color: "#" + hex(c)) }
        }
    }

    /// islet: the same colours for light and dark (its window is always dark).
    /// Native: light and dark palettes; each terminal view picks one from its effective appearance
    /// (AppTerminalView.viewDidChangeEffectiveAppearance → controller.setColorScheme)
    static func theme(native: Bool) -> TerminalTheme {
        native
            ? TerminalTheme(light: colors(TerminalPalette.nativeLight), dark: colors(TerminalPalette.nativeDark))
            : TerminalTheme(light: colors(TerminalPalette.islet), dark: colors(TerminalPalette.islet))
    }

    /// Whether the shared controller has been built (building it starts libghostty; don't do that just to restyle)
    private(set) static var built = false
    private static var appliedNative: Bool?

    /// Style switched: hand libghostty the new theme. `setTheme` renders a new config and calls
    /// `ghostty_app_update_config`, which every live surface picks up, so open terminals change colour at once
    static func applyTheme() {
        let native = ThemeStore.shared.native
        guard built, appliedNative != native else { return }
        appliedNative = native
        let changed = controller.setTheme(theme(native: native))
        AppLog.write("终端配色：换成 \(native ? "macOS 原生（浅/深两套）" : "islet")，setTheme \(changed)\(controller.lastConfigurationIssue.map { "，配置问题 \($0)" } ?? "")")
    }

    /// Call where the controller is first handed to a view
    static func shared() -> TerminalController {
        let c = controller
        if !built {
            built = true
            appliedNative = ThemeStore.shared.native
        }
        return c
    }
}

/// One session's terminal view. Takes focus only in passthrough; records when real keys are pressed, so their bytes can be marked as human input.
/// TerminalBox owns it; `TerminalStageView` only decides which pane it sits in and how it is clipped. Moving panes doesn't rebuild it (DESIGN.md §18)
final class IsletTerminalView: AppTerminalView, TerminalSurfaceClipboardConfirmationDelegate,
    TerminalSurfaceOpenURLHandlingDelegate, TerminalSurfaceLifecycleDelegate, TerminalSurfaceHoverLinkDelegate, TerminalSurfaceScrollbarDelegate {
    var address = ""
    /// Step 4: the attached libghostty surface (⌘C reads the selection from it). The delegate reports attach and detach
    private(set) var liveSurface: TerminalSurface?
    var allowFocus = false
    /// Whether the last placement was in passthrough (focus goes back to the composer only at the moment passthrough ends)
    var typing = false
    var onKey: (() -> Void)?
    /// Mouse down: this pane becomes the focused pane (libghostty takes first responder on mouse down, so the model must follow; §17.13 item 3)
    var onMouseDown: ((String) -> Void)?
    /// Time of the last click: a newly created composer doesn't take focus right after it (keeps text selection and ⌘C in the terminal working)
    static var lastClick = Date.distantPast

    override var acceptsFirstResponder: Bool { allowFocus }

    /// The first click counts even in a background window: the focused pane follows it (no mouse bytes outside passthrough: TerminalBox.fromTerminal)
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        Self.lastClick = Date()
        onMouseDown?(address)
        // ⌘-click on paths and URLs: with Claude Code's mouse reporting on, libghostty ignores links (unless ⇧ is held too), so islet reads the screen.
        // Leave it to libghostty if it already found a link (reported on hover) or when scrolled back (the view differs from the screen islet keeps)
        if event.modifierFlags.contains(.command), !event.modifierFlags.contains(.shift), hoverLink == nil, !scrolledBack {
            let p = convert(event.locationInWindow, from: nil)
            if Step4Bridge.model?.cmdClickTerminal(address, x: p.x, yFromTop: bounds.height - p.y) == true {
                swallowMouseUp = true
                return
            }
        }
        super.mouseDown(with: event)
    }

    /// islet handled the ⌘-click itself: keep the matching mouse up from libghostty too (it never saw the press)
    private var swallowMouseUp = false
    override func mouseUp(with event: NSEvent) {
        if swallowMouseUp {
            swallowMouseUp = false
            return
        }
        super.mouseUp(with: event)
    }

    /// Scrollbar reported by libghostty: offset + len < total means the user has scrolled back
    private var scrolledBack = false
    func terminalDidUpdateScrollbar(_ s: TerminalScrollbar) {
        scrolledBack = s.offset + s.len < s.total
    }

    override func keyDown(with event: NSEvent) {
        // The terminal can get focus outside passthrough: on mouse down libghostty calls makeFirstResponder(self), ignoring acceptsFirstResponder
        // (kept so text can be selected and copied with ⌘C). Keys typed then go to this pane's composer, not the terminal (logs/step2/E-app.log).
        // If this pane has no composer (waiting for approval, asking a question), swallow them: no digits or arrows for the terminal (DESIGN.md §16.2)
        if !allowFocus {
            // This pane is no longer the focused one (the keyboard moved focus, the first responder stayed here): use the focused pane's composer
            if let tv = ComposerField.field(for: address) ?? ComposerField.focusedField(), let w = window, tv.window === w {
                w.makeFirstResponder(tv)
                tv.keyDown(with: event)
            } else {
                AppLog.write("按键没转给终端（\(address) 不在直通、这一格没有输入框）：keyCode \(event.keyCode)")
            }
            return
        }
        onKey?()
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Step 4: handle ⌘C / ⌘V here. In libghostty ⌘C is copy_to_clipboard, which writes the system clipboard directly, and ⌘V is
        // paste_from_clipboard, which only takes text from it (no images or files). Matched by key code (8 = C, 9 = V), so input methods don't matter
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        if event.type == .keyDown, mods == [.command], window?.firstResponder === self, event.keyCode == 8 || event.keyCode == 9 {
            if event.keyCode == 8 { copy(nil) } else { paste(nil) }
            return true
        }
        if window?.firstResponder === self { onKey?() }
        return super.performKeyEquivalent(with: event)
    }

    // MARK: Step 4: copy, paste, drag and drop, OSC 52, ⌘-click on paths (logic in Step4.swift)

    /// Copy the terminal selection to the local clipboard (Copy in the context menu and in the Edit menu also come here)
    override func copy(_ sender: Any?) {
        guard let s = liveSurface, s.hasSelection(), let text = s.readSelection(), !text.isEmpty else {
            AppLog.write("终端复制：\(address) 没有选中的字")
            return
        }
        Step4Bridge.model?.terminalCopied(address, text)
    }

    /// In passthrough: paste text into the terminal; upload images and files, then paste their host paths. Otherwise the pane's composer gets it
    override func paste(_ sender: Any?) {
        Step4Bridge.model?.pasteInTerminal(address, passthrough: allowFocus)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        Step4Bridge.model?.dragEntered(sender.draggingPasteboard, on: address) ?? []
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        Step4Drop.accepts(sender.draggingPasteboard) ? .copy : []
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        Step4Bridge.model?.dragExited(address)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        Step4Bridge.model?.dropped(sender.draggingPasteboard, on: address, passthrough: allowFocus) ?? false
    }

    func terminalDidRequestClipboardConfirmation(_ request: TerminalClipboardConfirmationRequest) {
        switch request.kind {
        case .osc52Write:
            Step4Bridge.model?.osc52Write(address, request.contents)
        case .osc52Read:
            AppLog.write("OSC 52：\(address) 想读本机剪贴板，不给")
        case .paste:
            AppLog.write("粘贴确认：\(address) \(request.contents.count) 字，不走这条路（islet 自己粘贴）")
        }
        // Always answer “not allowed”: islet has already written the clipboard, libghostty must not write the system clipboard again
        request.respond(allow: false)
    }

    func terminalShouldHandleOpenURL(_ url: String, kind: TerminalOpenURLKind) -> Bool {
        switch TerminalLink.classify(url) {
        case .path(let p):
            Step4Bridge.model?.openTerminalPath(address, p)
            return true
        case .url:
            AppLog.write("⌘ 点了网址：\(address) \(url)，交给系统打开")
            return false
        }
    }

    /// ⌘ held over a link or path: libghostty reports it once (nil on leaving). Only logged, to tell an undetected link from a missed click
    private var hoverLink: String?
    func terminalDidUpdateHoverLink(_ url: String?) {
        guard url != hoverLink else { return }
        hoverLink = url
        if let url { AppLog.write("⌘ 悬在链接上：\(address) \(url.prefix(200))") }
    }

    func terminalDidAttachSurface(_ surface: TerminalSurface) { liveSurface = surface }
    func terminalDidDetachSurface() { liveSurface = nil }
}

/// Where a session's terminal goes: `clip` is this pane's terminal area (the frame), `size` is the terminal view's size (from the settled layout).
/// Dragging a divider or picking after ⌘D changes only the frame; the view keeps its size, bottom left, clipped: no RESIZE (UI-PLAN-split.md §10, 4 steps)
struct TerminalSlot: Equatable {
    let clip: CGRect
    let size: CGSize
    /// With the composer or approval bar over the bottom of this pane, the screen shifts up by 46 pt (columns and rows unchanged)
    let shift: CGFloat
    let passthrough: Bool
}

/// Container of all terminal views (AppKit). Each box has a clipping view with its terminal view inside.
/// Placed here instead of by SwiftUI, which tears a view down when its parent changes, and a rebuild means attaching again and a full repaint
@MainActor
struct TerminalStage: NSViewRepresentable {
    let boxes: [TerminalBox]
    let slots: [String: TerminalSlot]
    var dimmed = false
    var onMouseDown: (String) -> Void = { _ in }

    func makeNSView(context: Context) -> TerminalStageView { TerminalStageView() }

    func updateNSView(_ v: TerminalStageView, context: Context) {
        v.apply(boxes: boxes, slots: slots, dimmed: dimmed, onMouseDown: onMouseDown)
    }
}

final class TerminalStageView: NSView {
    override var isFlipped: Bool { true }
    private var clips: [String: NSView] = [:]
    /// To be hidden in this pass (checked again when hiding asynchronously, so a terminal that was just shown again isn't hidden)
    private var wantHidden = Set<String>()

    /// Clicks outside the terminals go to the SwiftUI layer below (pane title strips, empty areas)
    override func hitTest(_ point: NSPoint) -> NSView? {
        let h = super.hitTest(point)
        return h === self ? nil : h
    }

    /// Not flipped (origin bottom left): pinning the terminal view bottom left is just y = shift. Only the bottom corners are round (title strip above)
    private final class Clip: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? {
            let h = super.hitTest(point)
            return h === self ? nil : h
        }
    }

    func apply(boxes: [TerminalBox], slots: [String: TerminalSlot], dimmed: Bool, onMouseDown: @escaping (String) -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        alphaValue = dimmed ? 0.6 : 1
        let live = Set(boxes.map(\.address))
        for (addr, c) in clips where !live.contains(addr) {
            c.subviews.forEach { $0.removeFromSuperview() }
            c.removeFromSuperview()
            clips[addr] = nil
        }
        for b in boxes {
            let tv = b.ensureView()
            let clip: NSView
            if let c = clips[b.address] {
                clip = c
            } else {
                let c = Clip(frame: .zero)
                c.wantsLayer = true
                c.layer?.masksToBounds = true
                c.layer?.cornerRadius = Theme.islandRadius
                c.layer?.cornerCurve = .continuous
                c.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
                c.isHidden = true
                addSubview(c)
                clips[b.address] = c
                clip = c
            }
            if tv.superview !== clip { clip.addSubview(tv) }
            tv.onMouseDown = onMouseDown
            let typing: Bool
            if let s = slots[b.address] {
                wantHidden.remove(b.address)
                clip.isHidden = false
                if clip.frame != s.clip { clip.frame = s.clip }
                // Pinned to the bottom left: a pane that shrinks clips the right and top, one that grows shows a black edge
                let f = CGRect(x: 0, y: s.shift.rounded(), width: s.size.width, height: s.size.height)
                if tv.frame != f { tv.frame = f }
                tv.setSurfaceVisible(true)
                typing = s.passthrough
            } else {
                // Hidden: stop rendering, keep the view size (no resize, no RESIZE sent), still take in bytes
                hide(clip, address: b.address)
                tv.setSurfaceVisible(false)
                typing = false
            }
            let was = tv.typing
            tv.typing = typing
            tv.allowFocus = typing
            b.setPassthrough(typing)
            if typing || was {
                DispatchQueue.main.async {
                    guard let w = tv.window else { return }
                    if typing, w.firstResponder !== tv {
                        w.makeFirstResponder(tv)
                    } else if !typing, w.firstResponder === tv {
                        // Leaving passthrough: focus returns to the composer of this pane (now the focused one), or to the window if there is none
                        let field = ComposerField.focusedField()
                        w.makeFirstResponder(field?.window === w ? field : nil)
                    }
                }
            }
        }
    }

    /// Hide a pane's terminal. With focus inside it (passthrough) it can't be hidden right away: this runs in a SwiftUI update (updateNSView). To hide
    /// a view with the first responder, AppKit asks SwiftUI for the next key view; SwiftUI re-enters, its attribute graph cycles, the main thread hangs
    /// (logs/step2b/H-sample.txt: `_setHidden` → `nextValidKeyView` → `NSHostingView._recursiveGatherAllKeyViewCandidates` → `print_cycle`).
    /// So on the next run loop pass, first move focus to the focused pane's composer (or the window if there is none), then hide
    private func hide(_ clip: NSView, address: String) {
        guard !clip.isHidden else { return }
        wantHidden.insert(address)
        if let w = window, let fr = w.firstResponder as? NSView, fr.isDescendant(of: clip) {
            DispatchQueue.main.async { [weak self, weak clip] in
                guard let self, let clip, self.wantHidden.contains(address), let w = self.window else { return }
                if let fr = w.firstResponder as? NSView, fr.isDescendant(of: clip) {
                    let field = ComposerField.focusedField()
                    w.makeFirstResponder(field?.window === w ? field : nil)
                }
                clip.isHidden = true
                AppLog.write("终端 \(address) 藏起来之前先交出了焦点")
            }
        } else {
            clip.isHidden = true
        }
    }
}

/// Dev: `--dev-font-sample PATH.png` opens a window without connecting, draws a fixed Chinese/English sample with libghostty, saves it and quits.
/// Use with `--dev-font-variant` to compare Chinese character spacing under the three font setups
@MainActor
// l10n-ignore-begin: dev font sample with fixed mixed Chinese/English text
enum FontSample {
    static let text = "只回复 ok｜中文间距：只回复三个字。\r\n"
        + "ASCII  The quick brown fox 0123456789\r\n"
        + "混排   mixed 中文 text 对齐 |||| 一二三四\r\n"
        + "列尺   ||||||||||||||||||||||||||||||||\r\n"
        + "全角   （括号）「引号」，句号。\r\n"

    static func run(path: String) {
        let session = InMemoryTerminalSession(write: { _ in }, resize: { _ in })
        let v = AppTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 200))
        v.controller = GhosttyLook.shared()
        v.configuration = TerminalSurfaceOptions(backend: .inMemory(session))
        let w = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 640, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        w.title = "font sample \(GhosttyLook.fontVariant)"
        w.contentView = v
        w.makeKeyAndOrderFront(nil)
        session.receive(Data(text.utf8))
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            if let img = v.snapshotImage(), let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: path))
                AppLog.write("字体样张 \(GhosttyLook.fontVariant) → \(path)")
            }
            NSApp.terminate(nil)
        }
    }
}

/// Dev: `--dev-term-theme <prefix>` opens one libghostty view on an in-memory session, prints the 16 ANSI colours,
/// and saves three snapshots of the same live surface: islet, native light, native dark (`<prefix>-islet.png` …).
/// Proves that a style switch recolours an open terminal without reopening it. Restores the saved style and quits
@MainActor
enum TermThemeSample {
    static func run(prefix: String) {
        let session = InMemoryTerminalSession(write: { _ in }, resize: { _ in })
        let v = AppTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 220))
        v.controller = GhosttyLook.shared()
        v.configuration = TerminalSurfaceOptions(backend: .inMemory(session))
        let w = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 640, height: 220), styleMask: [.titled], backing: .buffered, defer: false)
        w.title = "terminal theme sample"
        w.contentView = v
        w.makeKeyAndOrderFront(nil)
        var text = "plain text  The quick brown fox 0123456789\r\n"
        for row in 0 ..< 2 {
            for i in 0 ..< 8 { text += "\u{1b}[\(row == 0 ? 30 + i : 90 + i)m color\(row * 8 + i) " }
            text += "\u{1b}[0m\r\n"
        }
        text += "\u{1b}[1mbold\u{1b}[0m  \u{1b}[7mreverse\u{1b}[0m  done\r\n"
        session.receive(Data(text.utf8))
        let saved = ThemeStore.shared.style
        let savedLook = ThemeStore.shared.appearance
        let steps: [(String, UIStyle, NSAppearance.Name)] = [("islet", .islet, .darkAqua), ("native-light", .native, .aqua), ("native-dark", .native, .darkAqua)]
        func shoot(_ i: Int) {
            guard i < steps.count else {
                ThemeStore.shared.set(style: saved)
                ThemeStore.shared.set(appearance: savedLook)
                NSApp.terminate(nil)
                return
            }
            let (name, style, look) = steps[i]
            ThemeStore.shared.set(style: style)
            GhosttyLook.applyTheme()
            w.appearance = NSAppearance(named: look)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                let path = "\(prefix)-\(name).png"
                if let img = v.snapshotImage(), let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                   let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: path))
                    AppLog.write("终端配色样张 \(name) → \(path)")
                } else {
                    AppLog.write("终端配色样张 \(name)：截不到")
                }
                shoot(i + 1)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { shoot(0) }
    }
}
// l10n-ignore-end

/// The terminal island in real mode when no session is selected
struct RealStage: View {
    @ObservedObject var model: AppModel

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Theme.islandRadius, style: .continuous)
    }

    private var line: (String, String) {
        switch model.host?.state ?? .connecting {
        case .online:
            if let note = model.paneNotes[model.layout.focus] { return (note, L("Resume an earlier conversation, or start a new session")) }
            return model.sessions.isEmpty
                ? (L("No sessions on the host yet"), L("Press ⌘N to create one; sessions started with hc on that Mac show up here too"))
                : (L("Pick a session on the left"), L("Its live terminal shows here once selected; ⌘N creates a new one"))
        case .connecting: return (L("Connecting to %@", model.host?.name ?? L("host")), model.hostReason)
        case .offline: return (L("Connection lost"), model.hostReason)
        case .failed: return (L("Can't reach the host"), model.hostReason)
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            // Can't connect or connection lost, with a known cause: say what happened and what you can do (UI-PLAN-v5 G; DESIGN.md §21)
            if model.host?.state != .online, let p = model.hostProblem {
                HostProblemBlock(problem: p, model: model)
            } else {
                Text(line.0)
                    .font(Theme.ui(15, .semibold))
                    .foregroundStyle(Theme.t1)
                Text(line.1)
                    .font(Theme.ui(12))
                    .foregroundStyle(Theme.t3)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            if model.host?.state == .failed, model.hostProblem == nil {
                HStack(spacing: 10) {
                    Button(L("Check Connection…")) { model.openFix() }
                        .buttonStyle(SecondaryButtonStyle())
                    Button(L("Settings…")) { SettingsNav.shared.open(.hosts) }
                        .buttonStyle(PlainTextButtonStyle())
                }
                .padding(.top, 8)
            } else if model.host?.state == .online {
                HStack(spacing: 10) {
                    if model.goneSessions[model.layout.focus] != nil {
                        Button(L("Resume an Earlier Conversation")) { model.continueGone(pane: model.layout.focus) }
                            .buttonStyle(SecondaryButtonStyle())
                            .background(DevMarker(id: "continue-gone-\(model.layout.focus)"))
                    }
                    Button {
                        model.beginNewSession()
                    } label: {
                        HStack(spacing: 6) {
                            Text(L("New Session"))
                            Keycap(keys: "⌘N", color: Theme.onFill(0.5))
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                }
                .padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(shape.fill(Theme.solid))
        .overlay(shape.strokeBorder(Theme.edgeSolid, lineWidth: 1))
    }
}
