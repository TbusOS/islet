import CoreVideo
import Foundation
import Vision

/// Finds the face, the body and the hands in one camera frame with Apple's Vision framework, on this device.
/// The frame is dropped right after; only the points in `BodyFrame` leave this class.
/// The three searches run side by side, so a frame costs about as much as the slowest one. Use it from one queue
public final class BodyReader {
    private let handlers = (0 ..< 3).map { _ in VNSequenceRequestHandler() }
    private let boxes = VNSequenceRequestHandler()
    /// How many bodies the last frame had: with company in the picture more hands are looked for, to pick the right ones
    private var company = 1

    public init() {}

    public func read(_ image: CVPixelBuffer, time: Double) -> BodyFrame {
        let size = CGSize(width: CVPixelBufferGetWidth(image), height: CVPixelBufferGetHeight(image))
        var frame = BodyFrame(time: time, aspect: size.width / max(1, size.height))
        let faces = VNDetectFaceLandmarksRequest()
        let bodies = VNDetectHumanBodyPoseRequest()
        let hands = VNDetectHumanHandPoseRequest()
        hands.maximumHandCount = company > 1 ? 6 : 2
        let handlers = handlers, boxes = boxes
        DispatchQueue.concurrentPerform(iterations: 3) { i in
            switch i {
            case 0:
                // Revision 3 of the box finder is the one that measures how far the head is turned and nodding
                let box = VNDetectFaceRectanglesRequest()
                box.revision = VNDetectFaceRectanglesRequestRevision3
                try? boxes.perform([box], on: image)
                guard let found = box.results, !found.isEmpty else { return }
                faces.inputFaceObservations = [found.max { $0.boundingBox.height < $1.boundingBox.height }!]
                try? handlers[0].perform([faces], on: image)
            case 1: try? handlers[1].perform([bodies], on: image)
            default: try? handlers[2].perform([hands], on: image)
            }
        }

        // Several people: the nearest one (the biggest face)
        let face = (faces.results ?? []).max { $0.boundingBox.height < $1.boundingBox.height }
        if let face { frame.face = Self.face(face, size: size) }
        let people = bodies.results ?? []
        let faceX = frame.face?.center.x
        let body = people.min { a, b in Self.distance(a, faceX) < Self.distance(b, faceX) }
        if let body { Self.fill(&frame, from: body) }
        frame.hands = (hands.results ?? []).compactMap(Self.hand)
        company = people.count
        if company > 1 { frame.hands = Self.own(frame.hands, in: frame) }
        return frame
    }

    /// Vision counts y from the bottom and x as the camera sees it; the mirror flips both
    private static func mirrored(_ p: CGPoint) -> CGPoint { CGPoint(x: 1 - p.x, y: 1 - p.y) }

    private static func joint(_ o: VNHumanBodyPoseObservation, _ name: VNHumanBodyPoseObservation.JointName, _ least: Float = 0.3) -> CGPoint? {
        guard let p = try? o.recognizedPoint(name), p.confidence >= least else { return nil }
        return mirrored(p.location)
    }

    private static func distance(_ o: VNHumanBodyPoseObservation, _ x: CGFloat?) -> CGFloat {
        guard let x, let n = joint(o, .neck, 0.1) ?? joint(o, .nose, 0.1) else { return 1 }
        return abs(n.x - x)
    }

    private static func fill(_ f: inout BodyFrame, from o: VNHumanBodyPoseObservation) {
        // In a mirror the person's left stays on the screen's left
        f.left = .init(shoulder: joint(o, .leftShoulder), elbow: joint(o, .leftElbow), wrist: joint(o, .leftWrist))
        f.right = .init(shoulder: joint(o, .rightShoulder), elbow: joint(o, .rightElbow), wrist: joint(o, .rightWrist))
        f.hip = joint(o, .root)
        if let a = joint(o, .leftKnee, 0.4), let b = joint(o, .rightKnee, 0.4) {
            f.knee = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        }
    }

    private static let handJoints: [VNHumanHandPoseObservation.JointName] = [
        .wrist, .thumbCMC, .thumbMP, .thumbIP, .thumbTip, .indexMCP, .indexPIP, .indexDIP, .indexTip,
        .middleMCP, .middlePIP, .middleDIP, .middleTip, .ringMCP, .ringPIP, .ringDIP, .ringTip,
        .littleMCP, .littlePIP, .littleDIP, .littleTip,
    ]

