import CoreGraphics
import Foundation
import IsletPlay

// People who play rock paper scissors as they really do, sitting close to a laptop (DESIGN.md §31): often no shoulders in the
// picture, strokes of uneven length and pace, a rebound at the bottom, a quick hand lost in a blur, fingers misread on the way,
// a fist that leaves the picture at the lower edge. Made up, but from numbers seen in a real session's log

struct Player {
    var dice: UInt64
    /// The face's height and the palm's length, in picture heights
    var face: CGFloat, palm: CGFloat
    var beat: Double
    /// Strokes in palm lengths; the lowest point in picture heights
    var deep: CGFloat, floor: CGFloat
    var strokes: Int
    var side: ScreenSide
    var sign: Throw
    /// The hand rests at the top before it starts, and comes back up a little after the last stroke
    var wait: Double, rebound: CGFloat
    /// Shoulders: never, now and then, always
    var shoulders: Int
    /// 0 a steady camera and good light ... 1 a dim room, where every quick hand is a blur
    var blur: Double

    init(_ seed: UInt64, strokes: Int = 3) {
        dice = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        (face, palm, beat, deep, floor, wait, rebound, blur) = (0, 0, 0, 0, 0, 0, 0, 0)
        (self.strokes, side, sign, shoulders) = (strokes, .right, .rock, 0)
        for _ in 0 ..< 8 { _ = roll() }
        face = CGFloat(roll(0.22, 0.46))
        palm = face * CGFloat(roll(0.40, 0.72))
        beat = roll(0.30, 0.75)
        deep = CGFloat(roll(0.8, 2.4))
        floor = CGFloat(roll(0.74, 1.02))
        side = roll() < 0.5 ? .left : .right
        sign = Throw(rawValue: Int(roll() * 3) % 3)!
        wait = roll(0.1, 0.9)
        rebound = CGFloat(roll(0, 0.35))
        shoulders = Int(roll() * 3)
        blur = roll()
    }

    mutating func roll() -> Double {
        dice ^= dice << 13; dice ^= dice >> 7; dice ^= dice << 17
        return Double(dice % 1_000_003) / 1_000_003
    }

    mutating func roll(_ a: Double, _ b: Double) -> Double { a + roll() * (b - a) }

    /// When the hand is shown, seconds from the start
    var shown: Double { 0.6 + wait + (Double(strokes) - 0.5) * beat }

