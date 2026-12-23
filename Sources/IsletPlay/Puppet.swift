import CoreGraphics
import Foundation

// MARK: - The islander as a puppet (DESIGN.md §28)
//
// Pure state: give it the time, the pointer and what the camera saw, and it says how to draw the next frame.
// No timers and no views, so the tests can run minutes of it in a moment and an iPhone version can reuse it.
// Units are those of the character's drawing: 100 = its square, y down; the ground is y 92.

public enum PuppetMood: Equatable, Sendable {
    case calm, happy, surprised, wink, dizzy, squeezed, sleepy, sad
}

/// Everything the drawing needs for one frame
public struct PuppetPose: Equatable, Sendable {
    public struct Arm: Equatable, Sendable {
        /// 0 = tucked away, 1 = fully out
        public var out: CGFloat = 0
        /// The wrist, in the character's space (before it leans)
        public var hand = CGPoint(x: 50, y: 74)
        public var shape = HandShape.open(.right)
        /// A short swell when it shows a gesture it has just worked out
        public var pop: CGFloat = 0
        /// 0 = beside its body, 1 = stretched out of the screen towards the person
        public var near: CGFloat = 0
        /// Their hands have just met: rays around it, 1 fading to 0
        public var clap: CGFloat = 0
    }

    /// From the middle of the island, and above it
    public var x: CGFloat = 0
    public var lift: CGFloat = 0
    /// Degrees, positive = leans to the right
    public var tilt: CGFloat = 0
    /// Vertical scale (the width gives way)
    public var stretch: CGFloat = 1
    /// Head turned / nodding, degrees
    public var yaw: CGFloat = 0
    public var pitch: CGFloat = 0
    public var gaze = CGPoint.zero
    public var eyeLeft: CGFloat = 1
    public var eyeRight: CGFloat = 1
    public var mouthOpen: CGFloat = 0
    public var tongue: CGFloat = 0, tongueX: CGFloat = 0
    /// Lips pushed forward
    public var pucker: CGFloat = 0
    public var smile: CGFloat = 0
    public var mood = PuppetMood.calm
    public var blush: CGFloat = 0
    public var sprout: CGFloat = 0
    public var left = Arm()
    public var right = Arm()
    /// 0 = sitting, 1 = standing on its feet
    public var legs: CGFloat = 0
    /// How much of `lift` only keeps a leaning, sitting body on the island. It is not off the ground then
    public var leanLift: CGFloat { abs(sin(tilt * .pi / 180)) * 3 * (1 - legs) }
    /// 0 = its bottom stays put when it leans, 1 = the whole body turns (hanging in the air)
    public var stiff: CGFloat = 0
    public var stride: CGFloat = 0
    public var walking: CGFloat = 0
    /// It is working out a gesture: a puzzled face, and three dots over its head
    public var think: CGFloat = 0
    /// Got it: a few rays over its head, 1 fading to 0
    public var idea: CGFloat = 0
    /// Which side it looks and pulls its mouth to while it thinks, -1...1
    public var ponder: CGFloat = 0
    public var asleep: CGFloat = 0
    /// For the moving bits (dizzy spirals, sleep letters, thinking dots)
    public var clock: Double = 0
    /// How far the island is widened for walking, 0...1
    public var island: CGFloat = 0
    /// Degrees it has rolled over as a whole, like an egg on a slope (`tilt` only bends its upper half)
    public var roll: CGFloat = 0

    public init() { left.shape = .open(.left) }
    public func arm(_ s: ScreenSide) -> Arm { s == .left ? left : right }
}

public struct Puppet: Sendable {
    public private(set) var pose = PuppetPose()
    /// Reduce Motion: it answers, but nothing bounces, sways or moves by itself
    public var calm = false
    /// How far it may walk to each side
    public var range: CGFloat = 90
    /// The pointer in the character's space, seen from its seat; nil = not over the page
    public var pointer: CGPoint? { didSet { if pointer != oldValue { pointerMoved = clock } } }
    /// What the camera sees; nil = not playing
    public var mirror: MirrorState?
    /// The gesture it shows, by side, and how many it has worked out (log and tests)
    public private(set) var showing: [ScreenSide: HandSign] = [:]
    public private(set) var copied = 0
    /// Gestures it has worked out before (`HandSign.lesson`): those it shows at once, without thinking.
    /// The caller keeps them between launches; they are only finger combinations
    public var learned: Set<Int> = [HandSign.open.lesson]

    /// What it knows about this person's hand. The caller gives it to the camera and keeps it (`Keepsake`)
    public var memory = HandMemory()
    /// It shows one gesture after the other and learns how this person's hand looks in each
    private var school: HandClass?
    private var schoolSide = ScreenSide.right
    private var schoolSaw = -1.0
    private var schoolAlone = 0.0
    /// The last pictures of each hand, for learning from what it asked for while playing
    private var recent: [(t: Double, side: ScreenSide, x: [Float], plain: HandSign)] = []

    /// For the page: which gesture it is showing, the how manieth, and how long it has been held
    public struct Lesson: Equatable, Sendable {
        public var sign: HandSign
        public var at: Int, count: Int
        public var progress: CGFloat
    }

    public var lesson: Lesson? {
        school.flatMap { $0.at < $0.count ? Lesson(sign: $0.sign, at: $0.at, count: $0.count, progress: ($0.progress * 20).rounded() / 20) : nil }
    }

    /// How much the ground leans, for a phone in the hand: the sideways part of gravity, -1...1, positive = the right side
    /// is lower. Always 0 on a Mac
    public var slope: CGFloat = 0
    /// How far to either side there is room, from the middle; the hands stay inside, and it bumps into the edge when it slides
    public var room: CGFloat = 200

    /// Something it can be felt by in the hand
    public enum Bump: Equatable, Sendable { case land(CGFloat), edge(CGFloat), clap, shown, dizzy }
    private var bumps: [Bump] = []
    public mutating func takeBumps() -> [Bump] {
        defer { bumps = [] }
        return bumps
    }

    private enum Body: Equatable { case seated, pressed, held, falling, walkingHome, sliding }
    private var body = Body.seated
    private var clock: Double = 0
    private var started = false
    private var dice: UInt64 = 0x9E37_79B9_7F4A_7C15

