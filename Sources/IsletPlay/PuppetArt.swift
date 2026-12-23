import SwiftUI

/// Colours of the character and its island; the app fills them from its theme
public struct PuppetColors {
    public var body: Color
    /// Outline between a hand and the body behind it, feet, folded fingers
    public var shade: Color
    public var ink: Color
    public var glint: Color
    public var sprout: Color
    /// A thin edge around the body, for a light background
    public var rim: Color = .clear
    public var blush: Color
    public var tongue: Color
    /// The tongue when it is out, in the light
    public var lick = Color(red: 0.93, green: 0.56, blue: 0.53)
    /// The island: fill, then the light on its top edge
    public var island: Color
    public var edge: Color
    /// Thinking dots and sleep letters, on the stage's own background
    public var note: Color

    public init(body: Color, shade: Color, ink: Color, glint: Color, sprout: Color, blush: Color, tongue: Color, island: Color, edge: Color, note: Color) {
        self.body = body; self.shade = shade; self.ink = ink; self.glint = glint; self.sprout = sprout
        self.blush = blush; self.tongue = tongue; self.island = island; self.edge = edge; self.note = note
    }

    /// The app icon's colours on black
    public static let icon = PuppetColors(
        body: rgb(0xD8D2C4), shade: rgb(0x948B78), ink: rgb(0x0F1C22), glint: rgb(0xF4F0E7), sprout: rgb(0x6EDEA2),
        blush: rgb(0xD98E78), tongue: rgb(0xC9776A), island: rgb(0x191918), edge: rgb(0x3A3936), note: rgb(0xB9B4A8))

    private static func rgb(_ v: UInt32) -> Color {
        Color(.sRGB, red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
    }
}

/// Outline of the character at rest in its 100 × 100 square; the session cards draw the same one
public enum IslanderOutline {
    /// `M 50 24 C 71 24 86 45 86 70 C 86 86 76 94 50 94 C 24 94 14 86 14 70 C 14 45 29 24 50 24 Z`
    public static let body: Path = {
        var p = Path()
        p.move(to: CGPoint(x: 50, y: 24))
        p.addCurve(to: CGPoint(x: 86, y: 70), control1: CGPoint(x: 71, y: 24), control2: CGPoint(x: 86, y: 45))
        p.addCurve(to: CGPoint(x: 50, y: 94), control1: CGPoint(x: 86, y: 86), control2: CGPoint(x: 76, y: 94))
        p.addCurve(to: CGPoint(x: 14, y: 70), control1: CGPoint(x: 24, y: 94), control2: CGPoint(x: 14, y: 86))
        p.addCurve(to: CGPoint(x: 50, y: 24), control1: CGPoint(x: 14, y: 45), control2: CGPoint(x: 29, y: 24))
        p.closeSubpath()
        return p
    }()

    /// The two-leaf sprout of the icon. Stem and leaves are joined: drawn as one path of overlapping parts that run in
    /// opposite directions, the overlap would stay empty
    public static let sprout: Path = {
        let stem = Path(roundedRect: CGRect(x: 48, y: 17, width: 4, height: 10), cornerRadius: 2)
        var p = Path()
        p.move(to: CGPoint(x: 50, y: 19))
        p.addQuadCurve(to: CGPoint(x: 29, y: 6), control: CGPoint(x: 46, y: 2))
        p.addQuadCurve(to: CGPoint(x: 50, y: 19), control: CGPoint(x: 33, y: 23))
        p.closeSubpath()
        p.move(to: CGPoint(x: 50, y: 19))
        p.addQuadCurve(to: CGPoint(x: 66, y: 9), control: CGPoint(x: 53, y: 6))
        p.addQuadCurve(to: CGPoint(x: 50, y: 19), control: CGPoint(x: 63, y: 22))
        p.closeSubpath()
        return p.union(stem)
    }()
}

/// Draws one pose. `ground` = the middle of the island's top on the canvas, `unit` = points per design unit
public enum PuppetArt {
    /// Where the body touches the ground
    static let ground: CGFloat = 92
    static let palm: CGFloat = 16.5

