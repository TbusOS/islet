import CoreGraphics
import Foundation
import simd

// MARK: - Which fingers are out, from the joints (DESIGN.md §31)
//
// Three very small networks (94 numbers in, 32 in the middle, one answer per finger); their mean counts. They were trained on
// made-up hands (scripts/train_fingers.py), so no photo of anybody went into them. A reading takes a few microseconds.

struct FingerNet: Sendable {
    static let shared = FingerNet()

    private static let inputs = 94, middle = 32, nets = 3
    private let numbers: [Float]

    private init?() {
        guard let url = PlayModels.url("Fingers", "bin"), let d = try? Data(contentsOf: url),
              d.count == Self.nets * (Self.inputs * Self.middle + Self.middle + Self.middle * 5 + 5) * 4 else { return nil }
        numbers = d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }

    /// How much each finger seems to be out, thumb first; above 0 = out, before the limits in `FingerReading`
    func read(_ h: HandShape, _ world: [SIMD3<Float>], _ side: ScreenSide) -> [Float]? {
        guard world.count == HandShape.count, h.points.count == HandShape.count else { return nil }
        let x = Self.measures(h.points, world, side)
        var out = [Float](repeating: 0, count: 5), at = 0
        numbers.withUnsafeBufferPointer { n in
            for _ in 0 ..< Self.nets {
                let a = at, c = a + Self.inputs * Self.middle, b = c + Self.middle, d = b + Self.middle * 5
                for j in 0 ..< Self.middle {
                    var v = n[c + j]
                    for i in 0 ..< Self.inputs { v += x[i] * n[a + i * Self.middle + j] }
                    if v > 0 { for k in 0 ..< 5 { out[k] += v * n[b + j * 5 + k] } }
                }
                for k in 0 ..< 5 { out[k] += n[d + k] }
                at = d + 5
            }
        }
        return out.map { $0 / Float(Self.nets) }
    }

    /// The same numbers as `measures` in scripts/train_fingers.py, in the same order: the joints along the hand's own axes (a left
    /// hand turned into a right one), how far each fingertip is from everything that matters, and the same in the picture
    static func measures(_ points: [CGPoint], _ world: [SIMD3<Float>], _ side: ScreenSide) -> [Float] {
        let flip = Float(side.sign)
        let w = world.map { v -> SIMD3<Float> in let q = v - world[0]; return SIMD3(q.x * flip, q.y, q.z) }
        let size = length(w[9]) + 1e-6
        func unit(_ v: SIMD3<Float>) -> SIMD3<Float> { v / (length(v) + 1e-9) }
        let y = unit(w[5] + w[9] + w[13] + w[17]), a = w[5] - w[17], x = unit(a - y * dot(a, y)), z = cross(x, y)
        let q = w.map { SIMD3(dot($0, x), dot($0, y), dot($0, z)) / size }
        var out: [Float] = []
        out.reserveCapacity(inputs)
        for v in q[1...] { out += [v.x, v.y, v.z] }
        for i in 0 ..< 5 {
            let b = i * 4 + 1, u = q[b + 1] - q[b], v = q[b + 3] - q[b + 2]
            out += [length(q[b + 3] - q[0]) - length(q[b + 1] - q[0]), length(q[b + 3] - q[b]),
                    i > 0 ? length(q[b + 3] - q[4]) : length(q[4] - q[14]), dot(u, v) / (length(u) * length(v) + 1e-9)]
        }
        var p = points.map { SIMD2(Float($0.x - points[0].x) * flip, Float($0.y - points[0].y)) }
        let k = max(length(p[9]), 1.2 * length(p[5] - p[17]), 1e-6)
        p = p.map { $0 / k }
        for i in 0 ..< 5 {
            let b = i * 4 + 1
            out += [length(p[b + 3]) - length(p[b + 1]), length(p[b + 3] - p[b])]
        }
        let depth = w.map(\.z)
        out += [length(p[4] - p[8]), length(p[4] - p[14]), length(p[4] - p[5]), (depth.max()! - depth.min()!) / size]
        return out
    }
}
