import CoreGraphics
import Foundation

// MARK: - A recording of points, never of pictures (DESIGN.md §31)
//
// What the detectors found, one line of text per frame. It can be read again through the same rules as the live camera: that is
// how a movement that was misunderstood is looked at, and how the rules are checked against people instead of made-up hands.

public enum Take {
    private struct Line: Codable {
        /// Seconds; the picture's width ÷ height
        var t: Double, a: Double
        var f: [Int]?, l: [Int]?, r: [Int]?, b: [Int]?
        var h: [Hand]?
    }
    private struct Hand: Codable {
        /// Side (-1, 0 = unknown, 1), number, how sure; joints in the picture and in space
        var s: Int, i: Int, c: Int
        var p: [Int]
        var w: [Int]?
    }
    private static let none = -99_999

    private static func n(_ v: CGFloat, _ k: CGFloat = 10_000) -> Int { v.isFinite ? Int((v * k).rounded()) : none }
    private static func xy(_ p: CGPoint?) -> [Int] { p.map { [n($0.x), n($0.y)] } ?? [none, none] }
    private static func arm(_ a: BodyFrame.Arm) -> [Int]? {
        a.shoulder == nil && a.elbow == nil && a.wrist == nil ? nil : xy(a.shoulder) + xy(a.elbow) + xy(a.wrist) + [n(a.sure)]
    }

    public static func line(_ f: BodyFrame) -> Data {
        var o = Line(t: (f.time * 10_000).rounded() / 10_000, a: (Double(f.aspect) * 10_000).rounded() / 10_000)
        o.f = f.face.map { [n($0.center.x), n($0.center.y), n($0.height), n($0.roll, 100), n($0.yaw, 100), n($0.pitch, 100)] + xy($0.gaze)
            + [n($0.blinkLeft), n($0.blinkRight), n($0.wide), n($0.smiling), n($0.pucker), n($0.mouthOpen), n($0.tongue), n($0.tongueX)] }
        (o.l, o.r) = (arm(f.left), arm(f.right))
        if f.hip != nil || f.knee != nil { o.b = xy(f.hip) + xy(f.knee) }
        if !f.hands.isEmpty {
            o.h = f.hands.map { h in
                Hand(s: h.side?.rawValue ?? 0, i: h.id, c: n(h.sure), p: h.points.flatMap { [n($0.x), n($0.y)] },
                     w: h.world.isEmpty ? nil : h.world.flatMap { v in [v.x, v.y, v.z].map { n(CGFloat($0), 100_000) } })
            }
        }
        var d = (try? JSONEncoder().encode(o)) ?? Data()
        d.append(0x0A)
        return d
    }

    /// Lines that can't be read are left out: the last one may be half written
    public static func frames(_ data: Data) -> [BodyFrame] {
        let json = JSONDecoder()
        return data.split(separator: 0x0A).compactMap { part in
            guard let o = try? json.decode(Line.self, from: part) else { return nil }
            func v(_ i: Int, _ k: CGFloat = 10_000) -> CGFloat { CGFloat(i) / k }
            func pt(_ a: [Int], _ i: Int) -> CGPoint? { a[i] == none ? nil : CGPoint(x: v(a[i]), y: v(a[i + 1])) }
            func arm(_ a: [Int]?) -> BodyFrame.Arm {
                guard let a, a.count == 7 else { return .init(sure: 0) }
                return .init(shoulder: pt(a, 0), elbow: pt(a, 2), wrist: pt(a, 4), sure: v(a[6]))
            }
            var f = BodyFrame(time: o.t, aspect: CGFloat(o.a), left: arm(o.l), right: arm(o.r))
            if let a = o.f, a.count >= 14 {
                var face = BodyFrame.Face(center: CGPoint(x: v(a[0]), y: v(a[1])), height: v(a[2]), roll: v(a[3], 100), yaw: v(a[4], 100),
                                          pitch: v(a[5], 100), gaze: pt(a, 6), blinkLeft: v(a[8]), blinkRight: v(a[9]), smiling: v(a[11]), mouthOpen: v(a[13]))
                (face.wide, face.pucker) = (v(a[10]), v(a[12]))
                if a.count >= 16 { (face.tongue, face.tongueX) = (v(a[14]), v(a[15])) }
                f.face = face
            }
            if let b = o.b, b.count == 4 { (f.hip, f.knee) = (pt(b, 0), pt(b, 2)) }
            f.hands = (o.h ?? []).compactMap { h in
                guard h.p.count == HandShape.count * 2 else { return nil }
                var out = BodyFrame.Hand(points: stride(from: 0, to: h.p.count, by: 2).map { CGPoint(x: v(h.p[$0]), y: v(h.p[$0 + 1])) },
                                         side: ScreenSide(rawValue: h.s), id: h.i, sure: v(h.c))
                if let w = h.w, w.count == HandShape.count * 3 {
                    out.world = stride(from: 0, to: w.count, by: 3).map { SIMD3(Float(w[$0]), Float(w[$0 + 1]), Float(w[$0 + 2])) / 100_000 }
                }
                return out
            }
            return f
        }
    }
}
