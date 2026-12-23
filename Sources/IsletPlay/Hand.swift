import CoreGraphics
import Foundation
import simd

// MARK: - A hand with five fingers (DESIGN.md §28)
//
// The islander doesn't pick from a list of gestures: it draws the joints it saw, so any gesture can be copied.
// `HandSign` only says which fingers are out, to notice "this is a new gesture".

/// 21 joints: 0 wrist, then four per finger from the base to the tip (thumb 1–4, index 5–8, middle 9–12, ring 13–16,
/// little 17–20). The wrist is the origin, 1 = the palm's length, x to the right of the screen, y down
public struct HandShape: Equatable, Sendable {
    public static let count = 21
    public var points: [CGPoint]

    public init(points: [CGPoint]) { self.points = points }

    /// From joints in the picture; `aspect` = its width ÷ height
    public init?(picture p: [CGPoint], aspect: CGFloat) {
        guard p.count == Self.count else { return nil }
        let q = p.map { CGPoint(x: $0.x * aspect, y: $0.y) }
        let palm = Self.palm(q)
        guard palm > 0.004 else { return nil }
        points = q.map { ($0 - q[0]) * (1 / palm) }
    }

    /// The palm's length; its width stands in when the hand points at the camera and looks short
    static func palm(_ q: [CGPoint]) -> CGFloat {
        max((q[9] - q[0]).length, (q[5] - q[17]).length * 1.2, (q[5] - q[0]).length * 0.95)
    }

    func joint(_ finger: Int, _ n: Int) -> CGPoint { points[1 + finger * 4 + n] }

    var mirrored: HandShape { HandShape(points: points.map { CGPoint(x: -$0.x, y: $0.y) }) }

    func mixed(_ b: HandShape, _ k: CGFloat) -> HandShape {
        HandShape(points: zip(points, b.points).map { $0 + ($1 - $0) * k })
    }

    /// The way the palm points, in degrees clockwise from straight up
    var turn: CGFloat {
        let d = (joint(1, 0) + joint(2, 0) + joint(3, 0) + joint(4, 0)) * 0.25 - points[0]
        return atan2(d.x, -d.y) * 180 / .pi
    }

    /// The same gesture, easier to read: joints measured half bent or on top of each other look like a lump when drawn
    /// with thick fingers. The person's hand keeps its direction, how far it is turned to the side, and `1 - k` of its own shape
    func tidied(_ sign: HandSign, side: ScreenSide, by k: CGFloat) -> HandShape {
        var out = Set((0 ..< 5).filter { sign.fingers & (1 << UInt8($0)) != 0 })
        if sign.pinch { out.remove(0) }
        // From index to little finger: which way round it is seen (the back of a hand looks like the other hand's palm), and how narrow
        let across = (joint(4, 0) - joint(1, 0)).rotated(-turn).x
        let seen: ScreenSide = abs(across) < 0.2 ? side : across > 0 ? .right : .left
        let book = sign.own.map { Self.own($0, side: seen) } ?? Self.make(out, side: seen, pinch: sign.pinch)
        let lean = book.turn, narrow = clamp(abs(across) / 0.73, 0.62, 1)
        return mixed(HandShape(points: book.points.map {
            let p = $0.rotated(-lean)
            return CGPoint(x: p.x * narrow, y: p.y).rotated(turn)
        }), k)
    }

    // MARK: Hands the islander makes by itself (and the tests use)

