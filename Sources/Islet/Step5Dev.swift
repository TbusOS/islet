import AppKit
import IsletKit
import Security
import SwiftUI

// MARK: - 第 5 步的开发脚本（DESIGN.md 第 21 节）
//
// 没连主机（空状态、演示）时 AppModel.init 就开始跑脚本；连上主机后 RealBackend.start 不再重跑一遍。
// 每一行到点时看现在有没有后端：有就交给第 1–4 步的动作（DevScript.perform），没有只认下面这些。
//
//   host-add                     打开添加主机表单（空状态在岛里；连着主机时在设置的主机页弹出）
//   host-set 字段 值              name / host / port / user / auth key|password / password / hc / jump on|off / jump-host / jump-port / jump-user
//   host-key 路径 / host-gen-key  选私钥文件 / 生成一把谁都没授权过的（测「私钥被拒」）
//   host-test / host-trust / host-retrust / host-connect / host-rehearse / host-copy-install / host-close
//   host-dump                    日志里写五步的状态
//   host-edit 名字 / host-fix 名字 / host-remove 名字 / host-switch 名字 / settings-test 名字
//   settings [hosts|clipboard|notifications|appearance] / settings-close
//   snapshot-window 标题里的字 路径   截某个窗口（设置窗口、表单）
//   demo / exit-demo / demo-add-host
//   screenshot-guide            打开截图权限引导（不真截）
//   screenshot-interactive      走「截图…」那条路（没有录屏权限时应该先弹说明）；shot-guide-cancel 关掉说明
//   caps-dump / problem-dump / reconnect / dock-detail（打开坞的弹层；snapshot-window popover 截它）/ open-fix
//   以下是第 5 步后一半（Tailscale 直连，DESIGN.md 第 22 节）加的：
//   ts-add                       打开直连的添加表单；字段照用 host-set name / host / port
//   host-set code 六位数字 / host-set code-file 路径   填配对码（后一种跑到这行才读文件）；日志只记位数
//   host-repair / ts-copy-up     「重新配对」/ 复制起服务的命令
//   settings-method 名字          设置主机页「方式」选另一种（打开那种方式的修改表单）
//   mode-dump                    日志里写每个会话输入框右边的模式标签（不显示的写「不显示」）
//   以及 click-marker、key、snapshot、window、type、quit（没有后端时也能用）
//   Added for the smooth UI (DESIGN.md §25):
//   quota-demo normal|ahead|critical|out|stale|default   demo usage rows in one of the dock's states
//   select ID                    go to a session (demo mode has no backend for `go`)
//   demo-set ID read|edit|bash|think|needs|done|stopped   put a demo session in that state
//   islander-sheet PATH          render every pose × colour × sprout offscreen to a PNG (2x)
//   menubar-snapshot PATH        render the menu bar glyph (idle, and 3 waiting) on light and dark bars, 1x and 2x
//   blink-dump                   log how many blinks the shared clock has done
// l10n-ignore-begin: dev script; messages go to the log only
extension DevScript {
    /// 脚本已经由谁开始跑了（防止空状态和连上主机后各跑一遍）
    static var started = false
    static let dockDetail = Notification.Name("islet.dev.dockDetail")

