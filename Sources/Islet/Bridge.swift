import SwiftUI

/// 收集"选中卡片 / 终端岛 / 卡片列表"的位置，用来画靠岸桥
struct BridgeAnchors: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] = [:]

    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

/// 靠岸：选中的卡穿过 20pt 水道和终端岛连成一体，
/// 与终端相接处上下各一个半径 10 的内凹圆角（刘海与菜单栏相接的形状）。
/// 桥只覆盖描边、圆角外侧的缺口和水道，不压住卡片内容。描边永远是中性色。
/// 选中卡与未选中卡的填充对比只有 1.05:1，"选中"只能靠这个形状来说。
struct BridgeOverlay: View {
    let anchors: [String: Anchor<CGRect>]
    let topInset: CGFloat
    /// 分屏时：桥够不着右边或下面的格，收成伸进水道 10 pt 的短桥，不碰分屏区（UI-PLAN-split.md 第 4 节）
    var split = false

    var body: some View {
        GeometryReader { proxy in
            if Theme.native {
                // Native style: selection is the accent outline on the card; no bridge across the channel
                EmptyView()
            } else if split, let c = anchors["card"], let l = anchors["list"] {
                let card = proxy[c]
                let list = proxy[l]
                let visibleBottom = list.maxY - Theme.dockHeight - Theme.gap / 2
                let y0 = max(card.minY, topInset)
                let y1 = min(card.maxY, visibleBottom)
                if y1 - y0 > 28 {
                    ZStack {
                        StubBridgeShape(card: card, y0: y0, y1: y1).fill(Theme.solid)
                        StubBridgeShape(card: card, y0: y0, y1: y1, outline: true)
                            .stroke(LinearGradient(colors: [Theme.ink(0.14), Theme.ink(0.06)], startPoint: .top, endPoint: .bottom),
                                    lineWidth: 1)
                    }
                }
            } else if let c = anchors["card"], let t = anchors["terminal"], let l = anchors["list"] {
                let card = proxy[c]
                let term = proxy[t]
                let list = proxy[l]
                let visibleBottom = list.maxY - Theme.dockHeight - Theme.gap / 2
                let y0 = max(card.minY, topInset)
                let y1 = min(card.maxY, visibleBottom)
                if y1 - y0 > 28 {
                    ZStack {
                        BridgeShape(card: card, termX: term.minX, y0: y0, y1: y1)
                            .fill(Theme.solid)
                        // 上沿接卡片描边的亮端，下沿接暗端（描边上亮下暗）
                        BridgeEdges(card: card, termX: term.minX, y0: y0, y1: y1, part: .top)
                            .stroke(Theme.ink(0.14), lineWidth: 1)
                        BridgeEdges(card: card, termX: term.minX, y0: y0, y1: y1, part: .bottom)
                            .stroke(Theme.ink(0.06), lineWidth: 1)
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// continuous 圆角的曲线大约从 1.53 × 半径处开始，桥要从那里接上
/// The bridge exists only in the islet style, so it uses islet's radius (18) directly
private let isletRadius: CGFloat = 18
private let cornerExtent: CGFloat = isletRadius * 1.55
private let filletRadius: CGFloat = Theme.filletRadius

typealias BridgeAnimatableData = AnimatablePair<CGRect.AnimatableData, AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>>>

struct BridgeShape: Shape {
    var card: CGRect
    var termX: CGFloat
    var y0: CGFloat
    var y1: CGFloat

    var animatableData: BridgeAnimatableData {
        get { AnimatablePair(card.animatableData, AnimatablePair(termX, AnimatablePair(y0, y1))) }
        set {
            card.animatableData = newValue.first
            termX = newValue.second.first
            y0 = newValue.second.second.first
            y1 = newValue.second.second.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let x0 = card.maxX - cornerExtent
        let r = filletRadius
        var p = Path()
        p.move(to: CGPoint(x: x0, y: y0))
        p.addLine(to: CGPoint(x: termX - r, y: y0))
        p.addQuadCurve(to: CGPoint(x: termX, y: y0 - r), control: CGPoint(x: termX, y: y0))
        p.addLine(to: CGPoint(x: termX + 1, y: y0 - r))
        p.addLine(to: CGPoint(x: termX + 1, y: y1 + r))
        p.addLine(to: CGPoint(x: termX, y: y1 + r))
        p.addQuadCurve(to: CGPoint(x: termX - r, y: y1), control: CGPoint(x: termX, y: y1))
        p.addLine(to: CGPoint(x: x0, y: y1))
        p.closeSubpath()

        // 减掉卡片内部（保留 1pt 描边带），内容就不会被盖住
        let inner = Path(
            roundedRect: card.insetBy(dx: 1, dy: 1),
            cornerRadius: isletRadius - 1,
            style: .continuous)
        return p.subtracting(inner)
    }
}

/// 只描桥的外缘（上沿 + 上内凹，下内凹 + 下沿），和卡片、终端的描边接上
struct BridgeEdges: Shape {
    enum Part { case top, bottom }

    var card: CGRect
    var termX: CGFloat
    var y0: CGFloat
    var y1: CGFloat
    var part: Part

    var animatableData: BridgeAnimatableData {
        get { AnimatablePair(card.animatableData, AnimatablePair(termX, AnimatablePair(y0, y1))) }
        set {
            card.animatableData = newValue.first
            termX = newValue.second.first
            y0 = newValue.second.second.first
            y1 = newValue.second.second.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let x0 = card.maxX - cornerExtent
        let r = filletRadius
        let top = y0 + 0.5
        let bottom = y1 - 0.5
        let tx = termX + 0.5
        var p = Path()
        switch part {
        case .top:
            p.move(to: CGPoint(x: x0, y: top))
            p.addLine(to: CGPoint(x: tx - r, y: top))
            p.addQuadCurve(to: CGPoint(x: tx, y: top - r), control: CGPoint(x: tx, y: top))
        case .bottom:
            p.move(to: CGPoint(x: tx, y: bottom + r))
            p.addQuadCurve(to: CGPoint(x: tx - r, y: bottom), control: CGPoint(x: tx, y: bottom))
            p.addLine(to: CGPoint(x: x0, y: bottom))
        }
        return p
    }
}

/// 短桥：从卡片右边伸出 10 pt（水道的一半），头上两个半径 6 的圆角，中段和卡片一样高（减去卡片的圆角）
struct StubBridgeShape: Shape {
    var card: CGRect
    var y0: CGFloat
    var y1: CGFloat
    /// 只描外缘（上沿、头、下沿），不描和卡片相接的那边
    var outline = false

    static let reach: CGFloat = 10

    func path(in rect: CGRect) -> Path {
        let x0 = card.maxX - cornerExtent
        let x1 = card.maxX + Self.reach
        let r: CGFloat = 6
        let top = y0 + cornerExtent * 0.6
        let bottom = y1 - cornerExtent * 0.6
        var p = Path()
        if outline {
            p.move(to: CGPoint(x: card.maxX, y: top + 0.5))
            p.addLine(to: CGPoint(x: x1 - r - 0.5, y: top + 0.5))
            p.addQuadCurve(to: CGPoint(x: x1 - 0.5, y: top + r), control: CGPoint(x: x1 - 0.5, y: top + 0.5))
            p.addLine(to: CGPoint(x: x1 - 0.5, y: bottom - r))
            p.addQuadCurve(to: CGPoint(x: x1 - r - 0.5, y: bottom - 0.5), control: CGPoint(x: x1 - 0.5, y: bottom - 0.5))
            p.addLine(to: CGPoint(x: card.maxX, y: bottom - 0.5))
            return p
        }
        p.move(to: CGPoint(x: x0, y: top))
        p.addLine(to: CGPoint(x: x1 - r, y: top))
        p.addQuadCurve(to: CGPoint(x: x1, y: top + r), control: CGPoint(x: x1, y: top))
        p.addLine(to: CGPoint(x: x1, y: bottom - r))
        p.addQuadCurve(to: CGPoint(x: x1 - r, y: bottom), control: CGPoint(x: x1, y: bottom))
        p.addLine(to: CGPoint(x: x0, y: bottom))
        p.closeSubpath()
        let inner = Path(roundedRect: card.insetBy(dx: 1, dy: 1), cornerRadius: isletRadius - 1, style: .continuous)
        return p.subtracting(inner)
    }
}
