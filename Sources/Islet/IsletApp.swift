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
        // Single window: closing only hides it, the app and sessions keep running; reopening (Dock, menu bar) returns to the same window
        Window("islet", id: "main") {
            RootView(model: model)
                .environmentObject(ticker)
                // Was fixed to Simplified Chinese so Chinese characters don't get Japanese glyphs
                // Now follows the UI language: zh-Hans in Chinese (same as before), en in English
                .environment(\.locale, uiLocale)
                // Minimum size follows the layout: no pane below 60 columns × 12 rows (UI-PLAN-split.md, spec list item 4); one pane: still 1040×640
                .frame(minWidth: model.minWindowSize.width, minHeight: model.minWindowSize.height)
        }
        .windowToolbarStyle(.unified(showsTitle: false))
        .defaultSize(width: 1320, height: 840)
        .commands {
            // Menu items make these easy to find; KeyRouter catches the keys first (they also work with the terminal focused)
            CommandMenu(L("Sessions")) {
                ForEach(1 ..< 10) { n in
                    Button(L("Card %@", n)) { model.goToCard(n) }
                        .keyboardShortcut(KeyEquivalent(Character("\(n)")), modifiers: .command)
                }
                Divider()
                Button(L("Last Used Session")) { model.goToRecent() }
                    .keyboardShortcut(.tab, modifiers: .control)
                Divider()
                // Step 3: KeyRouter handles the keys (with the terminal focused, Ghostty's ⌘N opens a new window and ⌘K clears the screen)
                Button(L("New Session")) { model.beginNewSession() }
                    .keyboardShortcut("n", modifiers: .command)
                Button(L("Sessions and Actions")) { model.openPalette() }
                    .keyboardShortcut("k", modifiers: .command)
            }
            // Split view: Ghostty's bindings. KeyRouter handles the keys (a focused terminal would take them first); the menu makes them easy to find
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
            // Step 4: clipboard and files between the two Macs. KeyRouter handles the keys (they also work with the terminal focused)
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

        // Settings window (⌘,): hosts, clipboard, notifications, appearance (Settings.swift)
        Settings {
            SettingsView(model: model)
                .environment(\.locale, uiLocale)
        }

        // Menu bar icon: shows who needs you even while the window is closed
        MenuBarExtra {
            MenuBarMenu(model: model)
        } label: {
            MenuBarLabel(count: model.needsYouCount)
        }
    }
}

/// The whole window: black “islands” on a frosted glass base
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
        .background(Backdrop(sidebar: model.mode != .empty).ignoresSafeArea())
        .background(WindowConfigurator(minContent: model.minWindowSize, native: Theme.native, appearance: ThemeStore.shared.appAppearance))
        .containerBackground(.clear, for: .window)
        .toolbar {
            // The home page has neither: there is nothing to filter and nowhere to start a session yet.
            // An empty item keeps the toolbar, and with it the place of the three window buttons
            if model.mode == .empty {
                ToolbarItem(placement: .navigation) { Color.clear.frame(width: 1, height: 28).accessibilityHidden(true) }
                    .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .navigation) {
                    FilterBar(model: model)
                }
                .sharedBackgroundVisibility(.hidden)
                ToolbarItem(placement: .navigation) {
                    NewSessionButton(model: model)
                }
                .sharedBackgroundVisibility(.hidden)
            }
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
        // Step 5: the 5-step check opened by “Fix…” in the dock or terminal island; the Screen Recording explanation before the first screenshot
        .sheet(item: $model.fixSetup) { s in
            HostSetupView(setup: s)
        }
        .sheet(item: $model.screenCaptureGuide) { g in
            ScreenCaptureGuideView(guide: g, model: model)
        }
    }

    private func content(topInset: CGFloat) -> some View {
        HStack(alignment: .top, spacing: Theme.channel) {
            if model.mode != .empty {
                SidebarColumn(model: model, topInset: topInset)
                    .transition(Motion.reduced ? .opacity : .move(edge: .leading).combined(with: .opacity))
            }
            // Right side. One pane: terminal island + one composer below, as before; split: composer at the bottom of the focused pane (SplitStage.swift)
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
        // Step 5: --sandbox-step5 with a host address and a fingerprint (Step5Dev.swift)
        if let host = DevArgs.value("--sandbox-step5"), let fp = DevArgs.value("--sandbox-fp") {
            SandboxStep5Test.run(host: host, fingerprint: fp)
            return
        }
        NSApp.setActivationPolicy(.regular)
        // Saved style and light/dark (DESIGN.md §26)
        MainActor.assumeIsolated { ThemeStore.shared.apply() }
        // Dev: --dev-no-activate launches in the background (tests alerts in that state, doesn't disturb whoever uses this Mac)
        if !CommandLine.arguments.contains("--dev-no-activate") {
            NSApp.activate(ignoringOtherApps: true)
        }
        // Launched in the background (--dev-no-activate), SwiftUI sometimes shows only the menu bar icon (logs/step2/W-app.log); open the window once
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            guard Snapshot.mainWindow == nil, DevArgs.value("--dev-font-sample") == nil, DevArgs.value("--dev-term-theme") == nil,
                  DevArgs.value("--sandbox-selftest") == nil else { return }
            AppLog.write("启动后没有主窗口，补开一次")
            AppDelegate.reopen?()
        }
        // Dev: --dev-font-sample PATH.png draws a Chinese/English sample, saves a snapshot and quits (compares Chinese character spacing)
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
        // Dev: --size 1040x640 sets the window's content area to this size (checks the layout at minimum width)
        if let i = args.firstIndex(of: "--size"), i + 1 < args.count {
            let wh = args[i + 1].split(separator: "x").compactMap { Double($0) }
            if wh.count == 2 {
                // Set again at 1.8 seconds: when the main window had to be opened again (see above), it doesn't exist yet at 0.3 seconds
                for t in [0.3, 1.8] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + t) {
                        Snapshot.mainWindow?.setContentSize(NSSize(width: wh[0], height: wh[1]))
                    }
                }
            }
        }
        // Dev: --snapshot <path> saves the window as a PNG and quits (no Screen Recording permission needed)
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            let path = args[i + 1]
            // --snapshot-delay SECONDS: with a real host, wait until it is connected (default 2.5 seconds)
            let delay = DevArgs.value("--snapshot-delay").flatMap(Double.init) ?? 2.5
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                Snapshot.write(to: path)
                NSApp.terminate(nil)
            }
        }
    }

    /// Closing the window doesn't quit: notifications, badge and menu bar keep working, sessions keep running on the host
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Set by RootView: save the layout right before quitting (normally saved 1 second after it settles, too late when quitting)
    static weak var model: AppModel?

    func applicationWillTerminate(_ notification: Notification) {
        Self.model?.saveLayoutNow()
    }

    /// Set by RootView: reopen the main window
    static var reopen: (() -> Void)?

    /// Dock icon clicked while the window is closed: reopen it
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag, let reopen = Self.reopen {
            reopen()
            return false
        }
        return true
    }
}