    static func runUI(path: String, model: AppModel) {
        guard !started else { return }
        started = true
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
            AppLog.write("开发脚本读不到：\(path)")
            return
        }
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let parts = line.split(separator: " ", maxSplits: 2).map(String.init)
            guard parts.count >= 2, let at = Double(parts[0]) else { continue }
            let action = parts[1], arg = parts.count > 2 ? parts[2] : ""
            DispatchQueue.main.asyncAfter(deadline: .now() + at) { [weak model] in
                guard let model else { return }
                // 密码、配对码不进日志（码只写位数）
                let shown: String
                if action == "host-set", arg.hasPrefix("password ") {
                    shown = "password ****"
                } else if action == "host-set", arg.hasPrefix("code ") {
                    shown = "code（\(arg.count - 5) 位）"
                } else {
                    shown = arg
                }
                AppLog.write("开发脚本 \(at)s：\(action) \(shown)")
                if performUI(action, arg, model: model) { return }
                if let b = model.backend {
                    perform(action, arg, model: model, backend: b)
                } else if !performBasic(action, arg, model: model) {
                    AppLog.write("开发脚本：没连主机时认不得 \(action)")
                }
            }
        }
    }

    /// 没有后端也能用的几个
    static func performBasic(_ action: String, _ arg: String, model: AppModel) -> Bool {
        switch action {
        case "key":
            guard let e = keyEvent(arg) else { AppLog.write("开发脚本：认不得 \(arg)"); return true }
            NSApp.sendEvent(e)
            if e.type == .keyDown, let up = keyEvent(arg, up: true) { NSApp.sendEvent(up) }
        case "click-marker":
            guard let v = DevMarker.registry[arg]?.view, let w = v.window, !v.isHiddenOrHasHiddenAncestor else {
                AppLog.write("开发脚本：找不到按钮 \(arg)")
                return true
            }
            click(at: v.convert(NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil), in: w)
            AppLog.write("开发脚本：点了 \(arg)")
        case "snapshot":
            Snapshot.write(to: arg)
        case "window":
            let wh = arg.split(separator: "x").compactMap { Double($0) }
            if wh.count == 2 { Snapshot.mainWindow?.setContentSize(NSSize(width: wh[0], height: wh[1])) }
        case "type":
            guard let tv = NSApp.keyWindow?.firstResponder as? NSTextView ?? Snapshot.mainWindow?.firstResponder as? NSTextView else {
                AppLog.write("开发脚本：type 第一响应者不是文本框")
                return true
            }
            tv.insertText(arg, replacementRange: NSRange(location: NSNotFound, length: 0))
        case "layout":
            AppLog.write("开发脚本：布局 \(AppModel.describe(model.layout)) 模式 \(model.mode) 会话 \(model.sessions.map(\.id))")
        case "quit":
            NSApp.terminate(nil)
        default:
            return false
        }
        return true
    }

    /// 第 5 步的动作。返回 false 表示不认得
    static func performUI(_ action: String, _ arg: String, model: AppModel) -> Bool {
        let setup = HostSetupModel.current
        switch action {
        case "host-add", "ts-add":
            // ts-add：Tailscale 直连的添加表单（第 5 步后一半）
            let kind: HostConfig.Kind = action == "ts-add" ? .tailscale : .ssh
            if model.mode == .empty {
                model.emptySetup = model.makeSetup(.add, kind: kind)
            } else {
                SettingsNav.shared.open(.hosts)
                SettingsNav.shared.sheet = model.makeSetup(.add, kind: kind)
            }
        case "host-set":
            guard let s = setup else { AppLog.write("开发脚本：没有打开的主机表单"); return true }
            let p = arg.split(separator: " ", maxSplits: 1).map(String.init)
            guard let k = p.first else { return true }
            let v = p.count > 1 ? p[1] : ""
            switch k {
            case "name": s.name = v
            case "host": s.host = v
            case "port": s.port = v
            case "user": s.user = v
            case "auth": s.auth = v == "password" ? .password : .key
            case "password": s.password = v
            case "hc": s.hcPath = v
            case "jump": s.useJump = v == "on"
            case "jump-host": s.jumpHost = v
            case "jump-port": s.jumpPort = v
            case "jump-user": s.jumpUser = v
            case "advanced": s.showAdvanced = v == "on"
            case "code": s.code = v
            case "code-file":
                // 跑到这一行时才读文件：配对码要在测试中途现生成（新码一出旧码就作废）
                let c = (try? String(contentsOfFile: v, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                AppLog.write("开发脚本：从文件读到 \(c.count) 位配对码")
                s.code = c
            default: AppLog.write("开发脚本：表单没有字段 \(k)")
            }
        case "host-key":
            setup?.loadKey(URL(fileURLWithPath: (arg as NSString).expandingTildeInPath))
        case "host-gen-key":
            setup?.useRandomKey()
        case "host-test":
            setup?.test()
        case "host-trust":
            setup?.trust()
        case "host-retrust":
            // 「我核对过了，改信新指纹…」跳过确认框那一步
            if let s = setup, case let .failed(p)? = s.steps[.identity] { s.acceptChangedFingerprint(p) }
        case "host-connect":
            setup?.connect()
        case "host-rehearse":
            setup?.rehearse()
        case "host-copy-install":
            setup?.copyInstallCommand()
        case "host-repair":
            // 「重新配对」
            setup?.startRepair()
        case "ts-copy-up":
            setup?.copy(HostdInstall.upCommand)
        case "host-close":
            if let s = setup {
                s.close()
                if model.emptySetup === s { model.emptySetup = nil }
                if model.fixSetup === s { model.fixSetup = nil }
                if SettingsNav.shared.sheet === s { SettingsNav.shared.sheet = nil }
            }
        case "host-dump":
            guard let s = setup else { AppLog.write("开发脚本：没有打开的主机表单"); return true }
            let steps = s.checkSteps.map { "\($0.tag)=\(HostSetupModel.describe(s.steps[$0] ?? .pending))" }
            AppLog.write("开发脚本：表单 \(s.title) 能测 \(s.formReady) 提示 \(s.formHint ?? "无") 错误 \(s.formError ?? "无") 忙 \(s.busy ?? "无") 各步 \(steps) 能连 \(s.report?.canConnect ?? false) 演练 \(s.rehearsal ?? [])\(s.kind == .tailscale ? " 直连：有令牌 \(s.directToken != nil) 设备 \(s.pairedDevice ?? "-") 刚配对 \(s.report?.pairedNow ?? false)" : "")")
        case "host-edit", "host-fix", "host-remove", "host-switch", "settings-test", "settings-method":
            guard let cfg = model.hosts.first(where: { $0.name == arg }) ?? model.hosts.first(where: { $0.id == arg }) else {
                AppLog.write("开发脚本：主机表里没有 \(arg)（有 \(model.hosts.map(\.name))）")
                return true
            }
            switch action {
            case "host-edit":
                SettingsNav.shared.open(.hosts)
                SettingsNav.shared.sheet = model.makeSetup(.edit(cfg.id), existing: cfg)
            case "settings-method":
                // 设置里「方式」选另一种：开那种方式的修改表单
                SettingsNav.shared.open(.hosts)
                SettingsNav.shared.sheet = model.makeSetup(.edit(cfg.id), existing: cfg, kind: cfg.kind == .ssh ? .tailscale : .ssh)
            case "host-fix":
                model.fixSetup = model.makeSetup(.fix(cfg.id), existing: cfg)
            case "settings-test":
                // 设置窗口不是 key 窗口时，合成的点击到不了「测试连接」，直接走它的动作
                SettingsNav.shared.open(.hosts)
                SettingsNav.shared.sheet = model.makeSetup(.fix(cfg.id), existing: cfg)
            case "host-remove":
                model.removeHost(cfg.id)
            default:
                model.switchHost(cfg.id)
            }
        case "settings":
            SettingsNav.shared.open(SettingsNav.Tab(rawValue: arg) ?? SettingsNav.shared.tab)
        case "settings-close":
            NSApp.windows.first { $0.identifier?.rawValue.contains("Settings") == true || $0.title.contains("设置") || $0.title.contains("Settings") }?.close()
        case "style":
            // Same path as the Style picker in Settings › Appearance: islet | native (DESIGN.md §26)
            guard let st = UIStyle(rawValue: arg) else { AppLog.write("开发脚本：没有风格 \(arg)"); return true }
            MainActor.assumeIsolated { ThemeStore.shared.set(style: st) }
        case "appearance":
            // Native style light/dark: system | light | dark
            guard let a = StyleAppearance(rawValue: arg) else { AppLog.write("开发脚本：没有明暗 \(arg)"); return true }
            MainActor.assumeIsolated { ThemeStore.shared.set(appearance: a) }
        case "text-size":
            // small | standard | large | extraLarge
            guard let t = TextSize(rawValue: arg) else { AppLog.write("开发脚本：没有字号 \(arg)"); return true }
            MainActor.assumeIsolated { ThemeStore.shared.set(textSize: t) }
        case "fake-hosts":
            // Host list with sample entries for Settings screenshots: in memory only, never connected
            guard KeyStore.ephemeral else { AppLog.write("开发脚本：fake-hosts 只在 --dev-ephemeral 下可用"); return true }
            let n = Int(arg) ?? 2
            let a = HostConfig(id: "dev-a", name: "Studio Mac", ssh: SSHTarget(host: "studio.local", user: "dev"),
                               hcPath: "/usr/local/bin/hc", fingerprint: "SHA256:3q2+7w8X1pYb0dPzK4m6Vt9uRn5sLc2eFg1hJk0aBcD")
            let b = HostConfig(id: "dev-b", name: "Build Mac", kind: .tailscale, ssh: SSHTarget(host: "build-mac", user: "dev"),
                               hcPath: "", direct: DirectTarget(host: "build-mac.example.ts.net"), deviceID: "d-7f3a91")
            model.hosts = Array([a, b].prefix(max(0, n)))
            SettingsNav.shared.selected = model.hosts.first?.id
            AppLog.write("开发脚本：主机表换成 \(model.hosts.map(\.name))")
        case "lang":
            // Same path as the language picker in Settings: system | en | zh-Hans
            guard let c = UILanguage(rawValue: arg) else { AppLog.write("开发脚本：没有语言 \(arg)"); return true }
            let t0 = Date()
            LanguagePrefs.set(c)
            AppLog.write("开发脚本：语言 \(c.rawValue) → 界面 \(Localization.shared.code)，要重开 \(LanguagePrefs.needsRelaunch)")
            // Rough cost of the re-render: two hops on the main queue land after SwiftUI's next update pass
            DispatchQueue.main.async { DispatchQueue.main.async {
                AppLog.write("开发脚本：换语言后主线程空下来用了 \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
            } }
        case "menu-dump":
            // Titles of the menu bar and of each menu's items, to see which ones follow a live language switch
            // Items are refreshed the way AppKit does right before a menu opens (menuNeedsUpdate), then read
            let menus = NSApp.mainMenu?.items.map { m -> String in
                if let sub = m.submenu { sub.delegate?.menuNeedsUpdate?(sub); sub.update() }
                return "\(m.title)[\(m.submenu?.items.filter { !$0.isSeparatorItem }.map(\.title).joined(separator: "|") ?? "")]"
            } ?? []
            AppLog.write("开发脚本：菜单 \(menus.joined(separator: " "))")
        case "snapshot-window":
            let p = arg.split(separator: " ", maxSplits: 1).map(String.init)
            guard p.count == 2 else { return true }
            Snapshot.write(window: p[0], to: p[1])
        case "open-fix":
            // 和问题块里「修复…」同一个入口
            model.openFix()
        case "mode-dump":
            // 每个会话的权限模式（输入框右边那个标签显示的）
            AppLog.write("开发脚本：模式 \(model.sessions.map { "\($0.hcName.isEmpty ? $0.id : $0.hcName)=\($0.permissionMode ?? "不显示")" })")
        case "dock-detail":
            // "dock-detail off" closes it again (the window is not key in dev runs, so esc does not reach the popover)
            NotificationCenter.default.post(name: dockDetail, object: arg == "off" ? false : nil)
        case "new-session":
            if arg == "off" { model.closeNewSession("dev script") } else { model.beginNewSession() }
        case "palette":
            if arg == "off" { model.closePalette() } else { model.openPalette() }
        case "split-right":
            model.splitFocused(.horizontal)
        case "close-pane":
            model.closePane()
        case "windows-dump":
            AppLog.write("开发脚本：窗口 \(NSApp.windows.map { "「\($0.title)」\($0.identifier?.rawValue ?? "-") visible=\($0.isVisible) \(Int($0.frame.width))x\(Int($0.frame.height))" })")
        case "demo":
            model.loadDemo()
        case "exit-demo":
            model.exitDemo()
        case "demo-add-host":
            model.exitDemoToAddHost()
        case "screenshot-guide":
            model.screenCaptureGuide = .init(target: model.selection, region: nil)
        case "screenshot-interactive":
            // 和 + 菜单的「截图…」同一条路：没有录屏权限时应该先弹说明，不起 screencapture
            AppLog.write("开发脚本：录屏权限预检 \(CGPreflightScreenCaptureAccess())")
            model.screenshot(for: model.selection)
        case "shot-guide-cancel":
            model.screenCaptureGuide = nil
        case "caps-dump":
            let c = model.hostCaps
            AppLog.write("开发脚本：主机能力 os=\(c.os ?? "?") gui=\(c.gui.map { "\($0)" } ?? "?") pbcopy=\(c.pbcopy) osascript=\(c.osascript) 版本=\(c.service?.version ?? "?") 上传=\(c.service?.canUpload ?? false) exec=\(c.service?.canExec ?? false) files=\(c.filesDir ?? "?") 剪贴板不能用=\(c.clipboardBlock ?? "无") 上传不能用=\(c.uploadBlock ?? "无") 取回不能用=\(c.fetchBlock ?? "无")")
        case "problem-dump":
            if let p = model.hostProblem {
                AppLog.write("开发脚本：主机问题 \(p.kind.rawValue)｜\(p.short)｜\(p.title)｜没问题的：\(p.fine)｜你能做的：\(p.fix)｜重试有用 \(p.retryHelps)")
            } else {
                AppLog.write("开发脚本：主机问题 无（主机状态 \(model.host?.state.rawValue ?? "nil")）")
            }
        case "reconnect":
            model.backend?.retryNow()
        case "quota-demo":
            model.demoQuota = SmoothDev.quota(arg)
            AppLog.write("开发脚本：演示额度 \(arg) → \(model.quotaWindows.map { "\($0.label) \(Int($0.used * 100))% elapsed \(Int($0.elapsed * 100))% stale \($0.stale)" })")
        case "select":
            model.go(to: arg)
        case "demo-set":
            SmoothDev.setDemo(arg, model: model)
        case "islander-sheet":
            SmoothDev.islanderSheet(to: arg)
        case "menubar-snapshot":
            SmoothDev.menuBarSnapshot(to: arg)
        case "blink-dump":
            AppLog.write("开发脚本：眨眼 \(Ticker.blinkCount) 次，减弱动态效果 \(Motion.reduced)")
        case "pb-dump" where model.backend == nil:
            // 空状态（没有后端）也要能看「复制安装命令」复制了什么；只读测试剪贴板
            guard LocalClip.testName != nil else { AppLog.write("开发脚本：没有 --dev-pasteboard，不读系统剪贴板"); return true }
            let t = LocalClip.board.string(forType: .string) ?? "空"
            AppLog.write("开发脚本：\(LocalClip.label) 计数 \(LocalClip.board.changeCount) 文字 \(t.replacingOccurrences(of: "\n", with: "⏎").prefix(200))")
        default:
            return false
        }
        return true
    }
}
// l10n-ignore-end

extension Snapshot {
    /// 截标题里带这几个字的窗口（设置窗口等）；找不到就截 key window
    static func write(window title: String, to path: String) {
        // 「sheet」：弹在某个窗口上的那一页（修复、截图权限说明、设置里的添加主机）
        let w: NSWindow?
        switch title {
        case "sheet": w = NSApp.windows.last { $0.isVisible && $0.sheetParent != nil }
        case "popover": w = NSApp.windows.last { $0.isVisible && String(describing: type(of: $0)).contains("Popover") }
        default: w = NSApp.windows.first { $0.isVisible && ($0.title.contains(title) || $0.identifier?.rawValue.contains(title) == true) } ?? NSApp.keyWindow
        }
        guard let window = w, let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            AppLog.write("开发脚本：没有窗口「\(title)」")
            return
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]) {
            do { try data.write(to: URL(fileURLWithPath: path)) } catch {
                let alt = NSTemporaryDirectory() + (path as NSString).lastPathComponent
                try? data.write(to: URL(fileURLWithPath: alt))
            }
        }
        try? "\(window.windowNumber)".write(toFile: path + ".wid", atomically: true, encoding: .utf8)
        AppLog.write("开发脚本：截了窗口「\(window.title)」\(Int(window.frame.width))x\(Int(window.frame.height)) → \(path)")
    }
}

