import CoreGraphics
import Foundation

// MARK: - From camera frames to "what the person is doing" (DESIGN.md §28)
//
// Everything here is plain arithmetic on a few points per frame, so it can be tested without a camera.
// Coordinates are those of a mirror: x grows to the right of the screen, so the person's right hand is on the
// screen's right; y grows downwards; both 0...1 over the frame.

public enum ScreenSide: Int, CaseIterable, Sendable {
    case left = -1, right = 1
    public var sign: CGFloat { CGFloat(rawValue) }
}

/// What the detectors found in one frame. No image, only points
public struct BodyFrame: Sendable {
    public struct Face: Sendable {
        public var center: CGPoint
        public var height: CGFloat
        /// Degrees, positive = the head tips towards the screen's right
        public var roll: CGFloat
        /// Degrees, positive = turned towards the screen's right
        public var yaw: CGFloat
        /// Degrees, positive = looking down
        public var pitch: CGFloat
        /// Where the pupils are inside the eyes, -1...1 (x right, y down)
        public var gaze: CGPoint?
        /// Eyelid height ÷ eye width, by screen side
        public var eyeLeft: CGFloat
        public var eyeRight: CGFloat
        /// Mouth width ÷ face width, and mouth opening ÷ mouth width
        public var mouthWidth: CGFloat
        public var mouthOpen: CGFloat

        public init(center: CGPoint, height: CGFloat, roll: CGFloat = 0, yaw: CGFloat = 0, pitch: CGFloat = 0, gaze: CGPoint? = nil,
                    eyeLeft: CGFloat = 0.3, eyeRight: CGFloat = 0.3, mouthWidth: CGFloat = 0.36, mouthOpen: CGFloat = 0) {
            self.center = center; self.height = height; self.roll = roll; self.yaw = yaw; self.pitch = pitch; self.gaze = gaze
            self.eyeLeft = eyeLeft; self.eyeRight = eyeRight; self.mouthWidth = mouthWidth; self.mouthOpen = mouthOpen
        }
    }

    public struct Arm: Sendable {
        public var shoulder: CGPoint?
        public var elbow: CGPoint?
        public var wrist: CGPoint?
        public init(shoulder: CGPoint? = nil, elbow: CGPoint? = nil, wrist: CGPoint? = nil) {
            self.shoulder = shoulder; self.elbow = elbow; self.wrist = wrist
        }
    }

    /// 21 joints in the picture, in `HandShape`'s order
    public struct Hand: Sendable {
        public var points: [CGPoint]
        /// The person's own right hand is on the mirror's right; nil = the detector can't tell
        public var side: ScreenSide?
        public init(points: [CGPoint], side: ScreenSide?) { self.points = points; self.side = side }
    }

    public var time: Double
    /// Frame width ÷ height: distances are compared in units of the frame's height
    public var aspect: CGFloat
    public var face: Face?
    public var left = Arm()
    public var right = Arm()
    public var hip: CGPoint?
    public var knee: CGPoint?
    public var hands: [Hand] = []

    public init(time: Double, aspect: CGFloat = 4.0 / 3, face: Face? = nil, left: Arm = Arm(), right: Arm = Arm(), hip: CGPoint? = nil, knee: CGPoint? = nil) {
        self.time = time; self.aspect = aspect; self.face = face
        self.left = left; self.right = right; self.hip = hip; self.knee = knee
    }

    public func arm(_ side: ScreenSide) -> Arm { side == .left ? left : right }

    /// Middle of the shoulders, or of the face
    var bodyX: CGFloat? {
        if let a = left.shoulder, let b = right.shoulder { return (a.x + b.x) / 2 }
        return face?.center.x ?? left.shoulder?.x ?? right.shoulder?.x
    }
}

