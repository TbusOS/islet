import CoreGraphics
import CoreML
import CoreVideo
import Foundation

// MARK: - One face: 478 points and what it is doing (DESIGN.md §28)
//
// `FacePoints` and `FaceLooks` are the face models of Google's MediaPipe (Apache License 2.0), converted to Core ML; as with
// the hands only the models are used, on this device. Vision's own face points nearly always move both eyes together,
// so a wink got lost; these models judge each eye by itself.

/// Follows one face from frame to frame. Use it from one queue
final class FaceTracker {
    private let points: PieceModel
    private let looks: MLModel
    private let input: MLMultiArray
    private var last: TurnedBox?
    /// Where it was lost, and for how many frames. The general search doesn't find faces tipped far to the side
    private var lost: (box: TurnedBox, frames: Int)?

    init?() {
        let how = MLModelConfiguration()
        how.computeUnits = .cpuOnly // so small that sending it elsewhere would take longer
        guard let p = PieceModel("FacePoints", size: 256),
              let url = PlayModels.url("FaceLooks"),
              let looks = try? MLModel(contentsOf: url, configuration: how),
              let input = try? MLMultiArray(shape: [1, 146, 2], dataType: .float32) else { return nil }
        points = p
        self.looks = looks
        self.input = input
    }

    var following: Bool { last != nil }

    /// `found` = the face box of the general search, in pixels: a new face, or the check that it is still the right one
    func read(_ image: CVPixelBuffer, found: (box: CGRect, turn: CGFloat)?) -> BodyFrame.Face? {
        let size = CGSize(width: CVPixelBufferGetWidth(image), height: CVPixelBufferGetHeight(image))
        if let (found, turn) = found {
            let here = CGPoint(x: found.midX, y: found.midY)
            // Someone nearer, or it slipped off
            if let l = last, (l.center - here).length > found.height * 0.7 || l.side < found.height * 0.9 || l.side > found.height * 3 { last = nil }
            if last == nil {
                // The search's box ends at the eyebrows
                let up = CGPoint(x: 0, y: -found.height * 0.12).rotated(turn * 180 / .pi)
                last = locate(image, TurnedBox(center: here + up, side: found.height * 1.9, turn: turn)).map(Self.box)
            }
        }
        if last == nil, let l = lost {
            var box = l.box
            box.turn = [-0.75, 0.75, 0][l.frames % 3]
            box.side *= 1.15
            last = locate(image, box).map(Self.box)
            lost = l.frames < 45 ? (l.box, l.frames + 1) : nil
        }
        guard var box = last, var p = locate(image, box) else {
            if let l = last { lost = (l, 0) }
            last = nil
            return nil
        }
        lost = nil
        // A head that moved far since the last frame was cut out crooked: once more, straight
        var next = Self.box(p)
        for _ in 0 ..< 2 where abs(next.turn - box.turn) > 0.12 || (next.center - box.center).length > box.side * 0.08 || abs(next.side / box.side - 1) > 0.15 {
            guard let again = locate(image, next) else { break }
            (box, p) = (next, again)
            next = Self.box(p)
        }
        last = next
        return face(p, size)
    }

    private func locate(_ image: CVPixelBuffer, _ box: TurnedBox) -> [SIMD3<Double>]? {
        guard let out = points.run(image, box), let v = out.featureValue(for: "points")?.multiArrayValue, v.count == 1434,
              let there = out.featureValue(for: "presence")?.multiArrayValue, there[0].doubleValue > 0 else { return nil }
        // The depth grows away from the camera, in the same unit
        let k = Double(box.side) / 256
        return (0 ..< 478).map { i in
            let q = box.out(CGFloat(v[i * 3].doubleValue / 256), CGFloat(v[i * 3 + 1].doubleValue / 256))
            return SIMD3(Double(q.x), Double(q.y), v[i * 3 + 2].doubleValue * k)
        }
    }

    /// One and a half times the points' extent, turned with the eyes
    private static func box(_ p: [SIMD3<Double>]) -> TurnedBox {
        let turn = atan2(p[263].y - p[33].y, p[263].x - p[33].x), c = cos(-turn), s = sin(-turn)
        var x0 = Double.infinity, x1 = -x0, y0 = x0, y1 = -x0
        for q in p {
            let x = q.x * c - q.y * s, y = q.x * s + q.y * c
            (x0, x1, y0, y1) = (min(x0, x), max(x1, x), min(y0, y), max(y1, y))
        }
        let mx = (x0 + x1) / 2, my = (y0 + y1) / 2
        let center = CGPoint(x: mx * cos(turn) - my * sin(turn), y: mx * sin(turn) + my * cos(turn))
        return TurnedBox(center: center, side: CGFloat(max(x1 - x0, y1 - y0) * 1.5), turn: CGFloat(turn))
    }

