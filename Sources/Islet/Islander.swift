import SwiftUI

/// The islander: the character on the app icon (DESIGN.md §24), smooth and flat, at any size.
/// Geometry lives in a 100×100 design space (origin top left, y down), scaled from the icon by 0.15
/// (`scripts/make_icon.py`); the body's bottom is closed because no island hides it on a card.
///
/// - Body colour and sprout shape tell sessions apart (`Theme.mascotPalette`, `Sprout`)
/// - The eyes say what it is doing: working (where it looks: read, edit, command, thinking), needs you
///   (wide eyes and the amber glow from the icon), done (eyes closed), stopped (flat eyes, grey body, drooping sprout)
/// - Poses are still and only move on a change: eyes slide 0.18 s; needs-you pops the glow once;
///   done hops 3 pt and then closes its eyes; awake ones blink on the shared clock (`Ticker`)
/// - Reduce Motion (and review screenshots): no slide, hop, pop or blink; the new pose just appears
/// Flat colours only, no glass or shadow: the card under it is a black island, and glass never sits on black.
struct Islander: View {
    let session: Session
    var size: CGFloat = 40
    /// The mouth is about 2.4 × 1 pt at 40 pt; DESIGN.md §25 has the screenshots it was judged on
    var mouth = true
    /// Whether session cards (40 pt) draw the mouth
    static let mouthOnCards = true

    @EnvironmentObject private var ticker: Ticker
    @State private var hop = false
    @State private var eyesShut: Bool
    @State private var sparkScale: CGFloat = 0.4
    @State private var sparkAlpha = 0.0
    @State private var halo = 0.0

    init(session: Session, size: CGFloat = 40, mouth: Bool = true) {
        self.session = session
        self.size = size
        self.mouth = mouth
        _eyesShut = State(initialValue: session.status == .done)
        // Without motion the glow is simply on from the first frame (also what an offscreen render sees,
        // since onAppear may not run before it)
        if session.status == .needsYou && (Motion.reduced || ReviewMode.isOn) {
            _sparkScale = State(initialValue: 1)
            _sparkAlpha = State(initialValue: 1)
            _halo = State(initialValue: 0.28)
        }
    }

    private var status: SessionStatus { session.status }
    private static let ink = Color(hex: 0x0F1C22)
    private static let glint = Color(hex: 0xF4F0E7)

    /// No motion at all: the user asked for less, or this is a review screenshot (same rule as NeedsYouGlow)
    private var still: Bool { Motion.reduced || ReviewMode.isOn }

    var body: some View {
        let pose = EyePose(status: status, tool: session.tool)
        let blink = status.isAwake && !still && ticker.blinking.contains(session.id)
        let stopped = status == .stopped
        ZStack {
            IslanderBody().fill(stopped ? Color(white: 0.42) : session.mascotColor)
            SproutShape(kind: session.sprout, droop: stopped).fill(stopped ? Theme.ink(0.35) : Theme.sprout)
            if mouth {
                MouthShape().fill(Self.ink.opacity(0.8))
            }
            if stopped {
                FlatEyes().fill(Self.ink)
            } else if status == .done && eyesShut {
                ClosedEyes().stroke(Self.ink, style: StrokeStyle(lineWidth: 2.6 * size / 100, lineCap: .round))
            } else {
                OpenEyes(dx: pose.dx, dy: pose.dy, ry: pose.ry, squash: blink ? 0.1 : 1).fill(Self.ink)
                Glints(dx: pose.dx, dy: pose.dy).fill(Self.glint).opacity(blink ? 0 : 1)
            }
            DesignCircle(x: 88, y: 30, r: 10).fill(Theme.amber).opacity(halo)
            DesignCircle(x: 88, y: 30, r: 6).fill(Theme.amber)
                .scaleEffect(sparkScale, anchor: UnitPoint(x: 0.88, y: 0.30))
                .opacity(sparkAlpha)
        }
        .frame(width: size, height: size)
        .animation(still ? nil : .easeOut(duration: 0.18), value: pose)
        .animation(still ? nil : .easeInOut(duration: 0.05), value: blink)
        .offset(y: hop ? -3 : 0)
        .accessibilityHidden(true)
        .onAppear {
            if status.isAwake { ticker.register(awake: [(session.id, session.seed)]) }
            if status == .needsYou { enterNeedsYou() }
        }
        .onChange(of: status) { old, new in
            if new.isAwake { ticker.register(awake: [(session.id, session.seed)]) }
            if new == .needsYou, old != .needsYou { enterNeedsYou() }
            if old == .needsYou, new != .needsYou { leaveNeedsYou() }
            if new == .done, old != .done { enterDone() } else if new != .done { eyesShut = false }
        }
    }

    // MARK: Moments