/// What the islander copies. Moving things come with their speed (`Track`), so they can be drawn without lag
public struct MirrorState: Sendable {
    /// When the frame was taken
    public var time: Double = 0
    public var present = false
    /// Is a face in the picture right now (someone turned away is present without one)
    public var hasFace = false
    /// Head: degrees, positive = tips / turns towards the screen's right, looks down
    public var roll = Track()
    public var yaw = Track()
    public var pitch = Track()
    public var gaze = CGPoint.zero
    /// Eyelids by screen side: 0 closed, 1 this person's usual, up to 1.3 wide open
    public var eyeLeft: CGFloat = 1
    public var eyeRight: CGFloat = 1
    /// 0 closed ... 1 wide open
    public var mouthOpen: CGFloat = 0
    /// 0 usual ... 1 broad smile
    public var smile: CGFloat = 0
    public var left: Hand?
    public var right: Hand?
    public var standing = false
    /// Where the body is, -1...1
    public var x = Track()
    /// Walked out of the picture on this side
    public var leftTowards: ScreenSide?
    /// Counters, for the log and the tests
    public var blinks = 0
    public var waves = 0

    /// A raised hand
    public struct Hand: Sendable {
        /// From the middle of the shoulders, in shoulder widths (x right, y down)
        public var x = Track()
        public var y = Track()
        public var shape: HandShape?
        /// The gesture, once the fingers have been still for a moment; nil while they move or can't be seen
        public var sign: HandSign?
        public init() {}
    }

    public init() {}

    public var eyesClosed: Bool { eyeLeft < 0.35 && eyeRight < 0.35 }
    public func hand(_ side: ScreenSide) -> Hand? { side == .left ? left : right }
    mutating func set(_ side: ScreenSide, _ h: Hand?) { if side == .left { left = h } else { right = h } }
}

/// Reads frames one after another and keeps what needs memory: this person's normal eye opening, where the head is
/// while sitting, how long something has been so
public struct MirrorReader: Sendable {
    public private(set) var state = MirrorState()

    // What is usual for this person: the last few seconds
    private var eyes: [(t: Double, v: CGFloat)] = []
    private var mouths: [(t: Double, v: CGFloat)] = []
    private var pitches: [(t: Double, v: CGFloat)] = []
    private var gazes: [(t: Double, v: CGFloat)] = []
    private var closed = false
    private var roll = OneEuro(steady: 1.6, quick: 0.12)
    private var yaw = OneEuro(steady: 1.2, quick: 0.10)
    private var pitch = OneEuro(steady: 1.2, quick: 0.10)
    private var bodyX = OneEuro(steady: 1.5, quick: 3)
    // Sitting: the face (or the shoulders) in the first second and a half
    private var firstSeen: Double?
    private var samples: [(y: CGFloat, h: CGFloat, shoulder: CGFloat?)] = []
    private var sitting: (y: CGFloat, h: CGFloat, shoulder: CGFloat?)?
    private var riseSince: Double?
    private var lastSeen: Double?
    private var lastFaceTop: CGFloat = 1
    private var lastFace: Double?
    private var hands: [ScreenSide: HandTrack] = [:]

    /// Memory of one hand
    private struct HandTrack {
        var x = OneEuro(steady: 2.0, quick: 1.6)
        var y = OneEuro(steady: 2.0, quick: 1.6)
        var seen: Double = -1
        var shape: HandShape?
        var shapeSeen: Double = -1
        var sign: HandSign?
        var guess: HandSign?
        var guessSince: Double = 0
        // Waving
        var swingAt: CGFloat = 0
        var swingWay: CGFloat = 0
        var turns: [Double] = []
    }

    public init() {}

    public mutating func read(_ f: BodyFrame) -> MirrorState {
        state.time = f.time
        readPresence(f)
        readFace(f)
        readHands(f)
        readPosture(f)
        return state
    }

    // MARK: Is anyone there

