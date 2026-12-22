import AppKit
import SwiftUI

enum Motion {
    /// `--dev-reduce-motion` acts as if Reduce Motion were on (testing without touching the system setting)
    private static let devReduced = CommandLine.arguments.contains("--dev-reduce-motion")
    static var reduced: Bool { devReduced || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
}

// MARK: - Flip text

/// Changes text like an airport departure board: each character shows two random glyphs, then settles; 45ms per frame, 25ms between characters.
/// Only when the text changes; with “Reduce Motion” on it changes at once.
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

// MARK: - Status pill

/// Full capsule, 18 high. NEEDS YOU is solid amber (the only mark in a status color on the card);
/// The others: ink α0.07 background and a 6 pt round status lamp (a 5 × 5 square in the pixel days).
struct StatusPill: View {
    let status: SessionStatus
    var elapsed: String? = nil
    var unread: Bool = false

    private var solid: Bool { status == .needsYou }

    private var lamp: Color {
        switch status {
        case .needsYou: return Theme.onFill(0.9)
        case .working: return Theme.working
        case .done: return Theme.doneUnread
        case .stopped: return Theme.danger
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Group {
                if status == .done && !unread {
                    Circle().strokeBorder(Theme.ink(0.5), lineWidth: 1)
                } else {
                    Circle().fill(lamp)
                }
            }
            .frame(width: Theme.lampSize, height: Theme.lampSize)

            FlipText(status.label)
                .readout(.pillWord)
                .foregroundStyle(solid ? Theme.onFill(0.9) : Theme.t1)
            if let elapsed {
                Text(elapsed)
                    .readout(.value)
                    .foregroundStyle(solid ? Theme.onFill(0.62) : Theme.t3)
            }
        }
        .padding(.horizontal, 7)
        .frame(height: Theme.s(18))
        .background(Capsule().fill(solid ? Theme.amber : Theme.lift))
        .fixedSize()
    }
}

// MARK: - Meter

/// One meter for usage and context (it replaced the block gauge, DESIGN.md §25): a round-ended track with a
/// round-ended fill. Given `cursor` and `aheadColor` it reads pace: the fill right of the time cursor is
/// `aheadColor` (a straight cut), and the bar is cut 1 pt on each side of the 2 × 12 pt cursor so the cursor stands
/// apart from the fill (the gaps between blocks used to do that). `mark` draws a 1 pt tick across the bar.
/// Width eases over 0.35 s and colour over 0.2 s when the value changes; with Reduce Motion they just change.
struct Meter: View {
    let value: Double
    let width: CGFloat
    let height: CGFloat
    var color: Color = Theme.ink(0.60)
    var aheadColor: Color? = nil
    /// Elapsed share of the window (0...1)
    var cursor: Double? = nil
    var mark: Double? = nil

    private var clamped: Double { min(max(value, 0), 1) }

    /// Above zero the fill is at least as wide as the bar is tall: a dot, never nothing
    private var fillWidth: CGFloat {
        guard clamped > 0 else { return 0 }
        return max(width * clamped, height)
    }

    private var cursorX: CGFloat? {
        cursor.map { width * min(max($0, 0), 1) }
    }