    /// `reaching` = whether to draw hands that come out of the screen; a window of their own can show them beyond the page's edge
    public static func draw(_ pose: PuppetPose, _ colors: PuppetColors, in canvas: GraphicsContext, ground at: CGPoint, unit: CGFloat, walk: CGFloat = 90,
                            reaching: Bool = true) {
        var c = canvas
        c.translateBy(x: at.x, y: at.y)
        c.scaleBy(x: unit, y: unit)
        c.translateBy(x: -50, y: -ground)

        // Feet first, then the body, the island in front of a sitting body, hands on top of everything
        var me = c
        me.translateBy(x: pose.x, y: -pose.lift)
        roll(pose, &me)
        if pose.legs > 0.02 || pose.roll != 0 {
            island(pose, colors, c, walk: walk, front: false)
            legs(pose, colors, me)
        }
        // Head and face lean by the full angle; the body bends and its bottom stays where it sits
        var lean = me
        lean.translateBy(x: hinge.x, y: hinge.y)
        lean.rotate(by: .degrees(pose.tilt))
        lean.translateBy(x: -hinge.x, y: -hinge.y)
        var b = lean
        b.translateBy(x: 50, y: ground)
        b.scaleBy(x: 1 / sqrt(max(0.3, pose.stretch)), y: pose.stretch)
        b.translateBy(x: -50, y: -ground)
        for side in ScreenSide.allCases { arm(pose, side, colors, me, behind: true) }
        sprout(pose, colors, b)
        let outline = body(pose)
        me.stroke(outline, with: .color(colors.rim), lineWidth: 2)
        me.fill(outline, with: .color(colors.body))
        face(pose, colors, b)
        if pose.legs <= 0.98, pose.roll == 0 {
            // Sitting: the island hides the body's bottom. It fades out of the way while the feet come out
            var f = c
            f.opacity = Double(1 - clamp(pose.legs * 1.6 + max(0, pose.lift - pose.leanLift - 1) * 0.12, 0, 1))
            island(pose, colors, f, walk: walk, front: true)
        }
        for side in ScreenSide.allCases where reaching || pose.arm(side).near <= Self.beyond { arm(pose, side, colors, me, behind: false) }
        notes(pose, colors, me)
    }

    /// A small hand for buttons and the score, filling a square
    public static func icon(_ t: Throw, _ colors: PuppetColors, in c: GraphicsContext, _ size: CGSize) {
        let k = size.height * (t == .rock ? 0.46 : 0.40)
        hand(.thrown(t, .right), at: CGPoint(x: size.width * 0.5, y: size.height * (t == .rock ? 0.86 : 0.93)), size: k, colors, c)
    }

    /// From here on a hand is drawn in front of everything
    public static let beyond: CGFloat = 0.36

    /// Only the hands that come out of the screen
    public static func drawReaching(_ pose: PuppetPose, _ colors: PuppetColors, in canvas: GraphicsContext, ground at: CGPoint, unit: CGFloat) {
        var c = canvas
        c.translateBy(x: at.x, y: at.y)
        c.scaleBy(x: unit, y: unit)
        c.translateBy(x: pose.x - 50, y: -ground - pose.lift)
        roll(pose, &c)
        for side in ScreenSide.allCases where pose.arm(side).near > Self.beyond { arm(pose, side, colors, c, behind: false) }
    }

    private static func roll(_ pose: PuppetPose, _ c: inout GraphicsContext) {
        guard pose.roll != 0 else { return }
        c.translateBy(x: 50, y: ground - Puppet.girth)
        c.rotate(by: .degrees(pose.roll))
        c.translateBy(x: -50, y: Puppet.girth - ground)
    }

    /// What head and body turn around
    static let hinge = CGPoint(x: 50, y: 80)

    /// `IslanderOutline.body`, stretched and bent: everything from the cheeks up turns, the bottom doesn't
    private static func body(_ pose: PuppetPose) -> Path {
        let wide = 1 / sqrt(max(0.3, pose.stretch))
        func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let p = CGPoint(x: 50 + (x - 50) * wide, y: ground - (ground - y) * pose.stretch), t = clamp((94 - y) / 8, 0, 1)
            let bent = t * t * (3 - 2 * t), k = bent + (1 - bent) * pose.stiff
            return p + (p.rotated(pose.tilt, around: hinge) - p) * k
        }
        var p = Path()
        p.move(to: P(50, 24))
        p.addCurve(to: P(86, 70), control1: P(71, 24), control2: P(86, 45))
        p.addCurve(to: P(50, 94), control1: P(86, 86), control2: P(76, 94))
        p.addCurve(to: P(14, 70), control1: P(24, 94), control2: P(14, 86))
        p.addCurve(to: P(50, 24), control1: P(14, 45), control2: P(29, 24))
        p.closeSubpath()
        return p
    }

