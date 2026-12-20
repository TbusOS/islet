import AppKit
import IsletKit
import UserNotifications

/// 提醒（UI-PLAN-v5 D）：会话转为等你、做完、停了，断线太久，额度到线。
///
/// | 事件 | 正看着这个会话 | 窗口在前台、看别的 | App 在后台 |
/// |---|---|---|---|
/// | 等你 | 不响 | 3 秒内没处理才轻响一声 | 横幅 + 声音 + Dock 图标跳一次（角标另算） |
/// | 做完 | 不响 | 不响 | 这一轮超过 60 秒才发横幅，无声 |
/// | 停了、出错 | 不响 | 不响 | 横幅一次 |
/// | 断线超过 60 秒 | 胶囊 | 坞 | 横幅一次，写明会话还在主机上跑 |
/// | 额度到 80%、95% | 坞 | 坞 | 每个窗口各一次，无声 |
///
/// 去重按 hc 的 status_ms：重连后同一次状态不再提醒；App 启动前就已经是这个状态的也不提醒。
/// 回答了（在哪答的都算）就撤掉那条横幅。点横幅走「去某个会话」的统一规则。
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    enum Presence: String { case viewing, foreground, background }

    weak var model: AppModel?
    private let deduper = AlertDeduper()
    /// App 启动的时刻（毫秒）。启动前就进入的状态不提醒，免得一打开就响一串
    private let launchMs = UInt64(Date().timeIntervalSince1970 * 1000)
    private var center: UNUserNotificationCenter?
    private var authorized = false
    private var softPending: [String: DispatchWorkItem] = [:]
    private var offlineBannerSent = false
    private var offlineTimer: DispatchWorkItem?
    private var quotaSent = Set<String>()
    /// 测试用：每种提醒做了什么（横幅、轻响、跳 Dock、什么都不做），按发生顺序
    private(set) var history: [String] = []
    /// `--dev-presence viewing|foreground|background`：测试时指定在场状态
    var presenceOverride: Presence? = DevArgs.value("--dev-presence").flatMap(Presence.init(rawValue:))
    /// 设置 › 通知里改（NotifyPrefs），每次用时读
    var softDelay: Double { NotifyPrefs.softDelay }
    var doneMinSeconds: Double { NotifyPrefs.doneMinSeconds }
    var offlineBannerAfter: Double = 60

    func start() {
        guard !ReviewMode.isSnapshot, Bundle.main.bundleIdentifier != nil else { return }
        let c = UNUserNotificationCenter.current()
        c.delegate = self
        center = c
        // 开发版测试用 provisional：不弹授权框，通知安静地进通知中心，能用 getDeliveredNotifications 查
        let provisional = CommandLine.arguments.contains("--dev-notify-provisional")
        let opts: UNAuthorizationOptions = provisional ? [.provisional, .alert, .sound, .badge] : [.alert, .sound, .badge]
        c.requestAuthorization(options: opts) { [weak self] ok, err in
            DispatchQueue.main.async {
                self?.authorized = ok
                AppLog.write("通知授权：\(ok)\(provisional ? "（provisional）" : "")\(err.map { " \($0)" } ?? "")")
            }
        }
    }

    // MARK: 在场状态

    /// 正看着 = App 在前台、主窗口看得见、这个会话在焦点格里。
    /// 分屏区里不是焦点的格算「窗口在前台、看别的」：等你时 3 秒没处理轻响一声（UI-PLAN-split.md 第 5 节）
    func presence(for addr: String) -> Presence {
        let focused = model.map { $0.layout.focusedSession == addr && $0.shownSessions.contains(addr) } ?? false
        if let o = presenceOverride { return o == .viewing && !focused ? .foreground : o }
        let window = NSApp.windows.first { $0.styleMask.contains(.titled) && $0.isVisible }
        let windowSeen = window.map { $0.occlusionState.contains(.visible) && !$0.isMiniaturized } ?? false
        guard NSApp.isActive, windowSeen else { return .background }
        return focused ? .viewing : .foreground
    }

    // MARK: 会话状态

    /// 这次状态该不该提醒（同一次状态只提醒一次；App 启动前就进入的不提醒）
    func shouldAlert(address: String, phase: SessionPhase, statusMs: UInt64?) -> Bool {
        switch phase {
        case .needsApproval, .question, .done, .error, .finished: break
        default: return false
        }
        let key: SessionPhase
        switch phase {
        case .error, .finished: key = .done // 去重器只认等你和做完，停了借做完的槽位
        default: key = phase
        }
        guard deduper.shouldAlert(address: address, phase: key, statusMs: statusMs ?? 0) else { return false }
        if let ms = statusMs, ms < launchMs {
            record("\(address) \(phase.tag) 启动前就是这个状态，不提醒")
            return false
        }
        return true
    }

    func alert(address: String, name: String, phase: SessionPhase, statusMs: UInt64?, turnSeconds: Double?, detail: String) {
        let where_ = presence(for: address)
        switch (phase, where_) {
        case (.needsApproval, .viewing), (.question, .viewing):
            record("\(address) 等你：正看着，不响")
        case (.needsApproval, .foreground) where !NotifyPrefs.sound(.needsYou), (.question, .foreground) where !NotifyPrefs.sound(.needsYou):
            record("\(address) 等你：前台看别的，设置里关了声音，不响")
        case (.needsApproval, .foreground), (.question, .foreground):
            // 3 秒内没处理（状态没变）才轻响一声
            let w = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.softPending[address] = nil
                guard self.model?.sessions.first(where: { $0.id == address })?.status == .needsYou else {
                    self.record("\(address) 等你：3 秒内处理了，不响")
                    return
                }
                NSSound(named: "Tink")?.play()
                self.record("\(address) 等你：前台看别的，轻响一声")
            }
            softPending[address]?.cancel()
            softPending[address] = w
            DispatchQueue.main.asyncAfter(deadline: .now() + softDelay, execute: w)
        case (.needsApproval, .background), (.question, .background):
            post(id: "blocked-\(address)", event: .needsYou, address: address, title: L("%@ needs you", name), body: detail)
            NSApp.requestUserAttention(.informationalRequest)
            record("\(address) 等你：后台，\(prefsLine(.needsYou)) + Dock 跳一次")
        case (.done, .background):
            if let s = turnSeconds, s >= doneMinSeconds {
                post(id: "done-\(address)", event: .done, address: address, title: L("%@ is done", name), body: L("This turn took %@ min", String(format: "%.0f", s / 60)))
                record("\(address) 做完：后台，这一轮 \(Int(s.rounded())) 秒，\(prefsLine(.done))")
            } else {
                record("\(address) 做完：后台，这一轮 \(turnSeconds.map { "\(Int($0.rounded())) 秒" } ?? "长度不知道") 不到 \(Int(doneMinSeconds)) 秒，不发")
            }
        case (.done, _):
            record("\(address) 做完：\(where_.rawValue)，不响")
        case (.error, .background), (.finished, .background):
            post(id: "stopped-\(address)", event: .stopped, address: address, title: L("%@ stopped", name), body: detail)
            record("\(address) 停了：后台，\(prefsLine(.stopped))")
        default:
            record("\(address) \(phase.tag)：\(where_.rawValue)，不响")
        }
    }

    /// 会话不再等你（在哪答的都算）：撤掉它的「等你」横幅；onlyDone 时只撤「做完」（看过了）
    func withdraw(_ address: String, onlyDone: Bool = false) {
        let ids = onlyDone ? ["done-\(address)"] : ["blocked-\(address)"]
        if !onlyDone {
            softPending.removeValue(forKey: address)?.cancel()
        }
        center?.removeDeliveredNotifications(withIdentifiers: ids)
    }

    // MARK: 断线、额度

    func hostState(_ s: HostState, since: Date?, hostName: String) {
        if s == .online {
            offlineTimer?.cancel()
            offlineTimer = nil
            if offlineBannerSent { center?.removeDeliveredNotifications(withIdentifiers: ["offline"]) }
            offlineBannerSent = false
            return
        }
        guard offlineTimer == nil, !offlineBannerSent, since != nil else { return }
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.model?.host?.state != .online else { return }
            self.offlineTimer = nil
            guard self.presence(for: "") == .background else {
                self.record("断线超过 \(Int(self.offlineBannerAfter)) 秒：在前台，看胶囊和坞")
                return
            }
            self.offlineBannerSent = true
            self.post(id: "offline", event: .offline, address: nil, title: L("Disconnected from %@", hostName),
                      body: L("It's been over a minute. Sessions keep running on the host and reattach when the connection is back"))
            self.record("断线超过 \(Int(self.offlineBannerAfter)) 秒：后台，\(self.prefsLine(.offline))")
        }
        offlineTimer = w
        DispatchQueue.main.asyncAfter(deadline: .now() + offlineBannerAfter, execute: w)
    }

    /// 额度到 80%、95%：每个窗口每档一次，无声，只在后台发（前台看坞）
    func quota(_ q: QuotaReading) {
        for w in q.windows where w.isSession || w.isAllModelsWeek {
            for line in [95.0, 80.0] where w.usedPercent >= line {
                let key = "\(w.title)@\(w.resetsAt.map { Int($0.timeIntervalSince1970) } ?? 0)@\(Int(line))"
                guard !quotaSent.contains(key) else { break }
                quotaSent.insert(key)
                if presence(for: "") == .background {
                    post(id: "quota-\(key)", event: .quota, address: nil, title: L("Usage at %@%%", Int(w.usedPercent)),
                         body: w.resetsText.map { L("%@, resets %@", w.isSession ? L("5-hour window") : L("Weekly window"), $0) }
                            ?? (w.isSession ? L("5-hour window") : L("Weekly window")))
                    record("额度 \(w.title) 到 \(Int(line))%：后台，\(prefsLine(.quota))")
                } else {
                    record("额度 \(w.title) 到 \(Int(line))%：前台，看坞")
                }
                break
            }
        }
    }

    // MARK: 发、点

    /// 日志里写这类事件按设置发了什么
    // l10n-ignore-begin: log only
    private func prefsLine(_ e: NotifyPrefs.Event) -> String {
        switch (NotifyPrefs.banner(e), NotifyPrefs.sound(e)) {
        case (true, true): return "横幅 + 声音"
        case (true, false): return "横幅无声"
        case (false, _): return "设置里关了横幅，不发"
        }
    }
    // l10n-ignore-end

    private func post(id: String, event: NotifyPrefs.Event, address: String?, title: String, body: String) {
        guard let center, NotifyPrefs.banner(event) else { return }
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        if NotifyPrefs.sound(event) { c.sound = .default }
        if let address { c.userInfo = ["address": address] }
        // UI-PLAN-v5 D 说「等你」算时效性通知；那要 time-sensitive 权限（开发者账号签名才有），这一步按普通的发
        let req = UNNotificationRequest(identifier: id, content: c, trigger: nil)
        center.add(req) { err in
            if let err { AppLog.write("通知发不出：\(err)") }
        }
    }

    /// App 在前台时也显示（「后台」包括窗口关着）
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let addr = response.notification.request.content.userInfo["address"] as? String
        DispatchQueue.main.async { self.open(address: addr, via: "点通知") }
        completionHandler()
    }

    /// 点通知：打开窗口、走「去某个会话」
    func open(address: String?, via: String) {
        AppLog.write("\(via)：\(address ?? "（没有会话）")")
        AppDelegate.reopen?()
        NSApp.activate(ignoringOtherApps: true)
        if let address, let model, model.sessions.contains(where: { $0.id == address }) {
            model.go(to: address)
        }
    }

    /// 开发用：取通知中心里第一条带会话的通知，当成被点了（合成不了真点击）
    func devClickFirst() {
        center?.getDeliveredNotifications { list in
            let n = list.first { $0.request.content.userInfo["address"] != nil }
            let addr = n?.request.content.userInfo["address"] as? String
            DispatchQueue.main.async { self.open(address: addr, via: "开发脚本：当成点了通知 \(n?.request.identifier ?? "无")") }
        }
    }

    private var deliveredCache: [String] = []

    private func record(_ s: String) {
        history.append(s)
        AppLog.write("提醒决定：\(s)")
    }

    func debugLine() -> String {
        center?.getDeliveredNotifications { [weak self] list in
            let ids = list.map { "\($0.request.identifier)「\($0.request.content.title)」" }.sorted()  // l10n-ignore: dev status line; log only
            DispatchQueue.main.async { self?.deliveredCache = ids }
        }
        return "notify authorized=\(authorized) delivered=\(deliveredCache) history=\(history)"
    }
}
