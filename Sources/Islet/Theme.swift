import AppKit
import CoreText
import IsletKit
import SwiftUI

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: alpha)
    }
}

/// Design spec v4. Three rules:
/// 1. Bodies are pigment, status is light; 2. everything appears only once; 3. amber is only for “needs you” (and quota about to run out).
/// Only three surfaces: pure black, glass, and a layer of ink at α0.07 on black. Warmth goes into the bright parts (ivory ink), not a warm black.
///
/// Every token resolves from the current style (`ThemeStore`, DESIGN.md §26): `islet` gives exactly the values above,
/// `native` gives system colours, materials and SF fonts. Sizes are multiplied by the interface text size (`k`).
enum Theme {
    /// Native style on (reading it makes the calling view redraw on a style switch)
    static var native: Bool { ThemeStore.shared.native }
    /// Interface text scale: 0.92 / 1 / 1.12 / 1.25
    static var k: CGFloat { ThemeStore.shared.scale }
    /// A text-holding length scaled with the interface text size
    static func s(_ v: CGFloat) -> CGFloat { v * k }

    // MARK: Ink (base colour of text, outlines and raised blocks)
    static let inkHex: UInt32 = 0xF4F0E7
    static func ink(_ alpha: Double) -> Color { native ? Color.primary.opacity(alpha) : Color(hex: inkHex, alpha: alpha) }

    /// Lightness on black is 0.898 / 0.748 / 0.590 / 0.402, in even steps
    static var t1: Color { native ? Color(nsColor: .labelColor) : ink(0.92) }
    static var t2: Color { native ? Color(nsColor: .secondaryLabelColor) : ink(0.72) }
    static var t3: Color { native ? Color.primary.opacity(0.40) : ink(0.52) }
    static var t4: Color { native ? Color.primary.opacity(0.24) : ink(0.30) }
    static var lift: Color { native ? Color.primary.opacity(0.06) : ink(0.07) }

    // MARK: Surfaces
    static var scrim: Color { native ? .clear : Color.black.opacity(0.30) }
    /// Unselected card
    static var smoke: Color { native ? Color.primary.opacity(0.05) : Color.black.opacity(0.46) }
    static var smokeHover: Color { native ? Color.primary.opacity(0.09) : Color.black.opacity(0.62) }
    /// Islands: terminal, panels, the bridge (native: control background, white in light mode)
    static var solid: Color { native ? Color(nsColor: .controlBackgroundColor) : Color.black }
    /// Terminal area: the terminal's own background (islet black; native white / #1E1E1E like the native palettes)
    static var termSurface: Color { native ? Color.dynamic(light: TerminalPalette.nativeLight.background, dark: TerminalPalette.nativeDark.background) : Color.black }
    /// Selected card (islet: the same black as the terminal it bridges to; native: accent tint)
    static var cardSelected: Color { native ? Color.accentColor.opacity(0.16) : solid }
    static var glassTint: Color { native ? .clear : Color.black.opacity(0.20) }
    static var reducedTransparencyBase: Color { native ? Color(nsColor: .windowBackgroundColor) : Color(hex: 0x161618) }
    /// Text and icons on an accent, amber or ivory fill (primary button, NEEDS YOU pill, send button)
    static func onFill(_ alpha: Double) -> Color { native ? Color.white.opacity(alpha) : Color.black.opacity(alpha) }
    /// Floating capsules over a terminal (disconnect, split readouts)
    static func veil(_ alpha: Double) -> Color {
        native ? Color(nsColor: .windowBackgroundColor).opacity(min(1, alpha + 0.06)) : Color.black.opacity(alpha)
    }

    // MARK: Status colours (derived in OKLCH, louder with urgency)
    static var amber: Color { native ? Color(nsColor: .systemOrange) : Color(hex: 0xFFB334) }      // oklch(0.82 0.158 75): only NEEDS YOU and quota almost used up
    static var working: Color { native ? Color(nsColor: .systemGreen) : Color(hex: 0x6EDEA2) }    // oklch(0.82 0.135 158)
    static var doneUnread: Color { native ? Color(nsColor: .systemBlue) : Color(hex: 0x80BDFB) } // oklch(0.78 0.11 250)
    static var danger: Color { native ? Color(nsColor: .systemRed) : Color(hex: 0xFF645F) }     // oklch(0.70 0.19 25): STOPPED, critical
    static var coral: Color { native ? Color.accentColor : Color(hex: 0xD97757) }      // Brand: send, cursor; native uses the system accent colour