    /// The points the expression model was made for
    private static let used = [
        0, 1, 4, 5, 6, 7, 8, 10, 13, 14, 17, 21, 33, 37, 39, 40, 46, 52, 53, 54, 55, 58, 61, 63,
        65, 66, 67, 70, 78, 80, 81, 82, 84, 87, 88, 91, 93, 95, 103, 105, 107, 109, 127, 132, 133, 136, 144, 145,
        146, 148, 149, 150, 152, 153, 154, 155, 157, 158, 159, 160, 161, 162, 163, 168, 172, 173, 176, 178, 181, 185, 191, 195,
        197, 234, 246, 249, 251, 263, 267, 269, 270, 276, 282, 283, 284, 285, 288, 291, 293, 295, 296, 297, 300, 308, 310, 311,
        312, 314, 317, 318, 321, 323, 324, 332, 334, 336, 338, 356, 361, 362, 365, 373, 374, 375, 377, 378, 379, 380, 381, 382,
        384, 385, 386, 387, 388, 389, 390, 397, 398, 400, 402, 405, 409, 415, 454, 466, 468, 469, 470, 471, 472, 473, 474, 475,
        476, 477,
    ]
    private enum Look: Int {
        case browInnerUp = 3, blinkLeft = 9, blinkRight = 10, wideLeft = 21, wideRight = 22, jawOpen = 25, pucker = 38, smileLeft = 44, smileRight = 45
    }

    private func face(_ p: [SIMD3<Double>], _ size: CGSize) -> BodyFrame.Face? {
        for (i, n) in Self.used.enumerated() {
            input[i * 2] = NSNumber(value: Float(p[n].x))
            input[i * 2 + 1] = NSNumber(value: Float(p[n].y))
        }
        guard let given = try? MLDictionaryFeatureProvider(dictionary: ["points": MLFeatureValue(multiArray: input)]),
              let s = try? looks.prediction(from: given).featureValue(for: "scores")?.multiArrayValue, s.count == 52 else { return nil }
        func look(_ l: Look) -> CGFloat { CGFloat(s[l.rawValue].doubleValue) }
        func at(_ i: Int) -> CGPoint { CGPoint(x: p[i].x, y: p[i].y) }

        // The middle and height of the face from eyebrows to chin, in mirror coordinates
        let top = at(9), chin = at(152), h = (chin - top).length
        let mid = (top + chin) * 0.5
        var f = BodyFrame.Face(center: CGPoint(x: 1 - mid.x / size.width, y: mid.y / size.height), height: h / size.height)
        // Which way the face looks: across the cheeks and from chin to forehead, in space
        let across = p[454] - p[234], up = p[10] - p[152]
        f.roll = -CGFloat(atan2(p[263].y - p[33].y, p[263].x - p[33].x) * 180 / .pi)
        f.yaw = CGFloat(atan2(-across.z, (across.x * across.x + across.y * across.y).squareRoot()) * 180 / .pi)
        f.pitch = CGFloat(atan2(-up.z, (up.x * up.x + up.y * up.y).squareRoot()) * 180 / .pi)
        // The person's right eye is on the mirror's right
        f.blinkLeft = look(.blinkLeft)
        f.blinkRight = look(.blinkRight)
        f.wide = max((look(.wideLeft) + look(.wideRight)) / 2, look(.browInnerUp) * 0.6)
        f.smiling = (look(.smileLeft) + look(.smileRight)) / 2
        f.pucker = look(.pucker)
        f.mouthOpen = (at(13) - at(14)).length / max(1, (at(78) - at(308)).length)
        // The irises between the corners of the eyes, with the head's tilt taken out
        func inside(_ iris: Int, _ a: Int, _ b: Int) -> CGPoint {
            let w = max(1, (at(a) - at(b)).length), d = (at(iris) - (at(a) + at(b)) * 0.5).rotated(f.roll)
            return CGPoint(x: -d.x / (w / 2), y: d.y / (w / 2))
        }
        f.gaze = (inside(468, 33, 133) + inside(473, 362, 263)) * 0.5
        return f
    }
}
