import AppKit
import IsletKit
import IsletWire
import SwiftUI

// UI language setting (DESIGN.md §23): Follow System / English / 简体中文.
//
// What switches at once: everything islet draws itself (windows, cards, the dock, Settings, alerts, notifications,
// menus built with CommandMenu), because every string goes through L(), which SwiftUI observes.
// What needs a relaunch: what AppKit builds from the app's launch language, such as the standard menu items
// (About, Hide, Quit, Edit, Window) and system panels. Settings shows a note with a "Reopen islet" button for that.

enum LanguagePrefs {
    static let key = "islet.language"
    /// Per-app language list read by AppKit at launch (the same key System Settings writes for a per-app language)
    static let appleLanguages = "AppleLanguages"

    /// The language this process started with: AppKit-drawn parts stay in it until relaunch
    private(set) static var launchCode = "en"

    static var choice: UILanguage {
        UILanguage(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .system
    }

    /// At launch: wait for the instance being replaced (relaunch), then apply the saved choice
    static func applyAtLaunch() {
        if let p = DevArgs.value("--relaunch-after").flatMap({ pid_t($0) }) { waitForExit(p) }
        let c = choice
        if c != .system, UserDefaults.standard.stringArray(forKey: appleLanguages) != [c.rawValue] {
            UserDefaults.standard.set([c.rawValue], forKey: appleLanguages)
        }
        Localization.shared.set(c)
        launchCode = Localization.shared.code
    }

    static func set(_ c: UILanguage) {
        let d = UserDefaults.standard
        if c == .system {
            d.removeObject(forKey: key)
            // Back to the system order: drop the per-app override so AppKit follows the system next launch
            d.removeObject(forKey: appleLanguages)
        } else {
            d.set(c.rawValue, forKey: key)
            d.set([c.rawValue], forKey: appleLanguages)
        }
        Localization.shared.set(c)
        AppLog.write("界面语言：选了 \(c.rawValue)，现在用 \(Localization.shared.code)，启动时是 \(launchCode)")
    }

    /// AppKit-drawn parts are still in another language
    static var needsRelaunch: Bool { Localization.shared.code != launchCode }

    /// Start a new instance that waits for this one to exit, then quit this one.
    /// The wait keeps two instances from holding host connections at the same time
    static func relaunch() {
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.createsNewApplicationInstance = true
        var args = Array(CommandLine.arguments.dropFirst())
        if let i = args.firstIndex(of: "--relaunch-after"), i + 1 < args.count { args.removeSubrange(i ... i + 1) }
        cfg.arguments = args + ["--relaunch-after", String(getpid())]
        AppLog.write("界面语言：重新打开（\(Bundle.main.bundlePath)）")
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: cfg) { _, error in
            DispatchQueue.main.async {
                if let error {
                    AppLog.write("界面语言：重新打开失败 \(error)")
                    return
                }
                NSApp.terminate(nil)
            }
        }
    }

    /// Up to 10 s. kill(pid, 0) fails with ESRCH once the process is gone (EPERM means it still exists)
    private static func waitForExit(_ pid: pid_t) {
        let until = Date().addingTimeInterval(10)
        while Date() < until {
            if kill(pid, 0) != 0 && errno == ESRCH { return }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }
}

/// The language section at the top of the Appearance pane
struct LanguageSection: View {
    @State private var choice = LanguagePrefs.choice

    var body: some View {
        Section(L("Language")) {
            Picker(L("Language"), selection: Binding(get: { choice }, set: { choice = $0; LanguagePrefs.set($0) })) {
                Text(L("Follow System")).tag(UILanguage.system)
                // Language names are written in their own language
                Text(verbatim: "English").tag(UILanguage.english)
                Text(verbatim: "简体中文").tag(UILanguage.simplifiedChinese)  // l10n-ignore: a language name written in that language
            }
            .background(DevMarker(id: "language-picker"))
            Text(L("Follow System shows Chinese when macOS is set to Chinese, English otherwise."))
                .font(.caption).foregroundStyle(.secondary)
            if LanguagePrefs.needsRelaunch {
                HStack(alignment: .firstTextBaseline) {
                    Text(L("The standard menu items (About, Hide, Quit, Edit, Window) and system panels switch after islet reopens."))
                        .font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button(L("Reopen islet")) { LanguagePrefs.relaunch() }
                        .background(DevMarker(id: "language-relaunch"))
                }
            }
        }
    }
}

/// Dev: `--l10n-selftest` logs where the translation bundles were found and one sample per language for each table,
/// then quits. Works in the sandboxed copy too (that is the point: it proves the bundles made it into the .app)
enum L10nSelfTest {
    static func run() {
        var lines: [String] = []
        for name in [appTable, "Islet_IsletKit"] {
            let b = Localization.resourceBundle(name)
            lines.append("\(name): \(b?.bundlePath ?? "missing") localizations \(b?.localizations.sorted() ?? [])")
        }
        lines.append("main bundle localizations \(Bundle.main.localizations.sorted()) preferred \(Bundle.main.preferredLocalizations)")
        let saved = Localization.shared.choice
        for c in [UILanguage.english, .simplifiedChinese] {
            Localization.shared.set(c)
            let wire: String
            if case let .rejected(why) = ListenPolicy.check(host: "0.0.0.0", port: 1, interfaces: []) { wire = String(why.prefix(24)) } else { wire = "?" }
            lines.append("\(c.rawValue): App [\(L("New Session"))] [\(L("Reconnect Now"))] IsletKit [\(CheckStep.reach.title)] IsletWire [\(wire)]")
        }
        Localization.shared.set(saved)
        for l in lines { AppLog.write("l10n selftest " + l) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
    }
}
