import CoreGraphics
import Foundation
import simd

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
        /// How closed each eye is, by screen side: about 0.1 open, 0.5 and more closed; 0...1 like the next ones
        public var blinkLeft: CGFloat
        public var blinkRight: CGFloat
        /// Eyes wide open or eyebrows up
        public var wide: CGFloat = 0
        public var smiling: CGFloat
        public var pucker: CGFloat = 0
        /// Mouth opening ÷ mouth width
        public var mouthOpen: CGFloat
        /// How far the tongue is out, 0...1, and to which side, -1...1 (x right on the screen)
        public var tongue: CGFloat = 0
        public var tongueX: CGFloat = 0

        public init(center: CGPoint, height: CGFloat, roll: CGFloat = 0, yaw: CGFloat = 0, pitch: CGFloat = 0, gaze: CGPoint? = nil,
                    blinkLeft: CGFloat = 0.1, blinkRight: CGFloat = 0.1, smiling: CGFloat = 0, mouthOpen: CGFloat = 0) {
            self.center = center; self.height = height; self.roll = roll; self.yaw = yaw; self.pitch = pitch; self.gaze = gaze
            self.blinkLeft = blinkLeft; self.blinkRight = blinkRight; self.smiling = smiling; self.mouthOpen = mouthOpen
        }
    }

    public struct Arm: Sendable {
        public var shoulder: CGPoint?
        public var elbow: CGPoint?
        public var wrist: CGPoint?
        /// How sure the detector is of the wrist, 0...1
        public var sure: CGFloat
        public init(shoulder: CGPoint? = nil, elbow: CGPoint? = nil, wrist: CGPoint? = nil, sure: CGFloat = 1) {
            self.shoulder = shoulder; self.elbow = elbow; self.wrist = wrist; self.sure = sure
        }
    }

    /// 21 joints in the picture, in `HandShape`'s order
    public struct Hand: Sendable {
        public var points: [CGPoint]
        /// The person's own right hand is on the mirror's right; nil = the detector can't tell
        public var side: ScreenSide?
        /// The joints in space, metres around the middle of the hand; empty = only the picture is known
        public var world: [SIMD3<Float>] = []
        /// The same number as long as it is followed without a gap; 0 = not followed
        public var id: Int
        /// How sure `side` is, 0...1
        public var sure: CGFloat
        public init(points: [CGPoint], side: ScreenSide?, id: Int = 0, sure: CGFloat = 1) {
            self.points = points; self.side = side; self.id = id; self.sure = sure
        }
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
    /// The tongue: 0 inside ... 1 far out, and to which side of the screen, -1...1
    public var tongue: CGFloat = 0
    public var tongueX: CGFloat = 0
    /// 0 usual ... 1 broad smile
    public var smile: CGFloat = 0
    /// 0 usual ... 1 lips pushed forward
    public var pucker: CGFloat = 0
    public var left: Hand?
    public var right: Hand?
    public var standing = false
    /// What the last change of `standing` was based on, for the log
    public var why = ""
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
        /// Not smoothed: the wrist (as `x` and `y`) and the palm's length in shoulder widths. 0 = the fingers can't be seen
        public var at = CGPoint.zero
        public var size: CGFloat = 0
        /// The same in the picture's own units (heights of the picture): the wrist and the palm's length. They don't jump when
        /// the shoulders come into view or go
        public var spot = CGPoint.zero
        public var palm: CGFloat = 0
        /// How far out each finger is in this very picture, 0...1, thumb first; empty = not known
        public var fingers: [CGFloat] = []
        /// For learning: what was measured of the hand in this very picture, and what the trained reader alone made of it
        public var measures: [Float] = []
        public var plain: HandSign?
        /// When it was really in the picture. For a moment after that the last values stay, and look like a hand that keeps still
        public var seen: Double = -1
        /// 1 the palm faces the camera, 0 seen from its edge, -1 the back of the hand
        public var facing: CGFloat = 0
        /// How much the fingers point at the camera, 0...1
        public var aim: CGFloat = 0
        /// The thumb is on top, as when offering a hand to shake
        public var thumbUp = false
        public init() {}
    }

    /// The head's place and height, in the hands' units; nil = no face
    public var head: (at: CGPoint, height: CGFloat)?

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
    /// In how many of the last pictures the tongue was out
    private var licks: CGFloat = 0
    private var pitches: [(t: Double, v: CGFloat)] = []
    private var gazes: [(t: Double, v: CGFloat)] = []
    private var closed = false
    /// For how many frames one eye has been closed and the other open
    private var winking = 0
    /// How much more the left eye is closed than the right one, over the last quarter of a second
    private var uneven: (t: Double, v: CGFloat) = (0, 0)
    private var roll = OneEuro(steady: 1.6, quick: 0.12)
    private var yaw = OneEuro(steady: 1.2, quick: 0.10)
    private var pitch = OneEuro(steady: 1.2, quick: 0.10)
    private var bodyX = OneEuro(steady: 1.5, quick: 3)
    // Sitting: the face (or the shoulders) in the first second and a half
    private var firstSeen: Double?
    private var samples: [(y: CGFloat, h: CGFloat, shoulder: CGFloat?)] = []
    private var sitting: (y: CGFloat, h: CGFloat, shoulder: CGFloat?)?
    private var riseSince: Double?
    /// The head's height over the last second
    private var climb: [(t: Double, y: CGFloat)] = []
    private var lastSeen: Double?
    private var lastFaceTop: CGFloat = 1
    private var lastFace: Double?
    private var hands: [ScreenSide: HandTrack] = [:]
    /// The shoulders' width and how far they are below the face, in heights of the face
    private var build: (wide: CGFloat, below: CGFloat) = (1.5, 1.1)

    /// Memory of one hand
    private struct HandTrack {
        var x = OneEuro(steady: 2.0, quick: 1.6)
        var y = OneEuro(steady: 2.0, quick: 1.6)
        var seen: Double = -1
        var id = 0
        /// The wrist in the picture
        var at = CGPoint.zero
        var fingers: FingerReading?
        var shape: HandShape?
        var shapeSeen: Double = -1
        var sign: HandSign?
        var guess: HandSign?
        var guessSince: Double = 0
        /// How sure it is that this is one of the gestures only this person's memory knows
        var own: (sign: HandSign, sure: CGFloat)?
        // Waving
        var swingAt: CGFloat = 0
        var swingWay: CGFloat = 0
        var turns: [Double] = []
    }

    /// What this person's hand looks like in each gesture, if they have shown it
    public var memory: HandMemory

    public init(memory: HandMemory = HandMemory()) { self.memory = memory }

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
                (state.eyeLeft, state.eyeRight, closed, uneven) = (1, 1, false, (0, 0))
                (state.mouthOpen, state.smile, state.pucker, state.gaze) = (0, 0, 0, .zero)
                (state.tongue, state.tongueX, licks) = (0, 0, 0)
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

        // Eyelids: how much more closed than this person's usual (some eyes read 0.05 when open, narrow ones 0.3)
        let mean = (face.blinkLeft + face.blinkRight) / 2
        // Eyes that stay closed don't become the usual: what is remembered are the open ones
        if !closed, winking == 0 { Self.remember(&eyes, mean, f.time, 12) }
        let open = eyes.count > 5 ? min(0.30, Self.percentile(eyes, 0.3)) : min(0.2, mean)
        // Too far away the eyes are only a few pixels; turned far to the side one of them is hidden
        if face.height > 0.07, abs(face.yaw) < 45 {
            func lid(_ v: CGFloat) -> CGFloat { 1 - clamp((v - open - 0.12) / 0.26, 0, 1) }
            var l = lid(face.blinkLeft), r = lid(face.blinkRight)
            let apart = face.blinkLeft - face.blinkRight, other = min(face.blinkLeft, face.blinkRight)
            // In a blink one lid can run ahead for a frame; a wink lasts
            winking = abs(apart) > 0.17 && max(face.blinkLeft, face.blinkRight) > 0.28 && (other < 0.3 || abs(apart) > 0.25) ? winking + 1 : 0
            // Many people can't close one eye without half closing the other. Then the difference is small, but it stays
            uneven = (f.time, uneven.v + (apart - uneven.v) * CGFloat(1 - exp(-min(0.2, max(0, f.time - uneven.t)) / 0.25)))
            let half = abs(uneven.v) > ((state.eyeLeft == 0) != (state.eyeRight == 0) ? 0.13 : 0.17) && apart * uneven.v > 0 && max(face.blinkLeft, face.blinkRight) > 0.45 && other < 0.44
            if winking > 1 || half {
                // One eye closed. The other one is always squeezed a little as well: that isn't what is meant
                if apart > 0 { (l, r) = (0, max(r, 0.8)) } else { (l, r) = (max(l, 0.8), 0) }
                closed = false
            } else {
                // Both together: small differences between the two are only noise
                let both = lid(mean)
                if !closed, both < 0.25 {
                    closed = true
                    state.blinks += 1
                } else if closed, both > 0.6 {
                    closed = false
                }
                (l, r) = closed && both < 0.5 ? (0, 0) : (both, both)
                if both > 0.95 { (l, r) = (1 + 0.3 * clamp((face.wide - 0.25) / 0.4, 0, 1), 1 + 0.3 * clamp((face.wide - 0.25) / 0.4, 0, 1)) }
            }
            (state.eyeLeft, state.eyeRight) = (l, r)
        } else {
            (state.eyeLeft, state.eyeRight, closed) = (1, 1, false)
        }

        if let g = face.gaze, !closed {
            Self.remember(&gazes, g.y, f.time, 8)
            let y = g.y - Self.percentile(gazes, 0.5)
            state.gaze = state.gaze + (CGPoint(x: clamp(g.x * 2.2, -1, 1), y: clamp(y * 2.2, -1, 1)) - state.gaze) * 0.45
        }

        // The mouth: opening as it is, smile against this person's usual (some faces smile at rest)
        let o = clamp((face.mouthOpen - 0.06) / 0.60, 0, 1)
        state.mouthOpen += (o - state.mouthOpen) * 0.8
        Self.remember(&mouths, face.smiling, f.time, 10)
        let usual = mouths.count > 15 ? min(0.4, Self.percentile(mouths, 0.3)) : 0
        state.smile += (clamp((face.smiling - usual - 0.12) / 0.45, 0, 1) - state.smile) * 0.4
        state.pucker += (clamp((face.pucker - 0.35) / 0.45, 0, 1) - state.pucker) * 0.5

        // The tongue: seen in most of the last pictures. A hand at the mouth is as bright and as red
        let covered = f.hands.contains { h in
            h.points.contains { abs($0.x - face.center.x) * f.aspect < face.height * 0.22 && abs($0.y - face.center.y - face.height * 0.27) < face.height * 0.2 }
        }
        let far = covered || face.pucker > 0.8 || abs(face.yaw) > 40 ? 0 : face.tongue
        licks += ((far > 0 ? 1 : 0) - licks) * 0.28
        if licks > (state.tongue > 0 ? 0.22 : 0.5) {
            if far > 0 {
                state.tongue = state.tongue == 0 ? far : state.tongue + (far - state.tongue) * 0.4
                state.tongueX += (clamp(face.tongueX * 2.5, -1, 1) - state.tongueX) * 0.25
            }
        } else {
            (state.tongue, state.tongueX) = (0, 0)
        }
    }

    // MARK: Hands

    private mutating func readHands(_ f: BodyFrame) {
        // Shoulders; when only head and hands are in the picture they are placed under the face
        let width: CGFloat, middle: CGPoint
        if let a = f.left.shoulder, let b = f.right.shoulder {
            width = max(0.12, abs(a.x - b.x) * f.aspect)
            middle = (a + b) * 0.5
            if let face = f.face, abs(face.yaw) < 25 {
                let now = (wide: width / face.height, below: (middle.y - face.center.y) / face.height)
                build = (build.wide + (now.wide - build.wide) * 0.1, build.below + (now.below - build.below) * 0.1)
            }
        } else if let face = f.face {
            // As this person's shoulders were when they could be seen: nothing jumps when they come and go
            width = max(0.12, face.height * build.wide)
            middle = CGPoint(x: face.center.x, y: face.center.y + face.height * build.below)
        } else {
            state.head = nil
            for side in ScreenSide.allCases { dropHand(side, f.time) }
            return
        }
        state.head = f.face.map { (CGPoint(x: ($0.center.x - middle.x) * f.aspect / width, y: ($0.center.y - middle.y) / width), $0.height / width) }

        // Left or right: the detector knows a left hand from a right one (right in more than 99% of 1296 test pictures).
        // Where the hand was a moment ago and where the arm ends only decide when it isn't sure
        var mine: [ScreenSide: BodyFrame.Hand] = [:]
        func cost(_ h: BodyFrame.Hand, _ s: ScreenSide) -> CGFloat {
            let p = h.points[0]
            func away(_ q: CGPoint) -> CGFloat { min(1, CGPoint(x: (p.x - q.x) * f.aspect, y: p.y - q.y).length / width) }
            var c: CGFloat = h.side.map { $0 == s ? 0 : h.sure } ?? 0.5
            if let t = hands[s], f.time - t.seen < 0.3 { c += h.id != 0 && t.id == h.id ? 0 : 0.35 * away(t.at) + 0.1 }
            if let w = f.arm(s).wrist { c += 0.25 * f.arm(s).sure * away(w) } else { c += 0.12 - clamp((p.x - middle.x) * f.aspect / width * s.sign, -1, 1) * 0.12 }
            return c
        }
        if f.hands.count == 1, let h = f.hands.first {
            mine[cost(h, .left) < cost(h, .right) ? .left : .right] = h
        } else if f.hands.count >= 2 {
            let a = f.hands[0], b = f.hands[1]
            let straight = cost(a, .left) + cost(b, .right), swapped = cost(b, .left) + cost(a, .right)
            (mine[.left], mine[.right]) = straight < swapped ? (a, b) : (b, a)
        }
        for side in ScreenSide.allCases { readHand(side, mine[side], mine[side == .left ? .right : .left], f, width: width, middle: middle) }
    }

    private mutating func dropHand(_ side: ScreenSide, _ t: Double) {
        guard state.hand(side) != nil, t - (hands[side]?.seen ?? 0) > 0.3 else { return }
        state.set(side, nil)
        hands[side] = nil
    }

    /// A wrist without a hand to it. The body search likes to put both wrists on the one raised hand, or to guess one at the
    /// picture's edge: those would raise the islander's other arm for nothing
    private func bareWrist(_ side: ScreenSide, _ other: BodyFrame.Hand?, _ f: BodyFrame, _ width: CGFloat) -> CGPoint? {
        let arm = f.arm(side)
        guard let w = arm.wrist, let e = arm.elbow, arm.sure > 0.5, w.x > 0.03, w.x < 0.97, w.y > 0.03, w.y < 0.97 else { return nil }
        func away(_ q: CGPoint) -> CGFloat { CGPoint(x: (w.x - q.x) * f.aspect, y: w.y - q.y).length }
        if let other, other.points.contains(where: { away($0) < width * 0.35 }) { return nil }
        return away(e) > width * 0.2 ? w : nil
    }

    private mutating func readHand(_ side: ScreenSide, _ hand: BodyFrame.Hand?, _ other: BodyFrame.Hand?, _ f: BodyFrame, width: CGFloat, middle: CGPoint) {
        guard let wrist = hand?.points[0] ?? bareWrist(side, other, f, width) else { return dropHand(side, f.time) }
        var h = hands[side] ?? HandTrack()
        // Another hand than a moment ago: nothing of the old one's movement or fingers is left
        if let hand, h.id != hand.id { (h.shape, h.fingers, h.sign, h.guess, h.own) = (nil, nil, nil, nil, nil) }
        (h.id, h.at) = (hand?.id ?? h.id, wrist)
        let rel = CGPoint(x: (wrist.x - middle.x) * f.aspect / width, y: (wrist.y - middle.y) / width)
        // Raised: anywhere above the belly. Down again only when clearly lower, so a hand at that height doesn't flicker.
        // A hand whose fingers can be seen may be lower than a bare wrist
        let limit: CGFloat = (hand == nil ? 0.35 : 1.20) + (state.hand(side) == nil ? 0 : 0.25)
        guard rel.y < limit else { return dropHand(side, f.time) }
        h.seen = f.time
        var out = MirrorState.Hand()
        out.at = rel
        out.seen = f.time
        if let hand {
            out.palm = HandShape.palm(hand.points.map { CGPoint(x: $0.x * f.aspect, y: $0.y) })
            out.size = out.palm / width
            out.spot = CGPoint(x: wrist.x * f.aspect, y: wrist.y)
            (out.facing, out.aim, out.thumbUp) = Self.turned(hand.world, side)
        }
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
            // Each finger is judged on its own and evened out over a few frames: one bad frame changes nothing
            var read = FingerReading(raw, world: hand.world, side: hand.side ?? side)
            if hand.world.count == HandShape.count {
                // Only the part that stays the same when the hand is turned
                out.measures = Array(FingerNet.measures(raw.points, hand.world, hand.side ?? side).prefix(HandMemory.size))
                out.plain = HandSign(read, raw)
            }
            // This person's own way of doing it goes before what hands look like in general
            let known = memory.match(out.measures)
            if let known { read.settle(known) }
            let own = known?.own == nil ? nil : known
            if let own, h.own?.sign != own { h.own = (own, 0) }
            h.own = h.own.map { ($0.sign, $0.sure + ((own == nil ? 0 : 1) - $0.sure) * 0.4) }
            h.fingers = h.fingers?.mixed(read, 0.4) ?? read
            out.fingers = read.out
            // A gesture counts once the same fingers have been out for a moment. Until then it is still the one before: a picture that
            // is misread now and then must not take it away. The thumb is the hardest to see, so on its own it needs longer
            var now = HandSign(h.fingers!, h.shape!, before: h.sign)
            if let o = h.own, o.sure > (h.sign == o.sign ? 0.35 : 0.55) { now = o.sign }
            if now != h.guess { (h.guess, h.guessSince) = (now, f.time) }
            let thumbOnly = h.sign.map { $0.fingers ^ now.fingers == 1 && $0.pinch == now.pinch } ?? false
            if f.time - h.guessSince >= (thumbOnly ? 0.2 : 0.10) { h.sign = now }
            out.sign = h.sign
        } else if f.time - h.shapeSeen > 0.5 {
            (h.shape, h.sign, h.guess, h.fingers, h.own) = (nil, nil, nil, nil, nil)
        }
        out.shape = h.shape

        // A wave = the hand changes direction at least three times within 1.6 s, each swing at least 16% of the shoulders' width.
        // The tips swing more than the wrist, so they count when they can be seen. Nobody waves with a fist:
        // it goes from side to side too when it is shaken for rock paper scissors
        let tip = hand.map { ($0.points[12].x - middle.x) * f.aspect / width } ?? rel.x
        if h.sign.map({ $0.fingers >> 1 == 0 }) == true {
            (h.swingAt, h.swingWay, h.turns) = (tip, 0, [])
        } else if abs(tip - h.swingAt) > 0.16 {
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

    /// Which way a hand is turned, from its joints in space (x right, y down, z away from the camera)
    static func turned(_ w: [SIMD3<Float>], _ side: ScreenSide) -> (facing: CGFloat, aim: CGFloat, thumbUp: Bool) {
        guard w.count == HandShape.count else { return (0, 0, false) }
        let n = cross(w[5] - w[0], w[17] - w[0]), along = (w[8] + w[12] + w[16]) / 3 - w[0]
        guard length(n) > 1e-7, length(along) > 1e-5 else { return (0, 0, false) }
        let up = w[4] - (w[5] + w[17]) / 2
        return (CGFloat(n.z / length(n)) * side.sign, clamp(CGFloat(-along.z / length(along)), 0, 1), -up.y > 0.6 * length(up))
    }

    // MARK: Sitting or standing

    /// Standing up = head and shoulders both go up by most of a head's height. The head alone isn't enough: it moves when
    /// someone tilts it, leans back or stretches, and it is the first thing lost at the picture's edge
    private mutating func readPosture(_ f: BodyFrame) {
        guard state.present else {
            // Whoever comes back is measured again
            if let last = lastSeen, f.time - last > 4 {
                firstSeen = nil; samples = []; sitting = nil; climb = []
                riseSince = nil
            }
            return
        }
        let shoulder: CGFloat? = {
            guard let a = f.left.shoulder, let b = f.right.shoulder else { return nil }
            return (a.y + b.y) / 2
        }()
        if let face = f.face {
            climb.removeAll { f.time - $0.t > 1 }
            climb.append((f.time, face.center.y))
        }

        // The legs, when they can be seen: standing thighs hang down, sitting ones point at the camera
        var legs: Bool?
        if let hip = f.hip, let knee = f.knee, let sh = shoulder, hip.y - sh > 0.08, knee.y < 0.98 {
            let k = (knee.y - hip.y) / (hip.y - sh)
            legs = k > 0.68 ? true : k < 0.5 ? false : nil
        }

        guard var base = sitting else {
            if let legs { hold(legs, f.time, "legs") }
            guard let face = f.face, let first = firstSeen else { return }
            samples.append((face.center.y, face.height, shoulder))
            if f.time - first > 1.2, samples.count >= 5, !state.standing {
                func mid(_ v: [CGFloat]) -> CGFloat { v.sorted()[v.count / 2] }
                let sh = samples.compactMap(\.shoulder)
                sitting = (mid(samples.map(\.y)), mid(samples.map(\.h)), sh.count * 2 < samples.count ? nil : mid(sh))
            }
            return
        }

        // How far they went up, in head heights
        let head = f.face.map { (base.y - $0.center.y) / base.h }
        var body: CGFloat?
        if let sh = shoulder, let b = base.shoulder { body = (b - sh) / base.h }
        let tilted = abs(state.roll.value) > 14
        var rise: CGFloat
        switch (head, body) {
        case let (h?, b?): rise = min(h, b + 0.15)
        // Without shoulders a tilted head says nothing, and a straight one has to go up further
        case let (h?, nil): if tilted, !state.standing { return hold(false, f.time, "tilted") }; rise = h - (state.standing ? 0 : 0.3)
        case let (nil, b?): rise = b
        case (nil, nil):
            // Nothing left to measure. The head left through the top, and it was on its way up: they stand right at the screen
            if lastFaceTop < 0.05, let t = lastFace, f.time - t > 0.2, let low = climb.map(\.y).max(), let end = climb.last?.y, low - end > base.h * 0.45 {
                hold(true, f.time, "over the top")
            }
            return
        }
        // Knees in the picture have a say: clearly sitting ones keep it down
        if legs == false { rise = min(rise, 0.3) }
        // Leaning over sideways moves everything as well, but the shoulders are no longer level
        if !state.standing, let a = f.left.shoulder, let b = f.right.shoulder, abs(a.y - b.y) > 0.4 * abs(a.x - b.x) * f.aspect { rise = min(rise, 0.3) }
        if rise < -0.9 {
            // Was standing when first measured, and has sat down now
            sitting = nil; samples = []; firstSeen = f.time
            hold(false, f.time, "sat down")
            return
        }
        hold(rise > (state.standing ? 0.4 : 0.75), f.time, "head \(Self.tenths(head)) shoulders \(Self.tenths(body))")
        // Shifting on the chair moves the zero along slowly; standing up is much quicker than that
        if !state.standing, riseSince == nil, let face = f.face, !tilted {
            let k: CGFloat = 0.004
            base.y += (face.center.y - base.y) * k
            base.h += (face.height - base.h) * k
            if let sh = shoulder { base.shoulder = base.shoulder.map { $0 + (sh - $0) * k } ?? sh }
            sitting = base
        }
    }

    private static func tenths(_ v: CGFloat?) -> String { v.map { String(format: "%+.1f", Double($0)) } ?? "?" }

    /// Changes only after a quarter of a second
    private mutating func hold(_ up: Bool, _ t: Double, _ why: String) {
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
            state.why = why
            riseSince = nil
        }
    }
}