    var body: some View {
        let still = Motion.reduced
        ZStack(alignment: .leading) {
            Capsule().fill(Theme.ink(0.10))
            ZStack(alignment: .leading) {
                Rectangle().fill(color)
                if let aheadColor, let cx = cursorX, cx < fillWidth {
                    Rectangle().fill(aheadColor).padding(.leading, cx)
                }
            }
            .frame(width: fillWidth)
            .clipShape(Capsule())
            if let mark {
                Rectangle()
                    .fill(Theme.ink(0.28))
                    .frame(width: 1)
                    .offset(x: width * mark - 0.5)
            }
        }
        .frame(width: width, height: height)
        .mask {
            if let cx = cursorX {
                Rectangle()
                    .overlay(alignment: .leading) {
                        Rectangle().frame(width: 4).offset(x: cx - 2).blendMode(.destinationOut)
                    }
                    .compositingGroup()
            } else {
                Rectangle()
            }
        }
        .overlay(alignment: .leading) {
            if let cx = cursorX {
                Capsule()
                    .fill(Theme.ink(0.9))
                    .frame(width: 2, height: 12)
                    .offset(x: cx - 1)
            }
        }
        .animation(still ? nil : .easeOut(duration: 0.35), value: value)
        .animation(still ? nil : .easeOut(duration: 0.2), value: color)
    }
}

// MARK: - Buttons

struct PrimaryButtonStyle: ButtonStyle {
    var minWidth: CGFloat = 84

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.ui(13, .semibold))
            .foregroundStyle(Theme.onFill(0.9))
            .padding(.horizontal, 12)
            .frame(minWidth: minWidth, minHeight: Theme.s(28))
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    // Native: an accent-filled push button, like .borderedProminent
                    .fill(Theme.native ? Color.accentColor.opacity(configuration.isPressed ? 0.8 : 1) : Theme.ink(configuration.isPressed ? 0.72 : 0.94)))
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .contentShape(Rectangle())
            .modifier(DimWhenDisabled())
    }
}

/// Dims a `.disabled` button. Added in step 5: “Connect” in the host form is disabled until the checks pass, and used to look the same as enabled
struct DimWhenDisabled: ViewModifier {
    @Environment(\.isEnabled) private var enabled
    func body(content: Content) -> some View { content.opacity(enabled ? 1 : 0.38) }
}

struct SecondaryButtonStyle: ButtonStyle {
    var minWidth: CGFloat = 64

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.ui(13))
            .foregroundStyle(Theme.native ? Theme.t1 : Theme.ink(0.86))
            .padding(.horizontal, 12)
            .frame(minWidth: minWidth, minHeight: Theme.s(28))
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
            .foregroundStyle(Theme.native ? Color.accentColor.opacity(configuration.isPressed ? 0.7 : 1) : (configuration.isPressed ? Theme.t1 : Theme.t2))
            .contentShape(Rectangle())
    }
}

/// Time left: 40 → "40M", 70 → "1H10M" (readouts are uppercase)
func formatMinutes(_ m: Double) -> String {
    let total = max(Int(m.rounded()), 1)
    return total < 60 ? "\(total)M" : "\(total / 60)H\(String(format: "%02d", total % 60))M"
}

// MARK: - Symbols

/// SF Symbols that replaced the pixel icons (DESIGN.md §25), at the size they are drawn in readout rows
enum Symbol: String {
    case branch = "arrow.triangle.branch"
    /// Waiting for approval
    case hand = "hand.raised.fill"
    /// Keyboard passthrough
    case keyboard = "keyboard"

    func image(_ color: Color) -> some View {
        Image(systemName: rawValue)
            .font(.system(size: Theme.s(self == .branch ? 10 : 11), weight: .medium))
            .foregroundStyle(color)
    }
}

/// Shortcut symbols in SF Pro 11 Medium. SF Pro has ⌘ ⇧ ⌥ but no ↩ (glyph check in DESIGN.md §25),
/// so ↩ is the `return` SF Symbol at the same size and weight
struct Keycap: View {
    let keys: String
    var color: Color = Theme.ink(0.55)

    var body: some View {
        HStack(spacing: 1) {
            ForEach(Array(keys.enumerated()), id: \.offset) { _, ch in
                if ch == "↩" {
                    Image(systemName: "return")
                } else {
                    Text(verbatim: String(ch))
                }
            }
        }
        .font(.system(size: Theme.s(11), weight: .medium))
        .foregroundStyle(color)
        .fixedSize()
    }
}

// MARK: - Noise

/// 128×128 grayscale noise, tiled over the backdrop and the glass to keep large dark gradients from banding. Not on the black islands or the terminal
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