    // MARK: Island

    /// `M -17 115 C -11 99 18 90 50 90 C 82 90 111 99 117 115 Z`, pulled wider when there is walking to do
    private static func island(_ pose: PuppetPose, _ colors: PuppetColors, _ c: GraphicsContext, walk: CGFloat, front: Bool) {
        let w = pose.island * walk
        var p = Path()
        p.move(to: CGPoint(x: -17 - w, y: 115))
        p.addCurve(to: CGPoint(x: 50 - w * 0.75, y: 90), control1: CGPoint(x: -11 - w, y: 99), control2: CGPoint(x: 18 - w, y: 90))
        p.addLine(to: CGPoint(x: 50 + w * 0.75, y: 90))
        p.addCurve(to: CGPoint(x: 117 + w, y: 115), control1: CGPoint(x: 82 + w, y: 90), control2: CGPoint(x: 111 + w, y: 99))
        p.closeSubpath()
        c.fill(p, with: .color(colors.island))
        c.stroke(p, with: .linearGradient(Gradient(colors: [colors.edge, colors.edge.opacity(0.15)]),
                                          startPoint: CGPoint(x: 50, y: 90), endPoint: CGPoint(x: 50, y: 115)), lineWidth: 0.7)
        // Its own small shadow, smaller the higher it is
        if !front {
            let r = 26 * (1 - clamp(pose.lift / 160, 0, 0.7))
            c.fill(Path(ellipseIn: CGRect(x: 50 + pose.x - r, y: 92.5, width: 2 * r, height: 4.5)), with: .color(.black.opacity(0.35)))
        }
    }

    // MARK: Legs

    private static func legs(_ pose: PuppetPose, _ colors: PuppetColors, _ c: GraphicsContext) {
        let k = pose.legs
        for side in ScreenSide.allCases {
            // Feet go round one after the other: forwards on the ground, back through the air
            let phase = pose.stride * .pi + (side == .left ? 0 : .pi)
            let step = cos(phase) * 8 * pose.walking, up = max(0, sin(phase)) * 6 * pose.walking
            let hip = CGPoint(x: 50 + side.sign * 13, y: 86)
            let foot = CGPoint(x: 50 + side.sign * 14 + step, y: 90 + 13 * k - up)
            var p = Path()
            p.move(to: hip)
            p.addQuadCurve(to: foot, control: CGPoint(x: (hip.x + foot.x) / 2 + step * 0.3, y: (hip.y + foot.y) / 2))
            c.stroke(p, with: .color(colors.body), style: StrokeStyle(lineWidth: 7.5, lineCap: .round))
            let shoe = CGRect(x: foot.x - 7 + side.sign * 2, y: foot.y - 3.6, width: 14, height: 7.6)
            c.fill(Path(roundedRect: shoe, cornerRadius: 3.8, style: .continuous), with: .color(colors.shade))
        }
    }

    // MARK: Sprout

    private static func sprout(_ pose: PuppetPose, _ colors: PuppetColors, _ c: GraphicsContext) {
        var s = c
        s.translateBy(x: 50 + pose.yaw * 0.10, y: 25)
        s.rotate(by: .degrees(pose.sprout + pose.yaw * 0.12))
        s.scaleBy(x: 1 - abs(pose.yaw) / 160, y: 1 - pose.asleep * 0.12)
        s.translateBy(x: -50, y: -25)
        s.fill(IslanderOutline.sprout, with: .color(colors.sprout))
    }

    // MARK: Face

    /// A point on the front of the head, `dx` beside and `y` level with the middle, after turning and nodding: like dots on a ball
    private static func onHead(_ dx: CGFloat, _ y: CGFloat, _ pose: PuppetPose) -> (p: CGPoint, squeeze: CGFloat) {
        let r: CGFloat = 35, a = asin(clamp(dx / r, -1, 1)), t = a + pose.yaw * 0.85 * .pi / 180
        return (CGPoint(x: 50 + r * sin(t), y: y + 26 * sin(pose.pitch * .pi / 180)), max(0, cos(t)) / max(0.2, cos(a)))
    }