    /// As a mirror shows a raised right hand, palm forward: thumb towards the middle. `out` = which fingers are straight
    public static func make(_ out: Set<Int>, turned: CGFloat = 0, side: ScreenSide = .right, pinch: Bool = false) -> HandShape {
        let bases = [CGPoint(x: -0.33, y: -0.97), CGPoint(x: -0.08, y: -1.0), CGPoint(x: 0.17, y: -0.95), CGPoint(x: 0.40, y: -0.82)]
        let lengths: [CGFloat] = [0.86, 0.96, 0.88, 0.70], fan: [CGFloat] = [-13, -3, 8, 21]
        var p = [CGPoint.zero]
        if pinch {
            p += [CGPoint(x: -0.32, y: -0.28), CGPoint(x: -0.60, y: -0.60), CGPoint(x: -0.74, y: -0.96), CGPoint(x: -0.70, y: -1.24)]
        } else if out.contains(0) {
            p += [CGPoint(x: -0.32, y: -0.25), CGPoint(x: -0.62, y: -0.48), CGPoint(x: -0.86, y: -0.68), CGPoint(x: -1.06, y: -0.86)]
        } else {
            p += [CGPoint(x: -0.32, y: -0.25), CGPoint(x: -0.44, y: -0.52), CGPoint(x: -0.22, y: -0.68), CGPoint(x: 0.02, y: -0.70)]
        }
        for i in 0 ..< 4 {
            let dir = CGPoint(x: 0, y: -1).rotated(fan[i]), b = bases[i], l = lengths[i]
            if pinch, i == 0 {
                p += [b, b + CGPoint(x: -0.20, y: -0.40), b + CGPoint(x: -0.40, y: -0.46), CGPoint(x: -0.66, y: -1.26)]
            } else if out.contains(i + 1) {
                p += [b, b + dir * (l * 0.46), b + dir * (l * 0.76), b + dir * l]
            } else {
                // Back beside itself, not exactly the way it came: a line that turns on the spot is drawn with a square end
                let aside = dir.rotated(90) * 0.035
                p += [b, b + dir * (l * 0.34), b + dir * (l * 0.18) + aside, b - dir * (l * 0.10) + aside]
            }
        }
        let shape = HandShape(points: p.map { $0.rotated(turned) })
        return side == .right ? shape : shape.mirrored
    }

    public static func open(_ side: ScreenSide) -> HandShape { make([0, 1, 2, 3, 4], side: side) }

    /// Seven: thumb, index and middle finger meet at their tips. Nine: the index finger is a hook
    static func own(_ o: HandSign.Own, side: ScreenSide) -> HandShape {
        var p = make([], side: .right).points
        switch o {
        case .seven:
            // A beak: the three run together to one point
            p[1...12] = [CGPoint(x: -0.32, y: -0.26), CGPoint(x: -0.70, y: -0.56), CGPoint(x: -1.00, y: -0.92), CGPoint(x: -1.20, y: -1.26),
                         CGPoint(x: -0.33, y: -0.97), CGPoint(x: -0.70, y: -1.26), CGPoint(x: -0.98, y: -1.38), CGPoint(x: -1.22, y: -1.42),
                         CGPoint(x: -0.08, y: -1.00), CGPoint(x: -0.42, y: -1.50), CGPoint(x: -0.82, y: -1.62), CGPoint(x: -1.20, y: -1.58)]
        case .nine:
            p[5...8] = [CGPoint(x: -0.33, y: -0.97), CGPoint(x: -0.46, y: -1.42), CGPoint(x: -0.76, y: -1.58), CGPoint(x: -0.94, y: -1.32)]
        }
        let shape = HandShape(points: p)
        return side == .right ? shape : shape.mirrored
    }

    static func thrown(_ t: Throw, _ side: ScreenSide) -> HandShape {
        make(t == .rock ? [] : t == .scissors ? [1, 2] : [0, 1, 2, 3, 4], side: side)
    }

    /// Held out to be shaken: seen from its edge, fingers together, forward and down, thumb on top
    static func offered(_ side: ScreenSide) -> HandShape {
        let p: [CGPoint] = [.zero, CGPoint(x: -0.28, y: -0.24), CGPoint(x: -0.52, y: -0.44), CGPoint(x: -0.80, y: -0.56), CGPoint(x: -1.10, y: -0.58)]
            + (0 ..< 4).flatMap { f -> [CGPoint] in
                let y = -0.24 + CGFloat(f) * 0.17, l: CGFloat = [0.90, 0.96, 0.90, 0.74][f]
                return [CGPoint(x: -0.92, y: y), CGPoint(x: -0.92 - l * 0.45, y: y + 0.03), CGPoint(x: -0.92 - l * 0.75, y: y + 0.07), CGPoint(x: -0.92 - l, y: y + 0.12)]
            }
        let shape = HandShape(points: p.map { $0.rotated(-68) })
        return side == .right ? shape : shape.mirrored
    }