    private mutating func readPresence(_ f: BodyFrame) {
        if let x = f.bodyX {
            if let last = lastSeen, f.time - last > 0.6 { bodyX.reset() }
            lastSeen = f.time
            if firstSeen == nil { firstSeen = f.time }
            state.present = true
            state.leftTowards = nil
            state.x = bodyX.add(clamp((x - 0.5) * 2 * 1.2, -1, 1), f.time)
            return
        }
        // Standing right at the screen can put the head above the picture and leave nothing to recognise: only
        // after a longer while does that count as gone
        let patience = state.standing && abs(state.x.value) < 0.45 && lastFaceTop < 0.12 ? 5.0 : 0.6
        if state.present, let last = lastSeen, f.time - last > patience {
            state.present = false
            state.leftTowards = abs(state.x.value) > 0.4 ? (state.x.value > 0 ? .right : .left) : nil
            state.x.rate = 0
        }
    }

    // MARK: Face

    private static func percentile(_ v: [(t: Double, v: CGFloat)], _ p: Double) -> CGFloat {
        let s = v.map(\.v).sorted()
        return s.isEmpty ? 0 : s[min(s.count - 1, Int(Double(s.count) * p))]
    }

    private static func remember(_ list: inout [(t: Double, v: CGFloat)], _ v: CGFloat, _ t: Double, _ span: Double) {
        list.removeAll { t - $0.t > span }
        list.append((t, v))
    }

    private mutating func readFace(_ f: BodyFrame) {
        guard let face = f.face else {
            // One lost frame changes nothing; after half a second the face goes back to neutral
            state.hasFace = false
            if let t = lastFace, f.time - t > 0.5 {
                (state.eyeLeft, state.eyeRight, closed) = (1, 1, false)
                (state.mouthOpen, state.smile, state.gaze) = (0, 0, .zero)
                (state.roll, state.yaw, state.pitch) = (Track(), Track(), Track())
                roll.reset(); yaw.reset(); pitch.reset()
            }
            return
        }
        lastFace = f.time
        lastFaceTop = face.center.y - face.height / 2
        state.hasFace = true

        // The head, degree for degree. Only the nod needs a zero of its own: a laptop camera looks up at the face
        Self.remember(&pitches, face.pitch, f.time, 12)
        state.roll = roll.add(clamp(face.roll, -60, 60), f.time)
        state.yaw = yaw.add(clamp(face.yaw, -70, 70), f.time)
        // Lowered eyelids pull the measured nod down for a moment: a blink is not a nod
        if !closed { state.pitch = pitch.add(clamp(face.pitch - Self.percentile(pitches, 0.5), -45, 45), f.time) }

        // Eyelids: compared with this person's own open eyes (the 70th percentile of the last 3 s).
        // Measured on real clips: open 0.23–0.33, closed 0.08–0.17
        let mean = (face.eyeLeft + face.eyeRight) / 2
        Self.remember(&eyes, mean, f.time, 3)
        let open = max(0.01, Self.percentile(eyes, 0.7))
        // Too far away the eyes are only a few pixels and the ratio is noise; turned far to the side one of them is hidden
        if face.height > 0.09, eyes.count > 5, abs(face.yaw) < 50 {
            let r = mean / open
            if !closed, r < 0.70 {
                closed = true
                state.blinks += 1
            } else if closed, r > 0.80 {
                closed = false
            }
            func lid(_ v: CGFloat) -> CGFloat {
                let r = v / open
                // 0.62 of the usual height is what a landmark fit gives for closed lids
                return r < 1 ? clamp((r - 0.62) / 0.26, 0, 1) : min(1.3, 1 + max(0, r - 1.12) * 1.5)
            }
            var l = lid(face.eyeLeft), r2 = lid(face.eyeRight)
            // Both eyes nearly always move together: the two readings are only taken apart for a clear wink
            if abs(face.eyeLeft - face.eyeRight) / open < 0.30 { (l, r2) = (lid(mean), lid(mean)) }
            if closed, abs(l - r2) < 0.5 { (l, r2) = (0, 0) }
            (state.eyeLeft, state.eyeRight) = (l, r2)
        } else {
            (state.eyeLeft, state.eyeRight, closed) = (1, 1, false)
        }

        if let g = face.gaze, !closed {
            Self.remember(&gazes, g.y, f.time, 8)
            let y = g.y - Self.percentile(gazes, 0.5)
            state.gaze = state.gaze + (CGPoint(x: clamp(g.x * 2.2, -1, 1), y: clamp(y * 2.2, -1, 1)) - state.gaze) * 0.45
        }

        // The mouth: opening as it is, smile against this person's usual width
        let o = clamp((face.mouthOpen - 0.10) / 0.60, 0, 1)
        state.mouthOpen += (o - state.mouthOpen) * 0.75
        Self.remember(&mouths, face.mouthWidth, f.time, 10)
        if mouths.count > 15 {
            let usual = max(0.01, Self.percentile(mouths, 0.35))
            let s = clamp((face.mouthWidth / usual - 1.06) / 0.16, 0, 1)
            state.smile += (s - state.smile) * 0.35
        }
    }