// MARK: - 沙盒副本上的第 5 步自测（`--sandbox-step5`，DESIGN.md 21 节）
//
// 只在临时编的沙盒副本上跑（包名 local.islet.prototype.sbtest）：钥匙串条目名、主机表搬家、沙盒里读不了容器外的文件、
// 沙盒里能连 SSH（只拿指纹，不发登录信息）、设置窗口、偏好读写。结果写日志后退出
// l10n-ignore-begin: dev sandbox self-test; results go to the log only
enum SandboxStep5Test {
    private static var lines: [String] = []

    private static func check(_ name: String, _ ok: Bool, _ detail: String) {
        lines.append("CHECK \(name): \(ok ? "PASS" : "FAIL") \(detail)")
    }

    static func run(host: String, fingerprint: String) {
        // 1. 沙盒在不在
        if let task = SecTaskCreateFromSelf(nil) {
            let sandbox = (SecTaskCopyValueForEntitlement(task, "com.apple.security.app-sandbox" as CFString, nil) as? Bool) == true
            check("entitlements", sandbox, "app-sandbox=\(sandbox) 包名 \(Bundle.main.bundleIdentifier ?? "?")")
        }
        // 2. 钥匙串：条目名按包名分；存、读、删一条假数据（不是私钥）
        let id = Bundle.main.bundleIdentifier ?? ""
        check("keystore-service", KeyStore.service == id + ".ssh-key", KeyStore.service)
        let fake = Data("islet6-sbtest-not-a-key".utf8)
        let st = KeyStore.save(fake, account: "islet6-sbtest")
        let back = KeyStore.load(account: "islet6-sbtest")
        KeyStore.delete(account: "islet6-sbtest")
        let gone = KeyStore.load(account: "islet6-sbtest") == nil
        check("keystore-roundtrip", st == errSecSuccess && back == fake && gone, "存 OSStatus \(st)，读回 \(back == fake)，删后读不到 \(gone)")
        // 2b. 直连令牌那一类（第 5 步后一半）：服务名也按包名分，和私钥那一类互不干扰
        check("keystore-token-service", KeyStore.serviceName(.directToken) == id + ".direct-token", KeyStore.serviceName(.directToken))
        let tok = Data("ih1_islet7-sbtest-not-a-token".utf8)
        let st2 = KeyStore.save(tok, account: "islet6-sbtest", kind: .directToken)
        let sshSide = KeyStore.load(account: "islet6-sbtest", kind: .sshKey)
        let back2 = KeyStore.load(account: "islet6-sbtest", kind: .directToken)
        KeyStore.delete(account: "islet6-sbtest", kind: .directToken)
        let gone2 = KeyStore.load(account: "islet6-sbtest", kind: .directToken) == nil
        check("keystore-token-roundtrip", st2 == errSecSuccess && back2 == tok && sshSide == nil && gone2,
              "存 OSStatus \(st2)，读回 \(back2 == tok)，私钥那一类读不到 \(sshSide == nil)，删后读不到 \(gone2)")
        // 3. 主机表：放一份第 1 步格式的老存档（假的主机），读的时候搬进表里，钥匙串账户沿用主机名
        let d = UserDefaults.standard
        for k in [HostStore.listKey, HostStore.activeKey, HostStore.legacyKey] { d.removeObject(forKey: k) }
        d.set(Data(#"{"name":"islet6 sb","kind":"ssh","ssh":{"host":"127.0.0.1","port":2,"user":"nobody"},"hcPath":"/x/hc"}"#.utf8), forKey: HostStore.legacyKey)
        let list = HostStore.all()
        let migrated = d.data(forKey: HostStore.listKey) != nil
        check("hoststore-migrate", list.count == 1 && list[0].id == "legacy-islet6 sb" && list[0].keyAccount == "islet6 sb"
              && migrated && HostStore.activeID == "legacy-islet6 sb" && d.data(forKey: HostStore.legacyKey) != nil,
              "\(list.map { "\($0.id)/\($0.keyAccount)" }) 表已写 \(migrated) 老的还在 \(d.data(forKey: HostStore.legacyKey) != nil)")
        for k in [HostStore.listKey, HostStore.activeKey, HostStore.legacyKey] { d.removeObject(forKey: k) }
        // 4. 沙盒里读容器外的文件（不经打开面板）应该被拦；表单写清「读不了」
        let home = getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
        let s = HostSetupModel(mode: .add)
        s.loadKey(URL(fileURLWithPath: home + "/work/claude-tools/islet/Package.swift"))
        check("sandbox-blocks-key-path", s.keyData == nil && ["读不了", "Can't read"].contains { (s.formError ?? "").hasPrefix($0) }, s.formError ?? "nil")
        // 5. 偏好
        NotifyPrefs.setBanner(.done, false)
        NotifyPrefs.doneMinSeconds = 120
        check("notify-prefs", !NotifyPrefs.banner(.done) && NotifyPrefs.doneMinSeconds == 120 && NotifyPrefs.banner(.needsYou), "")
        for k in ["islet.notify.done.banner", "islet.notify.doneMinSeconds"] { d.removeObject(forKey: k) }
        // 6. 网络：沙盒里连得上 SSH；第一次连拿到指纹就停（不发登录信息，用的是一把随机生成、谁都没授权过的钥匙）
        Task {
            do {
                let r = try await SSHReach.probe(SSHTarget(host: host, port: 22, user: "x"))
                check("sandbox-network", r.banner.hasPrefix("SSH-"), "\(r.banner) \(Int(r.connectMs)) ms")
            } catch { check("sandbox-network", false, "\(error)") }
            let key = try? OpenSSHKey.parse(OpenSSHKey.generateEd25519(comment: "islet6-sbtest").privateFile)
            if let key {
                let q = DispatchQueue(label: "sbtest")
                let seen = LockedBox<StepState?>(nil)
                let ch = HostChecker(queue: q) { step, st in if step == .identity { seen.set(st) } }
                // 停在确认指纹那一步，还没到登录，用户名用不到
                _ = await ch.run(HostCheckInput(name: "mini", target: SSHTarget(host: host, port: 22, user: "x"), credential: .key(key)))
                q.sync {}
                ch.close()
                if case let .needsTrust(fp, _, _)? = seen.get() {
                    check("sandbox-check-trust", fp == fingerprint, fp)
                } else { check("sandbox-check-trust", false, "\(String(describing: seen.get()))") }
            }
            await MainActor.run { settings() }
        }
    }

    /// 7. 设置窗口打得开、截得到
    private static func settings() {
        SettingsNav.shared.open(.hosts)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            let w = NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true }
            check("settings-window", w != nil, NSApp.windows.map { "「\($0.title)」\($0.identifier?.rawValue ?? "-")" }.joined(separator: " "))
            Snapshot.write(window: "Settings", to: NSTemporaryDirectory() + "islet-step5-settings.png")
            finish()
        }
    }

    private static func finish() {
        let text = lines.joined(separator: "\n") + "\nRESULT pass=\(lines.filter { $0.contains(": PASS") }.count) fail=\(lines.filter { $0.contains(": FAIL") }.count)\n"
        try? text.write(toFile: NSTemporaryDirectory() + "islet-step5-sbtest.txt", atomically: true, encoding: .utf8)
        for l in lines { AppLog.write("沙盒自测（第 5 步）：\(l)") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
    }
}
// l10n-ignore-end