    private var x = Spring(), lift = Spring(), stretch = Spring(1), tilt = Spring(), sprout = Spring()
    private var legs: CGFloat = 0
    private var rise = Spring()
    private var roll = Spring()
    /// Rolling, not just sliding; and since when the ground has been level again
    private var rolling = false
    private var rolled: CGFloat = 0
    private var levelSince: Double?
    private var jolts: [Double] = []
    // Mouse
    private var pressedAt = 0.0
    private var pressPoint = CGPoint.zero
    private var grab = CGPoint.zero
    private var clicks: [Double] = []
    private var pointerMoved = 0.0
    // Moods and small acts
    private var mood = PuppetMood.calm
    private var moodUntil = 0.0
    private var blinkAt = 2.0
    private var glanceAt = 5.0
    private var glance = CGPoint.zero
    private var asleep = false
    private var hello: (side: ScreenSide, from: Double)?
    /// A gesture it shows from memory, and when it began
    private var trick: (lesson: Int, side: ScreenSide, from: Double)?
    private var tricksShown = 0
    /// The name bubble is open on the right: hands it raises on its own go up on the left, so they don't cover the text
    public var rightIsTaken = false
    private var ideaAt = -10.0
    private var handsDownSince = 0.0
    private var askedAt = -100.0
    /// “Can you do this one?”: the gesture it is waiting for while playing, and how often the person did it
    public private(set) var asks: Int?
    public private(set) var matched = 0
    private var lastPresent = false
    private var peekSide: ScreenSide?
    private var arms: [ScreenSide: Arm] = [.left: Arm(), .right: Arm()]
    // Games
    public struct Match: Equatable, Sendable {
        /// Rounds the person won, it won, and nobody won
        public var yours = 0, its = 0, draws = 0
        /// The last round
        public var you: Throw?, it: Throw?
    }
    private struct Duel: Sendable {
        var side: ScreenSide
        /// Decided at the first stroke, long before the person's hand opens
        var mine: Throw
        var from: Double
        /// Strokes so far. After only one it still copies the person
        var strokes = 0
        var shown = false
        var over: Double?
        /// The person picked a sign with the mouse: it beats the time alone
        var picked: Throw?
        /// It counts, and reads the person's hand on the third word
        var call: HandCall?
        /// What the person showed; it counts once its own hand is open
        var theirs: Throw?
    }
    /// What it says about the game
    public enum Say: Equatable, Sendable {
        case offer
        /// The words it counts with, 0...2
        case count(Int)
        /// It couldn't see what the person threw
        case again
    }
    /// Who began it: itself, the person's fist, or the menu
    private enum Asked { case itself, fist, menu }
    private struct Meeting: Sendable {
        var kind: HandGames.Touch, side: ScreenSide
        var progress: CGFloat = 0
        var met: Double?
        var height: CGFloat = 0
    }
    /// The score, from the first finished round on; nil = no game
    public private(set) var match: Match?
    /// What it knows about this person's habits. The caller keeps it between launches
    public var rival = Rival()
    /// It asks “rock paper scissors?”: once, and only for a few seconds
    public private(set) var offers = false
    private var games = HandGames()
    private var gamesSaw = -1.0
    private var wavesSaw = 0
    private var duel: Duel?
    private var meeting: Meeting?
    private var lastRound = 0.0
    private var playingSince: Double?
    private var offeredAt: Double?
    private var asked = Asked.itself
    /// A fist, and any hand, that has been held up without a gap
    private var fist = Hold(), raised = Hold()
    private struct Hold: Sendable {
        var side: ScreenSide?
        var from = 0.0, last = 0.0
        /// How often it turned back, in either direction, and since when this is counted
        var turns = 0
        private var x = Swing(), y = Swing()
        private struct Swing: Sendable {
            var low = CGFloat.infinity, high = -CGFloat.infinity, up: Bool?, turns = 0
            /// A third of a palm is a movement, less is a hand that isn't quite still
            mutating func add(_ v: CGFloat) {
                (low, high) = (min(low, v), max(high, v))
                if up != false, high - v > 0.35 {
                    if up == true { turns += 1 }
                    (up, low) = (false, v)
                } else if up != true, v - low > 0.35 {
                    if up == false { turns += 1 }
                    (up, high) = (true, v)
                }
            }
        }

        mutating func follow(_ now: ScreenSide?, _ m: MirrorState, _ t: Double) {
            guard let now, let h = m.hand(now) else {
                if side != nil, t - last > 0.3 { self = Hold() }
                return
            }
            if side != now { self = Hold(); (side, from) = (now, t) }
            last = t
            let k = max(0.01, h.palm)
            x.add(h.spot.x / k); y.add(h.spot.y / k)
            turns = max(x.turns, y.turns)
        }

        mutating func recount() { (x, y, turns) = (Swing(), Swing(), 0) }
    }
    private var lastBob = -9.0, lastOffer = -99.0, misses = 0
    /// For the log: what the games saw, to set their limits by
    private var diary: [String] = []

    private struct Arm: Sendable {
        var x = Spring(50), y = Spring(74), pop = Spring(), near = Spring()
        var clapAt = -10.0
        var out: CGFloat = 0
        var target: HandShape?
        /// A gesture being worked out, and for how long it has been looked at
        var puzzling: HandSign?
        var studied = 0.0
        /// Something else has been seen since then; a moment of it (a badly read frame) doesn't count
        var otherSince: Double?
    }

    public init() {}

    /// How long it thinks about a gesture it has never seen
    public static let study = 0.95

    /// The filter's and `follow`'s share of the delay for a movement at an ordinary speed, tuned together with the filter for little delay, little overshoot and a still picture when the person is still
    private static let lag = 0.030

    /// True when nothing would change until the next event: the caller can stop drawing
    public var resting: Bool {
        guard mirror == nil, body == .seated, hello == nil, trick == nil, legs < 0.01, mood == .calm || clock > moodUntil else { return false }
        let armsIn = arms.values.allSatisfy { $0.out < 0.01 }
        return armsIn && calm && stretch.isStill(at: 1, 0.004) && lift.isStill(at: 0, 0.05) && clock - pointerMoved > 0.5
    }

    private mutating func random() -> Double {
        dice ^= dice << 13; dice ^= dice >> 7; dice ^= dice << 17
        return Double(dice % 10_000) / 10_000
    }

    private mutating func feel(_ m: PuppetMood, _ seconds: Double) {
        mood = m
        moodUntil = clock + seconds
    }

    // MARK: Mouse

    /// `p` in the character's space as it is on screen now
    public mutating func press(at p: CGPoint) {
        body = .pressed
        pressedAt = clock
        pressPoint = p
        grab = CGPoint(x: x.x + 50 - p.x, y: -lift.x + 60 - p.y)
        asleep = false
        pointerMoved = clock
        hello = nil
        trick = nil
    }

    public mutating func drag(to p: CGPoint) {
        pointerMoved = clock
        pointer = p
        if body == .pressed, (p - pressPoint).length > 5 {
            body = .held
            feel(.surprised, 0.5)
        }
    }

    public mutating func release() {
        guard body == .pressed || body == .held else { return }
        let wasClick = body == .pressed
        body = lift.x > 1 || abs(x.x) > 1 ? .falling : .seated
        guard wasClick else { return }
        // A click: up it bounces, with another face each time; too many in a row make it dizzy
        clicks.removeAll { clock - $0 > 1.8 }
        clicks.append(clock)
        if !calm { stretch.v += 5.5; lift.v += 60; body = .falling }
        if clicks.count >= 5 {
            clicks = []
            feel(.dizzy, 2.4)
            bumps.append(.dizzy)
            return
        }
        switch Int(random() * 4) {
        case 0: feel(.happy, 1.1)
        case 1: feel(.wink, 0.7)
        case 2: feel(.squeezed, 0.6)
        default: feel(.happy, 1.3)
        }
        guard clicks.count == 1 else { return }
        let side: ScreenSide = rightIsTaken || pressPoint.x - 50 < x.x ? .left : .right
        // Every other click it shows something it has learned, otherwise it waves
        tricksShown += 1
        if tricksShown % 2 == 1, let g = nextTrick() { trick = (g, side, clock) } else { hello = (side, clock) }
    }