    /// Islander body colours, handed out "first one nobody uses" (Models.swift assignIdentity), so the first
    /// session is oat, the colour of the one on the app icon. OKLCH (checked in DESIGN.md §25):
    /// oat L 0.865 C 0.020 · lagoon 0.779 / 0.084 · iris 0.760 / 0.086 · sage 0.790 / 0.069 ·
    /// periwinkle 0.780 / 0.086 h 270 · mist 0.780 / 0.020 h 231. No warm hues: coral and orange are
    /// banned, yellow would compete with amber, and 250° blue belongs to the done-unread lamp.
    /// Native style in light mode: the same six hues darker, all near L 0.68. On the light grey card the brand values
    /// have a contrast of only 1.1 to 1.6 (oat all but disappears); these have 2.0 to 2.3, and the eyes still 5.6 or more
    static var mascotPalette: [Color] { native ? nativeMascots : isletMascots }
    private static let isletMascots: [Color] = mascotHex.map { Color(hex: $0.dark) }
    private static let nativeMascots: [Color] = mascotHex.map { Color.dynamic(light: $0.light, dark: $0.dark) }
    private static let mascotHex: [(dark: UInt32, light: UInt32)] = [
        (0xD8D2C4, 0xAE9C77), (0x71C7D1, 0x42A9B5), (0xB9A5E0, 0xA084D1), (0xA3C69C, 0x77A76F), (0xA2B5EF, 0x7991DF), (0xABBAC2, 0x8399A5),
    ]
    static let oatIndex = 0
    /// Sprout green: the islet working-lamp value (the sprout is a shape, the lamp a dot in the pill). Darker in native light mode, like the bodies
    static var sprout: Color { native ? nativeSprout : Color(hex: 0x6EDEA2) }
    private static let nativeSprout = Color.dynamic(light: 0x2A9E63, dark: 0x6EDEA2)

    // MARK: Outlines: always bright at the top, dark at the bottom (the cut glass edge around an opening)
    /// Native: a flat separator line (or the given colour), no glass bevel
    static func edge(_ top: Double, _ bottom: Double, _ base: Color? = nil) -> LinearGradient {
        if native {
            let c = base.map { $0.opacity(0.85) } ?? Color(nsColor: .separatorColor)
            return LinearGradient(colors: [c, c], startPoint: .top, endPoint: .bottom)
        }
        let c = base ?? Color(hex: inkHex)
        return LinearGradient(colors: [c.opacity(top), c.opacity(bottom)], startPoint: .top, endPoint: .bottom)
    }
    private static let none = LinearGradient(colors: [.clear], startPoint: .top, endPoint: .bottom)
    static var edgeSolid: LinearGradient { edge(0.14, 0.04) }
    static var edgeSmoke: LinearGradient { native ? none : edge(0.10, 0.03) }
    static var edgeHover: LinearGradient { native ? none : edge(0.20, 0.06) }
    /// Selected card: islet keeps the neutral solid edge (the bridge says "selected"); native outlines in accent
    static var edgeSelected: LinearGradient { native ? edge(1, 1, Color.accentColor) : edgeSolid }
    /// An island that needs you: amber outline, 0.90 at the top, 0.55 at the bottom
    static var edgeAmber: LinearGradient { edge(0.90, 0.55, amber) }

    // MARK: Geometry
    static let gap: CGFloat = 8
    static let channel: CGFloat = 20            // The channel between the cards and the terminal
    /// islet 18, native 10 (rounded rows like a first-party list)
    static var islandRadius: CGFloat { native ? 10 : 18 }
    static let blockRadius: CGFloat = 8
    // Heights that hold text grow with the interface text size
    static var sidebarWidth: CGFloat { s(320) }
    static var cardHeight: CGFloat { s(82) }
    static var composerHeight: CGFloat { s(52) }
    static var dockHeight: CGFloat { s(88) }
    static var titleStripHeight: CGFloat { s(36) }
    static let filletRadius: CGFloat = 10