    private static func face(_ pose: PuppetPose, _ colors: PuppetColors, _ c: GraphicsContext) {
        let line = StrokeStyle(lineWidth: 2.8, lineCap: .round, lineJoin: .round)
        if pose.blush > 0.02 {
            for side in ScreenSide.allCases {
                let (p, q) = onHead(side.sign * 23.5, 74, pose)
                c.fill(Path(ellipseIn: CGRect(x: p.x - 5.5 * q, y: p.y - 3, width: 11 * q, height: 6)), with: .color(colors.blush.opacity(0.42 * Double(pose.blush))))
            }
        }
        for side in ScreenSide.allCases {
            let (e, q) = onHead(side.sign * 13, 64, pose)
            guard q > 0.12 else { continue }
            let lid = side == .left ? pose.eyeLeft : pose.eyeRight
            var arc = Path()
            // A puzzled face goes before any mood
            switch pose.think > 0.3 ? .calm : pose.mood {
            case .happy:
                arc.move(to: CGPoint(x: e.x - 6 * q, y: e.y + 2.5))
                arc.addQuadCurve(to: CGPoint(x: e.x + 6 * q, y: e.y + 2.5), control: CGPoint(x: e.x, y: e.y - 8))
                c.stroke(arc, with: .color(colors.ink), style: line)
            case .sleepy:
                closed(&arc, e, q)
                c.stroke(arc, with: .color(colors.ink), style: line)
            case .squeezed:
                let s = side.sign
                arc.move(to: CGPoint(x: e.x + s * 5 * q, y: e.y - 5))
                arc.addLine(to: CGPoint(x: e.x - s * 4 * q, y: e.y))
                arc.addLine(to: CGPoint(x: e.x + s * 5 * q, y: e.y + 5))
                c.stroke(arc, with: .color(colors.ink), style: line)
            case .dizzy:
                let turn = pose.clock * 7 * Double(side.sign)
                for i in 0 ... 40 {
                    let a = Double(i) / 40 * 4.2 * .pi, r = 0.6 + Double(i) / 40 * 7
                    let p = CGPoint(x: e.x + CGFloat(cos(a + turn) * r) * q, y: e.y + CGFloat(sin(a + turn) * r))
                    if i == 0 { arc.move(to: p) } else { arc.addLine(to: p) }
                }
                c.stroke(arc, with: .color(colors.ink), style: StrokeStyle(lineWidth: 1.9, lineCap: .round))
            case .wink where side == .right:
                closed(&arc, e, q)
                c.stroke(arc, with: .color(colors.ink), style: line)
            default:
                let big: CGFloat = pose.mood == .surprised ? 1.18 : 1
                eye(e, q, lid * big, pose, colors, c)
            }
        }
        mouth(pose, colors, c)
    }

    private static func closed(_ p: inout Path, _ e: CGPoint, _ q: CGFloat) {
        p.move(to: CGPoint(x: e.x - 6 * q, y: e.y))
        p.addQuadCurve(to: CGPoint(x: e.x + 6 * q, y: e.y), control: CGPoint(x: e.x, y: e.y + 5))
    }

    private static func eye(_ e: CGPoint, _ q: CGFloat, _ lid: CGFloat, _ pose: PuppetPose, _ colors: PuppetColors, _ c: GraphicsContext) {
        let at = CGPoint(x: e.x + pose.gaze.x * 3.4 * q, y: e.y + pose.gaze.y * 3.2)
        guard lid > 0.16 else {
            var arc = Path()
            closed(&arc, CGPoint(x: at.x, y: at.y + 1), q)
            c.stroke(arc, with: .color(colors.ink), style: StrokeStyle(lineWidth: 2.8, lineCap: .round))
            return
        }
        let ry = 8.6 * lid, rx = 6.5 * (lid > 1 ? 1 + (lid - 1) * 0.5 : 1) * q
        // The lid comes down from above: the lower edge stays nearly where it is
        let cy = at.y + (8.6 - min(8.6, ry)) * 0.55
        c.fill(Path(ellipseIn: CGRect(x: at.x - rx, y: cy - ry, width: 2 * rx, height: 2 * ry)), with: .color(colors.ink))
        if lid > 0.45 {
            let g = CGPoint(x: at.x - 2.2 * q + pose.gaze.x * 0.8, y: cy - ry * 0.40)
            c.fill(Path(ellipseIn: CGRect(x: g.x - 2.2 * q, y: g.y - 2.2, width: 4.4 * q, height: 4.4)), with: .color(colors.glint))
        }
    }