    /// The phone was shaken: one jolt, `side` -1...1 where it threw the islander, `force` about 1 for a firm one.
    /// Several in a row make it dizzy
    public mutating func shake(_ side: CGFloat, _ force: CGFloat) {
        guard body != .held, body != .pressed else { return }
        asleep = false
        jolts.removeAll { clock - $0 > 1.6 }
        jolts.append(clock)
        if !calm, body != .sliding {
            let f = clamp(force, 0.4, 1.6)
            lift.v = max(lift.v, 0) + 70 * f
            x.v += clamp(side, -1, 1) * 130 * f
            stretch.v += 2.5 * f
            body = .falling
        }
        if jolts.count >= 5 {
            jolts = []
            feel(.dizzy, 2.8)
            bumps.append(.dizzy)
        } else if mood != .dizzy {
            feel(.surprised, 0.5)
        }
    }

    /// The gestures it knows, one after the other; an open hand is no trick
    private func nextTrick() -> Int? {
        let known = learned.subtracting([HandSign.open.lesson]).sorted()
        return known.isEmpty ? nil : known[(tricksShown / 2) % known.count]
    }

    /// While playing: hands down for a while, so it shows a gesture itself and waits for the person to do it
    private mutating func invite(_ seen: MirrorState?) {
        guard let seen, seen.left == nil, seen.right == nil, !seen.standing, body == .seated, hello == nil, match == nil, !offers else {
            handsDownSince = clock
            if seen == nil { asks = nil }
            return
        }
        if asks != nil, clock - askedAt > 8 { asks = nil }
        // After a while of playing it asks for a game, once
        if !calm, offeredAt == nil, let since = playingSince, clock - since > 45, clock - handsDownSince > 3, asks == nil {
            propose(.itself)
            return
        }
        guard !calm, clock - handsDownSince > 5, clock - askedAt > 14, let g = nextTrick() else { return }
        tricksShown += 2
        askedAt = clock
        asks = g
        trick = (g, rightIsTaken || tricksShown % 4 < 2 ? .left : .right, clock)
    }

    // MARK: Learning one person's hand

    /// It goes through the gestures of `HandClass`; the person does each one after it
    public mutating func teach() {
        guard mirror != nil, school == nil else { return }
        if match != nil { endGame("上课") } // l10n-ignore: log only
        (offers, asks, trick, hello, meeting) = (false, nil, nil, nil, nil)
        school = HandClass(clock)
        schoolAlone = clock
        schoolSide = rightIsTaken ? .left : .right
        feel(.happy, 1)
    }

    public mutating func skipSign() { school?.skip(clock) }

    /// Finished, or stopped in between: what was learned so far counts. True = something was
    @discardableResult
    public mutating func endSchool() -> Bool {
        guard let c = school else { return false }
        school = nil
        (offers, handsDownSince, askedAt) = (false, clock, clock)
        guard c.done > 0 else { return false }
        memory.judge()
        diary.append("上课：学了 \(c.done) 个手势，认对 \(memory.before)% → \(memory.after)%，\(memory.inUse ? "用上了" : "没变好，不用")") // l10n-ignore: log only
        ideaAt = clock
        feel(.happy, 2)
        return true
    }

    private mutating func stepSchool(_ seen: MirrorState?) {
        guard mirror != nil else { endSchool(); return }
        guard let seen else {
            if clock - schoolAlone > 6 { endSchool() }
            return
        }
        schoolAlone = clock
        guard seen.time != schoolSaw else { return }
        schoolSaw = seen.time
        let sign = school!.sign
        // It shows the gesture on the side where the person's hand is, like a mirror
        if seen.hand(schoolSide) == nil, seen.hand(schoolSide == .left ? .right : .left) != nil, !rightIsTaken { schoolSide = schoolSide == .left ? .right : .left }
        switch school!.read(seen, &memory) {
        case .learned:
            learned.insert(sign.lesson)
            feel(.happy, 0.9)
            bumps.append(.shown)
            if !calm {
                arms[schoolSide]!.pop.v += 6
                if body == .seated { stretch.v += 2.6; lift.v += 70; body = .falling }
            }
        case .none, .skipped: break
        }
        if school!.over || school!.missed >= 3 { endSchool() }
    }

    /// Waves with one hand (greeting; also when someone sits down in front of the camera)
    public mutating func greet(_ side: ScreenSide = .right) {
        hello = (side, clock)
        feel(.happy, 1.4)
        asleep = false
    }

    // MARK: One step

    public mutating func step(_ now: Double) {
        if !started {
            started = true
            clock = now
            pointerMoved = now
            blinkAt = now + 1.5
            glanceAt = now + 4
        }
        let dt = min(0.05, max(0.001, now - clock))
        clock = now
        let seen = mirror.flatMap { $0.present ? $0 : nil }
        // Total age of the picture (exposure, recognition, waiting for the screen), plus what the smoothing itself holds
        // back (`lag`): moving things are drawn that much further on
        let ahead = mirror.map { clamp(now - $0.time + Self.lag, 0, 0.13) } ?? 0

        if school != nil {
            stepSchool(seen)
            (asks, handsDownSince) = (nil, now)
        } else {
            stepGames(seen)
            if mirror != nil { invite(seen) } else { asks = nil; handsDownSince = now }
        }
        stepBody(dt, seen, ahead)
        stepArms(dt, seen, ahead)
        stepFace(dt, seen, ahead)
        // Only the bits that move by themselves need the time; without it equal poses are equal and nothing is redrawn
        pose.clock = pose.think > 0 || pose.idea > 0 || pose.asleep > 0 || pose.mood == .dizzy ? now : 0
    }

    // MARK: Body: sitting, held, falling, walking