    /// A gesture it has learned (`HandSign.lesson`), made from memory
    public static func remembered(_ lesson: Int, side: ScreenSide) -> HandShape {
        if let own = HandSign.Own(rawValue: lesson - HandSign.ownLesson) { return Self.own(own, side: side) }
        let out = Set((0 ..< 5).filter { lesson & (1 << $0) != 0 }), way = lesson >> 6
        // Upright, a thumb alone points up and inwards, an index finger alone straight up
        let turned: CGFloat = switch (out, way) {
        case ([0], 1): 50
        case ([0], 2): -40
        case ([0], 3): -130
        case ([1], 2): 90
        case ([1], 3): 180
        default: 0
        }
        return make(out, turned: turned, side: side, pinch: lesson & 32 != 0)
    }
}

/// How clearly each finger is out, 0...1 (0.5 = can't say), and whether thumb and index finger make a ring.
/// The limits were measured on 1980 photos of 1351 people showing 18 gestures (HaGRID; none of them is included here)
public struct FingerReading: Equatable, Sendable {
    public var out: [CGFloat]
    public var ring: CGFloat

    /// `world` = the same joints in space, if known: then the trained reader decides. With the picture alone, two measures per
    /// finger have to do
    public init(_ h: HandShape, world: [SIMD3<Float>] = [], side: ScreenSide = .right) {
        let p = h.points, k = max(0.01, HandShape.palm(p))
        func unit(_ v: CGPoint) -> CGPoint { v * (1 / max(0.0001, v.length)) }
        func along(_ v: CGPoint, _ way: CGPoint) -> CGFloat { v.x * way.x + v.y * way.y }
        func sure(_ s: CGFloat) -> CGFloat { clamp(0.5 + s * 0.5, 0, 1) }
        // The thumb: away from the ring finger's middle joint, where it lies when folded, and beside the palm, not across it
        let across = unit(p[5] - p[17])
        let thumb = ((p[4] - p[14]).length / k - 0.90) / 0.7 + (along(p[4] - p[5], across) / k - 0.24) / 0.7
        ring = clamp(0.5 + (0.42 - (p[4] - p[8]).length / k) / 0.3, 0, 1)
        if let v = FingerNet.shared?.read(h, world, side) {
            // The limits come from 3,000 labelled photos, tested on 6,000 of other people (DESIGN.md §31)
            func out(_ i: Int, _ limit: Float) -> CGFloat { CGFloat(1 / (1 + exp(-(v[i] - limit) / 1.6))) }
            let others = [out(1, 0.9), out(2, 2.8), out(3, 5.15), out(4, 4.1)]
            // A thumb beside a fist belongs to the fist; beside four fingers it is as much out as they are
            let open = clamp((others.min()! - 0.35) / 0.3, 0, 1)
            self.out = [out(0, -2.78) * open + sure(thumb - 0.14) * (1 - open)] + others
            return
        }
        out = [sure(thumb)]
        // The others: the tip further from the wrist than the middle joint, and well beyond the knuckle
        let further: [CGFloat] = [0.10, 0.22, 0.18, 0.25], beyond: [CGFloat] = [0.38, 0.50, 0.48, 0.48]
        for f in 1 ... 4 {
            let base = h.joint(f, 0), tip = h.joint(f, 3)
            let a = ((tip - p[0]).length - (h.joint(f, 1) - p[0]).length) / k - further[f - 1]
            let b = along(tip - base, unit(base - p[0])) / k - beyond[f - 1]
            out.append(sure(a / 0.5 + b / 0.7))
        }
    }

