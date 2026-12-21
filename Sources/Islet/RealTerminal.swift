import AppKit
import GhosttyKit
import GhosttyTerminal
import IsletKit
import SwiftUI

/// libghostty 的外观设置：颜色、字体、边距和原来的模拟终端一致（Theme.swift 的 TerminalPalette）
@MainActor
enum GhosttyLook {
    private static func hex(_ v: UInt32) -> String { String(format: "%06X", v) }

    /// 中文字间距（DESIGN.md 第 17 节）：汉字按规矩占两格。Commit Mono 一格是 0.6 个字号宽（13pt 时 7.8pt，
    /// 2x 屏上取整成 16px），两格 = 1.2 个字号；苹方的汉字本身 1 个字号宽、字面约 0.92 个字号，
    /// 所以每个汉字后面空出约 4pt，「只回复」看着像「只 回 复」。libghostty 不设字体时（JetBrains Mono，也是 0.6）一样宽，
    /// 换 font-codepoint-map 只让苹方按 ic_width 放大约 4%（`CodepointResolver.zig:276`、`Metrics.zig:182`），看不出差别。
    /// 修法：格宽收窄 10%（adjust-cell-width），2x 屏上一格 16px → 14px，汉字间空隙从约 8px 降到约 4px；
    /// 代价是英文字母也紧了 10%。对比图在 logs/step2/font/。
    /// 中文仍用 font-codepoint-map 指定苹方（简体中文字形）。
    /// `--dev-font-variant current|fixed|default` 只给对比截图用：current 是第 1 步的写法，default 是不设字体。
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
            // 第 4 步：远端的 OSC 52（Claude 的 /copy 等）不直接写系统剪贴板，先问 islet（IsletTerminalView 的委托），
            // islet 自己写本机剪贴板（开发时写测试剪贴板，不冲掉正在用的那个）。默认是 allow：libghostty 会直接写 NSPasteboard.general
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

/// 一个会话的终端视图。只在键盘直通时接收焦点；记下真按键的时刻，好把按键字节标成「人敲的」。
/// 盒子（TerminalBox）持有它，`TerminalStageView` 只负责把它摆到哪一格、裁多少，挪格子不重建（DESIGN.md 第 18 节）
final class IsletTerminalView: AppTerminalView, TerminalSurfaceClipboardConfirmationDelegate,
    TerminalSurfaceOpenURLHandlingDelegate, TerminalSurfaceLifecycleDelegate, TerminalSurfaceHoverLinkDelegate, TerminalSurfaceScrollbarDelegate {
    var address = ""
    /// 第 4 步：挂着的 libghostty surface（⌘C 读选区用）。surface 挂上、拆下时由委托告诉
    private(set) var liveSurface: TerminalSurface?
    var allowFocus = false
    /// 上一次摆放时是不是在直通（只在从直通退出的那一刻把焦点交回输入框）
    var typing = false
    var onKey: (() -> Void)?
    /// 鼠标按下：这一格成为焦点格（libghostty 按下鼠标就自己抢第一响应者，模型里的焦点格要跟上，17.13 第 3 条）
    var onMouseDown: ((String) -> Void)?
    /// 最近一次被点的时刻：新建的输入框这时不抢焦点（留着在终端里选字、⌘C）
    static var lastClick = Date.distantPast

    override var acceptsFirstResponder: Bool { allowFocus }

    /// 窗口不在前台时第一下点终端也算数：焦点格要跟着这一下走（不在直通时鼠标字节不会发给远端，见 TerminalBox.fromTerminal）
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        Self.lastClick = Date()
        onMouseDown?(address)
        // ⌘ 点路径、网址：Claude Code 开着鼠标上报时，libghostty 不认链接（要再按住 ⇧），所以 islet 自己按画面上的字认。
        // libghostty 已经认出链接（悬停报过）、或者往上滚着看历史（画面和 islet 记的那一屏对不上）时交给 libghostty
        if event.modifierFlags.contains(.command), !event.modifierFlags.contains(.shift), hoverLink == nil, !scrolledBack {
            let p = convert(event.locationInWindow, from: nil)
            if Step4Bridge.model?.cmdClickTerminal(address, x: p.x, yFromTop: bounds.height - p.y) == true {
                swallowMouseUp = true
                return
            }
        }
        super.mouseDown(with: event)
    }

    /// 自己处理了 ⌘ 点：配对的松开也不给 libghostty（它没见过按下）
    private var swallowMouseUp = false
    override func mouseUp(with event: NSEvent) {
        if swallowMouseUp {
            swallowMouseUp = false
            return
        }
        super.mouseUp(with: event)
    }

    /// libghostty 报的滚动条：offset + len < total 说明往上滚着看历史
    private var scrolledBack = false
    func terminalDidUpdateScrollbar(_ s: TerminalScrollbar) {
        scrolledBack = s.offset + s.len < s.total
    }

