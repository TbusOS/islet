import AppKit
import CryptoKit
import IsletKit
import Quartz

/// islet 自己的键：⌘1–9 去第 N 张卡；⌃Tab 去最近用过的会话（按住 ⌃ 连按 Tab 往下走，松开 ⌃ 才去，Esc 取消）。
///
/// 为什么用本机事件监视器（`addLocalMonitorForEvents`）而不是菜单快捷键：键盘直通时 libghostty 的终端视图拿着焦点，
/// Ghostty 的默认键位里 ⌘1–8 是 goto_tab、⌘9 是 last_tab、⌃Tab 是 next_tab（vendor/ghostty `Config.zig`），
/// 视图的 performKeyEquivalent 会先把它们当终端的键吃掉。监视器在 NSApplication.sendEvent 里最先拿到按键，
/// 不管焦点在哪。⌘⇧A（键盘直通开关）在直通时也从这里切回来，见 DESIGN.md 第 17 节的实测。
final class KeyRouter {
    weak var model: AppModel?
    private var monitor: Any?
    /// ⌃Tab 按住期间走到第几步
    private var cycleStep = 0
    private var cycling = false
    static let disabled = CommandLine.arguments.contains("--dev-keyrouter-off")

    init(model: AppModel) {
        self.model = model
    }