    private mutating func stepBody(_ dt: Double, _ seen: MirrorState?, _ ahead: Double) {
        let before = x.x
        var stretchGoal: CGFloat = 1, tiltGoal: CGFloat = 0, legsGoal: CGFloat = 0, walk = false
        let follows = body == .seated || body == .walkingHome

        switch body {
        case .pressed:
            stretchGoal = 0.80
            if clock - pressedAt > 0.5 { stretchGoal = 0.74 }
        case .held:
            let p = (pointer ?? pressPoint) + grab
            x.step(to: p.x - 50, hz: calm ? 6 : 3.6, damping: calm ? 1 : 0.62, dt)
            lift.step(to: max(-3, 60 - p.y), hz: calm ? 6 : 3.6, damping: calm ? 1 : 0.62, dt)
            legsGoal = lift.x > 8 ? 1 : 0
            // Hanging by its middle it swings behind the movement and gets longer when pulled fast
            tiltGoal = clamp(-x.v * 0.09, -42, 42)
            stretchGoal = 1 + clamp(abs(lift.v) * 0.0009 + hypot(x.v, lift.v) * 0.0002, 0, 0.30)
        case .sliding:
            lift.step(to: 0, hz: 5, damping: 1, dt)
            slide(dt, &legsGoal, &tiltGoal)
        case .falling:
            lift.v -= 900 * CGFloat(dt)
            lift.x += lift.v * CGFloat(dt)
            x.x += x.v * CGFloat(dt)
            x.v *= CGFloat(exp(-dt * 2.5))
            legsGoal = lift.x > 14 ? 1 : 0
            tiltGoal = clamp(x.v * 0.04, -20, 20)
            if lift.x <= 0 {
                let hit = -lift.v
                lift = Spring(0)
                x.v = 0
                if !calm { stretch.v -= clamp(hit * 0.022, 0.5, 9) }
                if hit > 330 { feel(.squeezed, 0.45) }
                if hit > 90 { bumps.append(.land(clamp(hit / 420, 0.2, 1))) }
                body = abs(x.x) > 3 ? .walkingHome : .seated
            }
        case .seated, .walkingHome:
            lift.step(to: 0, hz: 5, damping: 1, dt)
        }

        // The ground leans too much to stay
        if follows, seen == nil, !calm, duel == nil, abs(slope) > Self.slips {
            body = .sliding
            (rolling, rolled, levelSince) = (false, 0, nil)
            (hello, trick, asleep) = (nil, nil, false)
            feel(.surprised, 0.6)
        } else if follows {
            // Where to be: following a standing person, waiting where they left, or home
            var goal: CGFloat = 0, speed: CGFloat = 60
            if let s = seen, s.standing {
                goal = clamp(s.x.ahead(ahead, most: 0.12), -1, 1) * range
                speed = 420
                legsGoal = 1
                peekSide = nil
            } else if let side = peekSide {
                goal = side.sign * range
                speed = 150
                legsGoal = 1
            }
            let gap = goal - x.x
            if abs(gap) > 2.5 || (walk && abs(gap) > 0.5) || (body == .walkingHome && abs(gap) > 0.5) {
                legsGoal = 1
                walk = legs > 0.55
                if walk {
                    let want = clamp(gap * 7, -speed, speed)
                    x.v += (want - x.v) * CGFloat(1 - exp(-dt / 0.06))
                    x.x += x.v * CGFloat(dt)
                }
            } else {
                x.v *= CGFloat(exp(-dt * 14))
                x.x += x.v * CGFloat(dt)
                if body == .walkingHome { body = .seated }
            }
            tiltGoal = clamp(x.v * 0.035, -12, 12)
        }

        let speed = abs(x.v)
        ease(&pose.walking, to: walk && speed > 6 ? 1 : 0, 0.07, dt)
        pose.stride += abs(x.x - before) * 0.13
        ease(&pose.stiff, to: body == .held || body == .falling && lift.x > 14 ? 1 : 0, 0.10, dt)
        ease(&legs, to: legsGoal, legsGoal > legs ? 0.09 : 0.14, dt)
        rise.step(to: legs, hz: 4.5, damping: calm ? 1 : 0.6, dt)

        stretch.step(to: stretchGoal, hz: calm ? 6 : 3.4, damping: calm ? 1 : 0.34, dt)
        // Not playing, or nobody there: a gentle lean. In front of the camera the head is copied instead (below)
        if let s = seen, body != .held, body != .pressed {
            // The same way and by the same angle as the person's head, on top of a slight lean from walking
            tilt.x = clamp(s.roll.ahead(ahead, most: 6), -55, 55) * follow(dt) + tilt.x * (1 - follow(dt))
            tilt.v = 0
            pose.tilt = tilt.x + tiltGoal * pose.walking * 0.4 - (calm ? 0 : pose.ponder * pose.think * 6)
        } else {
            tilt.step(to: tiltGoal, hz: calm ? 5 : 2.6, damping: calm ? 1 : 0.38, dt)
            pose.tilt = tilt.x
        }

        let bob = calm ? 0 : abs(sin(pose.stride * .pi)) * 2.2 * pose.walking
        pose.x = x.x
        // Leaning over an edge lifts the middle a little, or the face would sink into the island
        pose.lift = lift.x + rise.x * 13 + bob
        pose.stretch = clamp(stretch.x, 0.55, 1.45)
        if body != .sliding, roll.x != 0 {
            // Picked up in the middle of a roll: upright again the short way
            roll.x = roll.x.remainder(dividingBy: 360)
            roll.step(to: 0, hz: 3, damping: 0.8, dt)
            if roll.isStill(at: 0, 0.1) { roll = Spring() }
        }
        pose.roll = roll.x
        pose.legs = legs
        pose.lift += pose.leanLift
        ease(&pose.island, to: (seen?.standing == true || peekSide != nil || abs(x.x) > 30) ? 1 : 0, 0.25, dt)

        // The sprout lags behind everything the head does
        let shove = -(x.v * 0.10) - tilt.v * 0.03 - pose.tilt * 0.25
        sprout.step(to: calm ? 0 : clamp(shove, -45, 45), hz: 2.3, damping: 0.25, dt)
        pose.sprout = sprout.x
    }

    /// About 12°: from here on it slips; about 30°: it falls over and rolls
    static let slips: CGFloat = 0.21, falls: CGFloat = 0.50
    /// Half its width: it rolls on that
    static let girth: CGFloat = 35

    private mutating func slide(_ dt: Double, _ legsGoal: inout CGFloat, _ tiltGoal: inout CGFloat) {
        let edge = max(10, room - Self.girth - 1)
        if abs(slope) > Self.falls { rolling = true }
        // Feet hold a little, a rolling egg hardly at all
        let grip = rolling ? 0.04 : 0.13
        let push = abs(slope) > grip ? slope - (slope > 0 ? grip : -grip) : 0
        x.v += push * 620 * CGFloat(dt)
        x.v *= CGFloat(exp(-dt * (push == 0 ? (rolling ? 2.6 : 9) : 0.9)))
        let before = x.x
        x.x += x.v * CGFloat(dt)
        if abs(x.x) > edge {
            let hit = abs(x.v)
            x.x = x.x > 0 ? edge : -edge
            x.v = hit > 60 ? -x.v * 0.34 : 0
            if hit > 60 {
                stretch.v += clamp(hit * 0.012, 0.5, 5)
                bumps.append(.edge(clamp(hit / 420, 0.15, 1)))
                if hit > 200, mood != .dizzy { feel(.squeezed, 0.4) }
            }
        }
        if rolling {
            let turn = (x.x - before) / Self.girth * 180 / .pi
            roll.x += turn
            rolled += abs(turn)
        } else {
            legsGoal = 1
            // It leans against the slope and trips along
            tiltGoal = clamp(-slope * 70, -26, 26)
        }

        // Level again: it gets up, and walks home
        guard abs(slope) < Self.slips * 0.8 else { levelSince = nil; return }
        let since = levelSince ?? clock
        levelSince = since
        guard rolling else {
            if clock - since > 0.12 { body = .walkingHome }
            return
        }
        guard abs(x.v) < 45, clock - since > 0.35 else { return }
        let turned = rolled
        (rolling, rolled) = (false, 0)
        body = abs(x.x) > 3 ? .walkingHome : .seated
        lift.v += 60
        if turned > 200 {
            feel(.dizzy, 1.8)
            bumps.append(.dizzy)
        } else {
            feel(.happy, 1)
        }
    }

    /// Share of the way to a camera value covered in this step: only evens out the steps between two camera frames
    private func follow(_ dt: Double) -> CGFloat { CGFloat(1 - exp(-dt / 0.016)) }

    // MARK: Hands

    /// Person's space (shoulder widths from the middle of the shoulders) → the character's; ear height is ear height.
    /// A person holds a hand up in front of the chest, where the character has its face: such a hand goes beside the body.
    /// Two hands that come together (`apart` near 0) do meet in front of it
    static func place(_ x: CGFloat, _ y: CGFloat, _ side: ScreenSide, apart: CGFloat) -> CGPoint {
        let s = side.sign, out = x * s
        let beside = out > 0 ? 34 + out * 44 : 34 + out * 66
        let push = clamp((apart - 0.35) / 0.5, 0, 1)
        let reach = beside * push + out * 64 * (1 - push)
        return CGPoint(x: 50 + s * clamp(reach, -40, 92), y: clamp(78 + y * (y > 0 ? 80 : 60), -8, 103))
    }

