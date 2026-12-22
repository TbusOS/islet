import AppKit
import IsletKit
import SwiftUI

// MARK: - Settings window (⌘,; UI-PLAN-v5 F; DESIGN.md §21)
//
// Four pages: hosts, clipboard, notifications, appearance. Uses the system's own grouped forms, no custom style.
// Not in this version: the Input and Advanced pages of plan F, sleep prevention on the hosts page, iPhone devices (§21, differences from the plan).

/// Which page the Settings window is on and which form is open (dev scripts open it from here too)
final class SettingsNav: ObservableObject {
    static let shared = SettingsNav()

    enum Tab: String, CaseIterable { case hosts, clipboard, notifications, appearance }

    @Published var tab: Tab = .hosts
    /// The selected host on the hosts page
    @Published var selected: String?
    /// The add, edit or test form opened from the hosts page
    @Published var sheet: HostSetupModel? {
        didSet { sheet?.onClose = { [weak self] in self?.sheet = nil } }
    }

    /// Set when RootView appears (SwiftUI's openSettings can only be read from a view)
    var opener: (() -> Void)?

    func open(_ tab: Tab) {
        self.tab = tab
        opener?()
        NSApp.activate(ignoringOtherApps: !CommandLine.arguments.contains("--dev-no-activate"))
    }
}

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var nav = SettingsNav.shared

    /// Width stays 720 (grows with the larger text sizes); height follows the tab so no pane scrolls by default
    /// in either language (checked with screenshots, DESIGN.md §26)
    private var size: CGSize {
        let k = ThemeStore.shared.scale
        let h: CGFloat
        switch nav.tab {
        case .hosts: h = 560
        case .clipboard: h = 450
        case .notifications: h = 640
        case .appearance: h = 540
        }
        // The host form opens as a sheet on this window: make room for it
        let sheet: CGFloat = nav.sheet == nil ? 0 : 680
        return CGSize(width: 720 * max(1, k), height: max(h, sheet) * k)
    }

    var body: some View {
        TabView(selection: $nav.tab) {
            HostsPane(model: model, nav: nav)
                .tabItem { Label(L("Hosts"), systemImage: "desktopcomputer") }
                .tag(SettingsNav.Tab.hosts)
            ClipboardPane(model: model)
                .tabItem { Label(L("Clipboard"), systemImage: "doc.on.clipboard") }
                .tag(SettingsNav.Tab.clipboard)
            NotifyPane()
                .tabItem { Label(L("Notifications"), systemImage: "bell") }
                .tag(SettingsNav.Tab.notifications)
            AppearancePane()
                .tabItem { Label { Text(L("Appearance")) } icon: { Image(nsImage: localizedSymbol("textformat.size")) } }
                .tag(SettingsNav.Tab.appearance)
        }
        // Row text 13 pt (scaled with the interface text size); rows set their own fonts for descriptions
        .font(SettingsType.title)
        .frame(width: size.width, height: size.height)
        .sheet(item: $nav.sheet) { s in
            HostSetupView(setup: s)
                .onAppear { if s.model == nil { s.model = model } }
        }
    }
}

// MARK: - Hosts

struct HostsPane: View {
    @ObservedObject var model: AppModel
    @ObservedObject var nav: SettingsNav
    @State private var confirmRemove: HostConfig?