    private static func mouth(_ pose: PuppetPose, _ colors: PuppetColors, _ c: GraphicsContext) {
        var (m, q) = onHead(0, 78, pose)
        if pose.think > 0.3 {
            // A small mouth pulled to one side, a little wavy: "hm"
            m.x += pose.ponder * 4 * pose.think
            var p = Path()
            p.move(to: CGPoint(x: m.x - 4.6 * q, y: m.y + 1.2))
            p.addCurve(to: CGPoint(x: m.x + 4.6 * q, y: m.y - 0.6), control1: CGPoint(x: m.x - 1.6 * q, y: m.y - 3.4), control2: CGPoint(x: m.x + 1.2 * q, y: m.y + 3.6))
            c.stroke(p, with: .color(colors.ink.opacity(0.85)), style: StrokeStyle(lineWidth: 2.3, lineCap: .round))
            return
        }
        let sad = pose.mood == .sad || pose.mood == .dizzy
        let o = pose.mood == .surprised ? max(0.35, pose.mouthOpen) : pose.mouthOpen
        let s = pose.smile, w = (3.2 + 3.0 * s + 2.2 * o) * q * (1 - 0.45 * pose.pucker)
        if pose.tongue > 0.06 {
            // Out over the lower lip: a soft rounded shape with a line down its middle, below a small open mouth
            let t = pose.tongue, w = (5.4 + 1.6 * s + 1.2 * o) * q, h = 2.6 + 7 * o, top = m.y - 2.2
            var p = Path()
            p.move(to: CGPoint(x: m.x - w, y: top))
            p.addQuadCurve(to: CGPoint(x: m.x + w, y: top), control: CGPoint(x: m.x, y: top - 1.2))
            p.addCurve(to: CGPoint(x: m.x - w, y: top), control1: CGPoint(x: m.x + w * 0.95, y: top + h * 1.5), control2: CGPoint(x: m.x - w * 0.95, y: top + h * 1.5))
            p.closeSubpath()
            c.fill(p, with: .color(colors.ink))
            let half = w * 0.66, long = h * 0.45 + 3.5 + 9 * t, lean = pose.tongueX * 5 * t * q, y0 = top + 1.1
            var g = Path()
            g.move(to: CGPoint(x: m.x - half, y: y0 + 0.6))
            g.addQuadCurve(to: CGPoint(x: m.x + half, y: y0 + 0.6), control: CGPoint(x: m.x, y: y0 - 0.5))
            g.addCurve(to: CGPoint(x: m.x + lean, y: y0 + long), control1: CGPoint(x: m.x + half * 1.12 + lean * 0.3, y: y0 + long * 0.55), control2: CGPoint(x: m.x + half * 0.92 + lean, y: y0 + long))
            g.addCurve(to: CGPoint(x: m.x - half, y: y0 + 0.6), control1: CGPoint(x: m.x - half * 0.92 + lean, y: y0 + long), control2: CGPoint(x: m.x - half * 1.12 + lean * 0.3, y: y0 + long * 0.55))
            g.closeSubpath()
            c.fill(g, with: .color(colors.lick))
            var line = Path()
            line.move(to: CGPoint(x: m.x + lean * 0.15, y: y0 + 1.8))
            line.addQuadCurve(to: CGPoint(x: m.x + lean * 0.75, y: y0 + long * 0.68), control: CGPoint(x: m.x + lean * 0.3, y: y0 + long * 0.4))
            c.stroke(line, with: .color(colors.tongue.opacity(0.75)), style: StrokeStyle(lineWidth: 1.1, lineCap: .round))
            return
        }
        if o < 0.35, pose.pucker > 0.3 {
            // A small round mouth
            let r = 1.7 + 0.9 * pose.pucker + 4 * o
            c.fill(Path(ellipseIn: CGRect(x: m.x - r * q, y: m.y - r * 0.9, width: 2 * r * q, height: 2.2 * r)), with: .color(colors.ink.opacity(0.9)))
            return
        }
        if o < 0.07 {
            var p = Path()
            p.move(to: CGPoint(x: m.x - w, y: m.y - (sad ? -1.5 : 0.5)))
            p.addQuadCurve(to: CGPoint(x: m.x + w, y: m.y - (sad ? -1.5 : 0.5)), control: CGPoint(x: m.x, y: m.y + (sad ? -2.5 : 3.6 + 2.6 * s)))
            c.stroke(p, with: .color(colors.ink.opacity(0.85)), style: StrokeStyle(lineWidth: 2.1, lineCap: .round))
            return
        }
        // Open: the top edge stays, the jaw goes down as far as the person's
        let h = 2.4 + 12.5 * o, top = m.y - 1.5 - 1.5 * o
        var p = Path()
        p.move(to: CGPoint(x: m.x - w, y: top + 1.2 * (1 - s)))
        p.addQuadCurve(to: CGPoint(x: m.x + w, y: top + 1.2 * (1 - s)), control: CGPoint(x: m.x, y: top - 1.8 * (1 - s) + 0.8 * s))
        p.addCurve(to: CGPoint(x: m.x - w, y: top + 1.2 * (1 - s)), control1: CGPoint(x: m.x + w * 1.05, y: top + h * 1.25), control2: CGPoint(x: m.x - w * 1.05, y: top + h * 1.25))
        p.closeSubpath()
        c.fill(p, with: .color(colors.ink))
        if o > 0.25 {
            var t = c
            t.clip(to: p)
            t.fill(Path(ellipseIn: CGRect(x: m.x - w * 0.75, y: top + h * 0.62, width: w * 1.5, height: h * 0.8)), with: .color(colors.tongue))
        }
    }

