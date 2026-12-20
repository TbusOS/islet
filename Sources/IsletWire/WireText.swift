import Foundation

// MARK: - Two languages for islet-hostd (DESIGN.md §23)
//
// islet-hostd is a single executable copied to ~/.local/bin on the host; it can't carry a translation bundle
// (a SwiftPM .bundle has to sit next to it). So its user-facing text, and IsletWire's, is written in both
// languages side by side: HL("English", "中文").
// Language: the ISLET_LANG environment variable (en / zh-Hans) wins; otherwise this machine's system language
// (the same rule the App uses for "Follow System"). Inside the App, IsletKit's Localization.set overrides it.

public enum WireText {
    /// true = Simplified Chinese
    public static var chinese: Bool = detect()

    static func detect() -> Bool {
        let env = ProcessInfo.processInfo.environment["ISLET_LANG"]?.lowercased() ?? ""
        if env.hasPrefix("zh") { return true }
        if env.hasPrefix("en") { return false }
        let prefs = UserDefaults.standard.stringArray(forKey: "AppleLanguages") ?? Locale.preferredLanguages
        return Bundle.preferredLocalizations(from: ["en", "zh-Hans"], forPreferences: prefs).first == "zh-Hans"
    }
}

/// A user-facing sentence written in English and Simplified Chinese (scripts/check_l10n.py checks: no Chinese in the first, both must be literals)
@inline(__always)
public func HL(_ en: String, _ zh: String) -> String {
    WireText.chinese ? zh : en
}