    private mutating func stepArms(_ dt: Double, _ seen: MirrorState?, _ ahead: Double) {
        var thinking = false
        // How far apart the two hands are, in shoulder widths
        let apart: CGFloat = {
            guard let a = seen?.left, let b = seen?.right else { return 2 }
            return hypot(a.x.value - b.x.value, a.y.value - b.y.value)
        }()
        for side in ScreenSide.allCases {
            var a = arms[side]!
            let s = side.sign
            let own = side == .left ? pose.left.shape : pose.right.shape
            var goal = CGPoint(x: 50 + s * 34, y: 80), out: CGFloat = 0, quick = false
            var shape = a.target ?? .open(side)

            // The little jump of joy doesn't let go of the person's hand
            let round = duel.flatMap { $0.side == side ? $0 : nil }, meet = meeting.flatMap { $0.side == side ? $0 : nil }
            var near: CGFloat = 0
            if let c = school, body != .held, body != .pressed {
                (a.puzzling, a.target, showing[side]) = (nil, nil, nil)
                if side == schoolSide, !c.over {
                    out = 1
                    // It holds its hand still while the person holds theirs, and beckons a little while it waits
                    let nod = calm || c.progress > 0 ? 0 : sin(clock * 2 * .pi * 1.1) * 2
                    goal = CGPoint(x: 50 + s * 52, y: 50 + nod)
                    shape = .remembered(c.sign.lesson, side: side)
                    near = 0.22 + 0.16 * c.progress
                }
            } else if let h = seen?.hand(side), body != .held, body != .pressed, round?.picked == nil, round?.call == nil {
                out = 1
                trick = nil
                quick = true
                goal = Self.place(h.x.ahead(ahead, most: 0.22), h.y.ahead(ahead, most: 0.22), side, apart: apart)
                if let r = round, r.strokes > 1 || r.shown {
                    // Its own hand now: a fist in the same beat, and then what it had decided on
                    (a.puzzling, a.target, showing[side]) = (nil, nil, nil)
                    shape = .thrown(r.shown ? r.mine : .rock, side)
                    near = r.shown ? 0.34 : 0.08
                    // People end the last stroke low; what it shows has to be seen
                    if r.shown { goal.y = min(goal.y, 80) }
                } else if let m = meet {
                    (a.puzzling, a.target, showing[side]) = (nil, nil, nil)
                    shape = m.kind == .five ? .open(side) : .offered(side)
                    near = m.met == nil ? 0.15 + 0.6 * m.progress : 1
                    // Shaking: up and down together
                    let shake = m.kind == .shake && m.met != nil ? clamp((h.at.y - m.height) * 60, -16, 16) : 0
                    // Close things shift the other way when the person moves their head
                    let front = CGPoint(x: 50 + s * min(m.kind == .five ? 82 : 50, room - 43) - (seen?.x.value ?? 0) * 22, y: (m.kind == .five ? 106 : 80) + shake)
                    goal = goal + (front - goal) * near
                } else {
                    shape = watch(h, side, &a, dt)
                    if a.puzzling != nil { thinking = true }
                }
            } else if let r = round, body == .seated || body == .falling || r.call != nil, r.over != nil || r.picked != nil || r.call != nil {
                // The person's hand is down already (or they play with the mouse, or it counts): it moves by itself
                (a.puzzling, a.target, showing[side]) = (nil, nil, nil)
                out = 1
                goal = CGPoint(x: 50 + s * 50, y: 62 + (r.shown || calm ? 0 : -abs(CGFloat(cos((clock - r.from) / (r.call == nil ? Self.pace : HandCall.beat) * .pi))) * 20))
                shape = .thrown(r.shown ? r.mine : .rock, side)
                near = r.shown ? 0.34 : 0.08
            } else if offers, duel == nil, side == (seen?.left == nil ? .left : .right), seen != nil, body == .seated, let from = offeredAt {
                // “Shall we?”: two strokes with the fist, a pause, and again
                let t = (clock - from).truncatingRemainder(dividingBy: 1.9)
                out = 1
                goal = CGPoint(x: 50 + s * 50, y: 62 - (t < 1 ? abs(CGFloat(cos(t / 0.5 * .pi))) * 18 : 18))
                shape = .thrown(.rock, side)
            } else if seen != nil, body == .seated || body == .falling, let busy = arms[side == .left ? .right : .left]!.puzzling, busy != .open {
                // The chin rests on the free fist, which taps it
                (a.puzzling, a.target, showing[side]) = (nil, nil, nil)
                out = 1
                let tap = calm ? 0 : max(0, sin(clock * 11)) * 2.4
                goal = CGPoint(x: 50 + s * 13, y: 108 - tap)
                shape = HandShape.make([], turned: s * -14, side: side)
            } else {
                a.puzzling = nil
                showing[side] = nil
                a.target = nil
                shape = .open(side)
                if body == .held {
                    // Dangling: both arms up, flapping a little
                    out = 1
                    let flap = calm ? 0 : sin(clock * 17 + (side == .left ? 0 : 1.7)) * 5
                    goal = CGPoint(x: 50 + s * 50, y: 44 + flap)
                } else if body == .falling, lift.x > 14 {
                    out = 1
                    goal = CGPoint(x: 50 + s * 44, y: 34)
                } else if body == .sliding, !rolling {
                    // Arms out for balance, paddling
                    out = 1
                    let flap = sin(clock * 13 + (side == .left ? 0 : .pi)) * 9
                    goal = CGPoint(x: 50 + s * 50, y: 58 + flap - s * slope * 26)
                } else if let g = trick, g.side == side {
                    if clock - g.from < 2.2 {
                        out = 1
                        let nod = calm ? 0 : sin((clock - g.from) * 2 * .pi * 1.6) * 2.5
                        goal = CGPoint(x: 50 + s * 52, y: 50 + nod)
                        shape = .remembered(g.lesson, side: side)
                    } else {
                        trick = nil
                    }
                } else if let g = hello, g.side == side {
                    let t = clock - g.from
                    if t < 1.5 {
                        out = 1
                        let swing = calm ? 0 : sin(t * 2 * .pi * 2.4) * 17
                        goal = CGPoint(x: 50 + s * 50, y: 44)
                        shape = HandShape.make([0, 1, 2, 3, 4], turned: s * 8 + swing, side: side)
                    } else {
                        hello = nil
                    }
                }
            }

            if a.out < 0.05, out > 0 {
                // Grows out of its side
                a.x = Spring(50 + s * 34)
                a.y = Spring(78)
            }
            ease(&a.out, to: out, out > a.out ? 0.05 : 0.09, dt)
            if quick, a.out > 0.8 {
                let k = follow(dt)
                (a.x.v, a.y.v) = (0, 0)
                a.x.x += (goal.x - a.x.x) * k
                a.y.x += (goal.y - a.y.x) * k
            } else {
                a.x.step(to: goal.x, hz: calm ? 5 : 4.5, damping: calm ? 1 : 0.6, dt)
                a.y.step(to: goal.y, hz: calm ? 5 : 4.5, damping: calm ? 1 : 0.6, dt)
            }
            a.pop.step(to: 0, hz: 3.2, damping: calm ? 1 : 0.35, dt)
            a.near.step(to: near, hz: near > a.near.x ? 5.5 : 3.5, damping: calm ? 1 : 0.72, dt)

            var p = PuppetPose.Arm()
            p.out = a.out
            p.hand = CGPoint(x: a.x.x, y: a.y.x)
            p.pop = a.pop.x
            p.near = max(0, a.near.x)
            p.clap = CGFloat(clamp(1 - (clock - a.clapAt) / 0.55, 0, 1))
            p.shape = own.mixed(shape, CGFloat(1 - exp(-dt / (quick ? 0.035 : 0.05))))
            if side == .left { pose.left = p } else { pose.right = p }
            arms[side] = a
        }
        ease(&pose.think, to: thinking ? 1 : 0, thinking ? 0.06 : 0.09, dt)
    }