    // MARK: Hands

    private mutating func readHands(_ f: BodyFrame) {
        // Shoulders; when only head and hands are in the picture they are placed under the face
        let width: CGFloat, middle: CGPoint
        if let a = f.left.shoulder, let b = f.right.shoulder {
            width = max(0.12, abs(a.x - b.x) * f.aspect)
            middle = (a + b) * 0.5
        } else if let face = f.face {
            width = max(0.12, face.height * 1.5)
            middle = CGPoint(x: face.center.x, y: face.center.y + face.height * 1.1)
        } else {
            for side in ScreenSide.allCases { dropHand(side, f.time) }
            return
        }

        // Which hand belongs to which arm: the nearer wrist; without wrists the detector's word, then the side it is on
        var mine: [ScreenSide: BodyFrame.Hand] = [:]
        func cost(_ h: BodyFrame.Hand, _ s: ScreenSide) -> CGFloat {
            let p = h.points[0]
            if let w = f.arm(s).wrist { return CGPoint(x: (p.x - w.x) * f.aspect, y: p.y - w.y).length }
            let hint: CGFloat = h.side == nil ? 0 : (h.side == s ? -0.1 : 0.1)
            return 0.25 + hint - (p.x - middle.x) * s.sign * 0.5
        }
        if f.hands.count == 1, let h = f.hands.first {
            mine[cost(h, .left) < cost(h, .right) ? .left : .right] = h
        } else if f.hands.count >= 2 {
            let a = f.hands[0], b = f.hands[1]
            let straight = cost(a, .left) + cost(b, .right), swapped = cost(b, .left) + cost(a, .right)
            (mine[.left], mine[.right]) = straight < swapped ? (a, b) : (b, a)
        }
        for side in ScreenSide.allCases { readHand(side, mine[side], f, width: width, middle: middle) }
    }

    private mutating func dropHand(_ side: ScreenSide, _ t: Double) {
        guard state.hand(side) != nil, t - (hands[side]?.seen ?? 0) > 0.3 else { return }
        state.set(side, nil)
        hands[side] = nil
    }

