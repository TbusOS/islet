import AppKit
import IsletKit
import CoreText
import Network
import Quartz
import Security
import SwiftUI

@main
struct IsletApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()
    @StateObject private var ticker = Ticker()

    init() {
        // Before any view or menu is built: the saved UI language (DESIGN.md §23)
        LanguagePrefs.applyAtLaunch()
    }

    /// Locale for SwiftUI: follows the UI language (reading `revision` makes the scene update after a switch)
    private var uiLocale: Locale {
        _ = Localization.shared.revision
        return Localization.shared.locale
    }

    var body: some Scene {
        // 单窗口：关掉只是收起，App 和会话照常在后台跑；再打开（Dock、菜单栏）回到同一个窗口
        Window("islet", id: "main") {
            RootView(model: model)
                .environmentObject(ticker)
                // 固定简体中文，汉字不会走日文字形
                // Now follows the UI language: zh-Hans in Chinese (same as before), en in English
                .environment(\.locale, uiLocale)
                // 最小尺寸跟着布局走：每格不低于 60 列 × 12 行（UI-PLAN-split.md 规格清单第 4 条），单屏时还是 1040×640
                .frame(minWidth: model.minWindowSize.width, minHeight: model.minWindowSize.height)
        }
        .windowToolbarStyle(.unified(showsTitle: false))
        .defaultSize(width: 1320, height: 840)
        .commands {
            // 做成菜单项是为了好找；按键本身由 KeyRouter 在最前面接住（终端拿着焦点时也有效）
            CommandMenu(L("Sessions")) {
                ForEach(1 ..< 10) { n in
                    Button(L("Card %@", n)) { model.goToCard(n) }
                        .keyboardShortcut(KeyEquivalent(Character("\(n)")), modifiers: .command)
                }
                Divider()
                Button(L("Last Used Session")) { model.goToRecent() }
                    .keyboardShortcut(.tab, modifiers: .control)
                Divider()
                // 第 3 步：按键由 KeyRouter 接（终端拿着焦点时 Ghostty 的 ⌘N 是开新窗口、⌘K 是清屏）
                Button(L("New Session")) { model.beginNewSession() }
                    .keyboardShortcut("n", modifiers: .command)
                Button(L("Sessions and Actions")) { model.openPalette() }
                    .keyboardShortcut("k", modifiers: .command)
            }
            // 分屏：键位照 Ghostty。按键由 KeyRouter 接（终端拿着焦点时 Ghostty 会先吃掉这些键），菜单里列出来是为了好找
            CommandMenu(L("Split")) {
                Button(L("Split Right")) { model.splitFocused(.horizontal) }
                    .keyboardShortcut("d", modifiers: .command)
                Button(L("Split Down")) { model.splitFocused(.vertical) }
                    .keyboardShortcut("d", modifiers: [.command, .shift])
                Divider()
                Button(L("Close Pane")) { model.closePane() }
                    .disabled(!model.isSplit)
                Button(L("Keep Only This Pane")) { model.keepOnlyFocused() }
                    .disabled(!model.isSplit)
                Divider()
                Button(L("Zoom / Restore Pane")) { model.toggleZoom() }
                    .keyboardShortcut("z", modifiers: [.command, .option])
                    .disabled(!model.isSplit)
                Button(L("Equalize Panes")) { model.equalize() }
                    .keyboardShortcut("=", modifiers: [.command, .control])
                    .disabled(!model.isSplit)
                Divider()
                Button(L("Previous Pane")) { model.cycleFocus(-1) }
                    .keyboardShortcut("[", modifiers: .command)
                    .disabled(!model.isSplit)
                Button(L("Next Pane")) { model.cycleFocus(1) }
                    .keyboardShortcut("]", modifiers: .command)
                    .disabled(!model.isSplit)
                Button(L("Focus Left")) { model.moveFocus(.left) }
                    .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                    .disabled(!model.isSplit)
                Button(L("Focus Right")) { model.moveFocus(.right) }
                    .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                    .disabled(!model.isSplit)
                Button(L("Focus Up")) { model.moveFocus(.up) }
                    .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                    .disabled(!model.isSplit)
                Button(L("Focus Down")) { model.moveFocus(.down) }
                    .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                    .disabled(!model.isSplit)
            }
            // 第 4 步：两台电脑之间的剪贴板和文件。按键由 KeyRouter 接（终端拿着焦点时也有效）
            CommandMenu(L("Clipboard")) {
                Button(L("Push This Mac's Clipboard to %@", model.hostLabel)) { model.pushClipboard() }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    .disabled(model.hostCaps.clipboardBlock != nil)
                Button(L("Pull Clipboard from %@", model.hostLabel)) { model.pullClipboard() }
                    .keyboardShortcut("v", modifiers: [.command, .shift])
                    .disabled(model.hostCaps.clipboardBlock != nil)
                if let why = model.hostCaps.clipboardBlock {
                    Text(why)
                }
                Button(L("Copy Last Reply")) { model.copyLastReply() }
                    .keyboardShortcut("c", modifiers: [.command, .option])
                Divider()
                Button(L("Fetch File from Host…")) {
                    model.openPalette()
                    if model.palette != nil { model.palette = PaletteState(query: "~/", index: 0) }
                }
                Divider()
                Toggle(L("Sync Clipboard Between Both Macs Automatically"), isOn: Binding(get: { model.clipAutoSync }, set: { model.setClipAutoSync($0) }))
                    .disabled(model.hostCaps.clipboardBlock != nil)
            }
        }

        // 设置窗口（⌘,）：主机、剪贴板、通知、外观（Settings.swift）
        Settings {
            SettingsView(model: model)
                .environment(\.locale, uiLocale)
        }

        // 菜单栏小图标：窗口关着时也能看到谁在等你
        MenuBarExtra {
            MenuBarMenu(model: model)
        } label: {
            MenuBarLabel(count: model.needsYouCount)
        }
    }
}

