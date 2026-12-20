import Foundation
import IsletWire
import Observation

// MARK: - UI language (DESIGN.md §23)
//
// Translations live in each target's Resources/<lang>.lproj/Localizable.strings (en and zh-Hans; the key is the English text).
// SwiftPM builds them into <package>_<target>.bundle: in Contents/Resources inside the App, next to the executable for CLI tools.
// IsletKit's strings travel with IsletKit (an iPhone version can reuse them as is); the App's strings travel with the App.
//
// Why not Bundle.module: it crashes (fatalError) when the bundle is missing; here a missing bundle falls back to English (the key).
// Why not NSLocalizedString: it resolves the language once at launch, and switching languages in the App must take effect immediately.

/// The three choices in Settings
public enum UILanguage: String, CaseIterable, Sendable, Identifiable {
    case system
    case english = "en"
    case simplifiedChinese = "zh-Hans"

    public var id: String { rawValue }
}

/// The current language. The App reads the setting at launch (`set`); views get text through `L()`, which reads `revision`, so SwiftUI redraws them after a switch
@Observable
public final class Localization: @unchecked Sendable {
    public static let shared = Localization()

    /// Languages with translations (en is the development language: missing translations fall back to it)
    public static let supported = ["en", "zh-Hans"]

    /// Bumped on every switch. Written and read on the main thread only (for SwiftUI observation)
    public private(set) var revision = 0

    @ObservationIgnored private let lock = NSLock()
    @ObservationIgnored private var _choice: UILanguage = .system
    @ObservationIgnored private var _code: String = Localization.resolve(.system)
    @ObservationIgnored private var lprojs: [String: Bundle] = [:]
    @ObservationIgnored private var tables: [String: Bundle?] = [:]

    public init() {}

    /// What Settings says
    public var choice: UILanguage { lock.withLock { _choice } }
    /// What is actually used: "en" or "zh-Hans"
    public var code: String { lock.withLock { _code } }
    public var isChinese: Bool { code == "zh-Hans" }
    /// For formatting dates and numbers
    public var locale: Locale { Locale(identifier: code) }

    /// Switch language. `preferences` is for self-tests only (replaces the system language order)
    public func set(_ c: UILanguage, preferences: [String]? = nil) {
        let code = Self.resolve(c, preferences: preferences)
        lock.withLock {
            _choice = c
            _code = code
        }
        // IsletWire text (both languages inline, see IsletWire/WireText.swift) follows along
        WireText.chinese = code == "zh-Hans"
        if Thread.isMainThread {
            revision &+= 1
        } else {
            DispatchQueue.main.async { self.revision &+= 1 }
        }
    }

    /// Follow System: the first language in the system order that we have, else English.
    /// This is the same rule Apple uses to pick an app's language, so it matches the system menu items (About, Hide, Quit…).
    /// The language list comes from the App's own AppleLanguages first (a per-app language set in System Settings,
    /// or the one written when a specific language is chosen here), then the global one
    public static func resolve(_ c: UILanguage, preferences: [String]? = nil) -> String {
        if c != .system { return c.rawValue }
        let prefs = preferences ?? UserDefaults.standard.stringArray(forKey: "AppleLanguages") ?? Locale.preferredLanguages
        return Bundle.preferredLocalizations(from: supported, forPreferences: prefs).first ?? "en"
    }

    /// Finds the SwiftPM resource bundle `<name>.bundle`: Contents/Resources in the App, next to the executable for CLI tools. nil if missing (text falls back to English)
    public static func resourceBundle(_ name: String) -> Bundle? {
        var dirs: [URL] = []
        if let r = Bundle.main.resourceURL { dirs.append(r) }
        dirs.append(Bundle.main.bundleURL)
        if let exe = Bundle.main.executableURL?.deletingLastPathComponent() { dirs.append(exe) }
        for d in dirs {
            if let b = Bundle(url: d.appendingPathComponent(name + ".bundle")) { return b }
        }
        return nil
    }

    /// Bundle lookup by name, cached (misses are cached too)
    public func table(_ name: String) -> Bundle? {
        lock.withLock {
            if let b = tables[name] { return b }
            let b = Self.resourceBundle(name)
            tables[name] = b
            return b
        }
    }

    private static let missing = "\u{1}islet-missing\u{1}"

    private func lproj(_ bundle: Bundle, _ code: String) -> Bundle? {
        let k = bundle.bundlePath + "|" + code
        return lock.withLock {
            if let b = lprojs[k] { return b }
            guard let url = bundle.url(forResource: code, withExtension: "lproj"), let b = Bundle(url: url) else { return nil }
            lprojs[k] = b
            return b
        }
    }

    /// Looks up one string: current language, then English, then the key itself (the key is the English text). `args` fill %@ / %1$@
    public func string(_ key: String, bundle: Bundle?, args: [Any] = []) -> String {
        if Thread.isMainThread { _ = revision }
        let code = self.code
        // Fallback is the key itself, minus any "##note" suffix (used to tell apart identical English with different meanings)
        var template = key.range(of: "##").map { String(key[..<$0.lowerBound]) } ?? key
        if let bundle {
            for c in code == "en" ? ["en"] : [code, "en"] {
                if let lb = lproj(bundle, c) {
                    let s = lb.localizedString(forKey: key, value: Self.missing, table: nil)
                    if s != Self.missing { template = s; break }
                }
            }
        }
        return Self.format(template, args, locale: Locale(identifier: code))
    }

    /// Only %@ and %1$@-style placeholders (arguments are turned into strings first so a %d can't meet a string and crash; check_l10n.py rejects other forms)
    public static func format(_ template: String, _ args: [Any], locale: Locale) -> String {
        guard !args.isEmpty else { return template }
        let strs: [CVarArg] = args.map { "\($0)" as NSString }
        return String(format: template, locale: locale, arguments: strs)
    }
}

/// A sentence translated later: it keeps the key and arguments and resolves them in the language current at display time.
/// For text that stays on screen (connection-problem explanations, results of each check step): it must follow a language switch, which a stored String can't
public struct LText: Sendable, Equatable, CustomStringConvertible {
    /// The key (English text); with a nil table it is verbatim text (raw host errors, names, numbers)
    public let key: String
    /// Bundle name (such as Islet_IsletKit)
    public let table: String?
    public let args: [LText]

    public init(verbatim: String) {
        key = verbatim
        table = nil
        args = []
    }

    public init(_ key: String, table: String, args: [Any]) {
        self.key = key
        self.table = table
        self.args = args.map { $0 as? LText ?? LText(verbatim: "\($0)") }
    }

    public static let empty = LText(verbatim: "")

    /// Resolved in the current language
    public var string: String {
        guard let table else { return key }
        return Localization.shared.string(key, bundle: Localization.shared.table(table), args: args.map(\.string))
    }

    public var description: String { string }
}

/// IsletKit's own translation table (Sources/IsletKit/Resources)
let kitTable = "Islet_IsletKit"

/// User-facing text in IsletKit: the key is the English text; translations are in Resources/<lang>.lproj/Localizable.strings
func L(_ key: String, _ args: Any...) -> String {
    Localization.shared.string(key, bundle: Localization.shared.table(kitTable), args: args)
}

/// Same, but not translated yet (LText)
func T(_ key: String, _ args: Any...) -> LText {
    LText(key, table: kitTable, args: args)
}