    /// The glow pops from 0.4× to full size; its halo rises to 0.5 in 0.28 s and settles at 0.28 in 0.9 s,
    /// the same rhythm as the card's amber ring (NeedsYouGlow), so both light up together. Plays once
    private func enterNeedsYou() {
        if still {
            sparkScale = 1; sparkAlpha = 1; halo = 0.28
            return
        }
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) { sparkScale = 0.4; sparkAlpha = 1; halo = 0 }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.55)) { sparkScale = 1 }
        withAnimation(.easeOut(duration: 0.28)) { halo = 0.5 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
            guard sparkAlpha > 0 else { return }
            withAnimation(.easeInOut(duration: 0.9)) { halo = 0.28 }
        }
    }

    private func leaveNeedsYou() {
        withAnimation(still ? nil : .easeIn(duration: 0.18)) { sparkAlpha = 0; halo = 0 }
    }

    /// Hop 3 pt, land in 0.16 s, then close the eyes
    private func enterDone() {
        if still {
            eyesShut = true
            return
        }
        eyesShut = false
        withAnimation(.easeOut(duration: 0.1)) { hop = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            withAnimation(.easeIn(duration: 0.16)) { hop = false }
            // Harmless if the state moved on meanwhile: eyesShut only counts while the status is done,
            // and the next enterDone starts with the eyes open again
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { eyesShut = true }
        }
    }
}

/// Where the eyes look and how tall they are, per state (DESIGN.md §25). Same tool classes as before (`ToolKind`)
private struct EyePose: Equatable {
    var dx: CGFloat = 0
    var dy: CGFloat = 0
    var ry: CGFloat = 8.5

    init(status: SessionStatus, tool: ToolKind) {
        switch status {
        case .working:
            switch tool {
            case .read: (dx, dy) = (-2, 2)
            case .edit: (dx, dy) = (2, 2)
            case .bash: (dx, dy, ry) = (0, 1, 7)
            case .thinking: dy = -3
            }
        case .needsYou: ry = 9.5
        case .done, .stopped: break
        }
    }
}

// MARK: - Shapes (100 × 100 design space)

/// Maps design-space coordinates into the view's square
struct DesignSpace {
    let scale: CGFloat
    let origin: CGPoint

    init(_ rect: CGRect) {
        scale = min(rect.width, rect.height) / 100
        origin = CGPoint(x: rect.midX - 50 * scale, y: rect.midY - 50 * scale)
    }

    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: origin.x + x * scale, y: origin.y + y * scale)
    }

    func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
        CGRect(origin: p(x, y), size: CGSize(width: w * scale, height: h * scale))
    }

    /// Design-space transform, for rotating a whole group (the drooping sprout)
    var transform: CGAffineTransform {
        CGAffineTransform(translationX: origin.x, y: origin.y).scaledBy(x: scale, y: scale)
    }
}

/// A tiny path builder in design units, so the geometry reads like the SVG it came from
private struct DesignPath {
    var path = Path()

    mutating func move(_ x: CGFloat, _ y: CGFloat) { path.move(to: CGPoint(x: x, y: y)) }
    mutating func quad(_ cx: CGFloat, _ cy: CGFloat, _ x: CGFloat, _ y: CGFloat) {
        path.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: cx, y: cy))
    }
    mutating func cubic(_ c1x: CGFloat, _ c1y: CGFloat, _ c2x: CGFloat, _ c2y: CGFloat, _ x: CGFloat, _ y: CGFloat) {
        path.addCurve(to: CGPoint(x: x, y: y), control1: CGPoint(x: c1x, y: c1y), control2: CGPoint(x: c2x, y: c2y))
    }
    mutating func close() { path.closeSubpath() }
    mutating func roundedRect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) {
        path.addRoundedRect(in: CGRect(x: x, y: y, width: w, height: h), cornerSize: CGSize(width: r, height: r))
    }
    mutating func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) {
        path.addEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
    }

    func placed(in rect: CGRect, extra: CGAffineTransform = .identity) -> Path {
        path.applying(extra.concatenating(DesignSpace(rect).transform))
    }
}

/// Teardrop body: `M 50 24 C 71 24 86 45 86 70 C 86 86 76 94 50 94 C 24 94 14 86 14 70 C 14 45 29 24 50 24 Z`
struct IslanderBody: Shape {
    func path(in rect: CGRect) -> Path {
        var d = DesignPath()
        d.move(50, 24)
        d.cubic(71, 24, 86, 45, 86, 70)
        d.cubic(86, 86, 76, 94, 50, 94)
        d.cubic(24, 94, 14, 86, 14, 70)
        d.cubic(14, 45, 29, 24, 50, 24)
        d.close()
        return d.placed(in: rect)
    }
}

/// The sprout on its head, one path (filled once, so a translucent grey has no darker overlaps).
/// Stopped: the whole sprout droops 35° around where it meets the head (50, 24)
struct SproutShape: Shape {
    let kind: Sprout
    var droop = false

