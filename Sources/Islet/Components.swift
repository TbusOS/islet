import AppKit
import SwiftUI

enum Motion {
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
}

// MARK: - 翻牌字

/// 机场出发牌式换字：每个字符先跳两个乱码再落定，每帧 45ms，字符间错开 25ms。
/// 只在文字变化时发生；"减少动态效果"打开时直接换。
final class FlipModel: ObservableObject {
    @Published private(set) var shown: String
    private var pending: [DispatchWorkItem] = []
    private static let glyphs = Array("ABCDEFGHJKLMNPRSTUVWXYZ0123456789#%+=?")

    init(_ text: String) { shown = text }

    func flip(to target: String) {
        pending.forEach { $0.cancel() }
        pending.removeAll()
        guard !Motion.reduced, target != shown else {
            shown = target
            return
        }
        let n = max(target.count, shown.count)
        let goal = Array(target.padding(toLength: n, withPad: " ", startingAt: 0))
        for i in 0..<n {
            for step in 0...2 {
                let item = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    var cur = Array(self.shown.padding(toLength: n, withPad: " ", startingAt: 0))
                    if step < 2 {
                        cur[i] = goal[i] == " " ? " " : Self.glyphs.randomElement()!
                    } else {
                        cur[i] = goal[i]
                    }
                    self.shown = i == n - 1 && step == 2 ? target : String(cur)
                }
                pending.append(item)
                DispatchQueue.main.asyncAfter(
                    deadline: .now() + Double(i) * 0.025 + Double(step) * 0.045, execute: item)
            }
        }
    }
}

struct FlipText: View {
    let text: String
    @StateObject private var model: FlipModel

    init(_ text: String) {
        self.text = text
        _model = StateObject(wrappedValue: FlipModel(text))
    }

    var body: some View {
        Text(model.shown)
            .onChange(of: text) { _, new in model.flip(to: new) }
    }
}

// MARK: - 状态药丸

/// 整圆胶囊，高 18。NEEDS YOU 是实心琥珀（全卡唯一的状态色标记）；
/// 其余是墨色 α0.07 底 + 一个 5×5 的状态灯。
struct StatusPill: View {
    let status: SessionStatus
    var elapsed: String? = nil
    var unread: Bool = false

    private var solid: Bool { status == .needsYou }

    private var lamp: Color {
        switch status {
        case .needsYou: return Color.black.opacity(0.9)
        case .working: return Theme.working
        case .done: return Theme.doneUnread
        case .stopped: return Theme.danger
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Group {
                if status == .done && !unread {
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .strokeBorder(Theme.ink(0.5), lineWidth: 1)
                } else {
                    RoundedRectangle(cornerRadius: 1, style: .continuous).fill(lamp)
                }
            }
            .frame(width: 5, height: 5)

            FlipText(status.label)
                .foregroundStyle(solid ? Color.black.opacity(0.9) : Theme.t1)
            if let elapsed {
                Text(elapsed)
                    .foregroundStyle(solid ? Color.black.opacity(0.62) : Theme.t3)
            }
        }
        .font(Theme.pixel(11))
        .padding(.horizontal, 7)
        .frame(height: 18)
        .background(Capsule().fill(solid ? Theme.amber : Theme.lift))
        .fixedSize()
    }
}

// MARK: - 像素仪表

/// 一个像素仪表走天下：额度、上下文都是同一种方块条。
/// 给了 cursor 和 aheadColor 时按节奏上色：游标左边的亮块是 color，跑到游标前面的亮块是 aheadColor。
struct PixelGauge: View {
    let value: Double
    var blocks: Int = 20
    var size: CGFloat = 6
    /// 不给就是正方形
    var height: CGFloat? = nil
    var spacing: CGFloat = 1.5
    var color: Color = Theme.ink(0.60)
    var aheadColor: Color? = nil
    var cursor: Double? = nil
    var atLeastOne = false

    private var lit: Int {
        var n = Int((value * Double(blocks)).rounded())
        if atLeastOne && value > 0 { n = max(n, 1) }
        return min(max(n, 0), blocks)
    }

    private var paceIndex: Int {
        guard let cursor else { return blocks }
        return Int((cursor * Double(blocks)).rounded())
    }

    private var totalWidth: CGFloat {
        CGFloat(blocks) * size + CGFloat(blocks - 1) * spacing
    }

    private func fill(_ i: Int) -> Color {
        guard i < lit else { return Theme.ink(0.10) }
        if let aheadColor, i >= paceIndex { return aheadColor }
        return color
    }

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(0..<blocks, id: \.self) { i in
                RoundedRectangle(cornerRadius: size >= 6 ? 1.2 : 0.6, style: .continuous)
                    .fill(fill(i))
                    .frame(width: size, height: height ?? size)
            }
        }
        .overlay(alignment: .leading) {
            if let cursor {
                Capsule()
                    .fill(Theme.ink(0.9))
                    .frame(width: 1.5, height: (height ?? size) + 4)
                    .offset(x: totalWidth * cursor - 0.75)
            }
        }
    }
}