    /// As a hand that makes `sign` for sure
    mutating func settle(_ sign: HandSign) {
        guard sign.own == nil else { return }
        for i in 0 ..< 5 { out[i] = sign.fingers & (1 << UInt8(i)) != 0 ? 0.94 : 0.06 }
        ring = sign.pinch ? 1 : 0
        // A ring counts with the other three fingers out; its own two are neither here nor there
        if sign.pinch { (out[0], out[1]) = (0.5, 0.5) }
    }

    func mixed(_ b: FingerReading, _ k: CGFloat) -> FingerReading {
        var r = self
        for i in 0 ..< 5 { r.out[i] += (b.out[i] - r.out[i]) * k }
        r.ring += (b.ring - r.ring) * k
        return r
    }
}

/// Which fingers are out, whether thumb and index finger touch, and which way a lone finger points
public struct HandSign: Equatable, Hashable, Sendable {
    /// Bit 0 thumb ... bit 4 little finger
    public var fingers: UInt8
    public var pinch: Bool
    /// 0 up, 1 screen right, 2 down, 3 screen left; only for one finger or the thumb alone
    public var way: Int?
    /// A gesture that is more than which fingers are out; only known from what this person showed (`HandMemory`)
    public var own: Own?

    public static let open = HandSign(fingers: 0b11111, pinch: false, way: nil)

    init(fingers: UInt8, pinch: Bool, way: Int?, own: Own? = nil) { (self.fingers, self.pinch, self.way, self.own) = (fingers, pinch, way, own) }

    public init(_ h: HandShape) { self.init(FingerReading(h), h) }

    /// `before` = what this hand was a moment ago: a finger has to move clearly before it counts as changed
    public init(_ f: FingerReading, _ h: HandShape, before: HandSign? = nil) {
        var bits: UInt8 = 0
        for i in 0 ..< 5 {
            let was = before.map { $0.fingers & (1 << UInt8(i)) != 0 }
            if f.out[i] > (was == nil ? 0.5 : was! ? 0.40 : 0.60) { bits |= 1 << UInt8(i) }
        }
        // Touching tips are a ring only with the other three fingers out: a fist has them close too
        let ring = f.ring > (before?.pinch == true ? 0.35 : 0.5) && bits & 0b11100 == 0b11100
        if ring { bits &= ~UInt8(0b00011) }
        fingers = bits
        pinch = ring
        way = nil
        if bits == 0b00001 || bits == 0b00010 {
            let i = bits == 1 ? 0 : 1
            let d = h.joint(i, 3) - (i == 0 ? h.joint(0, 1) : h.joint(1, 0))
            way = abs(d.x) > abs(d.y) * (before?.way.map { $0 % 2 == 0 } == true ? 1.4 : 0.9) ? (d.x > 0 ? 1 : 3) : (d.y > 0 ? 2 : 0)
        }
    }

    /// The same gesture whichever hand makes it: what the islander remembers having learned
    public var lesson: Int {
        if let own { return Self.ownLesson + own.rawValue }
        return Int(fingers) | (pinch ? 32 : 0) | (way.map { $0 % 2 == 1 ? 1 : $0 }.map { ($0 + 1) << 6 } ?? 0)
    }

    /// Lessons from here on are `Own` ones
    static let ownLesson = 512

    /// For the log and the tests; copying doesn't need it
    public var name: String {
        if let own { return "\(own)" }
        if pinch { return "ok" }
        switch fingers {
        case 0: return "fist"
        case 0b00001: return way == 2 ? "thumb down" : way == 0 ? "thumb up" : "thumb"
        case 0b00010: return "one"
        case 0b00110: return "two"
        case 0b01110: return "three"
        case 0b11110: return "four"
        case 0b11111: return "open"
        case 0b10001: return "call me"
        case 0b10010: return "rock"
        case 0b10011: return "love you"
        case 0b00011: return "L"
        case 0b10000: return "little"
        case 0b00111: return "three (thumb)"
        default: return "fingers " + (0 ..< 5).map { fingers & (1 << UInt8($0)) != 0 ? "1" : "0" }.joined()
        }
    }
}