    // MARK: Fonts
    // Three families, fixed roles (DESIGN.md §25; the two pixel fonts are gone):
    // - Commit Mono (variable): names, paths, commands, tool verbs, and every readout (see `Readout`).
    //   UI text turns on cv03 (dotted zero), ss03, ss04, ss05 (smart kerning)
    // - Commit Mono static 400 / 700 + italics: the terminal. Only cv03; no ligatures, no ss01 / ss02 / ss05
    // - SF Pro + PingFang: sentences, shortcut symbols (`Keycap`), and Chinese status words in readouts
    //   (`Readout.word` in Chinese); Chinese never below 12pt
    // Native style (§26): SF Pro everywhere with monospaced digits; SF Mono only for code-like text (`mono`).
    /// Names and readouts. islet: Commit Mono; native: SF Pro with monospaced digits
    static func code(_ size: CGFloat, _ weight: CGFloat = 400) -> Font {
        native ? Font.system(size: size * k, weight: fontWeight(weight)).monospacedDigit() : FontKit.commit(size: size * k, weight: weight)
    }

    /// Code-like text: paths, commands, branch names. islet: Commit Mono; native: SF Mono
    static func mono(_ size: CGFloat, _ weight: CGFloat = 400) -> Font {
        native ? Font.system(size: size * k, weight: fontWeight(weight), design: .monospaced) : FontKit.commit(size: size * k, weight: weight)
    }

    /// The simulated terminal in demo mode (follows the terminal, not the interface text size)
    static func term(_ size: CGFloat, bold: Bool = false) -> Font {
        native ? Font.system(size: size, weight: bold ? .bold : .regular, design: .monospaced) : FontKit.terminal(size: size, bold: bold)
    }

    static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size * k, weight: weight)
    }

    static func fontWeight(_ w: CGFloat) -> Font.Weight {
        switch w {
        case ..<450: return .regular
        case ..<550: return .medium
        case ..<650: return .semibold
        default: return .bold
        }
    }

    /// Width of a line in the `code` / `mono` font (whether a command fits on a card)
    static func textWidth(_ text: String, size: CGFloat, weight: CGFloat, mono: Bool) -> CGFloat {
        guard native else { return FontKit.commitWidth(text, size: size * k, weight: weight) }
        let w: NSFont.Weight = weight >= 650 ? .bold : (weight >= 550 ? .semibold : (weight >= 450 ? .medium : .regular))
        let font = mono ? NSFont.monospacedSystemFont(ofSize: size * k, weight: w) : NSFont.systemFont(ofSize: size * k, weight: w)
        return (text as NSString).size(withAttributes: [.font: font]).width
    }

    /// Context meter: <60% ink α0.52, 60–84% ink α0.92, ≥85% red. No amber in the context meter
    static func contextColor(_ v: Double) -> Color {
        v < 0.60 ? ink(0.52) : (v < 0.85 ? ink(0.92) : danger)
    }

    /// Small context bar on a card: no red (a card may have only one mark in a status colour; red is for the STOPPED lamp and the title strip),
    /// brighter as it fills: <60% α0.45, 60–84% α0.72, ≥85% the brightest ink
    static func contextColorCard(_ v: Double) -> Color {
        v < 0.60 ? ink(0.45) : (v < 0.85 ? ink(0.72) : ink(1.0))
    }

    /// Diameter of every status lamp (pill, filter bar, host row, pane title). Round like the glow on the icon
    static let lampSize: CGFloat = 6
}

/// Readouts: the short uppercase strings (5H, 62%, THU 09:00, NEEDS YOU, 290MS) that used to be pixel type.
/// All Commit Mono at fixed sizes, so column widths and the flip-board stay steady (DESIGN.md §25 table).
/// Chinese status words (「用完」 / 「恢复」 / 「将压缩」 / 「断线」 / 「连接」, problem labels, 「N 分钟前」) use `.word`,
/// which switches to PingFang 12 Medium in Chinese.
enum Readout {
    /// NEEDS YOU, WORKING in the status pill: 10.5 / 600 / +0.4
    case pillWord
    /// Durations in the pill, the host row, attachment states, small values: 10.5 / 400 / +0.2
    case value
    /// Filter bar, 5H / 7D, title strip, split-area readouts, field labels: 10.5 / 500 / +0.2
    case label
    /// Main figures (62%): 11 / 600 / 0
    case figure
    /// Reset and remaining time (THU 09:00, 1H10M): 10.5 / 400 / 0
    case time
    /// Status words: LEFT, BACK, OFFLINE, COMPACT SOON (English 10.5 / 600 / +0.3); PingFang 12 Medium in Chinese
    case word
    /// Option-card tags (SSH, TAILSCALE DIRECT): 10.5 / 600 / +0.6
    case tag