    private var current: HostConfig? {
        model.hosts.first { $0.id == nav.selected } ?? model.hosts.first { $0.id == model.activeHostID } ?? model.hosts.first
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(selection: Binding(get: { current?.id }, set: { nav.selected = $0 })) {
                    ForEach(model.hosts) { h in
                        HStack(spacing: 8) {
                            Circle()
                                .fill(lampColor(h))
                                .frame(width: 7, height: 7)
                            Text(h.name).font(SettingsType.title).lineLimit(1)
                            Spacer()
                            Text(h.kind == .ssh ? "SSH" : "DIRECT")
                                .font(.system(size: 10 * SettingsType.k, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                        .tag(h.id)
                    }
                }
                .listStyle(.sidebar)
                HStack(spacing: 0) {
                    Button { nav.sheet = model.makeSetup(.add) } label: { Image(systemName: "plus").frame(width: 24, height: 20) }
                        .help(L("Add host"))
                        .background(DevMarker(id: "settings-host-add"))
                    Button { confirmRemove = current } label: { Image(systemName: "minus").frame(width: 24, height: 20) }
                        .help(L("Remove the selected host"))
                        .disabled(current == nil)
                    Spacer()
                }
                .buttonStyle(.borderless)
                .padding(6)
            }
            .frame(width: 200 * max(1, SettingsType.k))
            Divider()
            Group {
                if let h = current {
                    detail(h)
                } else {
                    VStack(spacing: 10) {
                        Text(L("No hosts yet")).font(.headline)
                        Text(L("Click + at the bottom left to add the Mac that runs Claude Code.")).foregroundStyle(.secondary)
                        Button(L("Add Host…")) { nav.sheet = model.makeSetup(.add) }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .alert(item: $confirmRemove) { h in
            Alert(
                title: Text(L("Remove “%@”?", h.name)),
                message: Text(h.kind == .tailscale
                    ? L("Removes this host's settings and the token in Keychain, and asks that Mac to revoke this computer's token. Sessions on that Mac keep running.\n\nIf that Mac can't be reached, run islet-hostd revoke %@ on it later to remove it.", h.deviceID ?? L("device-ID"))
                    : (h.keySource == .islet
                        ? L("Removes this host's settings and the private key in Keychain. Sessions on that Mac keep running.\n\nThe public key islet installed on that Mac isn't removed automatically: to stop this Mac from signing in, delete the line ending in islet@ from ~/.ssh/authorized_keys on that Mac.")
                        : L("Removes this host's settings and the private key in Keychain. Sessions on that Mac keep running."))),
                primaryButton: .destructive(Text(L("Remove"))) {
                    model.removeHost(h.id)
                    nav.selected = nil
                },
                secondaryButton: .cancel(Text(L("Cancel"))))
        }
    }

    private func lampColor(_ h: HostConfig) -> Color {
        guard h.id == model.activeHostID, model.mode == .real else { return Color.secondary.opacity(0.35) }
        if model.hostProblem != nil { return .red }
        switch model.host?.state {
        case .online?: return .green
        case .connecting?: return .yellow
        default: return .orange
        }
    }

    private func detail(_ h: HostConfig) -> some View {
        let active = h.id == model.activeHostID && model.mode == .real
        return Form {
            Section {
                LabeledContent(L("Name"), value: h.name)
                LabeledContent(L("Method")) {
                    // Picking the other method opens its edit form; nothing changes until the check has passed and Save is clicked
                    Picker("", selection: Binding(get: { h.kind }, set: { k in
                        guard k != h.kind else { return }
                        AppLog.write("设置：\(h.name) 的方式改成 \(k == .tailscale ? "Tailscale 直连" : "SSH")，打开表单")
                        nav.sheet = model.makeSetup(.edit(h.id), existing: h, kind: k)
                    })) {
                        Text("SSH").tag(HostConfig.Kind.ssh)
                        Text(L("Tailscale Direct")).tag(HostConfig.Kind.tailscale)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .background(DevMarker(id: "settings-method"))
                }
                if h.kind == .tailscale {
                    LabeledContent(L("Address"), value: L("%@  port %@", h.directTarget.host, h.directTarget.port))
                    LabeledContent(L("Token"), value: L("Long-lived token, in Keychain"))
                    LabeledContent(L("Device ID")) {
                        Text(h.deviceID ?? "?").font(.system(size: 11 * SettingsType.k, design: .monospaced)).textSelection(.enabled)
                    }
                    if active, let v = model.hostCaps.hostdVersion {
                        LabeledContent("islet-hostd", value: v)
                    }
                } else {
                    LabeledContent(L("Address"), value: L("%@  port %@", h.ssh.host, h.ssh.port))
                    LabeledContent(L("User"), value: h.ssh.user)
                    LabeledContent(L("Private key"), value: h.keySource == .islet ? L("islet's own key, in Keychain") : L("The private key file you chose, in Keychain"))
                    LabeledContent(L("Jump host"), value: h.jump.map { "\($0.ssh.user)@\($0.ssh.host)\($0.ssh.port == 22 ? "" : ":\($0.ssh.port)")" } ?? L("None"))
                    LabeledContent(L("Fingerprint")) {
                        Text(h.fingerprint ?? L("Not connected yet")).font(.system(size: 11 * SettingsType.k, design: .monospaced)).textSelection(.enabled)
                    }
                }
            } header: {
                HStack {
                    Text(h.name)
                    Spacer()
                    Text(statusLine(h, active: active))
                        .font(.system(size: 11 * SettingsType.k, design: .monospaced))
                        .foregroundStyle(active && model.hostProblem != nil ? .red : .secondary)
                }
            }
            Section(L("On That Mac")) {
                LabeledContent(L("Service")) {
                    Text(serviceLine(h, active: active)).multilineTextAlignment(.trailing)
                }
                LabeledContent("Claude", value: h.claudePath ?? L("Checked by “Test Connection” once connected"))
                if active, model.hostCaps.checked {
                    LabeledContent(L("Clipboard")) {
                        Text(model.hostCaps.clipboardBlock ?? L("Push and pull work (macOS, someone signed in to the desktop)"))
                            .multilineTextAlignment(.trailing)
                            .foregroundStyle(model.hostCaps.clipboardBlock == nil ? Color.primary : Color.orange)
                    }
                }
                if active, let p = model.hostProblem {
                    LabeledContent(L("Problem")) {
                        VStack(alignment: .trailing, spacing: SettingsType.lineGap) {
                            Text(p.title).foregroundStyle(.red)
                            Text(p.fix).font(SettingsType.note).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                            if let cmd = DirectHelp.command(for: p, kind: h.kind) { HelpCommandBox(command: cmd) }
                        }
                    }
                }
            }
            Section {
                HStack {
                    Button(L("Test Connection")) { nav.sheet = model.makeSetup(.fix(h.id), existing: h) }
                        .background(DevMarker(id: "settings-host-test"))
                    Button(L("Edit…")) { nav.sheet = model.makeSetup(.edit(h.id), existing: h) }
                        .background(DevMarker(id: "settings-host-edit"))
                    Spacer()
                    if !active {
                        Button(L("Switch to This Host")) { model.switchHost(h.id) }
                            .background(DevMarker(id: "settings-host-switch"))
                    } else if model.host?.state != .online {
                        Button(L("Reconnect Now")) { model.backend?.retryNow() }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func statusLine(_ h: HostConfig, active: Bool) -> String {
        guard active else { return L("Not connected") }
        if let p = model.hostProblem { return p.short }
        switch model.host?.state {
        case .online?: return "ONLINE \(model.host?.latencyMs ?? 0) MS"
        case .connecting?: return "CONNECTING"
        default: return "OFFLINE"
        }
    }

    private func serviceLine(_ h: HostConfig, active: Bool) -> String {
        guard active, let s = model.hostCaps.service else {
            return L("herdr-core (%@) · version shows once connected", h.hcPath.isEmpty ? L("found by islet-hostd") : h.hcPath)
        }
        let missing = s.missingWanted
        return "herdr-core \(s.version)" + (missing.isEmpty ? L(" · file transfer and clipboard both work") : L(" · missing %@: run hc update on that Mac", missing.joined(separator: L(", "))))
    }
}

// MARK: - Clipboard

struct ClipboardPane: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let block = model.mode == .real ? model.hostCaps.clipboardBlock : nil
        Form {
            Section {
                SettingsRow(title: L("Sync clipboard between both Macs automatically"),
                            note: L("What you copy on this Mac is pushed to the host, and what you copy on the host is pulled back here.")) {
                    Toggle("", isOn: Binding(get: { model.clipAutoSync }, set: { model.setClipAutoSync($0) }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .disabled(block != nil)
                        .background(DevMarker(id: "settings-clip-auto"))
                }
                // The label of a disabled switch in a Form doesn't dim by itself: dim it by hand when unavailable, so it doesn't look usable
                .opacity(block == nil ? 1 : 0.5)
                if let block {
                    Label(block, systemImage: "exclamationmark.triangle")
                        .font(SettingsType.note)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 2)
                }
            } footer: {
                Text(L("Off by default. Content a password manager marks as concealed or transient isn't synced (the nspasteboard.org markers and 1Password's). Each item can be up to %@. Push and pull need the host to be a Mac with someone signed in to the desktop.", TransferLimits.size(TransferLimits.maxBytes)))
                    .font(SettingsType.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section(L("Or Do It by Hand Any Time")) {
                shortcut(L("Push this Mac's clipboard to the host"), "⌘⇧C", available: block == nil)
                shortcut(L("Pull the clipboard from the host"), "⌘⇧V", available: block == nil)
                shortcut(L("Copy the selected session's last reply"), "⌥⌘C", available: true)
                shortcut(L("Fetch a file"), L("Type a host path in ⌘K"), available: true)
            }
        }
        .formStyle(.grouped)
    }

    /// One shortcut row: what it does on the left, the keys on the right
    private func shortcut(_ what: String, _ keys: String, available: Bool) -> some View {
        SettingsRow(title: what, note: available ? nil : L("Not available on this host now")) {
            // Plain system font like System Settings' keyboard shortcuts; the last row is a sentence
            Text(keys)
                .font(SettingsType.title)
                .foregroundStyle(.secondary)
        }
        .opacity(available ? 1 : 0.6)
    }
}

// MARK: - Notifications

/// Notification preferences (table in UI-PLAN-v5 D, Notifications page in F). Kept in UserDefaults; Notifier reads them before each one it sends
enum NotifyPrefs {
    enum Event: String, CaseIterable, Identifiable {
        case needsYou, done, stopped, offline, quota
        var id: String { rawValue }
        var title: String {
            switch self {
            case .needsYou: return L("Needs you (approvals, questions)")
            case .done: return L("Turn finished")
            case .stopped: return L("Stopped or failed")
            case .offline: return L("Disconnected from the host for over 1 minute")
            case .quota: return L("Usage reaches 80% and 95%")
            }
        }
        var note: String {
            switch self {
            case .needsYou: return L("Sent when the app is in the background; a soft sound only when the window is in front and you're looking at another session")
            case .done: return L("Sent when the app is in the background and the turn took longer than the seconds set below")
            case .stopped: return L("Sent once when the app is in the background")
            case .offline: return L("Sent once when the app is in the background, noting that sessions are still running on the host")
            case .quota: return L("Once per window per level")
            }
        }
        /// Default from the table in plan D: only "needs you" has a sound
        var defaultSound: Bool { self == .needsYou }
    }

    private static let d = UserDefaults.standard

    static func banner(_ e: Event) -> Bool { d.object(forKey: "islet.notify.\(e.rawValue).banner") as? Bool ?? true }
    static func sound(_ e: Event) -> Bool { d.object(forKey: "islet.notify.\(e.rawValue).sound") as? Bool ?? e.defaultSound }
    static func setBanner(_ e: Event, _ v: Bool) { d.set(v, forKey: "islet.notify.\(e.rawValue).banner") }
    static func setSound(_ e: Event, _ v: Bool) { d.set(v, forKey: "islet.notify.\(e.rawValue).sound") }

    /// Notify only if the finished turn took longer than this many seconds (default 60)
    static var doneMinSeconds: Double {
        get { (d.object(forKey: "islet.notify.doneMinSeconds") as? Double) ?? 60 }
        set { d.set(newValue, forKey: "islet.notify.doneMinSeconds") }
    }

    /// With another session in front of you: seconds a session may need you without a reaction before the soft sound (default 3)
    static var softDelay: Double {
        get { (d.object(forKey: "islet.notify.softDelay") as? Double) ?? 3 }
        set { d.set(newValue, forKey: "islet.notify.softDelay") }
    }

    /// Dock badge (counts only the sessions that need you)
    static var badge: Bool {
        get { d.object(forKey: "islet.notify.badge") as? Bool ?? true }
        set { d.set(newValue, forKey: "islet.notify.badge") }
    }
}

struct NotifyPane: View {
    /// Only to refresh the view; the values are in NotifyPrefs (UserDefaults)
    @State private var tick = 0

    /// Width of the Banner and Sound columns: header labels and switches are centred in the same width, so they line up
    private var column: CGFloat { 64 * SettingsType.k }

    var body: some View {
        let _ = tick
        Form {
            Section {
                // Column headers as the first row: same geometry as the rows below (text, 16 gap, two columns)
                HStack(spacing: 16) {
                    Text(L("Event")).frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 0) {
                        Text(L("Banner")).frame(width: column)
                        Text(L("Sound")).frame(width: column)
                    }
                }
                .font(SettingsType.caption)
                .foregroundStyle(.secondary)
                ForEach(NotifyPrefs.Event.allCases) { e in
                    SettingsRow(title: e.title, note: e.note) {
                        HStack(spacing: 0) {
                            Toggle("", isOn: Binding(get: { NotifyPrefs.banner(e) }, set: { NotifyPrefs.setBanner(e, $0); tick += 1 }))
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .frame(width: column)
                            Toggle("", isOn: Binding(get: { NotifyPrefs.sound(e) }, set: { NotifyPrefs.setSound(e, $0); tick += 1 }))
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .frame(width: column)
                        }
                    }
                }
            } footer: {
                Text(L("No notifications for the session you're looking at. If islet is turned off under Notifications in System Settings, nothing shows even if it's on here."))
                    .font(SettingsType.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                SettingsRow(title: L("Notify only when a turn took over %@ seconds", Int(NotifyPrefs.doneMinSeconds))) {
                    Stepper("", value: Binding(get: { NotifyPrefs.doneMinSeconds }, set: { NotifyPrefs.doneMinSeconds = $0; tick += 1 }),
                            in: 0 ... 600, step: 10)
                        .labelsHidden()
                }
                SettingsRow(title: L("When you're looking at another session, sound softly only after it has waited %@ seconds", Int(NotifyPrefs.softDelay))) {
                    Stepper("", value: Binding(get: { NotifyPrefs.softDelay }, set: { NotifyPrefs.softDelay = $0; tick += 1 }),
                            in: 1 ... 30, step: 1)
                        .labelsHidden()
                }
                SettingsRow(title: L("Show the number of sessions that need you on the Dock icon")) {
                    Toggle("", isOn: Binding(get: { NotifyPrefs.badge }, set: {
                        NotifyPrefs.badge = $0
                        tick += 1
                        if !$0 { NSApp.dockTile.badgeLabel = nil }
                    }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Appearance

enum AppearancePrefs {
    static let fontKey = "islet.terminalFontSize"
    static let range: ClosedRange<Double> = 11 ... 18
    /// Terminal font size: read once at launch (libghostty's configuration is fixed at launch)
    static var terminalFontSize: Double {
        let v = UserDefaults.standard.double(forKey: fontKey)
        return range.contains(v) ? v : 13
    }
}

struct AppearancePane: View {
    @AppStorage(AppearancePrefs.fontKey) private var size = 13.0
    private let atLaunch = TerminalPalette.fontSize

    private var store: ThemeStore { ThemeStore.shared }

    var body: some View {
        Form {
            // 1. Style
            Section(L("Style")) {
                SettingsRow(title: L("Interface style"),
                            note: store.native
                                ? L("Looks like a built-in Mac app: system colours and materials, SF fonts, follows light and dark.")
                                : L("islet's own look: dark glass window, black islands, ivory text.")) {
                    Picker("", selection: Binding(get: { store.style }, set: { store.set(style: $0) })) {
                        Text(verbatim: "islet").tag(UIStyle.islet)
                        Text(L("macOS Native")).tag(UIStyle.native)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                    .background(DevMarker(id: "style-picker"))
                }
                if store.native {
                    SettingsRow(title: L("Appearance")) {
                        Picker("", selection: Binding(get: { store.appearance }, set: { store.set(appearance: $0) })) {
                            Text(L("Follow System")).tag(StyleAppearance.system)
                            Text(L("Light")).tag(StyleAppearance.light)
                            Text(L("Dark")).tag(StyleAppearance.dark)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .fixedSize()
                        .background(DevMarker(id: "appearance-picker"))
                    }
                }
            }
            // 2. Text
            Section {
                SettingsRow(title: L("Interface text size"), note: L("Session list, terminal title bar, input box and Settings.")) {
                    Picker("", selection: Binding(get: { store.textSize }, set: { store.set(textSize: $0) })) {
                        Text(L("Small")).tag(TextSize.small)
                        Text(L("Standard")).tag(TextSize.standard)
                        Text(L("Large")).tag(TextSize.large)
                        Text(L("Extra Large")).tag(TextSize.extraLarge)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                    .background(DevMarker(id: "text-size-picker"))
                }
                SettingsRow(title: L("Terminal font size %@ pt", Int(size)),
                            note: L("Each split pane needs at least 60 columns × 12 rows: the larger the font, the fewer panes fit in the same window.")) {
                    Stepper("", value: $size, in: AppearancePrefs.range, step: 1)
                        .labelsHidden()
                }
                if Int(size) != Int(atLaunch) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(L("Takes effect next time you open islet (currently %@ pt).", Int(atLaunch)))
                            .font(SettingsType.note)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button(L("Reopen islet")) { LanguagePrefs.relaunch() }
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text(L("Text"))
            }
            // 3. Language
            LanguageSection()
        }
        .formStyle(.grouped)
    }
}

/// SF Symbols with per-language variants (textformat.size draws `大小` for Chinese) follow the language the app was
/// launched in; the Settings tabs are drawn by AppKit, so pick the variant for the current UI language explicitly
func localizedSymbol(_ name: String) -> NSImage {
    let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? NSImage()
    return image.withLocale(Localization.shared.locale)
}