    /// Fingers: an open hand is copied at once. Any other gesture it looks at, works out for a moment while its own hand
    /// tries it, and then shows with joy; from then on its fingers follow the person's for as long as the gesture stays the same
    private mutating func watch(_ h: MirrorState.Hand, _ side: ScreenSide, _ a: inout Arm, _ dt: Double) -> HandShape {
        if let plain = h.plain, !memory.isEmpty, recent.last(where: { $0.side == side })?.t != h.seen { recent.append((h.seen, side, h.measures, plain)) }
        if let old = recent.first, clock - old.t > 1.5 { recent.removeAll { clock - $0.t > 1 } }
        /// While it thinks: two half-hearted tries between an open hand and the real thing
        func attempt(_ goal: HandShape?) -> HandShape {
            guard let goal, a.puzzling != nil else { return a.target ?? .open(side) }
            let k = calm ? 0.3 : 0.62 * pow(sin(a.studied / Self.study * 2 * .pi), 2)
            return HandShape.open(side).mixed(goal, CGFloat(k))
        }
        guard let shape = h.shape else {
            a.puzzling = nil
            return a.target ?? .open(side)
        }
        let clean = h.sign.map { shape.tidied($0, side: side, by: 0.5) }
        if let puzzle = a.puzzling, h.sign != puzzle {
            // Fingers move and frames are misread: it only gives up after a while of something else
            if a.otherSince == nil { a.otherSince = clock }
            if clock - a.otherSince! < 0.28 { return attempt(clean) }
            (a.puzzling, a.otherSince) = (nil, nil)
        }
        guard let sign = h.sign, let clean else { return a.target ?? .open(side) }
        if sign == .open || sign == showing[side] || sign.fingers == 0b11110 && showing[side] == .open {
            a.puzzling = nil
            if sign == .open { showing[side] = .open }
            a.target = clean
            return clean
        }
        // The first time it has to work a gesture out; one it knows comes at once
        let known = learned.contains(sign.lesson)
        if !known {
            if a.puzzling != sign { (a.puzzling, a.studied) = (sign, 0) }
            a.otherSince = nil
            a.studied += dt
            guard a.studied >= Self.study else { return attempt(clean) }
            learned.insert(sign.lesson)
            ideaAt = clock
        }
        a.puzzling = nil
        a.target = clean
        showing[side] = sign
        copied += 1
        diary.append("手势 \(side == .left ? "左" : "右") \(String(sign.fingers, radix: 2))\(sign.pinch ? "捏" : "") \(known ? "会" : "新")") // l10n-ignore: log only
        if sign.lesson == asks {
            // The person did the one it asked for. That is another look at how their hand does it
            let mine = recent.filter { $0.side == side && clock - $0.t < 0.8 }.map { ($0.x, $0.plain) }
            if !memory.isEmpty, mine.count >= 6 {
                memory.add(sign, mine)
                memory.judge()
            }
            asks = nil
            matched += 1
            feel(.happy, 1.4)
            if !calm, body == .seated { stretch.v += 3.2; lift.v += 110; body = .falling }
        }
        // Joy shows in its eyes for a new one only: otherwise they stay the person's
        if !known { feel(.happy, 1.2) }
        if !calm {
            a.pop.v += known ? 2.5 : 6
            // Proud of a new one: a little jump
            if !known, body == .seated { stretch.v += 3.2; lift.v += 95; body = .falling }
        }
        return clean
    }

    // MARK: Games

    /// One stroke of its own beat, seconds
    static let pace = 0.42
    private static let verdict = 1.7

    /// The order in which it plays differs from launch to launch
    public mutating func shuffle(_ seed: UInt64) { dice = seed | 1 }

    /// What happened since the last call, for the log
    public mutating func takeDiary() -> [String] {
        defer { diary = [] }
        return diary
    }

    private mutating func decide() -> Throw {
        var d = dice
        defer { dice = d }
        return rival.choose {
            d ^= d << 13; d ^= d >> 7; d ^= d << 17
            return Double(d % 10_000) / 10_000
        }
    }

    /// A round with the mouse: the person has picked, it doesn't know yet what
    public mutating func play(_ theirs: Throw) {
        guard duel == nil || duel?.over != nil else { return }
        asleep = false
        hello = nil
        trick = nil
        duel = Duel(side: rightIsTaken || Int(random() * 2) == 0 ? .left : .right, mine: decide(), from: clock, picked: theirs)
    }

    /// The person picked “rock paper scissors” in the menu while the camera is on
    public mutating func offer() { propose(.menu) }

    private mutating func propose(_ who: Asked) {
        (offers, offeredAt, lastOffer, asked) = (true, clock, clock, who)
        handsDownSince = clock
        diary.append("问要不要猜拳（\(who)）") // l10n-ignore: log only
    }

    public var says: Say? {
        if let r = duel, r.call != nil { return r.over == nil ? .count(min(2, Int((clock - r.from) / HandCall.beat))) : nil }
        guard offers, duel == nil else { return nil }
        return misses > 0 ? .again : .offer
    }

    /// Whether to start counting. After the menu any hand held up is enough. Otherwise it takes a fist that stays: first it
    /// asks, and if the fist is shaken then, however, or still there after a while, it begins. A fist is also how a hand rests
    /// between two gestures, so it must not be quicker (§32). In a game every round needs a fist, or a hand that comes up anew
    private mutating func mayBegin(_ m: MirrorState) {
        fist.follow(ScreenSide.allCases.first { HandGames.fist(m, $0) }, m, clock)
        raised.follow(ScreenSide.allCases.first { m.hand($0).map { $0.seen == m.time && $0.fingers.count == 5 } ?? false }, m, clock)
        guard duel == nil, meeting == nil, body != .held, body != .pressed, offers || clock - lastBob > 1.2 else { return }
        // It is still learning what a fist is
        if let side = fist.side, arms[side]!.puzzling != nil { fist.from = clock }
        let held = fist.side == nil ? 0 : clock - fist.from
        if match != nil {
            if let side = fist.side, held > 0.3 { count(side) } else if let side = raised.side, raised.from > lastRound, clock - raised.from > (m.hand(side)?.sign == .open ? 0.6 : 0.3) { count(side) }
        } else if offers, asked == .menu {
            if let side = raised.side, clock - max(raised.from, offeredAt ?? 0) > 0.4 { count(side) }
        } else if let side = fist.side {
            if offers {
                if fist.turns >= 2 || clock - max(fist.from, offeredAt ?? 0) > Self.insists { count(side) }
            } else if held > (clock < waryUntil ? 3 : Self.insists), clock - lastOffer > (clock < waryUntil ? 90 : 30) {
                propose(.fist)
                fist.recount()
            }
        }
    }