/// 整窗：毛玻璃底板上摆黑色的"岛"
struct RootView: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject private var ticker: Ticker
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        GeometryReader { geo in
            content(topInset: geo.safeAreaInsets.top)
                .ignoresSafeArea()
        }
        .background(Backdrop().ignoresSafeArea())
        .background(WindowConfigurator(minContent: model.minWindowSize, native: Theme.native, appearance: ThemeStore.shared.appAppearance))
        .containerBackground(.clear, for: .window)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                FilterBar(model: model)
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarItem(placement: .navigation) {
                NewSessionButton(model: model)
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        // islet is always dark; the native style follows its light/dark choice (nil = system)
        .preferredColorScheme(ThemeStore.shared.mainColorScheme)
        .onAppear {
            ticker.setActive(model.anyAwake && !ReviewMode.isOn)
            AppDelegate.reopen = { openWindow(id: "main") }
            AppDelegate.model = model
            SettingsNav.shared.opener = { openSettings() }
            model.keyRouter.install()
        }
        .onChange(of: model.anyAwake) { _, awake in
            ticker.setActive(awake && !ReviewMode.isOn)
        }
        // 第 5 步：坞、终端岛上点「修复…」弹的五步检查；第一次截图前的录屏权限说明
        .sheet(item: $model.fixSetup) { s in
            HostSetupView(setup: s)
        }
        .sheet(item: $model.screenCaptureGuide) { g in
            ScreenCaptureGuideView(guide: g, model: model)
        }
    }

    private func content(topInset: CGFloat) -> some View {
        HStack(alignment: .top, spacing: Theme.channel) {
            SidebarColumn(model: model, topInset: topInset)
            // 右边整块：单屏时和原来一样（终端岛 + 底部一条输入框）；分屏时几格，输入条在焦点格底部（SplitStage.swift）
            StageView(model: model)
        }
        .padding(Theme.gap)
        .overlayPreferenceValue(BridgeAnchors.self) { anchors in
            BridgeOverlay(anchors: anchors, topInset: topInset, split: model.isSplit)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Register the bundled fonts: Commit Mono (names, paths, readouts, terminal)
        FontKit.registerBundledFonts()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppLog.write("启动 pid=\(getpid()) 参数=\(CommandLine.arguments.dropFirst().joined(separator: " ")) 界面语言 \(Localization.shared.code)（设置 \(LanguagePrefs.choice.rawValue)）")
        // Dev: `--l10n-selftest` logs which translation bundles were found and a sample in each language, then quits
        if CommandLine.arguments.contains("--l10n-selftest") {
            L10nSelfTest.run()
            return
        }
        if let host = DevArgs.value("--sandbox-selftest") {
            SandboxSelfTest.run(host: host)
            return
        }
        if let dir = DevArgs.value("--sandbox-step4") {
            SandboxStep4Test.run(dir: dir)
            return
        }
        // 第 5 步：--sandbox-step5 主机地址 指纹（Step5Dev.swift）
        if let host = DevArgs.value("--sandbox-step5"), let fp = DevArgs.value("--sandbox-fp") {
            SandboxStep5Test.run(host: host, fingerprint: fp)
            return
        }
        NSApp.setActivationPolicy(.regular)
        // Saved style and light/dark (DESIGN.md §26)
        MainActor.assumeIsolated { ThemeStore.shared.apply() }
        // 开发用：--dev-no-activate 启动时不抢前台（测「App 在后台」的提醒、不打扰正在用这台电脑的人）
        if !CommandLine.arguments.contains("--dev-no-activate") {
            NSApp.activate(ignoringOtherApps: true)
        }
        // 不抢前台启动时（--dev-no-activate），SwiftUI 有时不开主窗口，只有菜单栏图标（logs/step2/W-app.log）；补开一次
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            guard Snapshot.mainWindow == nil, DevArgs.value("--dev-font-sample") == nil, DevArgs.value("--dev-term-theme") == nil,
                  DevArgs.value("--sandbox-selftest") == nil else { return }
            AppLog.write("启动后没有主窗口，补开一次")
            AppDelegate.reopen?()
        }
        // 开发用：--dev-font-sample 路径.png，画一段中英文混排截图后退出（对比中文字间距）
        if let path = DevArgs.value("--dev-font-sample") {
            MainActor.assumeIsolated { FontSample.run(path: path) }
            return
        }
        // Dev: --dev-term-theme <prefix>, one live terminal snapshotted in islet, native light and native dark (§26)
        if let prefix = DevArgs.value("--dev-term-theme") {
            MainActor.assumeIsolated { TermThemeSample.run(prefix: prefix) }
            return
        }

        let args = CommandLine.arguments
        // 开发用：--size 1040x640 把窗口内容区设成指定大小（检查最小宽度下的排版）
        if let i = args.firstIndex(of: "--size"), i + 1 < args.count {
            let wh = args[i + 1].split(separator: "x").compactMap { Double($0) }
            if wh.count == 2 {
                // 1.8 秒再设一次：主窗口是补开的时候（见上面），0.3 秒时还没有窗口
                for t in [0.3, 1.8] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + t) {
                        Snapshot.mainWindow?.setContentSize(NSSize(width: wh[0], height: wh[1]))
                    }
                }
            }
        }
        // 开发用：--snapshot <path> 把窗口画面存成 PNG 后退出（不需要录屏权限）
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            let path = args[i + 1]
            // --snapshot-delay 秒数：连真主机截图时要等连上（默认 2.5 秒）
            let delay = DevArgs.value("--snapshot-delay").flatMap(Double.init) ?? 2.5
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                Snapshot.write(to: path)
                NSApp.terminate(nil)
            }
        }
    }

    /// 关窗不退出：通知、角标、菜单栏照常工作，会话在主机上照常跑
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// 由 RootView 设置：退出前把布局立刻存一次（平时是定下来 1 秒后存，退出时等不了）
    static weak var model: AppModel?

    func applicationWillTerminate(_ notification: Notification) {
        Self.model?.saveLayoutNow()
    }

    /// 由 RootView 设置：重新打开主窗口
    static var reopen: (() -> Void)?

    /// 点 Dock 图标时窗口已关：重新打开
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag, let reopen = Self.reopen {
            reopen()
            return false
        }
        return true
    }
}