    func install() {
        guard monitor == nil, !Self.disabled else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] e in
            guard let self else { return e }
            return self.handle(e) ? nil : e
        }
    }

    /// 返回 true 表示吃掉这个键
    func handle(_ e: NSEvent) -> Bool {
        guard let model else { return false }
        let mods = e.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        if e.type == .flagsChanged {
            // 松开 ⌃：真的去候选那个会话
            if cycling, !mods.contains(.control) { commitCycle() }
            return false
        }
        guard e.type == .keyDown else { return false }

        if cycling, e.keyCode == 53 { // Esc：取消，回到原来的
            cycling = false
            cycleStep = 0
            model.cyclePreview = nil
            AppLog.write("⌃Tab 取消")
            return true
        }

        if handleStep3(e, mods, model) { return true }
        if handleStep4(e, mods, model) { return true }

        // ⌃Tab / ⌃⇧Tab
        if e.keyCode == 48, mods == [.control] || mods == [.control, .shift] {
            let alive = Set(model.sessions.map(\.id))
            cycleStep += mods.contains(.shift) ? -1 : 1
            if !cycling {
                cycling = true
            }
            if let c = model.recent.candidate(step: cycleStep, alive: alive) {
                model.cyclePreview = c
                AppLog.write("⌃Tab 第 \(cycleStep) 下：候选 \(c)")
            } else {
                AppLog.write("⌃Tab：最近用过的不到两个，没有可去的")
            }
            return true
        }

        // ⌘1–9：侧栏里看得见的第 N 张卡
        if mods == [.command], let ch = e.charactersIgnoringModifiers, let n = Int(ch), (1 ... 9).contains(n) {
            let cards = model.visibleCards
            guard n <= cards.count else { return true }
            AppLog.write("⌘\(n)：去 \(cards[n - 1].id)")
            model.go(to: cards[n - 1].id)
            return true
        }

        // ⌘⇧A：键盘直通时终端视图拿着焦点，这里切回输入框；不在直通时交给输入框上的按钮（.keyboardShortcut）
        if mods == [.command, .shift], e.charactersIgnoringModifiers?.lowercased() == "a", model.passthrough {
            AppLog.write("⌘⇧A：退出键盘直通")
            model.passthrough = false
            return true
        }
        return handleSplit(e, mods, model)
    }

    /// 分屏的键（照 Ghostty 的键位，UI-PLAN-split.md 第 2 节）。按 keyCode 认，不受输入法和键盘布局影响。
    /// 这些键在 Ghostty 里都有默认用途（⌘D new_split、⌘[ goto_split、⌃⌘= equalize_splits……），
    /// 终端视图拿着焦点时它的 performKeyEquivalent 会先吃掉，所以和 ⌘1–9 一样在这里最先接住
    private func handleSplit(_ e: NSEvent, _ mods: NSEvent.ModifierFlags, _ model: AppModel) -> Bool {
        let code = e.keyCode
        let arrows: [UInt16: PaneLayout.Direction] = [123: .left, 124: .right, 125: .down, 126: .up]

        // 选人列表（⌘D 新分出来的格、空格）：↑↓ 选，↩ 放进来，Esc 不分了
        if mods.isEmpty, let pane = model.activePickerPane {
            let choices = model.pickChoices
            switch code {
            case 126: model.pickIndex = max(0, model.pickIndex - 1); return true
            case 125: model.pickIndex = min(max(0, choices.count - 1), model.pickIndex + 1); return true
            case 36, 76:
                if model.pickIndex < choices.count {
                    AppLog.write("选人列表 ↩：\(choices[model.pickIndex].id) 放进格 \(pane)")
                    model.pick(choices[model.pickIndex].id, into: pane)
                }
                return true
            case 53:
                if model.pendingPane != nil {
                    model.cancelPending()
                    return true
                }
            default: break
            }
        }

        switch (mods, code) {
        case ([.command], 2): // ⌘D
            AppLog.write("⌘D：向右分")
            model.splitFocused(.horizontal)
            return true
        case ([.command, .shift], 2): // ⌘⇧D
            AppLog.write("⌘⇧D：向下分")
            model.splitFocused(.vertical)
            return true
        case ([.command], 33): // ⌘[
            model.cycleFocus(-1)
            return true
        case ([.command], 30): // ⌘]
            model.cycleFocus(1)
            return true
        case ([.command, .option], 6): // ⌘⌥Z
            model.toggleZoom()
            return true
        case ([.control, .command], 24): // ⌃⌘=
            model.equalize()
            return true
        case ([.command], 13): // ⌘W：分屏时收起焦点格；单屏照旧交给系统（收起窗口）
            if model.isSplit || model.pendingPane != nil {
                AppLog.write("⌘W：收起焦点格")
                model.closePane()
                return true
            }
            return false
        case ([.command, .option], 13): // ⌥⌘W：只留焦点格
            if model.isSplit {
                AppLog.write("⌥⌘W：只留焦点格")
                model.keepOnlyFocused()
                return true
            }
            return false
        default: break
        }
        if let d = arrows[code] {
            if mods == [.command, .option] { // ⌘⌥方向键：移焦点
                model.moveFocus(d)
                return true
            }
            if mods == [.control, .command] { // ⌃⌘方向键：调大小
                model.nudge(d)
                return true
            }
        }

        // ⌘↩ / ⌘.：焦点格在等批准、不在直通时，在这里接（终端视图拿着焦点时，Ghostty 的 ⌘↩ 是全屏，会先被它吃掉）。
        // 输入框在问「终端里还有半句」时，⌘↩ 是「清掉再发」，交给输入框
        if (code == 36 || code == 47), mods == [.command], !model.passthrough, model.draftPrompt == nil, model.pendingPane == nil,
           let s = model.selected, s.permission != nil {
            if code == 36 {
                AppLog.write("⌘↩：允许 \(s.id)")
                model.allow(s.id)
            } else {
                AppLog.write("⌘.：拒绝 \(s.id)")
                model.deny(s.id)
            }
            return true
        }
        // Esc：先关列表（handleStep3 里）；中断 Claude 要连按两次，第一次只在标题条提示（UI-PLAN-v5 E 第 13 条）
        if code == 53, mods.isEmpty, !model.passthrough, model.draftPrompt == nil, model.pendingPane == nil, model.renaming == nil,
           model.escInterrupt() {
            return true
        }
        return false
    }

    /// 第 3 步的键（DESIGN.md 第 19 节）：⌘N、⌘K、列表和新建表单里的 ↑↓↩ Tab Esc、/ 直通结束、改名时的 Esc
    private func handleStep3(_ e: NSEvent, _ mods: NSEvent.ModifierFlags, _ model: AppModel) -> Bool {
        let code = e.keyCode
        // 空输入框打 / 进的一次性键盘直通：回车、Esc 照常发给终端，然后回到输入框
        if model.slashOneShot, model.passthrough {
            if mods.isEmpty, code == 36 || code == 76 || code == 53 {
                let why = code == 53 ? "按了 Esc" : "按了回车"  // l10n-ignore: log only (why the / passthrough ended)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { model.endSlashPassthrough(why, esc: code == 53) }
            }
            return false
        }
        if mods == [.command], code == 45 { // ⌘N
            AppLog.write("⌘N：新建会话")
            model.beginNewSession(keyAt: Date())
            return true
        }
        if mods == [.command], code == 40 { // ⌘K
            model.openPalette()
            return true
        }
        if model.palette != nil, mods.isEmpty {
            switch code {
            case 126: model.paletteMove(-1); return true
            case 125: model.paletteMove(1); return true
            case 36, 76: model.paletteChoose(); return true
            case 53: model.closePalette(); return true
            default: return false
            }
        }
        if model.renaming != nil, code == 53 {
            model.cancelRename()
            return true
        }
        if let f = model.newSession, mods.isEmpty {
            let emptyMessage = (model.drafts[AppModel.newSessionField] ?? "").isEmpty
            switch code {
            case 53:
                model.closeNewSession()
                return true
            case 126, 125 where f.stage == .dir || (f.resume && emptyMessage):
                model.newSessionMove(code == 126 ? -1 : 1)
                return true
            case 48 where f.stage == .dir:
                model.newSessionTab()
                return true
            case 36, 76 where f.stage == .dir:
                model.confirmNewSessionDir()
                return true
            default:
                break
            }
        }
        return false
    }

    /// 第 4 步的键：⌘⇧C 推到 mini、⌘⇧V 从 mini 拉回、⌥⌘C 复制最后一条回复。按键码认（8 = C，9 = V）。
    /// 放在这里接：终端拿着焦点时 libghostty 的 performKeyEquivalent 会先把 ⌘ 组合键当它自己的键
    private func handleStep4(_ e: NSEvent, _ mods: NSEvent.ModifierFlags, _ model: AppModel) -> Bool {
        guard model.mode == .real else { return false }
        switch (mods, e.keyCode) {
        case ([.command, .shift], 8):
            AppLog.write("⌘⇧C：把本机剪贴板推到 mini")
            model.pushClipboard()
            return true
        case ([.command, .shift], 9):
            AppLog.write("⌘⇧V：从 mini 拉回剪贴板")
            model.pullClipboard()
            return true
        case ([.command, .option], 8):
            AppLog.write("⌥⌘C：复制最后一条回复")
            model.copyLastReply()
            return true
        default:
            return false
        }
    }

    private func commitCycle() {
        guard let model else { return }
        cycling = false
        cycleStep = 0
        let target = model.cyclePreview
        model.cyclePreview = nil
        if let target {
            AppLog.write("松开 ⌃：去 \(target)")
            model.go(to: target)
        }
    }
}