    private mutating func readHand(_ side: ScreenSide, _ hand: BodyFrame.Hand?, _ f: BodyFrame, width: CGFloat, middle: CGPoint) {
        guard let wrist = hand?.points[0] ?? f.arm(side).wrist else { return dropHand(side, f.time) }
        var h = hands[side] ?? HandTrack()
        let rel = CGPoint(x: (wrist.x - middle.x) * f.aspect / width, y: (wrist.y - middle.y) / width)
        // Raised: anywhere above the belly. Down again only when clearly lower, so a hand at that height doesn't flicker.
        // A hand whose fingers can be seen may be lower than a bare wrist
        let limit: CGFloat = (hand == nil ? 0.35 : 0.80) + (state.hand(side) == nil ? 0 : 0.25)
        guard rel.y < limit else { return dropHand(side, f.time) }
        h.seen = f.time
        var out = MirrorState.Hand()
        out.x = h.x.add(clamp(rel.x, -2.4, 2.4), f.time)
        out.y = h.y.add(clamp(rel.y, -2.4, 1.2), f.time)

        if let hand, let raw = HandShape(picture: hand.points, aspect: f.aspect) {
            // Joints: still ones are smoothed, moving ones are taken as they are
            if let before = h.shape, f.time - h.shapeSeen < 0.3 {
                h.shape = HandShape(points: zip(before.points, raw.points).map { a, b in
                    a + (b - a) * clamp(0.25 + (b - a).length * 2.5, 0.25, 0.9)
                })
            } else {
                h.shape = raw
            }
            h.shapeSeen = f.time
            // A gesture counts once the same fingers have been out for a moment
            let now = HandSign(h.shape!, before: h.sign)
            if now != h.guess { (h.guess, h.guessSince) = (now, f.time) }
            if f.time - h.guessSince >= 0.13 { h.sign = now } else if now != h.sign { out.sign = nil }
            out.sign = h.sign == now ? now : nil
        } else if f.time - h.shapeSeen > 0.5 {
            (h.shape, h.sign, h.guess) = (nil, nil, nil)
        }
        out.shape = h.shape

        // A wave = the hand changes direction at least three times within 1.6 s, each swing at least 16% of the shoulders' width.
        // The tips swing more than the wrist, so they count when they can be seen
        let tip = hand.map { ($0.points[12].x - middle.x) * f.aspect / width } ?? rel.x
        if abs(tip - h.swingAt) > 0.16 {
            let way: CGFloat = tip > h.swingAt ? 1 : -1
            if h.swingWay != 0, way != h.swingWay { h.turns.append(f.time) }
            (h.swingWay, h.swingAt) = (way, tip)
        }
        h.turns.removeAll { f.time - $0 > 1.6 }
        if h.turns.count >= 3 {
            state.waves += 1
            h.turns = []
        }
        hands[side] = h
        state.set(side, out)
    }

    // MARK: Sitting or standing

    private mutating func readPosture(_ f: BodyFrame) {
        guard state.present else {
            // Whoever comes back is measured again
            if let last = lastSeen, f.time - last > 4 {
                firstSeen = nil; samples = []; sitting = nil
                riseSince = nil
            }
            return
        }
        let shoulder: CGFloat? = {
            guard let a = f.left.shoulder, let b = f.right.shoulder else { return nil }
            return (a.y + b.y) / 2
        }()

        // The whole body in the picture settles it: standing thighs hang down, sitting ones point at the camera
        if let hip = f.hip, let knee = f.knee, let sh = shoulder, hip.y - sh > 0.05 {
            hold(knee.y - hip.y > (hip.y - sh) * 0.55, f.time)
            return
        }

        guard let base = sitting else {
            guard let face = f.face, let first = firstSeen else { return }
            samples.append((face.center.y, face.height, shoulder))
            if f.time - first > 1.2, samples.count >= 5 {
                func mid(_ v: [CGFloat]) -> CGFloat { v.sorted()[v.count / 2] }
                let sh = samples.compactMap(\.shoulder)
                sitting = (mid(samples.map(\.y)), mid(samples.map(\.h)), sh.isEmpty ? nil : mid(sh))
            }
            return
        }
        // How far the head went up, in head heights. Head above the picture: ask the shoulders
        let rise: CGFloat
        if let face = f.face {
            rise = (base.y - face.center.y) / base.h
        } else if let sh = shoulder, let b = base.shoulder {
            rise = (b - sh) / base.h
        } else {
            // Nothing to measure, but the head was last seen leaving through the top
            if lastFaceTop < 0.06, let t = lastFace, f.time - t > 0.2 { hold(true, f.time) }
            return
        }
        if rise < -0.9 {
            // Was standing when first measured, and has sat down now
            sitting = nil; samples = []; firstSeen = f.time
            hold(false, f.time)
            return
        }
        hold(rise > (state.standing ? 0.4 : 0.75), f.time)
    }

    /// Changes only after a quarter of a second
    private mutating func hold(_ up: Bool, _ t: Double) {
        if up == state.standing {
            riseSince = nil
            return
        }
        guard let since = riseSince else {
            riseSince = t
            return
        }
        if t - since > 0.25 {
            state.standing = up
            riseSince = nil
        }
    }
}