    /// A fist held up this long, and as long again after it was asked, is meant
    private static let insists = 1.5

    private mutating func count(_ side: ScreenSide) {
        hello = nil
        trick = nil
        asks = nil
        duel = Duel(side: side, mine: decide(), from: clock, call: HandCall(from: clock, side: side))
        lastRound = clock
    }

    /// A game that came out of nowhere and stayed at one round was no game: for a minute it takes more to start one
    private var waryUntil = -1.0
    private var invited = false

    public mutating func endGame(_ why: String) {
        if let m = match, !invited, m.yours + m.its + m.draws < 2 { waryUntil = clock + 60 }
        invited = false
        misses = 0
        if let m = match { diary.append("猜拳结束（\(why)）你 \(m.yours) 它 \(m.its) 平 \(m.draws)") } // l10n-ignore: log only
        (match, duel, offers) = (nil, nil, false)
        rival.rest()
    }

    private mutating func stepGames(_ seen: MirrorState?) {
        if mirror == nil {
            // The camera is off: only a game with the mouse goes on
            if duel?.picked == nil { duel = nil }
            (meeting, offers, playingSince) = (nil, false, nil)
            (fist, raised, misses) = (Hold(), Hold(), 0)
            games = HandGames()
        } else if let m = seen {
            if playingSince == nil { (playingSince, wavesSaw) = (clock, m.waves) }
            if m.time != gamesSaw {
                gamesSaw = m.time
                if m.waves != wavesSaw {
                    wavesSaw = m.waves
                    if match != nil { endGame("挥手") } // l10n-ignore: log only
                }
                if duel?.call != nil {
                    if duel!.over == nil, duel!.theirs == nil, let a = duel!.call!.read(m) { answer(a) }
                } else {
                    games.wary = clock < waryUntil
                    // Once it has asked, it is the one who counts
                    let alone = match == nil && !offers
                    if games.beating != alone { games.beating = alone }
                    for e in games.read(m) { hear(e, m) }
                    diary += games.takeNotes()
                }
                mayBegin(m)
                tally(m)
            }
        }
        if offers, let at = offeredAt, clock - at > (asked == .fist ? 2.5 : 8), duel == nil { (offers, misses) = (false, 0) }
        if let r = duel {
            if let theirs = r.picked, r.over == nil {
                if clock - r.from > Self.pace * 2.5 { duel!.shown = true; bumps.append(.shown) }
                if clock - r.from > Self.pace * 2.8 { settle(theirs) }
            }
            if r.call != nil, r.over == nil {
                lastRound = clock
                if !r.shown, clock - r.from >= HandCall.shows { duel!.shown = true; bumps.append(.shown) }
                if duel!.shown, let theirs = r.theirs { settle(theirs) }
                // Nobody in the picture any more
                if clock - r.from > HandCall.shows + 2.5 { answer(.nothing(seen: false)) }
            }
            if let over = r.over, clock - over > Self.verdict { duel = nil }
        }
        // Whoever has played a few rounds may talk or laugh in between
        let pause = (match.map { $0.yours + $0.its + $0.draws } ?? 0) > 1 ? 8.0 : 5.0
        if match != nil, duel == nil, clock - lastRound > pause { endGame("没有再出手") } // l10n-ignore: log only
    }

    private struct Tally { var from = 0.0, frames = 0, faces = 0, hands = 0, undecided = 0, changes = 0; var last: [ScreenSide: HandSign] = [:] }
    private var tallied = Tally()

    /// Once a minute a line on how well it sees: numbers only, for finding out why something isn't recognised
    private mutating func tally(_ m: MirrorState) {
        if tallied.frames == 0 { tallied.from = clock }
        // Nobody may be reading the diary
        if diary.count > 300 { diary.removeFirst(150) }
        tallied.frames += 1
        if m.present { tallied.faces += 1 }
        let hands = ScreenSide.allCases.filter { m.hand($0)?.shape != nil && m.hand($0)?.seen == m.time }
        if !hands.isEmpty { tallied.hands += 1 }
        for s in hands {
            guard let sign = m.hand(s)?.sign else { tallied.undecided += 1; continue }
            if let last = tallied.last[s], last != sign { tallied.changes += 1 }
            tallied.last[s] = sign
        }
        guard clock - tallied.from > 60 else { return }
        let n = Double(tallied.frames), t = clock - tallied.from
        func share(_ v: Int) -> Int { Int((100 * Double(v) / n).rounded()) }
        diary.append("看得怎样：\(Int(n / t)) 帧/秒，有人 \(share(tallied.faces))%，有手 \(share(tallied.hands))%，手势没定 \(share(tallied.undecided))%，换手势 \(tallied.changes) 次，会的手势 \(learned.count)") // l10n-ignore: log only
        tallied = Tally()
    }

    private mutating func hear(_ e: HandGames.Event, _ m: MirrorState) {
        func f(_ v: CGFloat) -> String { String(format: "%.2f", v) }
        switch e {
        case let .bob(n, side, beat):
            diary.append("晃拳 \(n)（间隔 \(f(CGFloat(beat)))）") // l10n-ignore: log only
            (lastRound, lastBob) = (clock, clock)
            if n == 1 || duel == nil { duel = Duel(side: side, mine: decide(), from: clock) }
            duel?.strokes = n
            // Goes on and on: it is being waited for
            if n >= 4, clock - lastOffer > 30, clock >= waryUntil {
                duel = nil
                propose(.fist)
                fist.recount()
            }
        case .last:
            duel?.shown = true
            bumps.append(.shown)
            lastRound = clock
        case let .thrown(theirs, _):
            if offers { invited = true }
            offers = false
            settle(theirs)
        case .off:
            // Shaken, but nothing it could read: then it counts
            if let r = duel, r.over == nil {
                if r.strokes > 1, !offers, match == nil, clock - lastOffer > 30, clock >= waryUntil { propose(.fist) }
                duel = nil
            }
        case let .reach(kind, side, k):
            if meeting?.side != side || meeting?.kind != kind { meeting = Meeting(kind: kind, side: side) }
            meeting!.progress = max(k, meeting!.progress - 0.05)
        case let .touch(kind, side):
            diary.append("\(kind == .five ? "击掌" : "握手") 手 \(f(m.hand(side)?.size ?? 0)) 头 \(f(m.head?.height ?? 0)) 朝向 \(f(m.hand(side)?.facing ?? 0)) 指向 \(f(m.hand(side)?.aim ?? 0))") // l10n-ignore: log only
            meeting?.met = clock
            meeting?.height = m.hand(side)?.at.y ?? 0
            arms[side]!.clapAt = clock
            bumps.append(.clap)
            feel(.happy, 1.3)
            if !calm {
                arms[side]!.pop.v += 7
                if kind == .five, body == .seated { stretch.v += 3; lift.v += 80; body = .falling }
            }
        case .letGo:
            meeting = nil
        }
    }