/// 开发用：`--dev-script 文件`，每行「秒数 动作 参数」，从 attach 好开始计时。不用键盘和鼠标把整条路径走一遍。
///   go 名字             去某个会话（和点卡片同一条路）
///   key ⌘1 / ⌃tab / ⌃up / ⌘⇧a / esc   合成按键，经 NSApp.sendEvent（和真按键同一条分发路径）
///   kpe ⌘⇧a            只调主窗口的 performKeyEquivalent（不经过事件监视器）
///   focus-terminal      让终端视图成为第一响应者
///   passthrough on|off  键盘直通
///   presence viewing|foreground|background|auto
///   snapshot 路径       整窗截图
///   drop                模拟断线
///   click-notification  把通知中心里第一条当成被点了
///   activate            把窗口叫到前台（和点通知同一条路，不去会话）
///   click-terminal      在终端正中合成一次鼠标点击
///   send 名字 文字      从输入框发
///   allow / deny / interrupt   和按钮同一条路径
///   以下是分屏（第 2 步后半）加的：
///   key ⌘d / ⌘⇧d / ⌘⌥← / ⌃⌘→ / ⌃⌘= / ⌘⌥z / ⌘w / ⌘[ / ⌘] / ⌘↩ / ↑ / ↓ / return   分屏的键（同样经 NSApp.sendEvent）
///   pick 名字           选人列表里选这个会话（和点那一项同一条路径）
///   click-terminal 名字  在这个会话的终端正中合成一次鼠标点击（不写名字 = 焦点格的）
///   divider-down N / divider-move N dx dy / divider-up N   在第 N 条分隔线上合成按下、拖动（相对按下点）、松开
///   click-allow 名字 / click-deny 名字   在这个会话那一格的批准条按钮上合成一次鼠标点击
///   layout              日志里写布局、每格外框、每个终端的行列数和发过几次 RESIZE
///   window 宽x高         把窗口内容区设成这么大
///   cmd-click 名字 / open-right 名字 / open-below 名字   ⌘ 点卡片、卡片右键「在右边打开 / 在下面打开」
///   以下是第 3 步加的（DESIGN.md 第 19 节）：
///   key ⌘n / ⌘k / / / ↑ / ↓ / tab / esc   同样经 NSApp.sendEvent
///   focus-composer      焦点格的输入框拿焦点
///   type 文字           当成在第一响应者里打字（insertText，和输入法上屏同一条路）
///   new-dir 路径 / new-opt model|effort|mode|worktree|trust|resume 值 / new-confirm / new-submit   新建会话表单
///   palette-dump        日志里写 ⌘K 列表现在的顺序
///   draft 名字 文字      只改草稿不发（测草稿存盘）
///   begin-rename 名字 / rename 名字 新名 / end 名字 / archive 名字 / continue 名字   会话管理（不弹确认框）
///   tray-send 名字 / tray-dump   暂存托盘
///   click-marker id     在 DevMarker 标着的按钮上合成一次鼠标点击
///   以下是第 4 步加的（DESIGN.md 第 20 节；本机剪贴板要配 --dev-pasteboard 名字，不碰系统剪贴板）：
///   key ⌘v / ⌘c / ⌘⇧c / ⌘⇧v / ⌥⌘c   同样经 NSApp.sendEvent
///   pb-text 文字 / pb-image 路径 / pb-file 路径… / pb-concealed 文字 / pb-dump   往测试剪贴板里放东西、看里面有什么
///   paste               和菜单「粘贴」同一条路（发给第一响应者）
///   drop-files 名字|new 路径…  合成一次拖放：名字 = 那个会话的终端，new = 新建界面的输入框；composer:名字 = 那一格的输入框
///   cmd-click-text 名字 文字   在终端画面上找到这段字，按着 ⌘ 合成移动、按下、松开（libghostty 自己认链接）
///   open-link 名字 路径  直接走 ⌘ 点到路径之后的那一步
///   fetch 路径 / fetched-dump / preview-fetched [N] / ql-close / save-fetched [N]   取回、预览、存到本机（N 从 1 数，1 是最新的）
///   push-clip / pull-clip / copy-last [名字] / clip-auto on|off   两台电脑的剪贴板、复制最后一条回复
///   select-all 名字      终端里全选（之后 key ⌘c 复制）
///   attach-dump / attach-remove N / attach-retry N   焦点格输入框上的附件
///   screenshot-region x,y,w,h   不交互截一块屏幕当附件（要录屏权限）
///   quit
// l10n-ignore-begin: dev script; messages go to the log only
enum DevScript {
    static func run(path: String, model: AppModel?, backend: RealBackend) {
        // 和空状态同一个调度（Step5Dev.swift 的 runUI）：空状态时已经开始跑了就不重跑，换主机重连也不重跑；
        // 每一行到点时取当时的 model.backend，中途换了后端（修复页「保存并重连」、改连）后面的行照样跑
        guard let model else { return }
        runUI(path: path, model: model)
    }