enum Snapshot {
    /// 主窗口（带标题栏的那个；菜单栏图标也有自己的窗口，要排除）
    static var mainWindow: NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.styleMask.contains(.titled) }
    }

    static func write(to path: String) {
        guard let window = mainWindow,
              let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]) {
            do {
                try data.write(to: URL(fileURLWithPath: path))
            } catch {
                // 开沙盒后写不了 /tmp：改写到容器的 tmp，scripts/snapshot.sh 会从那里拷出来
                let alt = NSTemporaryDirectory() + (path as NSString).lastPathComponent
                try? data.write(to: URL(fileURLWithPath: alt))
                AppLog.write("截图写不了 \(path)，改写到 \(alt)")
            }
        }
        // 同时记下窗口编号，方便用 screencapture -l 截真实画面（需要录屏权限）
        try? "\(window.windowNumber)".write(toFile: path + ".wid", atomically: true, encoding: .utf8)
    }
}

// MARK: - 菜单栏

/// Menu bar icon: the islander sitting on its island, as an 18 × 18 pt template image (follows the menu bar's
/// light or dark look). When sessions need you, the amber glow from the app icon becomes an extra dot top right
/// (a template image has no colour) and the count follows, as before
struct MenuBarLabel: View {
    let count: Int
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 3) {
            Image(nsImage: IslandGlyph.image(waiting: count > 0))
            if count > 0 {
                Text("\(count)")
            }
        }
        .onAppear {
            // 菜单栏图标启动就画；主窗口没出来时（RootView 还没出现过）也能从这里把它打开
            if AppDelegate.reopen == nil { AppDelegate.reopen = { openWindow(id: "main") } }
        }
    }
}