    // MARK: Arms and hands

    private static func arm(_ pose: PuppetPose, _ side: ScreenSide, _ colors: PuppetColors, _ c: GraphicsContext, behind: Bool) {
        let a = pose.arm(side)
        guard a.out > 0.03 else { return }
        let s = side.sign
        // The root sits on the leaning body
        let root = CGPoint(x: 50 + s * 31 / sqrt(max(0.4, pose.stretch)), y: ground - (ground - 72) * pose.stretch).rotated(pose.tilt, around: hinge)
        let wrist = CGPoint(x: root.x + (a.hand.x - root.x) * a.out, y: root.y + (a.hand.y - root.y) * a.out)
        // The elbow hangs outwards and down, more so the nearer the hand is
        let d = wrist - root, slack = max(0, 46 - d.length) * 0.75
        let elbow = CGPoint(x: (root.x + wrist.x) / 2 + s * slack * 0.8, y: (root.y + wrist.y) / 2 + 5 + slack * 0.45)
        var p = Path()
        p.move(to: root)
        p.addQuadCurve(to: wrist, control: elbow)
        if behind {
            // Under the body, so the shoulder grows out of it without a seam
            c.stroke(p, with: .color(colors.body), style: StrokeStyle(lineWidth: 8, lineCap: .round))
            return
        }
        let size = palm * min(1, a.out * 1.5) * (1 + a.pop * 0.7)
        if a.near > 0.02 {
            // Towards the person: arm and hand get bigger the closer they come, and throw a shadow on what is behind them
            let big = 1 + a.near * (1.1 + a.near)
            var f = c
            f.addFilter(.shadow(color: .black.opacity(0.42 * Double(min(1, a.near))), radius: 2 + 9 * a.near, x: 0, y: 3 + 9 * a.near))
            f.drawLayer { l in
                // The end is a circle of its own: joined into one path, the arm was lost
                for (w, color) in [(4.7, colors.shade), (4, colors.body)] as [(CGFloat, Color)] {
                    l.fill(taper(root, elbow, wrist, w, w * big), with: .color(color))
                    l.fill(Path(ellipseIn: CGRect(x: wrist.x - w * big, y: wrist.y - w * big, width: 2 * w * big, height: 2 * w * big)), with: .color(color))
                }
                hand(a.shape, at: wrist, size: size * big, colors, l)
                creases(a.shape, at: wrist, size: size * big, Double(clamp((a.near - 0.45) * 2.5, 0, 1)), colors, l)
            }
            if a.clap > 0.02 { rays(a, wrist, size * big, colors, c) }
            return
        }
        // In front of the body the arm needs an edge to be seen; it starts a bit away from the shoulder
        let front = p.trimmedPath(from: 0.22, to: 1)
        c.stroke(front, with: .color(colors.shade), style: StrokeStyle(lineWidth: 9.4, lineCap: .round))
        c.stroke(p.trimmedPath(from: 0.05, to: 1), with: .color(colors.body), style: StrokeStyle(lineWidth: 8, lineCap: .round))
        hand(a.shape, at: wrist, size: size, colors, c)
    }