    static func perform(_ action: String, _ arg: String, model: AppModel, backend: RealBackend) {
        switch action {
        case "go":
            if let a = backend.address(named: arg) { model.go(to: a) } else { AppLog.write("开发脚本：没有叫 \(arg) 的会话") }
        case "key":
            guard let e = keyEvent(arg) else { return AppLog.write("开发脚本：认不得 \(arg)") }
            NSApp.sendEvent(e)
            if e.type == .keyDown, let up = keyEvent(arg, up: true) { NSApp.sendEvent(up) }
        case "kpe":
            guard let e = keyEvent(arg), let w = Snapshot.mainWindow else { return }
            let handled = w.performKeyEquivalent(with: e)
            AppLog.write("开发脚本：performKeyEquivalent(\(arg)) = \(handled)，第一响应者 \(responderName(w.firstResponder))")
        case "focus-terminal":
            if let v = backend.focusedBox?.termView, let w = v.window {
                let ok = w.makeFirstResponder(v)
                AppLog.write("开发脚本：终端视图拿焦点 \(ok)，第一响应者 \(responderName(w.firstResponder))")
            }
        case "passthrough":
            model.passthrough = arg == "on"
        case "presence":
            backend.notifier.presenceOverride = Notifier.Presence(rawValue: arg)
        case "snapshot":
            Snapshot.write(to: arg)
        case "drop":
            backend.simulateLoss()
        case "click-notification":
            backend.notifier.devClickFirst()
        case "click-terminal":
            // 在终端视图正中合成一次左键按下、松开（经 NSApp.sendEvent，和真点击同一条分发路径）
            let box = arg.isEmpty ? backend.focusedBox : backend.address(named: arg).flatMap { backend.boxes[$0] }
            guard let v = box?.termView, let w = v.window else { return AppLog.write("开发脚本：找不到 \(arg) 的终端") }
            // 终端视图比外框大（上移、裁切）时，点它露出来的那部分的正中
            let visible = v.visibleRect
            let p = v.convert(NSPoint(x: visible.midX, y: visible.midY), to: nil)
            click(at: p, in: w)
            AppLog.write("开发脚本：点了 \(arg.isEmpty ? "焦点格" : arg) 的终端，第一响应者 \(responderName(w.firstResponder))，焦点格 \(model.layout.focus)（\(model.selection)）")
        case "pick":
            guard let a = backend.address(named: arg), let pane = model.activePickerPane else {
                return AppLog.write("开发脚本：pick \(arg) 没有选人列表或没有这个会话")
            }
            model.pick(a, into: pane)
        case "divider-down", "divider-move", "divider-up":
            let p = arg.split(separator: " ").map(String.init)
            guard let n = p.first.flatMap(Int.init), let v = DividerHandleView.registry[n]?.view, let w = v.window else {
                return AppLog.write("开发脚本：没有第 \(arg) 条分隔线")
            }
            let type: NSEvent.EventType
            var at: NSPoint
            if action == "divider-down" {
                at = v.convert(NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil)
                dragStart = at
                type = .leftMouseDown
            } else {
                at = dragStart ?? v.convert(NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil)
                if action == "divider-move", p.count >= 3, let dx = Double(p[1]), let dy = Double(p[2]) {
                    // dy 按屏幕方向（往下为正），窗口坐标往下是减
                    at = NSPoint(x: at.x + dx, y: at.y - dy)
                    dragLast = at
                } else if let last = dragLast {
                    at = last
                }
                type = action == "divider-move" ? .leftMouseDragged : .leftMouseUp
            }
            if let e = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                          pressure: type == .leftMouseUp ? 0 : 1) {
                NSApp.sendEvent(e)
            }
            if action == "divider-up" { dragStart = nil; dragLast = nil }
            AppLog.write("开发脚本：\(action) \(arg) 窗口坐标 \(Int(at.x)),\(Int(at.y))；已发 RESIZE \(backend.resizeCounts())")
        case "click-allow", "click-deny":
            guard let a = backend.address(named: arg) else { return AppLog.write("开发脚本：没有叫 \(arg) 的会话") }
            let id = (action == "click-allow" ? "allow-" : "deny-") + a
            guard let v = DevMarker.registry[id]?.view, let w = v.window, !v.isHiddenOrHasHiddenAncestor else {
                return AppLog.write("开发脚本：\(arg) 那一格没有批准条按钮（\(id)）")
            }
            let p = v.convert(NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil)
            click(at: p, in: w)
            AppLog.write("开发脚本：点了 \(arg) 那一格的\(action == "click-allow" ? "允许一次" : "拒绝")，焦点格 \(model.layout.focus)（\(model.selection)）")
        case "layout":
            let shown: Set<String> = Set(model.layout.panes.values.compactMap { $0.session })
            let ups: [String] = StageView.lastShift.keys.filter { shown.contains($0) }.sorted().map { "\($0)=\(StageView.lastShift[$0] ?? 0)" }
            let shiftLine: String = "\(ups)" + (StageView.fixedShift ? "（固定 46）" : "")
            let a = model.area(single: model.layout.isSingle)
            let f = model.layout.frames(in: a, gap: Theme.gap, zoom: model.isZoomed)
            let frames = model.layout.order.compactMap { id in
                f[id].map { r in
                    let g = model.metrics.grid(for: r.size)
                    return "格\(id)=\(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))x\(Int(r.height)) 算出 \(g.cols)x\(g.rows) \(model.metrics.fit(r.size))"
                }
            }
            AppLog.write("开发脚本：布局 \(AppModel.describe(model.layout))\(model.liveLayout.map { "（临时：\(AppModel.describe($0))）" } ?? "") 窗口内容 \(Snapshot.mainWindow.map { "\(Int($0.contentLayoutRect.width))x\(Int($0.contentLayoutRect.height))" } ?? "?") 最小 \(Snapshot.mainWindow.map { "\(Int($0.contentMinSize.width))x\(Int($0.contentMinSize.height))" } ?? "?") 分屏区 \(Int(model.stageSize.width))x\(Int(model.stageSize.height)) 一格字 \(model.cellSize.width)x\(model.cellSize.height) \(frames) 终端 \(backend.sizesLine()) RESIZE \(backend.resizeCounts()) 上移 \(shiftLine) 直通的格 \(model.layout.order.filter { model.layout.panes[$0]?.passthrough == true }) 选人格 \(model.pendingPane.map(String.init) ?? "无") 放大 \(model.isZoomed)")
        case "cmd-click":
            // ⌘ 点卡片（Sidebar.swift 的 onTapGesture 里按着 ⌘ 走的就是这一句）
            guard let a = backend.address(named: arg) else { return AppLog.write("开发脚本：没有叫 \(arg) 的会话") }
            model.toggleInSplit(a)
        case "open-right", "open-below":
            // 卡片右键菜单「在右边打开 / 在下面打开」
            guard let a = backend.address(named: arg) else { return AppLog.write("开发脚本：没有叫 \(arg) 的会话") }
            model.openInSplit(a, axis: action == "open-right" ? .horizontal : .vertical)
        case "window":
            let wh = arg.split(separator: "x").compactMap { Double($0) }
            if wh.count == 2 { Snapshot.mainWindow?.setContentSize(NSSize(width: wh[0], height: wh[1])) }
        case "activate":
            backend.notifier.open(address: nil, via: "开发脚本：把窗口叫到前台")
        case "send":
            // send 名字 文字：从输入框发（和回车同一条路径）
            let p = arg.split(separator: " ", maxSplits: 1).map(String.init)
            guard p.count == 2, let a = backend.address(named: p[0]) else { return }
            model.drafts[a] = p[1]
            model.send(a)
        case "allow": model.allow(model.selection)
        case "deny": model.deny(model.selection)
        case "interrupt": model.interrupt(model.selection)
        case "state":
            let sel = model.selection
            AppLog.write("开发脚本：第 3 步状态 草稿=\(model.drafts.filter { !$0.value.isEmpty }.mapValues(\.count)) 历史=\(model.history.mapValues(\.count)) 翻到=\(model.historyIndex) 暂存=\(model.tray.mapValues(\.count)) 列表=\(model.palette.map { "开（\($0.query)）" } ?? "关") 新建=\(model.newSession.map { "格\($0.pane) \($0.stage) \($0.dir)" } ?? "关") 改名=\(model.renaming?.id ?? "无") 直通一次=\(model.slashOneShot) 直通=\(model.passthrough) 内容行=\(model.contentRows) Esc提示=\(model.escHint.keys.sorted()) 结束的=\(model.sessions.filter(\.ended).map(\.name)) 名字=\(model.sessions.map { "\($0.id):\($0.name)" }) 输入框=\(MainActor.assumeIsolated { ComposerField.field(for: sel)?.string ?? "nil" }.count)字 格注=\(model.paneNotes) 没了的=\(model.goneSessions)")
            AppLog.write("开发脚本：状态 selection=\(model.selection) passthrough=\(model.passthrough) preview=\(model.cyclePreview ?? "nil") recent=\(model.recent.items) 草稿字数=\((model.drafts[model.selection] ?? "").count) 第一响应者 \(responderName(Snapshot.mainWindow?.firstResponder)) 前台=\(NSApp.isActive) 主窗口=\(Snapshot.mainWindow?.isKeyWindow ?? false) 窗口=\(NSApp.windows.map { "\($0.styleMask.contains(.titled) ? "主" : "其他"):visible=\($0.isVisible):occ=\($0.occlusionState.contains(.visible))" }) \(backend.boxesLine()) \(backend.notifier.debugLine()) 状态=\(model.sessions.filter { $0.name.hasPrefix(DevArgs.value("--dev-attach-allow") ?? "islet") }.map { "\($0.name):\($0.status.label)" })")
        case "type":
            guard let w = Snapshot.mainWindow, let tv = w.firstResponder as? NSTextView else {
                return AppLog.write("开发脚本：type 第一响应者不是文本框（\(responderName(Snapshot.mainWindow?.firstResponder))）")
            }
            tv.insertText(arg, replacementRange: NSRange(location: NSNotFound, length: 0))
            AppLog.write("开发脚本：在 \(responderName(tv)) 里打了 \(arg.count) 个字")
        case "focus-composer":
            // 让焦点格的输入框拿焦点（审查模式下输入框不自己抢焦点）
            MainActor.assumeIsolated {
                if let tv = ComposerField.focusedField(), let w = tv.window { w.makeFirstResponder(tv) }
            }
            AppLog.write("开发脚本：第一响应者 \(responderName(Snapshot.mainWindow?.firstResponder))")
        case "new-dir":
            model.newSessionDirChanged(arg, typed: true)
        case "new-opt":
            let p = arg.split(separator: " ", maxSplits: 1).map(String.init)
            guard p.count == 2 else { return }
            model.setNewSessionOption { f in
                switch p[0] {
                case "model": f.options.model = p[1] == "-" ? "" : p[1]
                case "effort": f.options.effort = p[1] == "-" ? "" : p[1]
                case "mode": f.options.permission = p[1] == "-" ? "" : p[1]
                case "worktree": f.options.worktree = p[1] == "on"
                case "trust": f.autoTrust = p[1] == "on"
                default: break
                }
            }
            if p[0] == "resume" { model.setNewSessionResume(p[1] == "on") }
            AppLog.write("开发脚本：新建表单 \(model.newSession.map { "目录 \($0.dir) 选项 \($0.options) 接着以前 \($0.resume) 替你答信任 \($0.autoTrust)" } ?? "没开")")
        case "new-confirm":
            model.confirmNewSessionDir()
        case "new-submit":
            model.submitNewSession()
        case "palette-dump":
            let names = model.paletteItems.map { it -> String in
                if case let .session(s, n) = it { return "\(s.name)[\(s.status.label)\(s.unread ? "*" : "")\(n.map { " #\($0)" } ?? "")]" }
                return it.id
            }
            AppLog.write("开发脚本：⌘K 列表 \(names)")
        case "draft":
            // 只写名字 = 清掉草稿
            let p = arg.split(separator: " ", maxSplits: 1).map(String.init)
            guard let n = p.first, let a = backend.address(named: n, finished: true) else { return }
            model.drafts[a] = p.count == 2 ? p[1] : ""
        case "begin-rename":
            guard let a = backend.address(named: arg, finished: true) else { return AppLog.write("开发脚本：没有叫 \(arg) 的会话") }
            model.beginRename(a)
        case "rename":
            let p = arg.split(separator: " ", maxSplits: 1).map(String.init)
            guard p.count == 2, let a = backend.address(named: p[0], finished: true) else { return }
            model.renaming = RenameState(id: a, text: p[1])
            model.commitRename()
        case "end":
            guard let a = backend.address(named: arg, finished: true) else { return AppLog.write("开发脚本：没有叫 \(arg) 的会话") }
            model.endSession(a, confirm: false)
        case "archive":
            guard let a = backend.address(named: arg, finished: true) else { return AppLog.write("开发脚本：没有叫 \(arg) 的会话") }
            backend.archive(a)
        case "continue":
            guard let a = backend.address(named: arg, finished: true) else { return AppLog.write("开发脚本：没有叫 \(arg) 的会话") }
            model.continueSession(a)
        case "tray-send":
            guard let a = backend.address(named: arg, finished: true), let it = model.tray[a]?.first else { return AppLog.write("开发脚本：\(arg) 的暂存托盘是空的") }
            model.traySend(a, it.id)
        case "tray-remove":
            guard let a = backend.address(named: arg, finished: true), let it = model.tray[a]?.first else { return AppLog.write("开发脚本：\(arg) 的暂存托盘是空的") }
            model.trayRemove(a, it.id)
        case "tray-dump":
            AppLog.write("开发脚本：暂存 \(model.tray.map { "\($0.key):\($0.value.map { "\($0.reason.label)/\($0.text.count)字" })" })")
        case "click-marker":
            guard let v = DevMarker.registry[arg]?.view, let w = v.window, !v.isHiddenOrHasHiddenAncestor else {
                return AppLog.write("开发脚本：找不到按钮 \(arg)")
            }
            click(at: v.convert(NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil), in: w)
            AppLog.write("开发脚本：点了 \(arg)")
        case "quit":
            NSApp.terminate(nil)
        default:
            // 一启动就连主机时（--real）脚本从这里跑，第 5 步的动作（主机表单、设置、问题块）也要认
            if !performStep4(action, arg, model: model, backend: backend), !performUI(action, arg, model: model) {
                AppLog.write("开发脚本：认不得动作 \(action)")
            }
        }
    }

