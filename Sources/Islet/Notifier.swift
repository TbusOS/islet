import AppKit
import IsletKit
import UserNotifications

/// Alerts (UI-PLAN-v5 D): a session needs you, is done or stopped; disconnected for too long; quota reached a limit.
///
/// Defaults; the 3 seconds and the 60 seconds of “Done” can be changed in Settings (`NotifyPrefs`)
/// | Event | Looking at this session | Window in front, looking at another | App in background |
/// |---|---|---|---|
/// | Needs you | silent | soft sound only if not handled within 3 seconds | banner + sound + one Dock bounce (badge is separate) |
/// | Done | silent | silent | banner without sound, only if this turn took over 60 seconds |
/// | Stopped, error | silent | silent | one banner |
/// | Disconnected over 60 seconds | capsule | dock | one banner, saying the sessions still run on the host |
/// | Quota at 80%, 95% | dock | dock | once per window, no sound |
///
/// Deduplicated by hc's status_ms: no second alert for the same status after a reconnect, and none for a status from before the app started.
/// Once answered (anywhere), the banner is withdrawn. Clicking a banner follows the common "go to a session" rules.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    enum Presence: String { case viewing, foreground, background }

    weak var model: AppModel?
    private let deduper = AlertDeduper()
    /// When the app started (milliseconds). No alerts for statuses entered before that, or launching would set off a string of them
    private let launchMs = UInt64(Date().timeIntervalSince1970 * 1000)
    private var center: UNUserNotificationCenter?
    private var authorized = false
    private var softPending: [String: DispatchWorkItem] = [:]
    private var offlineBannerSent = false
    private var offlineTimer: DispatchWorkItem?
    private var quotaSent = Set<String>()
    /// For tests: what each alert did (banner, soft sound, Dock bounce, nothing), in order
    private(set) var history: [String] = []
    /// `--dev-presence viewing|foreground|background`: sets the presence for tests
    var presenceOverride: Presence? = DevArgs.value("--dev-presence").flatMap(Presence.init(rawValue:))
    /// Set in Settings › Notifications (NotifyPrefs), read at each use
    var softDelay: Double { NotifyPrefs.softDelay }
    var doneMinSeconds: Double { NotifyPrefs.doneMinSeconds }
    var offlineBannerAfter: Double = 60

    func start() {
        guard !ReviewMode.isSnapshot, Bundle.main.bundleIdentifier != nil else { return }
        let c = UNUserNotificationCenter.current()
        c.delegate = self
        center = c
        // Dev tests use provisional: no permission prompt, notifications go quietly to Notification Center, and getDeliveredNotifications can list them
        let provisional = CommandLine.arguments.contains("--dev-notify-provisional")
        let opts: UNAuthorizationOptions = provisional ? [.provisional, .alert, .sound, .badge] : [.alert, .sound, .badge]
        c.requestAuthorization(options: opts) { [weak self] ok, err in
            DispatchQueue.main.async {
                self?.authorized = ok
                AppLog.write("通知授权：\(ok)\(provisional ? "（provisional）" : "")\(err.map { " \($0)" } ?? "")")
            }
        }
    }

    // MARK: Presence

    /// Looking at it = the app is in front, the main window is visible, and this session is in the focused pane.
    /// Unfocused panes in the split area count as "window in front, looking at another": soft sound if not handled in 3 seconds (UI-PLAN-split.md §5)
    func presence(for addr: String) -> Presence {
        let focused = model.map { $0.layout.focusedSession == addr && $0.shownSessions.contains(addr) } ?? false
        if let o = presenceOverride { return o == .viewing && !focused ? .foreground : o }
        let window = NSApp.windows.first { $0.styleMask.contains(.titled) && $0.isVisible }
        let windowSeen = window.map { $0.occlusionState.contains(.visible) && !$0.isMiniaturized } ?? false
        guard NSApp.isActive, windowSeen else { return .background }
        return focused ? .viewing : .foreground
    }

    // MARK: Session status

    /// Whether this status should alert (once per status; not if it was entered before the app started)
    func shouldAlert(address: String, phase: SessionPhase, statusMs: UInt64?) -> Bool {
        switch phase {
        case .needsApproval, .question, .done, .error, .finished: break
        default: return false
        }
        let key: SessionPhase
        switch phase {
        case .error, .finished: key = .done // the deduper knows only needs-you and done; stopped borrows done's slot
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
            // Soft sound only if it isn't handled (the status hasn't changed) within 3 seconds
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

    /// The session no longer needs you (wherever it was answered): withdraw its needs-you banner; with onlyDone, just the done one (it was seen)
    func withdraw(_ address: String, onlyDone: Bool = false) {
        let ids = onlyDone ? ["done-\(address)"] : ["blocked-\(address)"]
        if !onlyDone {
            softPending.removeValue(forKey: address)?.cancel()
        }
        center?.removeDeliveredNotifications(withIdentifiers: ids)
    }

    // MARK: Disconnect, quota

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

    /// Quota at 80% and 95%: once per window and level, no sound, only in the background (in front, the dock shows it)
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

    // MARK: Post, click

    /// For the log: what this kind of event sent under the current settings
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
        // UI-PLAN-v5 D makes needs-you time-sensitive; that needs the entitlement (developer account signing only), so for now it's a normal one
        let req = UNNotificationRequest(identifier: id, content: c, trigger: nil)
        center.add(req) { err in
            if let err { AppLog.write("通知发不出：\(err)") }
        }
    }

    /// Show it even when the app is in front ("background" includes the window being closed)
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

    /// Notification clicked: open the window, then "go to a session"
    func open(address: String?, via: String) {
        AppLog.write("\(via)：\(address ?? "（没有会话）")")
        AppDelegate.reopen?()
        NSApp.activate(ignoringOtherApps: true)
        if let address, let model, model.sessions.contains(where: { $0.id == address }) {
            model.go(to: address)
        }
    }

    /// Dev: take the first notification with a session in Notification Center and treat it as clicked (a real click can't be synthesized)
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