    /// The end of a count
    private mutating func answer(_ a: HandCall.Answer) {
        switch a {
        case let .thrown(theirs, side):
            diary.append("数到三，看见 \(theirs) \(side == .left ? "左" : "右")手，\(String(format: "%.2f", clock - duel!.from)) 秒") // l10n-ignore: log only
            if asked != .fist { invited = true }
            (offers, misses) = (false, 0)
            duel!.theirs = theirs
        case let .nothing(seen):
            diary.append("数到三，\(seen ? "没看清" : "没有手")") // l10n-ignore: log only
            duel = nil
            misses += 1
            offers = false
            if seen, misses < 2 { propose(.menu) } else if match != nil { endGame("看不清") } else { misses = 0 } // l10n-ignore: log only
        }
    }

    private mutating func settle(_ theirs: Throw) {
        guard var r = duel, r.over == nil else { return }
        (r.shown, r.over) = (true, clock)
        duel = r
        var m = match ?? Match()
        (m.you, m.it) = (theirs, r.mine)
        if theirs.prey == r.mine {
            m.yours += 1
            feel(.sad, 1.3)
        } else if r.mine.prey == theirs {
            m.its += 1
            feel(.happy, 1.5)
            if !calm, body == .seated { stretch.v += 3.2; lift.v += 110; body = .falling }
        } else {
            m.draws += 1
            feel(.surprised, 0.9)
        }
        match = m
        rival.learn(theirs, against: r.mine)
        lastRound = clock
        if !calm { arms[r.side]!.pop.v += 4 }
        diary.append("猜拳 你 \(theirs) 它 \(r.mine)，你 \(m.yours) 它 \(m.its) 平 \(m.draws)") // l10n-ignore: log only
    }

    // MARK: Face

    private mutating func stepFace(_ dt: Double, _ seen: MirrorState?, _ ahead: Double) {
        if mood != .calm, clock > moodUntil { mood = .calm }
        var yaw: CGFloat = 0, pitch: CGFloat = 0, gaze = CGPoint.zero
        var left: CGFloat = 1, right: CGFloat = 1, open: CGFloat = 0, smile: CGFloat = 0, pucker: CGFloat = 0
        var tongue: CGFloat = 0, tongueX: CGFloat = 0
        var tau = 0.07

        // Someone came, or walked away
        if let m = mirror {
            if m.present, !lastPresent {
                peekSide = nil
                feel(.happy, 0.9)
                if seen?.left == nil, seen?.right == nil { hello = (.right, clock) }
            } else if !m.present, lastPresent {
                peekSide = m.leftTowards
                if peekSide == nil { feel(.surprised, 0.6) }
            }
            lastPresent = m.present
        } else {
            lastPresent = false
            peekSide = nil
        }

        if let s = seen {
            // Straight from the person: head, eyes, mouth
            asleep = false
            tau = 0.022
            yaw = s.yaw.ahead(ahead, most: 8)
            pitch = s.pitch.ahead(ahead, most: 5)
            gaze = s.gaze
            (left, right) = (s.eyeLeft, s.eyeRight)
            open = s.mouthOpen
            (tongue, tongueX) = (s.tongue, s.tongueX)
            smile = s.smile
            pucker = s.pucker
        } else if let side = peekSide {
            // Looks after them, and back now and then
            yaw = side.sign * (sin(clock * 1.1) > -0.6 ? 38 : -20)
        } else if mirror != nil {
            yaw = calm ? 0 : CGFloat(sin(clock * 0.9)) * 26
        } else {
            faceAlone(&yaw, &pitch, &gaze)
        }

        // Thinking: it looks up at the hand, then away to the other side, one eye narrowed and the mouth pulled aside
        let side: CGFloat = arms[.right]!.puzzling != nil ? 1 : -1, studied = max(arms[.left]!.studied, arms[.right]!.studied)
        ease(&pose.ponder, to: studied < Self.study * 0.55 ? side : -side, 0.05, dt)
        if pose.think > 0.05, seen != nil {
            gaze = CGPoint(x: pose.ponder * 0.95, y: -0.95)
            let narrow = 0.55, wide = 1.18
            if left > 0.4 { (left, right) = pose.ponder > 0 ? (narrow, wide) : (wide, narrow) }
            open = 0
            pitch -= 5
        }
        pose.idea = CGFloat(clamp(1 - (clock - ideaAt) / 0.9, 0, 1))

        // Its own blinks; in front of the camera the person's are copied instead
        if seen == nil {
            if clock > blinkAt + 0.13 { blinkAt = clock + 2 + random() * 3.5 }
            if clock > blinkAt, !asleep, !calm { (left, right) = (0, 0) }
        }
        if body == .held { left = 1.25; right = 1.25; open = max(open, 0.45) }

        ease(&pose.yaw, to: clamp(yaw, -60, 60), tau, dt)
        ease(&pose.pitch, to: clamp(pitch, -40, 40), tau, dt)
        ease(&pose.gaze.x, to: gaze.x, seen == nil ? 0.05 : 0.03, dt)
        ease(&pose.gaze.y, to: gaze.y, seen == nil ? 0.05 : 0.03, dt)
        // Eyelids go down in one or two frames
        ease(&pose.eyeLeft, to: left, 0.016, dt)
        ease(&pose.eyeRight, to: right, 0.016, dt)
        ease(&pose.mouthOpen, to: open, 0.022, dt)
        ease(&pose.tongue, to: tongue, 0.035, dt)
        ease(&pose.tongueX, to: tongueX, 0.05, dt)
        ease(&pose.pucker, to: pucker, 0.04, dt)
        ease(&pose.smile, to: max(smile, mood == .happy ? 1 : 0), 0.05, dt)
        ease(&pose.blush, to: mood == .happy || smile > 0.6 ? 1 : 0, 0.12, dt)
        ease(&pose.asleep, to: asleep ? 1 : 0, 0.3, dt)
        // A closed eye wins over a happy one: the blink has to be seen
        pose.mood = asleep ? .sleepy : (mood == .happy && seen.map { min($0.eyeLeft, $0.eyeRight) < 0.35 } == true ? .calm : mood)
    }

    /// No camera: it watches the pointer, looks around when nothing happens, and dozes off after a while
    private mutating func faceAlone(_ yaw: inout CGFloat, _ pitch: inout CGFloat, _ gaze: inout CGPoint) {
        let still = clock - pointerMoved
        if asleep {
            if still < 0.3 {
                asleep = false
                feel(.surprised, 0.5)
            }
            pitch = 9
            return
        }
        if still > 40, !calm, body == .seated {
            asleep = true
            return
        }
        if let p = pointer, still < 6 {
            let d = CGPoint(x: p.x - 50 - x.x, y: p.y - 62 + lift.x)
            yaw = clamp(d.x * 0.12, -20, 20)
            pitch = clamp(d.y * 0.11, -16, 14)
            gaze = CGPoint(x: clamp(d.x / 60, -1, 1), y: clamp(d.y / 60, -1, 1))
            return
        }
        guard !calm else { return }
        if clock > glanceAt {
            glanceAt = clock + 1.6 + random() * 3.4
            glance = random() < 0.45 ? .zero : CGPoint(x: random() * 2 - 1, y: random() * 1.2 - 0.7)
        }
        yaw = glance.x * 20
        pitch = glance.y * 8
        gaze = glance
    }
}