    /// The whole round as frames, 30 a second, from `from`; ends a second and a half after the hand is shown
    mutating func frames(_ from: Double) -> [BodyFrame] {
        // Every stroke has its own pace and depth
        var marks: [(t: Double, y: CGFloat)] = [(0, floor + 0.35)]
        let top = floor - deep * palm
        marks.append((0.6, top))
        marks.append((0.6 + wait, top))
        var t = 0.6 + wait
        for i in 0 ..< strokes {
            let down = beat * roll(0.40, 0.55), up = beat - down
            t += down
            marks.append((t, floor + CGFloat(roll(-0.12, 0.12)) * palm))
            if i < strokes - 1 {
                t += up * roll(0.85, 1.15)
                marks.append((t, top + CGFloat(roll(-0.2, 0.2)) * deep * palm * 0.5))
            }
        }
        let end = t
        marks.append((t + 0.10, floor - rebound * palm))
        marks.append((t + 1.2, floor - rebound * palm * 0.8))
        marks.append((t + 1.6, floor + 0.5))
        func height(_ t: Double) -> CGFloat {
            guard let i = marks.lastIndex(where: { $0.t <= t }), i + 1 < marks.count else { return marks.last!.y }
            let (a, b) = (marks[i], marks[i + 1]), k = CGFloat((t - a.t) / max(0.001, b.t - a.t))
            return a.y + (b.y - a.y) * (1 - cos(k * .pi)) / 2
        }
        let aspect: CGFloat = 16.0 / 9, x0 = CGFloat(roll(0.42, 0.58)), y0 = floor - deep * palm * 0.5 < 0.5 ? 0.42 : CGFloat(roll(0.34, 0.46))
        let x = x0 + side.sign * (face * CGFloat(roll(0.75, 1.3))) / aspect
        let out: Set<Int> = sign == .rock ? [] : sign == .scissors ? [1, 2] : [0, 1, 2, 3, 4]
        let turn = CGFloat(roll(-35, 35)), sway = CGFloat(roll(-0.35, 0.35)), openAt = end - beat * roll(0.02, 0.22)
        var list: [BodyFrame] = [], body = roll() < 0.5, id = 1, gone = false
        for n in 0 ..< Int((end + 1.5) * 30) {
            let t = Double(n) / 30 + roll(-0.002, 0.002)
            var f = BodyFrame(time: from + t, aspect: aspect)
            f.left.sure = 0; f.right.sure = 0
            f.face = .init(center: CGPoint(x: x0 + CGFloat(roll(-0.003, 0.003)), y: y0 + CGFloat(roll(-0.003, 0.003))), height: face * CGFloat(roll(0.985, 1.015)))
            if roll() < 0.12 { body.toggle() }
            if shoulders == 2 || shoulders == 1 && body {
                f.left.shoulder = CGPoint(x: x0 - face * 0.85 / aspect, y: y0 + face * 1.15)
                f.right.shoulder = CGPoint(x: x0 + face * 0.85 / aspect, y: y0 + face * 1.15)
            }
            let y = height(t), speed = abs(height(t + 0.016) - height(t - 0.016)) / 0.032 / palm
            // Blurred: the quicker the likelier. Below the lower edge: gone as soon as half of it is
            let lost = roll() < blur * clampUnit((Double(speed) - 5) / 12) || y - palm * 0.4 > 0.99
            if !lost {
                if gone { id += 1; gone = false }
                var fingers = t > openAt ? out : []
                // On the way fingers are misread, most often one that seems to be out
                if speed > 4, roll() < 0.10 + 0.25 * blur { fingers.formSymmetricDifference([Int(roll() * 5) % 5]) }
                let shape = HandShape.make(fingers, turned: turn + CGFloat(roll(-4, 4)), side: side), k = palm * CGFloat(roll(0.90, 1.10))
                let w = CGPoint(x: x + sway * (y - floor) / aspect, y: y)
                f.hands = [.init(points: shape.points.map { CGPoint(x: w.x + ($0.x * k + CGFloat(roll(-0.02, 0.02)) * palm) / aspect, y: w.y + $0.y * k + CGFloat(roll(-0.02, 0.02)) * palm) },
                                 side: side, id: id)]
            } else if n > 0, roll() < 0.6 {
                gone = true
            }
            list.append(f)
        }
        return list
    }

    private func clampUnit(_ v: Double) -> Double { min(1, max(0, v)) }
}

/// `rounds` people, one after another. `warm` = they were invited, or are in the middle of a game
func tryPlayers(_ rounds: Int, strokes: Int, warm: Bool, seed: UInt64 = 1) -> (right: Int, wrong: Int, none: Int, why: [String]) {
    var right = 0, wrong = 0, none = 0, why: [String] = []
    for i in 0 ..< rounds {
        var p = Player(seed &* 1000 &+ UInt64(i), strokes: strokes), m = MirrorReader(), g = HandGames(), got: Throw?, bobs = 0
        g.warm = warm
        for f in p.frames(1) {
            for e in g.read(m.read(f)) {
                if case let .thrown(t, _) = e, got == nil { got = t }
                if case let .bob(n, _, _) = e { bobs = max(bobs, n) }
            }
        }
        if got == p.sign { right += 1 } else if got != nil { wrong += 1 } else { none += 1 }
        if got != p.sign {
            why.append("#\(i) \(p.sign)→\(got.map { "\($0)" } ?? "nothing, \(bobs) counted") beat \(String(format: "%.2f", p.beat)) deep \(String(format: "%.1f", Double(p.deep))) floor \(String(format: "%.2f", Double(p.floor))) palm \(String(format: "%.2f", Double(p.palm))) shoulders \(p.shoulders) blur \(String(format: "%.1f", p.blur))")
        }
    }
    return (right, wrong, none, why)
}
