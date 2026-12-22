import CoreGraphics
import Foundation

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

    /// How straight a finger is: base to tip ÷ the length along its joints
    func straightness(_ f: Int) -> CGFloat {
        let a = joint(f, 0), b = joint(f, 1), c = joint(f, 2), d = joint(f, 3)
        return (d - a).length / max(0.001, (b - a).length + (c - b).length + (d - c).length)
    }

    /// How far the tip is from the wrist compared with the middle joint: below 1 = folded back
    func reach(_ f: Int) -> CGFloat { (joint(f, 3) - points[0]).length / max(0.001, (joint(f, 1) - points[0]).length) }

    /// Is the thumb out? Either its tip is far from the index finger's lower half, or it is at least a bit away and
    /// clearly beside the palm (not across it). Values measured on sign-alphabet clips of two people
    func thumbOut(_ was: Bool) -> Bool {
        let tip = joint(0, 3), base = joint(1, 0), little = joint(4, 0)
        let gap = min((tip - base).length, (tip - joint(1, 1)).length)
        let across = base - little, n = max(0.01, across.length)
        let beside = ((tip - base).x * across.x + (tip - base).y * across.y) / n
        guard straightness(0) > 0.85 else { return false }
        return gap > (was ? 0.62 : 0.76) || (gap > (was ? 0.24 : 0.30) && beside > (was ? 0.18 : 0.30))
    }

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
        let book = Self.make(out, side: seen, pinch: sign.pinch)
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
                p += [b, b + dir * (l * 0.34), b + dir * (l * 0.18), b - dir * (l * 0.10)]
            }
        }
        let shape = HandShape(points: p.map { $0.rotated(turned) })
        return side == .right ? shape : shape.mirrored
    }

    public static func open(_ side: ScreenSide) -> HandShape { make([0, 1, 2, 3, 4], side: side) }

    /// A gesture it has learned (`HandSign.lesson`), made from memory
    public static func remembered(_ lesson: Int, side: ScreenSide) -> HandShape {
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

/// Which fingers are out, whether thumb and index finger touch, and which way a lone finger points
public struct HandSign: Equatable, Hashable, Sendable {
    /// Bit 0 thumb ... bit 4 little finger
    public var fingers: UInt8
    public var pinch: Bool
    /// 0 up, 1 screen right, 2 down, 3 screen left; only for one finger or the thumb alone
    public var way: Int?

    public static let open = HandSign(fingers: 0b11111, pinch: false, way: nil)

    init(fingers: UInt8, pinch: Bool, way: Int?) { self.fingers = fingers; self.pinch = pinch; self.way = way }

    /// `before` = what this hand was a moment ago: a finger has to move clearly before it counts as changed
    public init(_ h: HandShape, before: HandSign? = nil) {
        var bits: UInt8 = 0
        func was(_ f: Int) -> Bool { before.map { $0.fingers & (1 << UInt8(f)) != 0 } ?? false }
        for f in 1 ... 4 {
            let reach = h.reach(f), straight = h.straightness(f)
            if was(f) ? (reach > 1.06 && straight > 0.88) : (reach > 1.14 && straight > 0.93) { bits |= 1 << UInt8(f) }
        }
        if h.thumbOut(was(0)) { bits |= 1 }
        let gap = (h.joint(0, 3) - h.joint(1, 3)).length
        // Touching tips count as a ring only when the index finger is bent and others are out: a fist has them close too
        let ring = gap < (before?.pinch == true ? 0.46 : 0.34) && bits & 0b00010 == 0 && bits & 0b11000 != 0
        if ring { bits &= ~UInt8(1) }
        fingers = bits
        pinch = ring
        way = nil
        if bits == 0b00001 || bits == 0b00010 {
            let f = bits == 1 ? 0 : 1
            let d = h.joint(f, 3) - (f == 0 ? h.joint(0, 1) : h.joint(1, 0))
            way = abs(d.x) > abs(d.y) * (before?.way.map { $0 % 2 == 0 } == true ? 1.4 : 0.9) ? (d.x > 0 ? 1 : 3) : (d.y > 0 ? 2 : 0)
        }
    }

    /// The same gesture whichever hand makes it: what the islander remembers having learned
    public var lesson: Int { Int(fingers) | (pinch ? 32 : 0) | (way.map { $0 % 2 == 1 ? 1 : $0 }.map { ($0 + 1) << 6 } ?? 0) }

    /// For the log and the tests; copying doesn't need it
    public var name: String {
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