    func path(in rect: CGRect) -> Path {
        var d = DesignPath()
        switch kind {
        case .pair:
            d.roundedRect(48, 17, 4, 10, 2)
            d.move(50, 19); d.quad(46, 2, 29, 6); d.quad(33, 23, 50, 19); d.close()
            d.move(50, 19); d.quad(53, 6, 66, 9); d.quad(63, 22, 50, 19); d.close()
        case .single:
            d.roundedRect(48, 17, 4, 10, 2)
            d.move(50, 19); d.quad(48, 3, 64, 3); d.quad(66, 19, 50, 19); d.close()
        case .triple:
            d.roundedRect(48, 17, 4, 10, 2)
            d.move(50, 19); d.quad(43, 9, 50, 1); d.quad(57, 9, 50, 19); d.close()
            d.move(50, 19); d.quad(45, 7, 32, 11); d.quad(37, 23, 50, 19); d.close()
            d.move(50, 19); d.quad(55, 7, 68, 11); d.quad(63, 23, 50, 19); d.close()
        case .bud:
            d.roundedRect(48, 10, 4, 17, 2)
            d.circle(50, 8, 6)
            d.move(50, 21); d.quad(52, 13, 61, 14); d.quad(59, 22, 50, 21); d.close()
        }
        let tilt = droop
            ? CGAffineTransform(translationX: 50, y: 24).rotated(by: 35 * .pi / 180).translatedBy(x: -50, y: -24)
            : .identity
        return d.placed(in: rect, extra: tilt)
    }
}

/// `M 47 77 Q 50 82 53 77 Z`
private struct MouthShape: Shape {
    func path(in rect: CGRect) -> Path {
        var d = DesignPath()
        d.move(47, 77); d.quad(50, 82, 53, 77); d.close()
        return d.placed(in: rect)
    }
}

/// Two ellipses (rx 6.5, ry `ry`) at (37, 64) and (63, 64) plus the look offset; `squash` scales them vertically (blink)
private struct OpenEyes: Shape {
    var dx: CGFloat
    var dy: CGFloat
    var ry: CGFloat
    var squash: CGFloat

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(AnimatablePair(dx, dy), AnimatablePair(ry, squash)) }
        set { (dx, dy, ry, squash) = (newValue.first.first, newValue.first.second, newValue.second.first, newValue.second.second) }
    }

    func path(in rect: CGRect) -> Path {
        var d = DesignPath()
        let h = ry * squash
        for cx in [37.0, 63.0] as [CGFloat] {
            d.path.addEllipse(in: CGRect(x: cx + dx - 6.5, y: 64 + dy - h, width: 13, height: 2 * h))
        }
        return d.placed(in: rect)
    }
}

/// Highlights (r 2.2) at (34.8, 60.6) and (60.8, 60.6); they move with the eyes
private struct Glints: Shape {
    var dx: CGFloat
    var dy: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(dx, dy) }
        set { (dx, dy) = (newValue.first, newValue.second) }
    }

    func path(in rect: CGRect) -> Path {
        var d = DesignPath()
        d.circle(34.8 + dx, 60.6 + dy, 2.2)
        d.circle(60.8 + dx, 60.6 + dy, 2.2)
        return d.placed(in: rect)
    }
}

/// Done: two arcs `M 31 64 Q 37 69 43 64`, `M 57 64 Q 63 69 69 64` (stroked 2.6, round caps)
private struct ClosedEyes: Shape {
    func path(in rect: CGRect) -> Path {
        var d = DesignPath()
        d.move(31, 64); d.quad(37, 69, 43, 64)
        d.move(57, 64); d.quad(63, 69, 69, 64)
        return d.placed(in: rect)
    }
}

/// Stopped: two rounded bars 12 × 2.6 centred where the eyes were
private struct FlatEyes: Shape {
    func path(in rect: CGRect) -> Path {
        var d = DesignPath()
        d.roundedRect(31, 62.7, 12, 2.6, 1.3)
        d.roundedRect(57, 62.7, 12, 2.6, 1.3)
        return d.placed(in: rect)
    }
}

/// A circle given in design units (the amber glow and its halo)
struct DesignCircle: Shape {
    let x: CGFloat
    let y: CGFloat
    let r: CGFloat

    func path(in rect: CGRect) -> Path {
        var d = DesignPath()
        d.circle(x, y, r)
        return d.placed(in: rect)
    }
}

/// The island mound the islander sits on in the empty state:
/// `M -17 115 C -11 99 18 90 50 90 C 82 90 111 99 117 115 Z` (wider and lower than the 100 × 100 square)
struct IslandMound: Shape {
    func path(in rect: CGRect) -> Path {
        var d = DesignPath()
        d.move(-17, 115)
        d.cubic(-11, 99, 18, 90, 50, 90)
        d.cubic(82, 90, 111, 99, 117, 115)
        d.close()
        return d.placed(in: rect)
    }
}