enum Snapshot {
    /// The main window (the one with a title bar; the menu bar icon has its own window, which must be excluded)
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
                // With the sandbox on, /tmp isn't writable: write to the container's tmp instead, scripts/snapshot.sh copies it from there
                let alt = NSTemporaryDirectory() + (path as NSString).lastPathComponent
                try? data.write(to: URL(fileURLWithPath: alt))
                AppLog.write("截图写不了 \(path)，改写到 \(alt)")
            }
        }
        // Also save the window number, for real screenshots with screencapture -l (needs Screen Recording permission)
        try? "\(window.windowNumber)".write(toFile: path + ".wid", atomically: true, encoding: .utf8)
    }
}

// MARK: - Menu bar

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
            // The menu bar icon is drawn at launch, so the main window can be opened from here even if it never came up (RootView hasn't appeared yet)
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

/// Menu: sessions that need you (a click opens the window and selects one; no approving here, so no command is approved unread), open, quit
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

/// Dev: `--sandbox-selftest <host>` checks three things in the sandboxed build, logs the results and quits:
/// the Keychain can be written and read, the network works (reads the SSH banner on port 22, no sign-in), ~/.ssh is unreadable (the sandbox is on)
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

/// Dev: `--sandbox-step4 <dir>` checks the step 4 things that only matter in the sandboxed build, logs the results and quits (DESIGN.md §20):
/// entitlements, temp folder in the container, reading an image from a named pasteboard, launching the screenshot tool, saving where the user picks in
/// a save panel, Quick Look panel, NSItemProvider for dragging out. `<dir>` is where the save panel opens and saves (a script deletes the files later)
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
        // 2. Temp folder in the container (fetched files and screenshots go here)
        let tmp = FileManager.default.temporaryDirectory
        let probe = tmp.appendingPathComponent("islet-step4-probe.txt")
        let body = Data("islet step4 sandbox probe".utf8)
        let wrote = (try? body.write(to: probe)) != nil
        let back = try? Data(contentsOf: probe)
        check("container-tmp", wrote && back == body, tmp.path)
        // 3. Named pasteboard: put a 1×1 PNG on it; read by the paste rules it must come back as an image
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
        // 4. Drag out: does NSItemProvider carry a file URL
        if let p = NSItemProvider(contentsOf: probe) {
            check("drag-out-provider", p.registeredTypeIdentifiers.contains("public.file-url") || p.hasItemConformingToTypeIdentifier("public.file-url"),
                  "类型 \(p.registeredTypeIdentifiers)")
        } else {
            check("drag-out-provider", false, "建不出 NSItemProvider")
        }
        // 5. Screenshot tool: first only the Screen Recording preflight (no prompt). With permission, capture the top left 4×4 pixels (no interaction)
        //    to see if it launches and can write to the container; without it, skip, so no system prompt appears in front of whoever uses this Mac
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
        // 6. Quick Look panel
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

    /// 7. Save panel. Negative control first: write straight to <dir> (outside the container) without the panel; the sandbox must block it.
    ///    Then show the save panel (opens at <dir>), record after 2 seconds whether it appeared, and finish: in the sandbox the system runs the panel,
    ///    and pressing Save from code throws (`-[NSSavePanel ok:]`, crashed here in a test on 2026-12-19), so picking a place and saving needs a person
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