    private static func hand(_ o: VNHumanHandPoseObservation) -> BodyFrame.Hand? {
        guard let all = try? o.recognizedPoints(.all) else { return nil }
        let p = handJoints.compactMap { all[$0] }
        // A hand coming into the picture has joints without a position: wait until they are all there
        guard p.count == HandShape.count, p[0].confidence > 0.3, p.allSatisfy({ $0.confidence > 0.05 }),
              p.map(\.confidence).reduce(0, +) / Float(p.count) > 0.45 else { return nil }
        let side: ScreenSide? = switch o.chirality {
        case .left: .left
        case .right: .right
        default: nil
        }
        return .init(points: p.map { mirrored($0.location) }, side: side)
    }

    /// Someone else is in the picture: only hands at the end of this person's own arms count
    private static func own(_ hands: [BodyFrame.Hand], in f: BodyFrame) -> [BodyFrame.Hand] {
        guard let a = f.left.shoulder, let b = f.right.shoulder else { return [] }
        let near = abs(a.x - b.x) * f.aspect * 0.55
        return [f.left.wrist, f.right.wrist].compactMap { w in
            guard let w else { return nil }
            func away(_ h: BodyFrame.Hand) -> CGFloat { hypot((h.points[0].x - w.x) * f.aspect, h.points[0].y - w.y) }
            return hands.min { away($0) < away($1) }.flatMap { away($0) < near ? $0 : nil }
        }
    }

    private static func face(_ o: VNFaceObservation, size: CGSize) -> BodyFrame.Face {
        let box = o.boundingBox
        let center = mirrored(CGPoint(x: box.midX, y: box.midY))
        var out = BodyFrame.Face(center: center, height: box.height)
        // Vision's yaw grows towards the picture's right; in the mirror that is the left
        out.yaw = -CGFloat(o.yaw?.doubleValue ?? 0) * 180 / .pi
        out.pitch = CGFloat(o.pitch?.doubleValue ?? 0) * 180 / .pi
        guard let marks = o.landmarks else { return out }

        // Head tilt from the line between the eyes: finer than Vision's own roll, which comes in steps
        func points(_ r: VNFaceLandmarkRegion2D?) -> [CGPoint] { r?.pointsInImage(imageSize: size) ?? [] }
        func middle(_ p: [CGPoint]) -> CGPoint {
            CGPoint(x: p.map(\.x).reduce(0, +) / CGFloat(max(1, p.count)), y: p.map(\.y).reduce(0, +) / CGFloat(max(1, p.count)))
        }
        let a = points(marks.leftEye), b = points(marks.rightEye)
        guard a.count > 3, b.count > 3 else { return out }
        // By where they are, not by name: seen by the camera, the smaller x is on the mirror's right
        let (camLeft, camRight) = middle(a).x < middle(b).x ? (a, b) : (b, a)
        let l = middle(camLeft), r = middle(camRight)
        let slope = atan2(r.y - l.y, r.x - l.x)
        out.roll = slope * 180 / .pi

        /// Height ÷ width with the head's tilt taken out
        func ratio(_ p: [CGPoint]) -> CGFloat {
            let m = middle(p), c = cos(-slope), s = sin(-slope)
            let q = p.map { CGPoint(x: ($0.x - m.x) * c - ($0.y - m.y) * s, y: ($0.x - m.x) * s + ($0.y - m.y) * c) }
            let w = (q.map(\.x).max() ?? 0) - (q.map(\.x).min() ?? 0), h = (q.map(\.y).max() ?? 0) - (q.map(\.y).min() ?? 0)
            return h / max(1, w)
        }
        out.eyeRight = ratio(camLeft)
        out.eyeLeft = ratio(camRight)
        // Pupils inside the eyes, with the head's tilt taken out
        if let p1 = points(marks.leftPupil).first, let p2 = points(marks.rightPupil).first {
            let (pl, pr) = middle(a).x < middle(b).x ? (p1, p2) : (p2, p1)
            func inside(_ pupil: CGPoint, _ eye: [CGPoint]) -> CGPoint {
                let xs = eye.map(\.x), w = max(1, (xs.max() ?? 1) - (xs.min() ?? 0))
                let mid = CGPoint(x: ((xs.max() ?? 0) + (xs.min() ?? 0)) / 2, y: middle(eye).y)
                let d = (pupil - mid).rotated(-slope * 180 / .pi)
                return CGPoint(x: -d.x / (w / 2), y: -d.y / (w / 2))
            }
            out.gaze = (inside(pl, camLeft) + inside(pr, camRight)) * 0.5
        }
        let lips = points(marks.outerLips), inner = points(marks.innerLips)
        if lips.count > 3 {
            let w = (lips.map(\.x).max() ?? 0) - (lips.map(\.x).min() ?? 0)
            out.mouthWidth = w / max(1, hypot(r.x - l.x, r.y - l.y))
        }
        if inner.count > 3 { out.mouthOpen = ratio(inner) }
        return out
    }
}
