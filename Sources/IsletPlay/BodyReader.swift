import CoreVideo
import Foundation
import Vision

/// Finds the body in one camera frame with Apple's Vision framework, which also says where faces and hands are; the models
/// in `FacePoints` and `HandJoints` then read those closely. All of it on this device. The frame is dropped right after; only the points in `BodyFrame` leave this class.
/// The three searches run side by side, so a frame costs about as much as the slowest one. Use it from one queue
public final class BodyReader {
    private let handlers = (0 ..< 3).map { _ in VNSequenceRequestHandler() }
    /// How many bodies the last frame had: with company in the picture more hands are looked for, to pick the right ones
    private var company = 1
    private let hands: HandTracker?
    private let face: FaceTracker?
    private var count = 0

    public init() {
        hands = HandTracker()
        face = FaceTracker()
    }

    /// Whether the models could be loaded
    public var ready: Bool { hands != nil && face != nil }

    public func read(_ image: CVPixelBuffer, time: Double) -> BodyFrame {
        let size = CGSize(width: CVPixelBufferGetWidth(image), height: CVPixelBufferGetHeight(image))
        var frame = BodyFrame(time: time, aspect: size.width / max(1, size.height))
        let faces = VNDetectFaceRectanglesRequest()
        let bodies = VNDetectHumanBodyPoseRequest()
        let search = VNDetectHumanHandPoseRequest()
        search.maximumHandCount = company > 1 ? 6 : 4
        let handlers = handlers, hands = hands, face = face
        // What is being followed doesn't have to be searched for in every frame, only checked now and then
        count += 1
        let wantHands = hands.map { !$0.full } ?? true || count % 5 == 0
        let wantFace = face.map { !$0.following } ?? true || count % 7 == 0
        var seen: BodyFrame.Face?
        DispatchQueue.concurrentPerform(iterations: 4) { i in
            switch i {
            case 0:
                if wantFace { try? handlers[0].perform([faces], on: image) }
                // Several people: the nearest one (the biggest face)
                let near = (faces.results ?? []).max { $0.boundingBox.height < $1.boundingBox.height }
                seen = face?.read(image, found: near.map {
                    let b = $0.boundingBox
                    return (CGRect(x: b.minX * size.width, y: (1 - b.maxY) * size.height, width: b.width * size.width, height: b.height * size.height),
                            -CGFloat($0.roll?.doubleValue ?? 0))
                })
            case 1: try? handlers[1].perform([bodies], on: image)
            case 2: if wantHands { try? handlers[2].perform([search], on: image) }
            default: hands?.follow(image)
            }
        }
        frame.face = seen

        let people = bodies.results ?? []
        let faceX = frame.face?.center.x
        let body = people.min { a, b in Self.distance(a, faceX) < Self.distance(b, faceX) }
        if let body { Self.fill(&frame, from: body) }
        if let hands {
            var found = Self.candidates(search.results ?? [], frame, size)
            if people.count > 1 {
                // Someone else is in the picture: only hands at the end of this person's own arms count
                let ends = [frame.left, frame.right].compactMap { a in a.wrist.map { CGPoint(x: (1 - $0.x) * size.width, y: $0.y * size.height) } }
                let near: CGFloat = if let a = frame.left.shoulder, let b = frame.right.shoulder { abs(a.x - b.x) * size.width * 0.55 } else { 0 }
                func mine(_ p: CGPoint) -> Bool { ends.contains { ($0 - p).length < near } }
                hands.keep(mine)
                found.removeAll { !mine($0.wrist) }
            }
            hands.add(found, image)
            frame.hands = hands.hands(size)
        }
        company = people.count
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
        func sure(_ n: VNHumanBodyPoseObservation.JointName) -> CGFloat { CGFloat((try? o.recognizedPoint(n))?.confidence ?? 0) }
        f.left = .init(shoulder: joint(o, .leftShoulder), elbow: joint(o, .leftElbow), wrist: joint(o, .leftWrist), sure: sure(.leftWrist))
        f.right = .init(shoulder: joint(o, .rightShoulder), elbow: joint(o, .rightElbow), wrist: joint(o, .rightWrist), sure: sure(.rightWrist))
        f.hip = joint(o, .root, 0.5)
        if let a = joint(o, .leftKnee, 0.5), let b = joint(o, .rightKnee, 0.5) {
            f.knee = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        }
    }

    private static let handJoints: [VNHumanHandPoseObservation.JointName] = [
        .wrist, .thumbCMC, .thumbMP, .thumbIP, .thumbTip, .indexMCP, .indexPIP, .indexDIP, .indexTip,
        .middleMCP, .middlePIP, .middleDIP, .middleTip, .ringMCP, .ringPIP, .ringDIP, .ringTip,
        .littleMCP, .littlePIP, .littleDIP, .littleTip,
    ]

    /// Where to look for hands that are not followed yet: what Vision's hand search found, then the ends of the arms
    private static func candidates(_ found: [VNHumanHandPoseObservation], _ f: BodyFrame, _ size: CGSize) -> [HandTracker.Candidate] {
        // The picture as the camera sees it, in pixels, y down
        var out: [HandTracker.Candidate] = found.compactMap { o in
            guard let all = try? o.recognizedPoints(.all) else { return nil }
            func P(_ n: VNHumanHandPoseObservation.JointName) -> CGPoint? {
                guard let p = all[n], p.confidence > 0.1 else { return nil }
                return CGPoint(x: p.location.x * size.width, y: (1 - p.location.y) * size.height)
            }
            let p = TurnedBox.steady.compactMap { P(handJoints[$0]) }
            guard let wrist = P(.wrist), let knuckle = P(.middleMCP) ?? P(.indexMCP) ?? P(.ringMCP), p.count >= 6,
                  let box = TurnedBox(p, wrist: wrist, knuckles: knuckle) else { return nil }
            let side: ScreenSide? = switch o.chirality {
            case .left: .left
            case .right: .right
            default: nil
            }
            return .init(box: box, wrist: wrist, side: side)
        }
        for s in ScreenSide.allCases {
            let a = f.arm(s)
            guard let e = a.elbow, let w = a.wrist, a.sure > 0.4 else { continue }
            func raw(_ p: CGPoint) -> CGPoint { CGPoint(x: (1 - p.x) * size.width, y: p.y * size.height) }
            if let box = TurnedBox(elbow: raw(e), wrist: raw(w)) { out.append(.init(box: box, wrist: raw(w), side: nil)) }
        }
        return out
    }
}