    /// 第 4 步的开发动作。返回 false 表示不认得
    static func performStep4(_ action: String, _ arg: String, model: AppModel, backend: RealBackend) -> Bool {
        let pb = LocalClip.board
        switch action {
        case "pb-text", "pb-concealed":
            guard LocalClip.testName != nil else { AppLog.write("开发脚本：没有 --dev-pasteboard，不往系统剪贴板里写"); return true }
            pb.clearContents()
            pb.setString(arg.replacingOccurrences(of: "\\n", with: "\n"), forType: .string)
            if action == "pb-concealed" { pb.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")) }
            AppLog.write("开发脚本：\(LocalClip.label) 放了文字 \(arg.count) 字\(action == "pb-concealed" ? "，带机密标记" : "")，计数 \(pb.changeCount)")
        case "pb-image":
            guard LocalClip.testName != nil else { AppLog.write("开发脚本：没有 --dev-pasteboard，不往系统剪贴板里写"); return true }
            guard let d = FileManager.default.contents(atPath: arg) else { AppLog.write("开发脚本：读不到 \(arg)"); return true }
            pb.clearContents()
            pb.setData(d, forType: arg.lowercased().hasSuffix(".png") ? .png : NSPasteboard.PasteboardType("public.jpeg"))
            AppLog.write("开发脚本：\(LocalClip.label) 放了图片 \(arg)（\(d.count) 字节），计数 \(pb.changeCount)")
        case "pb-file":
            guard LocalClip.testName != nil else { AppLog.write("开发脚本：没有 --dev-pasteboard，不往系统剪贴板里写"); return true }
            let urls = arg.split(separator: " ").map { URL(fileURLWithPath: String($0)) }
            pb.clearContents()
            pb.writeObjects(urls as [NSURL])
            AppLog.write("开发脚本：\(LocalClip.label) 放了 \(urls.count) 个文件，计数 \(pb.changeCount)")
        case "pb-dump":
            let types = (pb.types ?? []).map(\.rawValue)
            var what = "空"
            if let c = PasteContent.read(pb) {
                switch c {
                case .text(let s): what = "文字 \(s.count) 字：\(s.replacingOccurrences(of: "\n", with: "⏎").prefix(200))"
                case .image(let d, let e):
                    let md5 = Insecure.MD5.hash(data: d).map { String(format: "%02x", $0) }.joined()
                    what = "图片 \(e) \(d.count) 字节 md5 \(md5)"
                case .files(let u): what = "文件 \(u.map(\.path))"
                }
            }
            AppLog.write("开发脚本：\(LocalClip.label) 计数 \(pb.changeCount) 类型 \(types) 内容 \(what)")
        case "paste", "menu-key":
            // 开发版不在前台、没有 key 窗口，菜单发给 nil 会落空：照菜单项的 action 直接发给主窗口的第一响应者。
            // menu-key ⌘v：先在主菜单里找这个快捷键对应的菜单项（证明真按 ⌘V 走的是哪个 action）
            let r = Snapshot.mainWindow?.firstResponder
            var sel = #selector(NSText.paste(_:))
            var title = "（没找菜单）"
            if action == "menu-key" {
                let key = String(arg.filter { !"⌘⌃⇧⌥".contains($0) }).lowercased()
                func find(_ m: NSMenu?) -> NSMenuItem? {
                    for it in m?.items ?? [] {
                        if it.keyEquivalent == key, it.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control]) == .command { return it }
                        if let f = find(it.submenu) { return f }
                    }
                    return nil
                }
                guard let it = find(NSApp.mainMenu), let a = it.action else { AppLog.write("开发脚本：主菜单里没有 \(arg)"); return true }
                sel = a
                title = "「\(it.menu?.title ?? "?") › \(it.title)」\(NSStringFromSelector(a))"
            }
            let ok = r?.tryToPerform(sel, with: nil) ?? false
            AppLog.write("开发脚本：菜单项 \(title) 发给第一响应者 \(responderName(r))，接了 \(ok)")
        case "drop-files":
            let p = arg.split(separator: " ", maxSplits: 1).map(String.init)
            guard p.count == 2 else { return true }
            let urls = p[1].split(separator: " ").map { URL(fileURLWithPath: String($0)) }
            let dpb = NSPasteboard(name: NSPasteboard.Name("local.islet.test.drag"))
            dpb.clearContents()
            dpb.writeObjects(urls as [NSURL])
            let info = DevDrag(dpb)
            var target: NSView?
            MainActor.assumeIsolated {
                if p[0] == "new" {
                    target = ComposerField.field(for: AppModel.newSessionField)
                } else if p[0].hasPrefix("composer:") {
                    target = backend.address(named: String(p[0].dropFirst(9))).flatMap { ComposerField.field(for: $0) }
                } else {
                    target = backend.address(named: p[0]).flatMap { backend.boxes[$0]?.termView }
                }
            }
            guard let v = target else { AppLog.write("开发脚本：drop 找不到 \(p[0])"); return true }
            let op = v.draggingEntered(info)
            let ok = v.performDragOperation(info)
            AppLog.write("开发脚本：拖了 \(urls.count) 个文件到 \(p[0])（\(type(of: v))），进来时 \(op.rawValue)，松手 \(ok)")
        case "cmd-click-text", "cmd-shift-click-text":
            let p = arg.split(separator: " ", maxSplits: 1).map(String.init)
            guard p.count == 2, let a = backend.address(named: p[0]), let box = backend.boxes[a] else { AppLog.write("开发脚本：cmd-click-text 没有 \(arg)"); return true }
            guard let loc = box.locate(p[1]) else { AppLog.write("开发脚本：\(p[0]) 的画面上找不到「\(p[1])」"); return true }
            MainActor.assumeIsolated {
                guard let v = box.termView, let w = v.window else { return }
                let cell = box.cellPixels
                let scale = w.backingScaleFactor
                // libghostty 内存后端报的一格像素可能是 0：退回 AppModel 量好的一格（点）
                let cw = cell.w > 0 ? CGFloat(cell.w) / scale : model.cellSize.width
                let ch = cell.h > 0 ? CGFloat(cell.h) / scale : model.cellSize.height
                let x = 16 + (CGFloat(loc.col) + 1.5) * cw
                let yTop = 12 + (CGFloat(loc.row) + 0.5) * ch
                let wp = v.convert(NSPoint(x: x, y: v.bounds.height - yTop), to: nil)
                let t = ProcessInfo.processInfo.systemUptime
                func ev(_ type: NSEvent.EventType) -> NSEvent? {
                    NSEvent.mouseEvent(with: type, location: wp, modifierFlags: action == "cmd-shift-click-text" ? [.command, .shift] : .command, timestamp: t,
                                       windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
                }
                if let m = ev(.mouseMoved) { v.mouseMoved(with: m) }
                if let d = ev(.leftMouseDown) { v.mouseDown(with: d) }
                if let u = ev(.leftMouseUp) { v.mouseUp(with: u) }
                AppLog.write("开发脚本：按着 ⌘ 点了 \(p[0]) 画面第 \(loc.row + 1) 行第 \(loc.col + 1) 格的「\(p[1])」（窗口坐标 \(Int(wp.x)),\(Int(wp.y))，一格 \(cw)x\(ch) 点）")
            }
        case "open-link":
            let p = arg.split(separator: " ", maxSplits: 1).map(String.init)
            guard p.count == 2, let a = backend.address(named: p[0]), let v = backend.boxes[a]?.termView else { return true }
            let handled = MainActor.assumeIsolated { v.terminalShouldHandleOpenURL(p[1], kind: .text) }
            AppLog.write("开发脚本：open-link \(p[1]) 接了 \(handled)")
        case "fetch":
            model.fetch(arg, from: model.selection.isEmpty ? nil : model.selection)
        case "fetched-dump":
            AppLog.write("开发脚本：取回的 \(model.fetched.map { "\($0.name):\($0.state):\($0.md5 ?? "-")" })")
        case "preview-fetched", "save-fetched":
            let n = max(1, Int(arg) ?? 1)
            guard n <= model.fetched.count else { AppLog.write("开发脚本：没有第 \(n) 个取回的文件"); return true }
            let id = model.fetched[n - 1].id
            if action == "preview-fetched" { model.previewFetched(id) } else { model.saveFetched(id) }
        case "ql-close":
            let p = QLPreviewPanel.shared()
            AppLog.write("开发脚本：Quick Look 面板关之前可见 \(p?.isVisible ?? false)")
            p?.orderOut(nil)
        case "push-clip": model.pushClipboard()
        case "pull-clip": model.pullClipboard()
        case "copy-last": model.copyLastReply(arg.isEmpty ? nil : backend.address(named: arg))
        case "clip-auto": model.setClipAutoSync(arg == "on", persist: false)
        case "select-all":
            guard let a = backend.address(named: arg), let v = backend.boxes[a]?.termView else { return true }
            let ok = MainActor.assumeIsolated { v.liveSurface?.performBindingAction("select_all") ?? false }
            AppLog.write("开发脚本：\(arg) 终端全选 \(ok)")
        case "attach-dump":
            AppLog.write("开发脚本：附件 \(model.attachments.mapValues { ids in ids.compactMap { model.uploads[$0] }.map { "\($0.name)[\(AppModel.describe($0.state))]" } }) 托盘 \(model.tray.mapValues { $0.map { "\($0.reason.label)/\($0.text.count)字/附件\($0.fileList.map { $0.remotePath ?? $0.problem ?? "在传" })" } })")
        case "attach-remove", "attach-retry":
            let ids = model.attachments[model.selection] ?? model.attachments[AppModel.newSessionField] ?? []
            let n = max(1, Int(arg) ?? 1)
            guard n <= ids.count else { AppLog.write("开发脚本：没有第 \(n) 个附件"); return true }
            if action == "attach-remove" { model.removeAttachment(ids[n - 1]) } else { model.retryAttachment(ids[n - 1]) }
        case "screenshot-region":
            // 没有录屏权限时不跑（会弹系统授权框，打扰正用这台电脑的人）
            guard CGPreflightScreenCaptureAccess() else {
                AppLog.write("开发脚本：录屏权限预检 false，不截图")
                return true
            }
            model.screenshot(for: model.selection, region: arg)
        default:
            return false
        }
        return true
    }

