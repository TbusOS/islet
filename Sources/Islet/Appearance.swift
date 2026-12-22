import AppKit
import GhosttyTerminal
import IsletKit
import Observation
import SwiftUI

// Appearance settings (DESIGN.md §26): style, light/dark for the native style, interface text size.
//
// `Theme.xxx` keeps its names; every token reads `ThemeStore.shared`, which is @Observable, so a view whose body
// reads a token redraws when the style or the text size changes (the same mechanism as `Localization.revision`).
// Style, light/dark and text size apply at once. Terminal colours switch at once too (libghostty takes a new theme
// with `TerminalController.setTheme`); only the terminal font size still waits for a relaunch.

/// The two looks
enum UIStyle: String, CaseIterable, Identifiable {
    /// Dark glass window, black islands, ivory ink, Commit Mono readouts, amber for "needs you"
    case islet
    /// Looks like a first-party Mac app: system materials and colours, SF Pro, follows light/dark
    case native
    var id: String { rawValue }
}

/// Light or dark for the native style (islet is always dark)
enum StyleAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
}

/// Interface text size. Scales every `Theme.ui` / `Theme.code` size and the fixed heights that hold text
enum TextSize: String, CaseIterable, Identifiable {
    case small, standard, large, extraLarge
    var id: String { rawValue }

    var scale: CGFloat {
        switch self {
        case .small: return 0.92
        case .standard: return 1.0
        case .large: return 1.12
        case .extraLarge: return 1.25
        }
    }
}

@Observable
final class ThemeStore {
    static let shared = ThemeStore()

    static let styleKey = "islet.style"
    static let appearanceKey = "islet.appearance"
    static let textSizeKey = "islet.textSize"

    private(set) var style: UIStyle
    private(set) var appearance: StyleAppearance
    private(set) var textSize: TextSize

    private init() {
        let d = UserDefaults.standard
        style = UIStyle(rawValue: d.string(forKey: Self.styleKey) ?? "") ?? .islet
        appearance = StyleAppearance(rawValue: d.string(forKey: Self.appearanceKey) ?? "") ?? .system
        textSize = TextSize(rawValue: d.string(forKey: Self.textSizeKey) ?? "") ?? .standard
    }

    var native: Bool { style == .native }
    var scale: CGFloat { textSize.scale }

    @MainActor
    func set(style s: UIStyle) {
        guard s != style else { return }
        style = s
        UserDefaults.standard.set(s.rawValue, forKey: Self.styleKey)
        AppLog.write("外观：风格 \(s.rawValue)")
        apply()
    }

    @MainActor
    func set(appearance a: StyleAppearance) {
        guard a != appearance else { return }
        appearance = a
        UserDefaults.standard.set(a.rawValue, forKey: Self.appearanceKey)
        AppLog.write("外观：明暗 \(a.rawValue)")
        apply()
    }

    @MainActor
    func set(textSize t: TextSize) {
        guard t != textSize else { return }
        textSize = t
        UserDefaults.standard.set(t.rawValue, forKey: Self.textSizeKey)
        AppLog.write("外观：界面字号 \(t.rawValue)（\(t.scale)）")
    }

    /// The appearance AppKit should use for the whole app: nil follows the system.
    /// islet forces dark on its main window only (WindowConfigurator); Settings and menus follow the system as before
    var appAppearance: NSAppearance? {
        guard native else { return nil }
        switch appearance {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    /// SwiftUI colour scheme for the main window: islet is dark; native follows the choice (nil = system)
    var mainColorScheme: ColorScheme? {
        guard native else { return .dark }
        switch appearance {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    /// Push the choice to AppKit and libghostty. Called at launch and after every change
    @MainActor
    func apply() {
        NSApp.appearance = appAppearance
        GhosttyLook.applyTheme()
    }
}

// MARK: - Native colours

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

extension Color {
    /// A colour that resolves per appearance (light / dark), like the system colours
    static func dynamic(light: UInt32, dark: UInt32, alpha: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { ap in
            ap.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(hex: dark, alpha: alpha) : NSColor(hex: light, alpha: alpha)
        })
    }
}

/// Sidebar material behind the session column in the native style
struct SidebarMaterialView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .sidebar
        v.blendingMode = .behindWindow
        v.state = .followsWindowActiveState
        return v
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// Native style backdrop: sidebar material under the session column, window background under the rest.
/// Snapshots can't capture behind-window materials, so review mode paints an approximation of the sidebar
struct NativeBackdrop: View {
    var sidebar = true

    var body: some View {
        HStack(spacing: 0) {
            if sidebar {
                Group {
                    if ReviewMode.isOn {
                        Color.dynamic(light: 0xE8E8EA, dark: 0x2A2A2D)
                    } else {
                        SidebarMaterialView()
                    }
                }
                .frame(width: Theme.gap + Theme.sidebarWidth + Theme.channel / 2)
                Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1)
            }
            Color(nsColor: .windowBackgroundColor)
        }
        // Under the translucent separator line: without it, snapshots have a see-through line there
        .background(alignment: .trailing) { if ReviewMode.isOn { Color(nsColor: .windowBackgroundColor) } }
    }
}

// MARK: - Settings typography

/// Row rhythm of macOS System Settings, scaled with the interface text size (Settings.swift)
enum SettingsType {
    static var k: CGFloat { ThemeStore.shared.scale }
    /// Row title 13 pt regular
    static var title: Font { .system(size: 13 * k) }
    /// Row description 11 pt, secondary
    static var note: Font { .system(size: 11 * k) }
    /// Column headers and footnotes
    static var caption: Font { .system(size: 11 * k) }
    /// Space between a title and its description
    static let lineGap: CGFloat = 3
    /// Extra vertical padding inside a two-line row (the Form adds its own on top)
    static let rowPadding: CGFloat = 4
}

/// A two-line Settings row: title and a secondary description, then a trailing control that never sits over the text
struct SettingsRow<Trailing: View>: View {
    let title: String
    var note: String? = nil
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: SettingsType.lineGap) {
                Text(title).font(SettingsType.title)
                if let note {
                    Text(note)
                        .font(SettingsType.note)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing()
        }
        .padding(.vertical, note == nil ? 2 : SettingsType.rowPadding)
        .frame(minHeight: note == nil ? 24 : 36)
    }
}

/// islet draws its own surfaces dark on purpose (the host form, the screen-capture guide); the native style leaves
/// the colour scheme to the window so they follow light and dark like the rest
struct IsletDarkScheme: ViewModifier {
    func body(content: Content) -> some View {
        if Theme.native {
            content
        } else {
            content.environment(\.colorScheme, .dark)
        }
    }
}
