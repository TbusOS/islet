import AppKit
import SwiftUI

/// L0 底板：整窗只有这一个 behind-window 模糊层。
struct BackdropView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        // 一直保持激活：这个应用大部分时间在后台被瞄一眼，失活变灰板就没有玻璃了
        v.state = .active
        v.appearance = NSAppearance(named: .darkAqua)
        return v
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// 开发用的审查模式（--snapshot）：系统合成的毛玻璃截不进 App 自己的截图，
/// 所以截图时用假壁纸 + 半透明色块模拟玻璃，只用来检查布局，不代表真实质感。
enum ReviewMode {
    /// --dev-review：不退出、只换成假壁纸，开发脚本里的 snapshot 动作要靠它才截得到内容
    static let isOn = CommandLine.arguments.contains("--snapshot") || CommandLine.arguments.contains("--dev-review")
    /// 真正的截图退出模式：不发通知、不动 Dock 角标（--dev-review 照常发，方便同一轮里既截图又测提醒）
    static let isSnapshot = CommandLine.arguments.contains("--snapshot")
    /// --wallpaper light：模拟亮色桌面
    static let lightWallpaper: Bool = {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "--wallpaper"), i + 1 < a.count else { return false }
        return a[i + 1] == "light"
    }()
}

/// 底板 + 遮罩；"降低透明度"打开时改成不透明深色。
struct Backdrop: View {
    private let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency

    var body: some View {
        if ReviewMode.isOn {
            // 假壁纸 + 深色 HUD 材质的近似；验收线：暗壁纸底板不低于 #131313，亮壁纸不高于 #4A4A4E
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

/// 把窗口设成透明，让 behind-window 模糊能透出壁纸；只做暗色。
/// 内容区最小尺寸跟着分屏布局走（每格不低于 60 列 × 12 行，单屏时 1040×640）
struct WindowConfigurator: NSViewRepresentable {
    var minContent = CGSize(width: 1040, height: 640)

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        let min = minContent
        DispatchQueue.main.async {
            guard let w = v.window else { return }
            w.contentMinSize = min
            guard !ReviewMode.isOn else { return }
            w.isOpaque = false
            w.backgroundColor = .clear
            w.titlebarAppearsTransparent = true
            w.appearance = NSAppearance(named: .darkAqua)
        }
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        let min = minContent
        DispatchQueue.main.async {
            guard let w = nsView.window, w.contentMinSize != min else { return }
            w.contentMinSize = min
            AppLog.write("窗口最小内容区 \(Int(min.width))x\(Int(min.height))")
        }
    }
}

extension View {
    /// L2 Liquid Glass：只给本机控件（筛选、新建、额度坞、输入框）
    @ViewBuilder
    func islandGlass<S: Shape>(_ shape: S, tint: Color = Theme.glassTint, interactive: Bool = false) -> some View {
        if ReviewMode.isOn {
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