    var spec: (size: CGFloat, weight: CGFloat, tracking: CGFloat) {
        switch self {
        case .pillWord: return (10.5, 600, 0.4)
        case .value: return (10.5, 400, 0.2)
        case .label: return (10.5, 500, 0.2)
        case .figure: return (11, 600, 0)
        case .time: return (10.5, 400, 0)
        case .word: return (10.5, 600, 0.3)
        case .tag: return (10.5, 600, 0.6)
        }
    }
}

extension View {
    /// Font and letter spacing of a readout. `.word` follows the UI language (reads `revision` so it redraws on a switch)
    func readout(_ r: Readout) -> some View {
        _ = Localization.shared.revision
        if r == .word && Localization.shared.isChinese {
            return font(.system(size: Theme.s(12), weight: .medium)).tracking(0)
        }
        let s = r.spec
        // Native: SF Pro half a point larger (it is smaller than Commit Mono at the same size), lighter tracking
        if Theme.native {
            return font(Theme.code(s.size + 0.5, s.weight)).tracking(s.tracking * 0.4)
        }
        return font(Theme.code(s.size, s.weight)).tracking(s.tracking)
    }
}

/// Terminal colours (written into libghostty's configuration). Background, foreground and cursor match islet;
/// 16 hues from islet's status colours (red 25, blue 250) and Claude's green (150); yellow is yellower and paler than amber, so test warnings don't read as “needs you”.
enum TerminalPalette {
    static let background: UInt32 = 0x000000
    static let foreground: UInt32 = 0xE0DDD5
    static let cursor: UInt32 = 0xD97757
    static let cursorText: UInt32 = 0x000000
    static let selection: UInt32 = 0x4A2F24
    static let ansi: [UInt32] = [
        0x181817, 0xED756E, 0x6FC884, 0xE8BE62, 0x6DA9E7, 0xC18DD8, 0x6AC9CE, 0xB0ADA6,
        0x7F7D78, 0xFF9189, 0x8CE6A0, 0xF7D883, 0x8FC6FF, 0xDCABF2, 0x93E5E9, 0xF4F0E7,
    ]
    /// Only Latin monospaced fonts; Chinese is mapped to cjkFont by font-codepoint-map (see the notes in GhosttyLook)
    static let fontFamilies = ["CommitMono"]
    static let cjkFont = "PingFang SC"
    /// Cell 10% narrower: gaps between two-cell Chinese characters go from about 8px to 4px (2x), Latin gets 10% tighter. Try others with --dev-cell-adjust
    static let cellWidthAdjust = "-10%"
    /// Set in Settings › Appearance, takes effect at the next launch (AppearancePrefs)
    static let fontSize = CGFloat(AppearancePrefs.terminalFontSize)
    static let cellHeight: CGFloat = 18

    /// One set of terminal colours
    struct Colors: Equatable {
        var background, foreground, cursor, cursorText, selection: UInt32
        var ansi: [UInt32]
    }

    static let islet = Colors(background: background, foreground: foreground, cursor: cursor, cursorText: cursorText,
                              selection: selection, ansi: ansi)

    /// Native style, light mode: close to Apple Terminal's "Basic" (white, near-black text); the bright and normal
    /// ANSI colours are darkened so yellow and cyan stay readable on white
    static let nativeLight = Colors(
        background: 0xFFFFFF, foreground: 0x1D1D1F, cursor: 0x007AFF, cursorText: 0xFFFFFF, selection: 0xB3D7FF,
        ansi: [
            0x000000, 0xC23621, 0x25A63A, 0x9A7B00, 0x2E5BD8, 0xA23EB5, 0x1D8C9A, 0x8E8E93,
            0x636366, 0xE0392B, 0x2CB843, 0xB08D00, 0x3B6FF0, 0xBE4FD1, 0x22A2B3, 0x1D1D1F,
        ])