    /// An arm that is `from` thick (half its width) at the shoulder and `to` at the wrist
    private static func taper(_ a: CGPoint, _ b: CGPoint, _ d: CGPoint, _ from: CGFloat, _ to: CGFloat) -> Path {
        var left: [CGPoint] = [], right: [CGPoint] = []
        for i in 0 ... 14 {
            let t = CGFloat(i) / 14, u = 1 - t
            let p = a * (u * u) + b * (2 * u * t) + d * (t * t), v = (b - a) * u + (d - b) * t
            let n = CGPoint(x: -v.y, y: v.x) * (1 / max(0.001, v.length)), w = from + (to - from) * t * t
            left.append(p + n * w)
            right.append(p - n * w)
        }
        var p = Path()
        p.addLines(left + right.reversed())
        p.closeSubpath()
        return p
    }

    /// The lines of an open palm: only seen from close
    private static func creases(_ h: HandShape, at wrist: CGPoint, size k: CGFloat, _ seen: Double, _ colors: PuppetColors, _ c: GraphicsContext) {
        guard seen > 0.02, HandSign(h).fingers >> 1 == 0b1111, abs(h.points[5].x - h.points[17].x) > 0.45, h.points[9].y < -0.6 else { return }
        func P(_ a: Int, _ b: Int, _ t: CGFloat, _ up: CGFloat) -> CGPoint {
            let p = h.points[a] + (h.points[b] - h.points[a]) * t
            return CGPoint(x: wrist.x + p.x * up * k, y: wrist.y + p.y * up * k)
        }
        var p = Path()
        p.move(to: P(5, 17, 0.02, 0.80))
        p.addQuadCurve(to: P(5, 17, 0.98, 0.78), control: P(5, 17, 0.5, 0.64))
        p.move(to: P(5, 17, -0.05, 0.70))
        p.addQuadCurve(to: P(5, 17, 0.42, 0.16), control: P(5, 17, 0.62, 0.62))
        c.stroke(p, with: .color(colors.shade.opacity(0.55 * seen)), style: StrokeStyle(lineWidth: k * 0.045, lineCap: .round))
    }

    /// Their hands met
    private static func rays(_ a: PuppetPose.Arm, _ wrist: CGPoint, _ k: CGFloat, _ colors: PuppetColors, _ c: GraphicsContext) {
        let mid = wrist + a.shape.points[9] * (k * 0.8), t = 1 - a.clap
        for i in 0 ..< 10 {
            let r = CGFloat(i) * 36 * .pi / 180, from = k * (1.35 + 0.9 * sqrt(t)), to = from + k * 0.55 * a.clap
            var p = Path()
            p.move(to: CGPoint(x: mid.x + cos(r) * from, y: mid.y + sin(r) * from))
            p.addLine(to: CGPoint(x: mid.x + cos(r) * to, y: mid.y + sin(r) * to))
            c.stroke(p, with: .color(colors.sprout.opacity(Double(min(1, a.clap * 1.5)))), style: StrokeStyle(lineWidth: k * 0.11 * a.clap + 0.6, lineCap: .round))
        }
    }