    override func keyDown(with event: NSEvent) {
        // 不在直通时终端也会拿到焦点：libghostty 按下鼠标就直接 makeFirstResponder(self)，不问 acceptsFirstResponder
        // （留着它是为了能在终端里选字、⌘C）。这时敲的字不进终端，交回这一格的输入框（logs/step2/E-app.log）。
        // 这一格没有输入框（在等批准、在问问题）时整个吞掉：数字键、方向键不转给终端（DESIGN.md 16.2）
        if !allowFocus {
            // 这一格不是焦点格了（键盘换了焦点、第一响应者还留在这里）：交给焦点格的输入框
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
        // 第 4 步：⌘C / ⌘V 自己接。交给 libghostty 的话，⌘C 是它的 copy_to_clipboard，直接写系统剪贴板；
        // ⌘V 是 paste_from_clipboard，只认系统剪贴板里的字（图片、文件不认）。按键码认（8 = C，9 = V），不受输入法影响
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        if event.type == .keyDown, mods == [.command], window?.firstResponder === self, event.keyCode == 8 || event.keyCode == 9 {
            if event.keyCode == 8 { copy(nil) } else { paste(nil) }
            return true
        }
        if window?.firstResponder === self { onKey?() }
        return super.performKeyEquivalent(with: event)
    }

    // MARK: 第 4 步：复制、粘贴、拖放、OSC 52、⌘ 点路径（逻辑在 Step4.swift）

    /// 终端里选中的字进本机剪贴板（右键菜单的「Copy」、编辑菜单的「拷贝」也走这里）
    override func copy(_ sender: Any?) {
        guard let s = liveSurface, s.hasSelection(), let text = s.readSelection(), !text.isEmpty else {
            AppLog.write("终端复制：\(address) 没有选中的字")
            return
        }
        Step4Bridge.model?.terminalCopied(address, text)
    }

    /// 直通时：字粘进终端；图片、文件传上去后把主机上的路径粘进终端。不在直通时：交给这一格的输入框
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
        // 都回「不允许」：写剪贴板的事 islet 已经做了，libghostty 不要再写一遍系统剪贴板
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

    /// 按着 ⌘ 移到链接、路径上：libghostty 报一次（移开报 nil）。只记日志，⌘ 点没反应时据此分清是没认出链接还是没点到
    private var hoverLink: String?
    func terminalDidUpdateHoverLink(_ url: String?) {
        guard url != hoverLink else { return }
        hoverLink = url
        if let url { AppLog.write("⌘ 悬在链接上：\(address) \(url.prefix(200))") }
    }

    func terminalDidAttachSurface(_ surface: TerminalSurface) { liveSurface = surface }
    func terminalDidDetachSurface() { liveSurface = nil }
}

/// 一个会话的终端摆在哪：`clip` 是这一格的终端区（外框），`size` 是终端视图的大小（按定下来的布局算）。
/// 拖分隔线、⌘D 还没选人时外框跟着变、终端视图大小不变（贴住左下角），本机裁切，不发 RESIZE（UI-PLAN-split.md 第 10 节四步）
struct TerminalSlot: Equatable {
    let clip: CGRect
    let size: CGSize
    /// 输入条或批准条压在这一格底部时，画面上移 46 pt（行列数不变）
    let shift: CGFloat
    let passthrough: Bool
}

/// 所有终端视图的容器（AppKit）。每个盒子一个裁切框，终端视图放在里面；
/// 由这里摆位置而不是交给 SwiftUI 建视图：SwiftUI 换了父视图就会拆掉重建，重建 = 重新 attach + 整屏重画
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
    /// 这一轮要藏起来的（异步藏的时候再核对一次，免得藏掉刚又显示出来的）
    private var wantHidden = Set<String>()

    /// 点在终端以外的地方交给下面的 SwiftUI（格的标题条、空白处）
    override func hitTest(_ point: NSPoint) -> NSView? {
        let h = super.hitTest(point)
        return h === self ? nil : h
    }

    /// 不翻转（原点在左下）：终端视图贴住左下角就是 y = 上移量；只圆下面两个角（上面接标题条）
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
                // 贴住左下角：变小的一边裁掉右边和上边，变大的一边露出黑边
                let f = CGRect(x: 0, y: s.shift.rounded(), width: s.size.width, height: s.size.height)
                if tv.frame != f { tv.frame = f }
                tv.setSurfaceVisible(true)
                typing = s.passthrough
            } else {
                // 藏起来：停渲染，视图大小不动（不改尺寸、不发 RESIZE），字节照收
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
                        // 退出直通：焦点回这一格（现在的焦点格）的输入框；没有输入框时交给窗口
                        let field = ComposerField.focusedField()
                        w.makeFirstResponder(field?.window === w ? field : nil)
                    }
                }
            }
        }
    }

    /// 藏一格的终端。焦点（键盘直通时）在它里面时不能当场藏：这时正在 SwiftUI 的更新里（updateNSView），
    /// AppKit 藏一个装着第一响应者的视图会去找下一个能接焦点的视图，又去问 SwiftUI，SwiftUI 重入、属性图成环，主线程卡死
    /// （logs/step2b/H-sample.txt：`_setHidden` → `nextValidKeyView` → `NSHostingView._recursiveGatherAllKeyViewCandidates` → `print_cycle`）。
    /// 所以先在下一轮把焦点交给焦点格的输入框（没有就交给窗口），再藏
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

/// 开发用：`--dev-font-sample 路径.png` 不连主机，开一个窗口用 libghostty 画一段固定的中英文混排，截图后退出。
/// 和 `--dev-font-variant` 一起用，对比三种字体设置下的中文字间距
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

/// 真实模式里没有选中会话时的终端岛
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
            // 连不上、断线时有具体原因：写清出了什么事、你能做什么（UI-PLAN-v5 G；DESIGN.md 21 节）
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
