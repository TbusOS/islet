import CoreML
import CoreVideo
import Foundation
import Vision

/// Whose hand it is when there are others in the picture. Pixels
public struct HandOwner {
    /// Height of the followed face
    public var face: CGFloat?
    /// Wrists of this person's body, and of everybody else's
    public var own: [CGPoint]
    public var others: [CGPoint]

    public init(face: CGFloat?, own: [CGPoint] = [], others: [CGPoint] = []) {
        (self.face, self.own, self.others) = (face, own, others)
    }

    /// A hand is this person's unless something speaks against it: far too small for the face (their palms are 0.35 to 1.3 faces high
    /// in 98% of 205,000 pictures), or at the end of someone else's arm and not of theirs. Asking for a wrist of their own at the
    /// spot loses two thirds of the hands as soon as somebody walks past behind them
    public func mine(_ wrist: CGPoint, palm: CGFloat?) -> Bool {
        if let face, let palm, palm < face * 0.26 { return false }
        guard let reach = palm.map({ $0 * 1.1 }) ?? face.map({ $0 * 0.6 }) else { return true }
        func nearest(_ v: [CGPoint]) -> CGFloat { v.map { ($0 - wrist).length }.min() ?? .infinity }
        let theirs = nearest(others)
        return theirs > reach || nearest(own) <= theirs
    }
}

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
        #if targetEnvironment(simulator)
        [faces, bodies, search].forEach(Self.useProcessor)
        #endif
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
        let fits = people.map { o in (o, Self.distance(o, frame.face, frame.aspect)) }
        let own = fits.min { $0.1 < $1.1 }
        // Nobody's shoulders are better than those of someone further back
        if let own, own.1 < 1 { Self.fill(&frame, from: own.0) }
        if let hands {
            var found = Self.candidates(search.results ?? [], frame, size)
            // With others in the picture: whose hands are they
            func raw(_ p: CGPoint) -> CGPoint { CGPoint(x: (1 - p.x) * size.width, y: p.y * size.height) }
            let owner = HandOwner(
                face: frame.face.map { $0.height * size.height },
                own: [frame.left, frame.right].compactMap { $0.wrist.map(raw) },
                others: people.filter { $0 !== own?.0 || own!.1 >= 1 }.flatMap { o in
                    [VNHumanBodyPoseObservation.JointName.leftWrist, .rightWrist].compactMap { Self.joint(o, $0).map(raw) }
                })
            hands.keep { owner.mine($0, palm: $1) }
            found.removeAll { !owner.mine($0.wrist, palm: $0.palm) }
            hands.add(found, image, searched: wantHands)
            frame.hands = hands.hands(size)
        }
        company = people.count
        return frame
    }

    #if targetEnvironment(simulator)
    /// The simulator has no Neural Engine; left alone, every search fails there
    private static func useProcessor(_ r: VNRequest) {
        for (stage, devices) in (try? r.supportedComputeStageDevices) ?? [:] {
            if let cpu = devices.first(where: { if case .cpu = $0 { true } else { false } }) { r.setComputeDevice(cpu, for: stage) }
        }
    }
    #endif

    /// Vision counts y from the bottom and x as the camera sees it; the mirror flips both
    private static func mirrored(_ p: CGPoint) -> CGPoint { CGPoint(x: 1 - p.x, y: 1 - p.y) }

    private static func joint(_ o: VNHumanBodyPoseObservation, _ name: VNHumanBodyPoseObservation.JointName, _ least: Float = 0.3) -> CGPoint? {
        guard let p = try? o.recognizedPoint(name), p.confidence >= least else { return nil }
        return mirrored(p.location)
    }

    /// How badly a body fits the face that is followed, in face heights; 1 and more = it is someone else's.
    /// The nose is in the face and the shoulders are right under it, neither far narrower nor far wider than it (98% of 200,000 pictures)
    private static func distance(_ o: VNHumanBodyPoseObservation, _ face: BodyFrame.Face?, _ aspect: CGFloat) -> CGFloat {
        guard let face else { return 0.5 }
        func off(_ p: CGPoint, _ below: CGFloat) -> CGFloat {
            CGPoint(x: (p.x - face.center.x) * aspect / face.height, y: (p.y - face.center.y) / face.height - below).length
        }
        var worst: [CGFloat] = []
        if let n = joint(o, .nose) { worst.append(off(n, 0.05) / 0.6) }
        if let a = joint(o, .leftShoulder), let b = joint(o, .rightShoulder) {
            worst.append(off((a + b) * 0.5, 0.9) / 1.0)
            let wide = abs(a.x - b.x) * aspect / face.height
            if wide < 0.45, abs(face.yaw) < 30 { worst.append(1.2) }
            if wide > 3.6 { worst.append(1.2) }
        } else if let n = joint(o, .neck, 0.1) { worst.append(off(n, 0.8) / 1.0) }
        return worst.max() ?? 1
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
            return .init(box: box, wrist: wrist, palm: max((knuckle - wrist).length, box.side * 0.3), side: side)
        }
        for s in ScreenSide.allCases {
            let a = f.arm(s)
            guard let e = a.elbow, let w = a.wrist, a.sure > 0.4 else { continue }
            func raw(_ p: CGPoint) -> CGPoint { CGPoint(x: (1 - p.x) * size.width, y: p.y * size.height) }
            if let box = TurnedBox(elbow: raw(e), wrist: raw(w)) { out.append(.init(box: box, wrist: raw(w), palm: nil, side: nil)) }
        }
        return out
    }
}