    private static var dragStart: NSPoint?
    private static var dragLast: NSPoint?

    static func click(at p: NSPoint, in w: NSWindow) {
        let t = ProcessInfo.processInfo.systemUptime
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: t, windowNumber: w.windowNumber,
                                          context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) {
                NSApp.sendEvent(e)
            }
        }
    }

    static func responderName(_ r: NSResponder?) -> String {
        if let t = r as? IsletTerminalView { return "IsletTerminalView(allowFocus=\(MainActor.assumeIsolated { t.allowFocus }))" }
        return r.map { String(describing: type(of: $0)) } ?? "无"
    }

    /// 「⌘1」「⌃tab」「⌃⇧tab」「⌘⇧a」「esc」「⌃up」（松开 ⌃：flagsChanged）
    static func keyEvent(_ spec: String, up: Bool = false) -> NSEvent? {
        let w = Snapshot.mainWindow
        let t = ProcessInfo.processInfo.systemUptime
        if spec == "⌃up" {
            return NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: [], timestamp: t,
                                    windowNumber: w?.windowNumber ?? 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                    isARepeat: false, keyCode: 59)
        }
        var mods: NSEvent.ModifierFlags = []
        var rest = Substring(spec)
        while let c = rest.first, "⌘⌃⇧⌥".contains(c) {
            switch c {
            case "⌘": mods.insert(.command)
            case "⌃": mods.insert(.control)
            case "⇧": mods.insert(.shift)
            default: mods.insert(.option)
            }
            rest = rest.dropFirst()
        }
        let key = String(rest).lowercased()
        func fk(_ k: Int) -> String { String(Character(UnicodeScalar(UInt16(k))!)) }
        let table: [String: (UInt16, String)] = [
            "tab": (48, "\t"), "esc": (53, "\u{1b}"), "a": (0, "a"),
            "1": (18, "1"), "2": (19, "2"), "3": (20, "3"), "4": (21, "4"), "5": (23, "5"),
            "6": (22, "6"), "7": (26, "7"), "8": (28, "8"), "9": (25, "9"),
            "d": (2, "d"), "w": (13, "w"), "z": (6, "z"), "[": (33, "["), "]": (30, "]"), "=": (24, "="),
            ".": (47, "."), "↩": (36, "\r"), "return": (36, "\r"), "x": (7, "x"),
            "n": (45, "n"), "k": (40, "k"), "/": (44, "/"), "r": (15, "r"), "s": (1, "s"), "o": (31, "o"),
            "c": (8, "c"), "v": (9, "v"),
            "←": (123, fk(NSLeftArrowFunctionKey)), "→": (124, fk(NSRightArrowFunctionKey)),
            "↓": (125, fk(NSDownArrowFunctionKey)), "↑": (126, fk(NSUpArrowFunctionKey)),
        ]
        guard let (code, ch) = table[key] else { return nil }
        // 方向键的真事件带 numericPad 和 function 两个标志
        if (123 ... 126).contains(code) { mods.formUnion([.numericPad, .function]) }
        return NSEvent.keyEvent(with: up ? .keyUp : .keyDown, location: .zero, modifierFlags: mods, timestamp: t,
                                windowNumber: w?.windowNumber ?? 0, context: nil,
                                characters: mods.contains(.shift) ? ch.uppercased() : ch, charactersIgnoringModifiers: ch,
                                isARepeat: false, keyCode: code)
    }
}
// l10n-ignore-end

/// 开发用：合成一次拖放的「拖着的东西」（不用真拖），只给 drop 动作用
final class DevDrag: NSObject, NSDraggingInfo {
    let pb: NSPasteboard
    init(_ pb: NSPasteboard) { self.pb = pb }
    var draggingDestinationWindow: NSWindow? { Snapshot.mainWindow }
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { pb }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var draggingFormation: NSDraggingFormation {
        get { .default }
        set {}
    }
    var animatesToDestination: Bool {
        get { false }
        set {}
    }
    var numberOfValidItemsForDrop: Int {
        get { 1 }
        set {}
    }
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes classArray: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}
