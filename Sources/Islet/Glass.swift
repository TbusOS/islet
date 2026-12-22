import AppKit
import SwiftUI

/// L0 backdrop: the only behind-window blur layer in the whole window.
struct BackdropView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        // Always active: this app is mostly glanced at while in the background; an inactive window turns into a grey slab with no glass
        v.state = .active
        v.appearance = NSAppearance(named: .darkAqua)
        return v
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// Review mode for development (--snapshot): the glass the system composites isn't captured in the app's own screenshots,
/// so screenshots imitate it with a fake wallpaper and translucent colour blocks. Only for checking layout; it doesn't show the real material.
enum ReviewMode {
    /// --dev-review: doesn't quit, only switches to the fake wallpaper; the snapshot action in dev scripts needs it to capture any content
    static let isOn = CommandLine.arguments.contains("--snapshot") || CommandLine.arguments.contains("--dev-review")
    /// The real screenshot-and-quit mode: no notifications, no Dock badge (--dev-review keeps both, so one run can take screenshots and test alerts)
    static let isSnapshot = CommandLine.arguments.contains("--snapshot")
    /// --wallpaper light: imitates a light desktop
    static let lightWallpaper: Bool = {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "--wallpaper"), i + 1 < a.count else { return false }
        return a[i + 1] == "light"
    }()
}

/// Backdrop + scrim; becomes opaque dark when "Reduce transparency" is on.
struct Backdrop: View {
    /// False on the home page: no sidebar there, so no sidebar material either (native style)
    var sidebar = true
    private let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency

    var body: some View {
        if Theme.native {
            NativeBackdrop(sidebar: sidebar)
        } else if ReviewMode.isOn {
            // Approximates a fake wallpaper + dark HUD material; acceptance: backdrop at least #131313 on dark wallpaper, at most #4A4A4E on light
            ZStack {
                if ReviewMode.lightWallpaper {
                    LinearGradient(
                        colors: [Color(hex: 0xF6EBDD), Color(hex: 0xDCE8F6), Color(hex: 0xE6F1E2)],
                        startPoint: .topLeading, endPoint: .bottomTrailing)
                    Color.black.opacity(0.68)
                } else {
                    LinearGradient(
                        colors: [Color(hex: 0x3B2A6E), Color(hex: 0x2B4F8F), Color(hex: 0x1F6F78)],
                        startPoint: .topLeading, endPoint: .bottomTrailing)
                    Color.black.opacity(0.55)
                }
                Theme.scrim
            }
        } else if reduceTransparency {
            Theme.reducedTransparencyBase
        } else {
            ZStack {
                BackdropView()
                Theme.scrim
                NoiseOverlay()
            }
        }
    }
}

/// Makes the window transparent so the behind-window blur can show the wallpaper; dark only.
/// The minimum content size follows the split layout (each pane at least 60 columns × 12 rows; 1040×640 with a single pane)
/// Native style (§26): an ordinary opaque window that follows the chosen appearance (nil = the app's, i.e. system)
struct WindowConfigurator: NSViewRepresentable {
    var minContent = CGSize(width: 1040, height: 640)
    var native = false
    var appearance: NSAppearance? = nil

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        let cfg = self
        DispatchQueue.main.async {
            guard let w = v.window else { return }
            w.contentMinSize = cfg.minContent
            cfg.style(w)
        }
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        let cfg = self
        DispatchQueue.main.async {
            guard let w = nsView.window else { return }
            if w.contentMinSize != cfg.minContent {
                w.contentMinSize = cfg.minContent
                // A larger text size can raise the minimum above the current size: grow the window to fit
                let size = w.contentRect(forFrameRect: w.frame).size
                if size.width < cfg.minContent.width || size.height < cfg.minContent.height {
                    w.setContentSize(NSSize(width: max(size.width, cfg.minContent.width), height: max(size.height, cfg.minContent.height)))
                }
                AppLog.write("窗口最小内容区 \(Int(cfg.minContent.width))x\(Int(cfg.minContent.height))")
            }
            cfg.style(w)
        }
    }

    private func style(_ w: NSWindow) {
        if native {
            if w.appearance != appearance { w.appearance = appearance }
            w.titlebarAppearsTransparent = true
            w.isOpaque = true
            w.backgroundColor = .windowBackgroundColor
            return
        }
        guard !ReviewMode.isOn else {
            // Review snapshots leave the window as islet always did; only undo a light appearance left by the native style
            if w.appearance?.name == .aqua { w.appearance = nil }
            return
        }
        w.titlebarAppearsTransparent = true
        w.isOpaque = false
        w.backgroundColor = .clear
        if w.appearance?.name != .darkAqua { w.appearance = NSAppearance(named: .darkAqua) }
    }
}

extension View {
    /// L2 Liquid Glass: only for local controls (filter, new session, quota dock, composer)
    @ViewBuilder
    func islandGlass<S: Shape>(_ shape: S, tint: Color = Theme.glassTint, interactive: Bool = false) -> some View {
        if Theme.native {
            // Native: a plain control surface with a hairline, like a text field or a grouped box
            self
                .background(shape.fill(Color(nsColor: .controlBackgroundColor)))
                .overlay(shape.stroke(Color(nsColor: .separatorColor), lineWidth: 1))
        } else if ReviewMode.isOn {
            self
                .background(shape.fill(Theme.ink(0.08)))
                .background(shape.fill(tint))
                .overlay(shape.stroke(Theme.ink(0.14), lineWidth: 1))
        } else {
            glassEffect(.regular.tint(tint).interactive(interactive), in: shape)
                .overlay(NoiseOverlay().clipShape(shape))
        }
    }
}