// MARK: - 按钮

struct PrimaryButtonStyle: ButtonStyle {
    var minWidth: CGFloat = 84

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.ui(13, .semibold))
            .foregroundStyle(Color.black.opacity(0.9))
            .padding(.horizontal, 12)
            .frame(minWidth: minWidth, minHeight: 28)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Theme.ink(configuration.isPressed ? 0.72 : 0.94)))
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .contentShape(Rectangle())
            .modifier(DimWhenDisabled())
    }
}

/// 按钮被 `.disabled` 时变淡。第 5 步加：主机表单的「连接」在五步没过时是禁用的，原来看起来和能点时一样
struct DimWhenDisabled: ViewModifier {
    @Environment(\.isEnabled) private var enabled
    func body(content: Content) -> some View { content.opacity(enabled ? 1 : 0.38) }
}

struct SecondaryButtonStyle: ButtonStyle {
    var minWidth: CGFloat = 64

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.ui(13))
            .foregroundStyle(Theme.ink(0.86))
            .padding(.horizontal, 12)
            .frame(minWidth: minWidth, minHeight: 28)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Theme.ink(configuration.isPressed ? 0.16 : 0.09)))
            .contentShape(Rectangle())
            .modifier(DimWhenDisabled())
    }
}

struct PlainTextButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.ui(12))
            .foregroundStyle(configuration.isPressed ? Theme.t1 : Theme.t2)
            .contentShape(Rectangle())
    }
}

/// 剩余时间：40 → "40M"，70 → "1H10M"（像素体大写）
func formatMinutes(_ m: Double) -> String {
    let total = max(Int(m.rounded()), 1)
    return total < 60 ? "\(total)M" : "\(total / 60)H\(String(format: "%02d", total % 60))M"
}

// MARK: - 像素图标

/// 读数区的图标和吉祥物同一种画法：字符画，一格 1pt（2x 屏上 2px，落在整数点上）
struct PixelIcon: View {
    let rows: [String]
    var color: Color = Theme.t2
    var cell: CGFloat = 1

    var body: some View {
        let w = rows.map(\.count).max() ?? 0
        Canvas { gc, _ in
            for (r, line) in rows.enumerated() {
                for (c, ch) in line.enumerated() where ch != "." && ch != " " {
                    gc.fill(Path(CGRect(x: CGFloat(c) * cell, y: CGFloat(r) * cell, width: cell, height: cell)),
                            with: .color(color))
                }
            }
        }
        .frame(width: CGFloat(w) * cell, height: CGFloat(rows.count) * cell)
    }

    /// ✻：Claude 的星（三个字体都没有这个字形）
    static let spark = [
        "x..x..x",
        ".x.x.x.",
        "..xxx..",
        "xxxxxxx",
        "..xxx..",
        ".x.x.x.",
        "x..x..x",
    ]

    /// git 分支
    static let branch = [
        ".x...x.",
        ".x...x.",
        ".x...x.",
        ".x..x..",
        ".xxx...",
        ".x.....",
        ".x.....",
    ]

    /// 举起的手：等待批准
    static let hand = [
        "...x.x...",
        "..xx.x.x.",
        "..xx.x.x.",
        "..xxxxxx.",
        "x.xxxxxx.",
        "xxxxxxxx.",
        ".xxxxxxx.",
        "..xxxxx..",
        "...xxxx..",
    ]

    /// 键盘：键盘直通
    static let keyboard = [
        "xxxxxxxxxxx",
        "x.........x",
        "x.x.x.x.x.x",
        "x.........x",
        "x.xxxxxxx.x",
        "x.........x",
        "xxxxxxxxxxx",
    ]
}

/// 快捷键符号用 Ark Pixel 12（它有 ⌘ ↩ ⇧ ⏵），和像素读数同一种笔画
struct Keycap: View {
    let keys: String
    var color: Color = Theme.ink(0.55)

    var body: some View {
        Text(keys)
            .font(Theme.pixelCJK())
            .foregroundStyle(color)
            .fixedSize()
    }
}

// MARK: - 噪点

/// 128×128 灰度噪点，平铺在海和玻璃上，防止大面积暗色渐变出现色带。黑岛和终端上不加
enum Noise {
    static let image: Image = {
        let n = 128
        var bytes = [UInt8](repeating: 0, count: n * n)
        var seed: UInt32 = 0x9E37_79B9
        for i in 0..<bytes.count {
            seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5
            bytes[i] = UInt8(truncatingIfNeeded: seed)
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        let cg = CGImage(
            width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: n,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        return Image(decorative: cg, scale: 2)
    }()
}

struct NoiseOverlay: View {
    var body: some View {
        Noise.image
            .resizable(resizingMode: .tile)
            .opacity(0.035)
            .blendMode(.overlay)
            .allowsHitTesting(false)
    }
}
