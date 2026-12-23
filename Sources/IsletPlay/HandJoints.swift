import CoreGraphics
import CoreVideo
import Foundation

// MARK: - The joints of one hand (DESIGN.md §28)
//
// `HandJoints.mlmodelc` is the hand model of Google's MediaPipe (Apache License 2.0), converted to Core ML. Only the
// model is used, not Google's software around it: it runs on this device and talks to nobody.
// On 648 labelled photos it gets all five fingers right clearly more often than Vision's own joints do (96% to 89%).

extension TurnedBox {
    /// The joints that move little when fingers bend: the box is measured on them alone, as MediaPipe does
    static let steady = [0, 1, 2, 3, 5, 6, 9, 10, 13, 14, 17, 18]

    /// Around the joints of the last frame: twice their extent, a little towards the fingers
    init?(around p: [CGPoint]) {
        guard p.count == HandShape.count else { return nil }
        let knuckles = CGPoint(x: (p[5].x + p[13].x) / 4 + p[9].x / 2, y: (p[5].y + p[13].y) / 4 + p[9].y / 2)
        self.init(Self.steady.map { p[$0] }, wrist: p[0], knuckles: knuckles)
    }

    init?(_ p: [CGPoint], wrist: CGPoint, knuckles: CGPoint) {
        guard p.count > 4 else { return nil }
        let turn = atan2(knuckles.x - wrist.x, -(knuckles.y - wrist.y))
        let c = cos(-turn), s = sin(-turn)
        let q = p.map { CGPoint(x: $0.x * c - $0.y * s, y: $0.x * s + $0.y * c) }
        let xs = q.map(\.x), ys = q.map(\.y)
        let w = xs.max()! - xs.min()!, h = ys.max()! - ys.min()!
        let mid = CGPoint(x: (xs.max()! + xs.min()!) / 2, y: (ys.max()! + ys.min()!) / 2 - 0.1 * h)
        let side = max(w, h) * 2
        guard side > 24, side.isFinite else { return nil }
        self.init(center: CGPoint(x: mid.x * cos(turn) - mid.y * sin(turn), y: mid.x * sin(turn) + mid.y * cos(turn)), side: side, turn: turn)
    }

    /// Where a hand should be at the end of a forearm
    init?(elbow: CGPoint, wrist: CGPoint) {
        let d = wrist - elbow, n = d.length
        guard n > 24 else { return nil }
        self.init(center: wrist + d * 0.34, side: n * 1.7, turn: atan2(d.x, -d.y))
    }
}

/// What the model says about one crop
struct HandReading: Sendable {
    /// Pixels in the picture
    var points: [CGPoint]
    /// Metres around the middle of the hand, turned as in the crop
    var world: [SIMD3<Float>]
    /// 0...1: is there a hand at all
    var presence: Float
    /// 0...1: 1 = the person's right hand (in a picture that is not mirrored)
    var right: Float
}

/// Runs the model. Use it from one queue
final class HandJoints {
    private let model: PieceModel

    init?() {
        guard let m = PieceModel("HandJoints", size: 224) else { return nil }
        model = m
    }

    func read(_ image: CVPixelBuffer, _ box: TurnedBox) -> HandReading? {
        guard let out = model.run(image, box),
              let joints = out.featureValue(for: "joints")?.multiArrayValue, joints.count == 63,
              let world = out.featureValue(for: "world")?.multiArrayValue, world.count == 63,
              let presence = out.featureValue(for: "presence")?.multiArrayValue,
              let handed = out.featureValue(for: "handed")?.multiArrayValue else { return nil }
        return HandReading(
            points: (0 ..< 21).map { box.out(CGFloat(joints[$0 * 3].doubleValue) / 224, CGFloat(joints[$0 * 3 + 1].doubleValue) / 224) },
            world: (0 ..< 21).map { SIMD3(world[$0 * 3].floatValue, world[$0 * 3 + 1].floatValue, world[$0 * 3 + 2].floatValue) },
            presence: presence[0].floatValue, right: handed[0].floatValue)
    }
}

/// Follows up to two hands from frame to frame. Where one was is where the model looks next, so a hand is not lost when
/// the general search misses a frame, and it keeps its side: every frame votes on whether it is a left or a right hand
final class HandTracker {
    struct Candidate {
        var box: TurnedBox
        var wrist: CGPoint
        /// Its size; nil for a guess from the arm
        var palm: CGFloat?
        /// Vision's word on the side; nil for a guess from the arm
        var side: ScreenSide?
    }

    private struct Trail {
        var id: Int
        var box: TurnedBox
        var reading: HandReading
        /// Positive = right
        var vote: Double = 0
        var age = 0
        var before: CGPoint
        /// 0...1: how often the general search sees a hand here too. Folds in a shirt look like a hand to the model now and then,
        /// but the search confirms those in 10 to 17% of the pictures and real hands in 50 to 100%
        var trust: Double
        /// `presence`, evened out: 0.93 and more for real hands, 0.55 to 0.86 for folds
        var sure: Float
        /// Pictures since it was last seen
        var lost = 0
    }

    private let model: HandJoints
    private var trails: [Trail] = []
    /// Hands that have just slipped away, by blur or behind something. Found again nearby they are the same hand: whoever watches
    /// their fingers doesn't have to start over
    private var gone: [Trail] = []
    private var next = 1
    /// How sure the model has to be that a crop shows a hand
    private let least: Float = 0.55
    /// Less is enough for one that has been followed for a while
    private let still: Float = 0.35