/// The menu bar glyph, drawn in points with y down (DESIGN.md §25 has the geometry and why the body floats 1.1 pt
/// above the island: in one colour, touching shapes read as a bell, not as someone sitting on an island)
enum IslandGlyph {
    static let size = NSSize(width: 18, height: 18)
    private static let idle = make(waiting: false)
    private static let alert = make(waiting: true)

    static func image(waiting: Bool) -> NSImage { waiting ? alert : idle }

    private static func make(waiting: Bool) -> NSImage {
        let img = NSImage(size: size, flipped: true) { _ in
            NSColor.black.setFill()
            // Body with the eyes cut out (even-odd: the eye ellipses inside the body become holes)
            let body = NSBezierPath()
            body.move(to: NSPoint(x: 9, y: 3.6))
            body.curve(to: NSPoint(x: 13.3, y: 9.2), controlPoint1: NSPoint(x: 11.5, y: 3.6), controlPoint2: NSPoint(x: 13.3, y: 6.1))
            body.curve(to: NSPoint(x: 9, y: 12.9), controlPoint1: NSPoint(x: 13.3, y: 11.7), controlPoint2: NSPoint(x: 11.9, y: 12.9))
            body.curve(to: NSPoint(x: 4.7, y: 9.2), controlPoint1: NSPoint(x: 6.1, y: 12.9), controlPoint2: NSPoint(x: 4.7, y: 11.7))
            body.curve(to: NSPoint(x: 9, y: 3.6), controlPoint1: NSPoint(x: 4.7, y: 6.1), controlPoint2: NSPoint(x: 6.5, y: 3.6))
            body.close()
            for cx in [7.35, 10.65] {
                body.appendOval(in: NSRect(x: cx - 0.85, y: 9.2 - 1.1, width: 1.7, height: 2.2))
            }
            body.windingRule = .evenOdd
            body.fill()
            // Sprout: stem and two leaves
            NSBezierPath(rect: NSRect(x: 8.65, y: 2.7, width: 0.7, height: 1.2)).fill()
            let leaves = NSBezierPath()
            leaves.move(to: NSPoint(x: 9, y: 3))
            leaves.quad(to: NSPoint(x: 6.4, y: 1.4), control: NSPoint(x: 8.5, y: 0.8))
            leaves.quad(to: NSPoint(x: 9, y: 3), control: NSPoint(x: 6.9, y: 3.5))
            leaves.close()
            leaves.move(to: NSPoint(x: 9, y: 3))
            leaves.quad(to: NSPoint(x: 10.95, y: 1.8), control: NSPoint(x: 9.3, y: 1.4))
            leaves.quad(to: NSPoint(x: 9, y: 3), control: NSPoint(x: 10.6, y: 3.4))
            leaves.close()
            leaves.fill()
            // Island, 1.1 pt below the body
            let island = NSBezierPath()
            island.move(to: NSPoint(x: 1.5, y: 17))
            island.curve(to: NSPoint(x: 9, y: 14), controlPoint1: NSPoint(x: 2.4, y: 15.1), controlPoint2: NSPoint(x: 5.6, y: 14))
            island.curve(to: NSPoint(x: 16.5, y: 17), controlPoint1: NSPoint(x: 12.4, y: 14), controlPoint2: NSPoint(x: 15.6, y: 15.1))
            island.close()
            island.fill()
            if waiting {
                NSBezierPath(ovalIn: NSRect(x: 15.6 - 1.5, y: 6.6 - 1.5, width: 3, height: 3)).fill()
            }
            return true
        }
        img.isTemplate = true
        return img
    }
}

