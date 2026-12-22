import SwiftUI

/// Collects the positions of the selected card, the terminal island and the card list, for drawing the docking bridge
struct BridgeAnchors: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] = [:]

    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

/// Docking: the selected card crosses the 20pt channel and joins the terminal island,
/// with a concave corner of radius 10 above and below where it meets the terminal (the shape where the notch meets the menu bar).
/// The bridge covers only the outlines, the gaps outside the rounded corners and the channel, not the card's content. Its outline is always neutral.
/// The fill contrast between selected and unselected cards is only 1.05:1, so this shape alone has to say “selected”.
struct BridgeOverlay: View {
    let anchors: [String: Anchor<CGRect>]
    let topInset: CGFloat
    /// Split view: the bridge can't reach panes on the right or below, so it is a stub 10 pt into the channel, clear of the panes (UI-PLAN-split.md §4)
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
                        // The top edge meets the bright end of the card's outline, the bottom edge the dark end (outlines are bright at the top)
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

/// The curve of a continuous corner starts at about 1.53 × the radius; the bridge has to join there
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

        // Subtract the inside of the card (keep a 1pt band for the outline), so the content isn't covered
        let inner = Path(
            roundedRect: card.insetBy(dx: 1, dy: 1),
            cornerRadius: isletRadius - 1,
            style: .continuous)
        return p.subtracting(inner)
    }
}

/// Strokes only the bridge's outer edges (top edge + upper concave corner, lower concave corner + bottom edge), joining card and terminal outlines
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

/// Stub bridge: sticks out 10 pt right of the card (half the channel), two corners of radius 6 at its end, as tall as the card minus its corners
struct StubBridgeShape: Shape {
    var card: CGRect
    var y0: CGFloat
    var y1: CGFloat
    /// Stroke only the outer edges (top, end, bottom), not the side that meets the card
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