    init?() {
        guard let m = HandJoints() else { return nil }
        model = m
    }

    var full: Bool { trails.count >= 2 }

    /// Looks where the hands of the last frame were
    func follow(_ image: CVPixelBuffer) {
        gone = gone.compactMap { var t = $0; t.lost += 1; return t.lost > 12 ? nil : t }
        trails = trails.compactMap { old in
            var t = old
            func look(_ at: TurnedBox) -> (HandReading, TurnedBox)? {
                guard let r = model.read(image, at), r.presence > (old.age > 5 && old.trust > 0.45 ? still : least), let box = TurnedBox(around: r.points),
                      // A box that jumps in size has slipped off the hand
                      box.side < old.box.side * 1.9, box.side > old.box.side * 0.5 else { return nil }
                return (r, box)
            }
            // Not where it was heading: once more around where it was, and wider
            var wider = TurnedBox(around: old.reading.points) ?? old.box
            wider.side *= 1.35
            guard let (r, box) = look(old.box) ?? look(wider) else {
                gone.append(old)
                return nil
            }
            t.age += 1
            t.vote = max(-6, min(6, t.vote * 0.97 + Double(r.right - 0.5)))
            // A fast hand: look a bit further on
            let moved = r.points[9] - t.before
            t.before = r.points[9]
            t.reading = r
            t.sure += (r.presence - t.sure) * 0.15
            t.box = box
            let ahead = moved * 0.6
            if ahead.length < box.side * 0.35 { t.box.center = t.box.center + ahead }
            return t
        }
        // Both on the same hand: the older one stays
        if trails.count == 2, Self.same(trails[0].reading.points, trails[1].reading.points) {
            trails.remove(at: trails[0].age >= trails[1].age ? 1 : 0)
        }
    }

    /// New hands, and the general search's word on the known ones
    func add(_ found: [Candidate], _ image: CVPixelBuffer, searched: Bool = true) {
        var confirmed: Set<Int> = []
        defer {
            if searched { for i in trails.indices { trails[i].trust += ((confirmed.contains(trails[i].id) ? 1 : 0) - trails[i].trust) * 0.12 } }
            trails.removeAll { $0.trust < 0.25 && $0.sure < 0.9 }
        }
        for c in found {
            if let i = trails.firstIndex(where: { (c.box.center - $0.box.center).length < min(c.box.side, $0.box.side) * 0.28 }) {
                if c.palm != nil { confirmed.insert(trails[i].id) }
                if let s = c.side { trails[i].vote = max(-6, min(6, trails[i].vote + Double(s.sign))) }
                continue
            }
            guard trails.count < 2, let first = model.read(image, c.box), first.presence > (c.palm == nil ? 0.8 : least), var box = TurnedBox(around: first.points) else { continue }
            var r = first
            // The first box is rough: once more with a good one
            if let again = model.read(image, box), again.presence > least, let b = TurnedBox(around: again.points) { (r, box) = (again, b) }
            guard !trails.contains(where: { Self.same($0.reading.points, r.points) }) else { continue }
            let vote = (c.side.map { Double($0.sign) * 1.5 } ?? 0) + Double(r.right - 0.5)
            // One that slipped away a moment ago, unless it is clearly the other hand
            let near = gone.indices.filter { i in
                let g = gone[i]
                return (g.reading.points[9] - r.points[9]).length < g.box.side * (0.5 + 0.12 * CGFloat(g.lost))
                    && box.side < g.box.side * 1.8 && box.side > g.box.side * 0.55 && !(vote * g.vote < 0 && abs(vote) > 1 && abs(g.vote) > 2)
            }.min { (gone[$0].reading.points[9] - r.points[9]).length < (gone[$1].reading.points[9] - r.points[9]).length }
            if let near {
                let g = gone.remove(at: near)
                trails.append(Trail(id: g.id, box: box, reading: r, vote: max(-6, min(6, g.vote + vote)), age: g.age, before: r.points[9], trust: g.trust, sure: g.sure))
                if c.palm != nil { confirmed.insert(g.id) }
            } else {
                trails.append(Trail(id: next, box: box, reading: r, vote: vote, before: r.points[9], trust: c.palm == nil ? 0.4 : 0.6, sure: r.presence))
                if c.palm != nil { confirmed.insert(next) }
                next += 1
            }
        }
    }

    private static func same(_ a: [CGPoint], _ b: [CGPoint]) -> Bool {
        let size = max(HandShape.palm(a), HandShape.palm(b))
        return (a[0] - b[0]).length < size * 0.5 && (a[9] - b[9]).length < size * 0.5
    }

    /// In mirror coordinates
    func hands(_ size: CGSize) -> [BodyFrame.Hand] {
        // One that has only just turned up has to be clear, or seen again
        trails.filter { $0.sure > 0.9 || $0.age > 2 && $0.trust > 0.5 || $0.age > 12 }.map { t in
            var h = BodyFrame.Hand(points: t.reading.points.map { CGPoint(x: 1 - $0.x / size.width, y: $0.y / size.height) },
                                   side: abs(t.vote) < 0.2 ? nil : t.vote > 0 ? .right : .left, id: t.id, sure: CGFloat(min(1, abs(t.vote) / 2)))
            h.world = t.reading.world.map { SIMD3(-$0.x, $0.y, $0.z) }
            return h
        }
    }

    /// Someone else's hands are let go
    func keep(_ mine: (CGPoint, CGFloat) -> Bool) { trails.removeAll { !mine($0.reading.points[0], HandShape.palm($0.reading.points)) } }
}