    /// Five fingers from the joints: straight ones behind the palm, folded ones over it
    static func hand(_ h: HandShape, at wrist: CGPoint, size k: CGFloat, _ colors: PuppetColors, _ c: GraphicsContext) {
        guard k > 0.5 else { return }
        func P(_ i: Int) -> CGPoint { CGPoint(x: wrist.x + h.points[i].x * k, y: wrist.y + h.points[i].y * k) }
        let w = k * 0.36, edge = k * 0.085
        func finger(_ f: Int) -> Path {
            let j = (0 ..< 4).map { P(1 + f * 4 + $0) }
            var p = Path()
            p.move(to: j[0])
            p.addLine(to: CGPoint(x: (j[0].x + j[1].x) / 2, y: (j[0].y + j[1].y) / 2))
            p.addQuadCurve(to: CGPoint(x: (j[1].x + j[2].x) / 2, y: (j[1].y + j[2].y) / 2), control: j[1])
            p.addQuadCurve(to: j[3], control: j[2])
            return p
        }
        func stroke(_ f: Int) {
            let p = finger(f), width = w * (f == 0 ? 1.12 : f == 4 ? 0.88 : 1)
            c.stroke(p, with: .color(colors.shade), style: StrokeStyle(lineWidth: width + 2 * edge, lineCap: .round, lineJoin: .round))
            c.stroke(p, with: .color(colors.body), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        }
        let out = FingerReading(h).out, sign = (1 ... 4).map { out[$0] > 0.5 }
        // Straight fingers, little one first, so the index finger lies on top
        for f in (1 ... 4).reversed() where sign[f - 1] { stroke(f) }
        let thumb = out[0] > 0.5
        if thumb { stroke(0) }
        // The palm, slightly smaller than the joints because of its thick round edge
        var palm = Path()
        let ring = [0, 1, 5, 9, 13, 17].map(P), mid = CGPoint(x: ring.map(\.x).reduce(0, +) / 6, y: ring.map(\.y).reduce(0, +) / 6)
        for (i, p) in ring.enumerated() {
            let q = CGPoint(x: mid.x + (p.x - mid.x) * 0.86, y: mid.y + (p.y - mid.y) * 0.86)
            if i == 0 { palm.move(to: q) } else { palm.addLine(to: q) }
        }
        palm.closeSubpath()
        let round = StrokeStyle(lineWidth: w * 1.05, lineCap: .round, lineJoin: .round)
        c.stroke(palm, with: .color(colors.shade), style: StrokeStyle(lineWidth: w * 1.05 + 2 * edge, lineCap: .round, lineJoin: .round))
        // Finger bases again over the palm's outline: no line across them
        for f in 1 ... 4 where sign[f - 1] {
            c.stroke(finger(f).trimmedPath(from: 0, to: 0.55), with: .color(colors.body), style: StrokeStyle(lineWidth: w * 0.96, lineCap: .round))
        }
        c.stroke(palm, with: .color(colors.body), style: round)
        c.fill(palm, with: .color(colors.body))
        for f in 1 ... 4 where !sign[f - 1] { stroke(f) }
        if !thumb { stroke(0) }
        // The thumb's root melts into the palm
        c.stroke(finger(0).trimmedPath(from: 0, to: 0.4), with: .color(colors.body), style: StrokeStyle(lineWidth: w * 1.1, lineCap: .round))
    }

    // MARK: Dots and letters

    private static func notes(_ pose: PuppetPose, _ colors: PuppetColors, _ c: GraphicsContext) {
        if pose.think > 0.02 {
            // Growing dots, up and away from the head
            for i in 0 ..< 3 {
                let beat = max(0, sin(pose.clock * 8 - Double(i) * 1.1)), n = CGFloat(i)
                let r = (2.1 + 1.0 * n) * pose.think * CGFloat(0.85 + 0.25 * beat)
                let at = CGPoint(x: 57 + n * 9.5, y: 1 - n * 5.5 - CGFloat(beat) * 1.8)
                c.fill(Path(ellipseIn: CGRect(x: at.x - r, y: at.y - r, width: 2 * r, height: 2 * r)),
                       with: .color(colors.note.opacity((0.6 + 0.4 * beat) * Double(pose.think))))
            }
        }
        if pose.idea > 0.02 {
            // Rays that shoot out and thin away
            let t = 1 - pose.idea, near = 5 + 9 * sqrt(t), far = near + 7 * pose.idea
            for i in 0 ..< 5 {
                let a = CGFloat(-150 + i * 30) * .pi / 180
                var p = Path()
                p.move(to: CGPoint(x: 50 + cos(a) * near * 1.5, y: 2 + sin(a) * near))
                p.addLine(to: CGPoint(x: 50 + cos(a) * far * 1.5, y: 2 + sin(a) * far))
                c.stroke(p, with: .color(colors.sprout.opacity(Double(min(1, pose.idea * 1.6)))), style: StrokeStyle(lineWidth: 2.6 * pose.idea + 0.6, lineCap: .round))
            }
        }
        if pose.asleep > 0.02 {
            for i in 0 ..< 3 {
                let t = (pose.clock * 0.32 + Double(i) / 3).truncatingRemainder(dividingBy: 1)
                let s = 3 + 4.5 * CGFloat(t), at = CGPoint(x: 74 + CGFloat(t) * 17 + CGFloat(sin(t * 6)) * 2, y: 26 - CGFloat(t) * 26)
                var z = Path()
                z.move(to: at)
                z.addLine(to: CGPoint(x: at.x + s, y: at.y))
                z.addLine(to: CGPoint(x: at.x, y: at.y + s))
                z.addLine(to: CGPoint(x: at.x + s, y: at.y + s))
                c.stroke(z, with: .color(colors.note.opacity(sin(t * .pi) * 0.8 * Double(pose.asleep))), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
        }
    }
}