    /// Native style, dark mode: Apple-like dark grey
    static let nativeDark = Colors(
        background: 0x1E1E1E, foreground: 0xE6E6E6, cursor: 0x0A84FF, cursorText: 0xFFFFFF, selection: 0x3F638B,
        ansi: [
            0x48484A, 0xFF6159, 0x32D74B, 0xFFD60A, 0x409CFF, 0xDA8FFF, 0x64D2FF, 0xBDBDC2,
            0x6E6E73, 0xFF8A80, 0x5DE372, 0xFFE15C, 0x70B4FF, 0xE6A8FF, 0x8FE0FF, 0xFFFFFF,
        ])
}

/// Builds fonts with variable axes and OpenType features through CoreText, cached by (size, weight)
enum FontKit {
    private static let wght = 0x7767_6874 as NSNumber // 'wght'
    private static let ital = 0x6974_616C as NSNumber // 'ital'
    private static var commitBase: CTFontDescriptor?
    private static var cache: [String: Font] = [:]

    /// Called at app launch: registers all bundled fonts and keeps the base descriptor of the variable font
    static func registerBundledFonts() {
        let urls = (Bundle.main.urls(forResourcesWithExtension: "otf", subdirectory: nil) ?? [])
            + (Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? [])
        for url in urls {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            if url.lastPathComponent.hasPrefix("CommitMonoV143-VF"),
               let descs = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor] {
                commitBase = descs.first
            }
        }
    }

    private static func feature(_ tag: String, _ on: Bool) -> [CFString: Any] {
        [kCTFontOpenTypeFeatureTag: tag, kCTFontOpenTypeFeatureValue: on ? 1 : 0]
    }

    static func commit(size: CGFloat, weight: CGFloat) -> Font {
        let key = "ui-\(size)-\(weight)"
        if let f = cache[key] { return f }
        guard let base = commitBase else {
            return .custom(weight >= 600 ? "CommitMono-Bold" : "CommitMono-Regular", size: size)
        }
        let attrs: [CFString: Any] = [
            kCTFontVariationAttribute: [wght: weight, ital: 0],
            kCTFontFeatureSettingsAttribute: [
                feature("cv03", true), feature("ss03", true), feature("ss04", true), feature("ss05", true),
            ],
        ]
        let desc = CTFontDescriptorCreateCopyWithAttributes(base, attrs as CFDictionary)
        let f = Font(CTFontCreateWithFontDescriptor(desc, size, nil))
        cache[key] = f
        return f
    }

    /// Width of UI text in Commit Mono (to tell whether a command is truncated on a card)
    static func commitWidth(_ text: String, size: CGFloat, weight: CGFloat) -> CGFloat {
        let font: CTFont
        if let base = commitBase {
            let attrs: [CFString: Any] = [kCTFontVariationAttribute: [wght: weight, ital: 0]]
            font = CTFontCreateWithFontDescriptor(
                CTFontDescriptorCreateCopyWithAttributes(base, attrs as CFDictionary), size, nil)
        } else {
            font = CTFontCreateWithName((weight >= 600 ? "CommitMono-Bold" : "CommitMono-Regular") as CFString, size, nil)
        }
        let str = NSAttributedString(string: text, attributes: [.font: font])
        return CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(str), nil, nil, nil))
    }

    static func terminal(size: CGFloat, bold: Bool) -> Font {
        let key = "term-\(size)-\(bold)"
        if let f = cache[key] { return f }
        let attrs: [CFString: Any] = [
            kCTFontNameAttribute: bold ? "CommitMono-Bold" : "CommitMono-Regular",
            kCTFontFeatureSettingsAttribute: [
                feature("cv03", true), feature("calt", false),
                feature("ss01", false), feature("ss02", false), feature("ss05", false),
            ],
        ]
        let desc = CTFontDescriptorCreateWithAttributes(attrs as CFDictionary)
        let f = Font(CTFontCreateWithFontDescriptor(desc, size, nil))
        cache[key] = f
        return f
    }
}