private extension NSBezierPath {
    /// Quadratic segment written as the equivalent cubic (control points at 2/3 of the way to the quadratic one)
    func quad(to end: NSPoint, control c: NSPoint) {
        let start = currentPoint
        let c1 = NSPoint(x: start.x + 2 / 3 * (c.x - start.x), y: start.y + 2 / 3 * (c.y - start.y))
        let c2 = NSPoint(x: end.x + 2 / 3 * (c.x - end.x), y: end.y + 2 / 3 * (c.y - end.y))
        curve(to: end, controlPoint1: c1, controlPoint2: c2)
    }
}

/// 菜单：等你的会话（点了打开窗口并选中它，不在菜单里批准——不批准没看过的命令）、打开、退出
struct MenuBarMenu: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let waiting = model.sessions.filter { $0.status == .needsYou }
        if waiting.isEmpty {
            Text(L("No sessions need you"))
        } else {
            Section(L("Waiting for You")) {
                ForEach(waiting) { s in
                    Button(title(s)) { show(s.id) }
                }
            }
        }
        Divider()
        Button(L("Open islet")) { show(nil) }
        Divider()
        Button(L("Quit islet")) { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private func title(_ s: Session) -> String {
        guard let p = s.permission else { return s.name }
        let cmd = p.command.count > 36 ? String(p.command.prefix(35)) + "…" : p.command
        return "\(s.name)  ·  \(p.tool) \(cmd)"
    }

    private func show(_ id: String?) {
        if let id { model.selection = id }
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// 开发用：`--sandbox-selftest <主机>` 在开沙盒的版本里查三件事，结果写进日志后退出：
/// 钥匙串能存能读、能连出去（读主机 22 端口的 SSH 横幅，不登录）、读不了 ~/.ssh（反向检查沙盒真的开着）
// l10n-ignore-begin: dev sandbox self-test; results go to the log only
enum SandboxSelfTest {
    static func run(host: String) {
        var lines: [String] = []
        let acct = "islet-selftest"
        let st = KeyStore.save(Data("islet-selftest".utf8), account: acct)
        let back = KeyStore.load(account: acct)
        KeyStore.delete(account: acct)
        lines.append("CHECK keychain: \(st == errSecSuccess && back == Data("islet-selftest".utf8) ? "PASS" : "FAIL") save=\(st) load=\(back.map { "\($0.count)B" } ?? "nil")")
        var home = NSHomeDirectory()
        if let pw = getpwuid(getuid()) { home = String(cString: pw.pointee.pw_dir) }
        let ssh = (try? FileManager.default.contentsOfDirectory(atPath: home + "/.ssh")) != nil
        lines.append("CHECK sandbox-blocks-ssh-dir: \(ssh ? "FAIL（读得到）" : "PASS（读不到）") \(home)/.ssh")
        let conn = NWConnection(host: NWEndpoint.Host(host), port: 22, using: .tcp)
        let t0 = Date()
        conn.stateUpdateHandler = { state in
            if case .failed(let e) = state { finish(lines + ["CHECK network: FAIL \(e)"]) }
        }
        conn.receive(minimumIncompleteLength: 4, maximumLength: 64) { data, _, _, error in
            let banner = data.map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            let ok = banner.hasPrefix("SSH-")
            finish(lines + [String(format: "CHECK network: %@ 横幅 %@（%.0f ms）%@", ok ? "PASS" : "FAIL", banner, Date().timeIntervalSince(t0) * 1000, error.map { " \($0)" } ?? "")])
            conn.cancel()
        }
        conn.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { finish(lines + ["CHECK network: FAIL 15 秒没连上"]) }
    }

    private static var done = false

    private static func finish(_ lines: [String]) {
        guard !done else { return }
        done = true
        for l in lines { AppLog.write("沙盒自检 " + l) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
    }
}
// l10n-ignore-end

/// 开发用：`--sandbox-step4 <目录>` 在开沙盒的版本里查第 4 步只有沙盒才有的几件事，结果写进日志后退出（DESIGN.md 第 20 节）：
/// 权限（entitlements）、容器里的临时目录、单独命名的剪贴板读图片、截图程序起不起得来、存储面板能不能存到用户选的位置、
/// Quick Look 面板、拖出用的 NSItemProvider。`<目录>` 是存储面板默认打开、要存进去的地方（测完由脚本删）
// l10n-ignore-begin: dev sandbox self-test; results go to the log only
enum SandboxStep4Test {
    private static var lines: [String] = []
    private static let ql = QuickLookSource()

    static func check(_ name: String, _ ok: Bool, _ detail: String) {
        lines.append("CHECK \(name): \(ok ? "PASS" : "FAIL") \(detail)")
    }

    static func run(dir: String) {
        // 1. entitlements
        if let task = SecTaskCreateFromSelf(nil) {
            func ent(_ k: String) -> Bool { (SecTaskCopyValueForEntitlement(task, k as CFString, nil) as? Bool) == true }
            let sandbox = ent("com.apple.security.app-sandbox")
            let rw = ent("com.apple.security.files.user-selected.read-write")
            let ro = ent("com.apple.security.files.user-selected.read-only")
            check("entitlements", sandbox && rw, "app-sandbox=\(sandbox) user-selected.read-write=\(rw) user-selected.read-only=\(ro)")
        }
        // 2. 容器里的临时目录（取回的文件、截图放这里）
        let tmp = FileManager.default.temporaryDirectory
        let probe = tmp.appendingPathComponent("islet-step4-probe.txt")
        let body = Data("islet step4 sandbox probe".utf8)
        let wrote = (try? body.write(to: probe)) != nil
        let back = try? Data(contentsOf: probe)
        check("container-tmp", wrote && back == body, tmp.path)
        // 3. 单独命名的剪贴板：放一张 1×1 的 PNG，按粘贴的规则读出来应该是图片
        let pb = NSPasteboard(name: NSPasteboard.Name("local.islet.test.sbtest"))
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        let png = rep?.representation(using: .png, properties: [:]) ?? Data()
        pb.clearContents()
        pb.setData(png, forType: .png)
        if case .image(let d, let e)? = PasteContent.read(pb) {
            check("named-pasteboard-image", d == png, "读回 \(e) \(d.count) 字节")
        } else {
            check("named-pasteboard-image", false, "读回不是图片：\(pb.types?.map(\.rawValue) ?? [])")
        }
        pb.releaseGlobally()
        // 4. 拖出：NSItemProvider 带不带文件地址
        if let p = NSItemProvider(contentsOf: probe) {
            check("drag-out-provider", p.registeredTypeIdentifiers.contains("public.file-url") || p.hasItemConformingToTypeIdentifier("public.file-url"),
                  "类型 \(p.registeredTypeIdentifiers)")
        } else {
            check("drag-out-provider", false, "建不出 NSItemProvider")
        }
        // 5. 截图程序：先只做录屏权限的预检（不弹框）。有权限才截左上角 4×4 像素（不交互），看能不能起、能不能写进容器；
        //    没权限就不跑，免得在正用这台电脑的人面前弹系统授权框
        let granted = CGPreflightScreenCaptureAccess()
        if granted {
            let shot = tmp.appendingPathComponent("islet-step4-shot.png")
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-x", "-R0,0,4,4", shot.path]
            do {
                try p.run()
                p.waitUntilExit()
                let size = (try? FileManager.default.attributesOfItem(atPath: shot.path)[.size] as? Int) ?? 0
                check("screencapture", p.terminationStatus == 0 && size > 0, "退出码 \(p.terminationStatus)，图 \(size) 字节")
            } catch {
                check("screencapture", false, "起不来：\(error)")
            }
        } else {
            lines.append("INFO screencapture 录屏权限预检 false：不跑，免得弹系统授权框")
        }
        // 6. Quick Look 面板
        ql.url = probe
        NSApp.activate(ignoringOtherApps: true)
        if let panel = QLPreviewPanel.shared() {
            panel.dataSource = ql
            panel.reloadData()
            panel.makeKeyAndOrderFront(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                check("quicklook-panel", panel.isVisible, "面板可见 \(panel.isVisible)，项数 \(ql.numberOfPreviewItems(in: panel))")
                panel.orderOut(nil)
                savePanel(dir: dir)
            }
        } else {
            check("quicklook-panel", false, "拿不到面板")
            savePanel(dir: dir)
        }
    }

    /// 7. 存储面板。先做负对照：不经面板直接写 <目录>（容器外），沙盒应该拦下。
    ///    再弹存储面板（默认打开 <目录>），2 秒后记下它弹没弹出来就结束：沙盒里的存储面板由系统代管，
    ///    程序替人按「存储」会抛异常（`-[NSSavePanel ok:]`，2026-12-19 实测崩在这里），所以「选好位置、写进去」这半段要人点
    private static func savePanel(dir: String) {
        let direct = URL(fileURLWithPath: dir).appendingPathComponent("islet-sbtest-direct.txt")
        do {
            try Data("x".utf8).write(to: direct)
            check("sandbox-blocks-direct-write", false, "没经面板也写进了 \(direct.path)")
        } catch {
            check("sandbox-blocks-direct-write", true, "没经面板写 \(direct.path) 被拦（\((error as NSError).domain) \((error as NSError).code)）")
        }
        let s = NSSavePanel()
        s.directoryURL = URL(fileURLWithPath: dir)
        s.nameFieldStringValue = "islet-sbtest-save.txt"
        s.begin { r in
            lines.append("INFO save-panel 有人按了\(r == .OK ? "存储" : "取消")")
            if r == .OK, let url = s.url {
                do {
                    try Data("saved by sandboxed islet".utf8).write(to: url)
                    check("save-panel-write", FileManager.default.fileExists(atPath: url.path), "写进了 \(url.path)")
                } catch {
                    check("save-panel-write", false, "选到 \(url.path) 但写不进：\(error)")
                }
            }
            finish()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            check("save-panel-shown", s.isVisible, "存储面板可见 \(s.isVisible)（不替人按存储，结束）")
            finish()
        }
    }

    private static var done = false

    private static func finish() {
        guard !done else { return }
        done = true
        for l in lines { AppLog.write("沙盒自检第 4 步 " + l) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
    }
}
// l10n-ignore-end
