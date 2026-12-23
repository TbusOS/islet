import CoreGraphics
import Foundation
import IsletPlay

// Checks for the home page's islander (DESIGN.md §28). No camera and no window: made-up frames go through the same
// reading and the same puppet as in the app, minutes of it in a moment

/// A person in front of the camera, 30 pictures a second, seen `delay` later; the puppet is drawn 60 times a second
private struct Rehearsal {
    var puppet = Puppet()
    var reader = MirrorReader()
    var t = 0.0
    /// Head tilt of the last picture that has arrived, as it is
    var arrived: CGFloat = 0
    let delay: Double
    /// The last score there was, and all it wrote in its diary
    var lastMatch: Puppet.Match?
    var said: [String] = []
    private var queue: [BodyFrame] = []
    private var nextFrame = 0.0

    init(delay: Double = 0.05) {
        self.delay = delay
        puppet.step(0)
    }

    /// Runs `seconds`; `person` = what is really there at a moment, `look` sees the pose after each drawn frame
    mutating func run(_ seconds: Double, _ person: (Double) -> BodyFrame?, _ look: (Double, Puppet) -> Void = { _, _ in }) {
        let end = t + seconds
        while t < end - 1e-9 {
            t += 1.0 / 60
            while nextFrame <= t {
                if let f = person(nextFrame) { queue.append(f) }
                nextFrame += 1.0 / 30
            }
            while let f = queue.first, f.time + delay <= t {
                puppet.mirror = reader.read(f)
                arrived = f.face?.roll ?? 0
                queue.removeFirst()
            }
            puppet.step(t)
            said += puppet.takeDiary()
            lastMatch = puppet.match ?? lastMatch
            look(t, puppet)
        }
    }
}

private func person(_ t: Double, x: CGFloat = 0.5, y: CGFloat = 0.45, roll: CGFloat = 0, eyes: CGFloat = 0.1, mouth: CGFloat = 0,
                    right: (CGPoint, HandShape)? = nil, left: (CGPoint, HandShape)? = nil) -> BodyFrame {
    let aspect: CGFloat = 16.0 / 9, h: CGFloat = 0.22
    var f = BodyFrame(time: t, aspect: aspect)
    f.face = .init(center: CGPoint(x: x, y: y), height: h, roll: roll, blinkLeft: eyes, blinkRight: eyes, mouthOpen: mouth)
    func shoulder(_ s: CGFloat) -> CGPoint { CGPoint(x: x + s * 0.17 / aspect, y: y + h * 1.1) }
    f.left.shoulder = shoulder(-1)
    f.right.shoulder = shoulder(1)
    for (side, hand) in [(ScreenSide.left, left), (.right, right)] {
        guard let (at, shape) = hand else { continue }
        // `at` in shoulder widths from the middle of the shoulders
        let w = CGPoint(x: x + at.x * 0.34 / aspect, y: y + h * 1.1 + at.y * 0.34)
        f.hands.append(.init(points: shape.points.map { CGPoint(x: w.x + $0.x * 0.10 / aspect, y: w.y + $0.y * 0.10) }, side: side))
        if side == .left { f.left.wrist = w } else { f.right.wrist = w }
    }
    return f
}

func selfTestPlay() {
    log("— play: the islander copies a person —")
    let spot = CGPoint(x: 0.8, y: -0.2)

    // One eye closed while the other is squeezed along with it (as many people do), and both closed but not quite alike
    do {
        func eyes(_ l: CGFloat, _ r: CGFloat) -> (CGFloat, CGFloat) {
            var m = MirrorReader(), left: CGFloat = 0, right: CGFloat = 0, n: CGFloat = 0
            for i in 0 ..< 150 {
                let t = Double(i) / 30, on = t > 2, noise: CGFloat = i % 2 == 0 ? 0.03 : -0.03
                var f = person(t)
                (f.face!.blinkLeft, f.face!.blinkRight) = on ? (l + noise, r - noise) : (0.12, 0.10)
                let s = m.read(f)
                if t > 2.6 { left += s.eyeLeft; right += s.eyeRight; n += 1 }
            }
            return (left / n, right / n)
        }
        let a = eyes(0.36, 0.59), b = eyes(0.60, 0.36), c = eyes(0.48, 0.60)
        check("play-half-wink", a.0 > 0.7 && a.1 < 0.1 && b.0 < 0.1 && b.1 > 0.7 && c.0 < 0.1 && c.1 < 0.1,
              "right eye closed: \(String(format: "%.1f/%.1f", Double(a.0), Double(a.1))), left: \(String(format: "%.1f/%.1f", Double(b.0), Double(b.1))), both: \(String(format: "%.1f/%.1f", Double(c.0), Double(c.1)))")
    }

    // Every gesture, either hand
    let gestures: [(String, Set<Int>, CGFloat, Bool)] = [
        ("open", [0, 1, 2, 3, 4], 0, false), ("fist", [], 0, false), ("one", [1], 0, false), ("two", [1, 2], 0, false), ("three", [1, 2, 3], 0, false),
        ("four", [1, 2, 3, 4], 0, false), ("thumb up", [0], 50, false), ("thumb down", [0], -130, false), ("call me", [0, 4], 0, false), ("rock", [1, 4], 0, false),
        ("love you", [0, 1, 4], 0, false), ("ok", [2, 3, 4], 0, true), ("L", [0, 1], 0, false), ("little", [4], 0, false),
    ]
    var wrong: [String] = []
    for side in ScreenSide.allCases {
        for (name, out, turn, pinch) in gestures {
            let got = HandSign(HandShape.make(out, turned: turn * (side == .right ? 1 : 1), side: side, pinch: pinch)).name
            if got != name { wrong.append("\(side == .left ? "L" : "R") \(name)→\(got)") }
        }
    }
    check("play-gestures", wrong.isEmpty, wrong.isEmpty ? "\(gestures.count) gestures, both hands" : wrong.joined(separator: ", "))

    // What it draws is tidied towards the textbook shape. That must never turn one gesture into another, nor turn the hand:
    // every gesture, leaning five ways, seen from the palm and from the back
    do {
        var bad: [String] = [], worst = 0.0, tried = 0
        for (name, out, turn, pinch) in gestures {
            for lean in [-70, -35, 0, 35, 70] as [CGFloat] {
                for seen in ScreenSide.allCases {
                    let hand = HandShape.make(out, turned: turn + lean, side: seen, pinch: pinch), want = HandSign(hand)
                    var r = Rehearsal(delay: 0.03)
                    r.puppet.learned = [want.lesson]
                    r.run(0.4, { person($0) })
                    r.run(1.2, { person($0, right: (spot, hand)) })
                    let shape = r.puppet.pose.right.shape, got = HandSign(shape)
                    func direction(_ h: HandShape) -> Double { atan2(Double(h.points[9].x), Double(-h.points[9].y)) * 180 / .pi }
                    let off = abs(remainder(direction(shape) - direction(hand), 360))
                    worst = max(worst, off)
                    tried += 1
                    if got.fingers != want.fingers || got.pinch != want.pinch || off > 5 {
                        bad.append("\(name) \(Int(lean))° \(seen == .right ? "palm" : "back")→\(got.name) \(Int(off))° off")
                    }
                }
            }
        }
        check("play-tidy", bad.isEmpty, bad.isEmpty ? "\(tried) hands keep their fingers; direction off by at most \(String(format: "%.1f", worst))°" : bad.prefix(8).joined(separator: ", "))
    }

    // The models are found in the bundle and run
    check("play-models", BodyReader().ready, "hands and face")
    // The formats of a 2026 MacBook Pro camera: an upright picture would cut off both sides and the raised hands
    let macBook: [PlayCamera.Shape] = [.init(640, 480, 30), .init(1280, 720, 30), .init(1760, 1328, 30), .init(1328, 1760, 30),
                                       .init(1552, 1552, 30), .init(1920, 1080, 30), .init(1080, 1920, 30)]
    let webcam: [PlayCamera.Shape] = [.init(1920, 1080, 30), .init(1280, 720, 60), .init(1080, 1920, 60), .init(3840, 2160, 60)]
    let picks = [PlayCamera.best(macBook), PlayCamera.best(webcam), PlayCamera.best([.init(640, 480, 30), .init(1080, 1920, 30)])]
    check("play-format", picks == [1, 1, nil], "\(picks.map { $0.map(String.init) ?? "keep" })")

    // Head tilt: same way, same angle, little lag. Truth: ±25° in two seconds, seen 50 ms late
    do {
        var r = Rehearsal(), worst: CGFloat = 0, sum: CGFloat = 0, plain: CGFloat = 0, n: CGFloat = 0
        func truth(_ t: Double) -> CGFloat { 25 * CGFloat(sin(2 * .pi * t / 2)) }
        for i in 0 ..< 360 {
            r.run(1.0 / 60, { person($0, roll: truth($0) + CGFloat(sin($0 * 97)) * 0.4) })
            guard i > 120 else { continue }
            let e = abs(r.puppet.pose.tilt - truth(r.t))
            worst = max(worst, e); sum += e; n += 1
            plain += abs(r.arrived - truth(r.t))
        }
        check("play-tilt", sum / n < 2 && worst < 4 && sum < plain * 0.6,
              "error \(String(format: "%.1f", sum / n))° on average, \(String(format: "%.1f", worst))° at worst, of 25°; drawing the last picture as it is: \(String(format: "%.1f", plain / n))°")
        // A quick tilt that stops dead must not swing past it
        var q = Rehearsal(), over: CGFloat = 0
        q.run(3.5, { person($0, roll: CGFloat(max(0, min(1, ($0 - 2) / 0.15))) * 25) }) { t, p in over = max(over, p.pose.tilt - 25) }
        check("play-tilt-stop", over < 6.5 && abs(q.puppet.pose.tilt - 25) < 0.6, "25° in 150 ms: at most \(String(format: "%.1f", over))° too far, then \(String(format: "%.1f", q.puppet.pose.tilt))°")
        // Reverse check: the same measure must fail for a camera whose delay isn't made up for
        var s = Rehearsal(delay: 0.25), bad: CGFloat = 0
        s.run(6, { person($0, roll: truth($0)) }) { t, p in if t > 2 { bad = max(bad, abs(p.pose.tilt - truth(t))) } }
        check("play-tilt-rev", bad > 6, "250 ms late is seen as \(String(format: "%.1f", bad))° off")
    }

    // Blink and mouth
    do {
        var r = Rehearsal(), shutAt: Double?, openAt: Double?, shut = 0
        r.run(3, { person($0) })
        r.run(1.5, { person($0, eyes: $0 >= 3.5 && $0 < 3.63 ? 0.6 : 0.1) }) { t, p in
            if p.pose.eyeLeft < 0.3 { shut += 1; if shutAt == nil { shutAt = t } } else if shutAt != nil, openAt == nil, p.pose.eyeLeft > 0.8 { openAt = t }
        }
        let a = (shutAt ?? 9) - 3.5, b = (openAt ?? 9) - 3.63
        check("play-blink", a < 0.13 && b < 0.15 && shut > 3, "closes \(Int(a * 1000)) ms and opens \(Int(b * 1000)) ms after the person (50 ms of it the camera)")
        var open: CGFloat = 0
        r.run(1, { person($0, mouth: 0.7) }) { _, p in open = max(open, p.pose.mouthOpen) }
        r.run(1, { person($0) })
        check("play-mouth", open > 0.9 && r.puppet.pose.mouthOpen < 0.1, "open \(String(format: "%.2f", open)), closed again \(String(format: "%.2f", r.puppet.pose.mouthOpen))")
        // The tongue: out and in again; one picture alone, or a hand at the mouth, is none
        do {
            func tongue(_ t: Double, _ v: CGFloat, _ x: CGFloat = 0) -> BodyFrame { var f = person(t, mouth: 0.6); (f.face!.tongue, f.face!.tongueX) = (v, x); return f }
            var q = Rehearsal(), out: Double?, once: CGFloat = 0, covered: CGFloat = 0
            q.run(1, { person($0) })
            q.run(1, { tongue($0, 0.8, 0.4) }) { t, p in if out == nil, p.pose.tongue > 0.4 { out = t - 1 } }
            let far = q.puppet.pose
            q.run(1, { person($0) })
            let gone = q.puppet.pose.tongue
            q.run(1, { tongue($0, $0 >= 3.5 && $0 < 3.53 ? 0.8 : 0) }) { _, p in once = max(once, p.pose.tongue) }
            q.run(1, { t in
                var f = person(t, mouth: 0.6, right: (CGPoint(x: 0, y: -0.28), .make([], side: .right)))
                f.face!.tongue = 0.8
                return f
            }) { _, p in covered = max(covered, p.pose.tongue) }
            check("play-tongue", (out ?? 9) < 0.3 && far.tongue > 0.7 && far.tongueX > 0.5 && gone < 0.05 && once < 0.05 && covered < 0.05,
                  "out \(Int((out ?? 9) * 1000)) ms after the person's, \(String(format: "%.2f", far.tongue)) far, to their side \(String(format: "%.2f", far.tongueX)), in again \(String(format: "%.2f", gone)); one picture \(String(format: "%.2f", once)), behind a hand \(String(format: "%.2f", covered))")
        }
        var wink = Rehearsal(), l: CGFloat = 1, rr: CGFloat = 0
        wink.run(3, { person($0) })
        // The other eye is always squeezed a little as well
        wink.run(0.5, { var f = person($0); f.face?.blinkLeft = 0.6; f.face?.blinkRight = 0.25; return f })
        (l, rr) = (wink.puppet.pose.eyeLeft, wink.puppet.pose.eyeRight)
        let happy = wink.puppet.pose.mood == .happy
        wink.run(1, { person($0) })
        // One lid a frame ahead of the other is still a blink of both
        var apart: CGFloat = 0, began = false
        wink.run(0.3, { t in var f = person(t, eyes: t > 4.6 ? 0.6 : 0.1); if t > 4.6, !began { began = true; f.face?.blinkRight = 0.2 }; return f }) { _, p in apart = max(apart, abs(p.pose.eyeLeft - p.pose.eyeRight)) }
        check("play-wink", l < 0.3 && rr > 0.7 && !happy && apart < 0.3,
              String(format: "left %.2f right %.2f; an uneven blink: %.2f apart", l, rr, apart))
    }

    // Hands: the right one is the right one, an open hand at once, a new gesture after a thought, a known one at once
    do {
        var r = Rehearsal(), first: Double?, second: Double?, thought: CGFloat = 0
        r.run(2.5, { person($0) })
        var up: Double?
        r.run(0.6, { person($0, right: (spot, .make([0, 1, 2, 3, 4]))) }) { t, p in if up == nil, p.pose.right.out > 0.8 { up = t - 2.5 } }
        check("play-hand", (up ?? 9) < 0.25 && r.puppet.pose.left.out < 0.05 && r.puppet.showing[.right] == .open, "right hand up after \(Int((up ?? 9) * 1000)) ms, left stays in")
        let from = r.t
        r.run(1.7, { person($0, right: (spot, .make([1, 2]))) }) { t, p in
            thought = max(thought, p.pose.think)
            if first == nil, p.showing[.right]?.name == "two" { first = t - from }
        }
        check("play-think", (first ?? 0) > 0.8 && (first ?? 9) < 1.5 && thought > 0.8 && r.puppet.copied == 1, "first time: shows it after \(Int((first ?? 9) * 1000)) ms, dots \(String(format: "%.1f", thought))")
        r.run(0.5, { person($0, right: (spot, .make([0, 1, 2, 3, 4]))) })
        let again = r.t
        thought = 0
        r.run(1, { person($0, left: (CGPoint(x: -0.8, y: -0.2), .make([1, 2], side: .left))) }) { t, p in
            thought = max(thought, p.pose.think)
            if second == nil, p.showing[.left]?.name == "two" { second = t - again }
        }
        check("play-remember", (second ?? 9) < 0.30 && thought < 0.05, "same gesture with the other hand: \(Int((second ?? 9) * 1000)) ms, no dots")
        var fresh = Rehearsal()
        fresh.puppet.learned = r.puppet.learned
        fresh.run(2, { person($0) })
        var third: Double?
        fresh.run(1, { person($0, right: (spot, .make([1, 2]))) }) { t, p in if third == nil, p.showing[.right] != nil { third = t - 2 } }
        check("play-remember-later", (third ?? 9) < 0.30, "after a restart with the saved list: \(Int((third ?? 9) * 1000)) ms")
    }

    // Both hands, each its own gesture; the detector's side counts even when the arms' ends are given the wrong way round
    do {
        let known: Set<Int> = Set(([[1, 2], [1], [0], [4]] as [Set<Int>]).map { HandSign(HandShape.make($0)).lesson })
        var bad: [String] = []
        for swapped in [false, true] {
            for (l, rr) in [([1, 2], [1]), ([0, 1, 2, 3, 4], [4])] as [(Set<Int>, Set<Int>)] {
                var r = Rehearsal()
                r.puppet.learned = known
                r.run(2, { person($0) })
                r.run(0.6, { t in
                    var f = person(t, right: (spot, .make(rr)), left: (CGPoint(x: -spot.x, y: spot.y), .make(l, side: .left)))
                    if swapped { (f.left.wrist, f.right.wrist) = (f.right.wrist, f.left.wrist) }
                    return f
                })
                let want = (HandSign(.make(l, side: .left)).name, HandSign(.make(rr)).name)
                let got = (r.puppet.showing[.left]?.name ?? "-", r.puppet.showing[.right]?.name ?? "-")
                if got != want { bad.append("\(want) → \(got)\(swapped ? " swapped" : "")") }
            }
        }
        // Only the left hand: nothing goes up on the right
        var one = Rehearsal(), wrong: CGFloat = 0
        one.run(2, { person($0) })
        one.run(1, { person($0, left: (CGPoint(x: -spot.x, y: spot.y), .make([0, 1, 2, 3, 4], side: .left))) }) { _, p in wrong = max(wrong, p.pose.right.out) }
        if one.puppet.pose.left.out < 0.9 || wrong > 0.05 { bad.append("left alone: \(one.puppet.pose.left.out) right \(wrong)") }
        check("play-hands", bad.isEmpty, bad.isEmpty ? "two different hands at once, and the left one alone" : bad.joined(separator: ", "))
    }

    // Now and then a finger is misread for a frame or two: it goes on thinking and learns the right gesture
    do {
        var r = Rehearsal(), at: Double?
        r.run(2.5, { person($0) })
        r.run(2, { t in
            let n = Int((t - 2.5) * 30)
            return person(t, right: (spot, .make((3 ... 6).contains(n % 13) ? [1] : [1, 2])))
        }) { t, p in if at == nil, p.showing[.right]?.name == "two" { at = t - 2.5 } }
        check("play-misread", (at ?? 9) < 2.0 && r.puppet.copied == 1, "four of thirteen frames wrong: shown after \(Int((at ?? 9) * 1000)) ms, \(r.puppet.copied) learned")
    }

    // Tilting the head, leaning back or forward and leaning over is not standing up
    do {
        var bad: [String] = []
        let moves: [(String, (Double, inout BodyFrame) -> Void)] = [
            ("tilt", { t, f in let a = 30 * sin(t * 2); f.face?.roll = a; f.face?.center.x += a * 0.002; f.face?.center.y -= abs(a) * 0.001 }),
            ("tilt, no shoulders", { t, f in let a = 35 * sin(t * 2); f.face?.roll = a; f.face?.center.y -= abs(a) * 0.004; f.left.shoulder = nil; f.right.shoulder = nil }),
            // Without shoulders a tipped head that goes up says nothing
            ("tilt and stretch, no shoulders", { t, f in let a = 35 * sin(t * 2); f.face?.roll = a; f.face?.center.y -= abs(a) * 0.008; f.left.shoulder = nil; f.right.shoulder = nil }),
            ("lean out, face lost", { t, f in let k = CGFloat(max(0, sin(t * 1.5))); f.left.shoulder?.y -= 0.38 * k; f.right.shoulder?.y -= 0.06 * k; if k > 0.5 { f.face = nil } }),
            ("tilt, face lost at the top", { t, f in let a = 40 * sin(t * 2); f.face?.roll = a; f.face?.center.y = 0.13 - abs(a) * 0.001; if abs(a) > 32 { f.face = nil } }),
            ("lean back", { t, f in let k = CGFloat(0.5 - 0.5 * cos(t * 1.5)); f.face?.height *= 1 - 0.25 * k; f.face?.center.y += 0.06 * k }),
            ("lean in", { t, f in let k = CGFloat(0.5 - 0.5 * cos(t * 1.5)); f.face?.height *= 1 + 0.4 * k; f.face?.center.y -= 0.06 * k }),
            ("lean over", { t, f in let k = CGFloat(sin(t * 1.5)); f.face?.roll = 35 * k; f.left.shoulder?.y += 0.1 * k; f.right.shoulder?.y -= 0.1 * k; f.face?.center.x += 0.1 * k }),
        ]
        for (name, move) in moves {
            var r = Rehearsal(), legs: CGFloat = 0
            r.run(2.5, { person($0) })
            r.run(8, { t in var f = person(t); move(t - 2.5, &f); return f }) { _, p in legs = max(legs, p.pose.legs) }
            if legs > 0.05 { bad.append("\(name): legs \(String(format: "%.1f", legs)), \(r.reader.state.why)") }
        }
        check("play-seated", bad.isEmpty, bad.isEmpty ? "\(moves.count) ways of moving on the chair, never up" : bad.joined(separator: "; "))
    }

    // What it learned it can also do by itself: on a click, and to invite the person, who then does the same
    do {
        var bad: [String] = []
        for side in ScreenSide.allCases {
            for (name, out, turn, pinch) in gestures where name != "open" {
                let sign = HandSign(HandShape.make(out, turned: turn, side: side, pinch: pinch))
                let again = HandSign(HandShape.remembered(sign.lesson, side: side))
                if again.lesson != sign.lesson { bad.append("\(name)→\(again.name)") }
            }
        }
        check("play-memory", bad.isEmpty, bad.isEmpty ? "every gesture comes back from its number, both hands" : bad.joined(separator: ", "))

        let two = HandSign(HandShape.make([1, 2]))
        var r = Rehearsal()
        r.puppet.learned.insert(two.lesson)
        r.run(1, { _ in nil })
        r.puppet.press(at: CGPoint(x: 70, y: 60))
        r.run(0.1, { _ in nil })
        r.puppet.release()
        r.run(1.2, { _ in nil })
        let arm = max(r.puppet.pose.left.out, r.puppet.pose.right.out)
        let shown = HandSign(r.puppet.pose.left.out > 0.5 ? r.puppet.pose.left.shape : r.puppet.pose.right.shape).name
        check("play-trick", arm > 0.9 && shown == "two", "a click: it shows \"\(shown)\"")
        // Clicks on its right half, first with the name bubble open there, then without
        func hands(_ taken: Bool) -> (left: Double, right: Double) {
            var r = Rehearsal()
            r.puppet.learned.insert(two.lesson)
            r.puppet.rightIsTaken = taken
            var most = (left: 0.0, right: 0.0)
            for _ in 0 ..< 2 {
                r.run(1, { _ in nil })
                r.puppet.press(at: CGPoint(x: 70, y: 60))
                r.run(0.1, { _ in nil })
                r.puppet.release()
                for _ in 0 ..< 12 {
                    r.run(0.2, { _ in nil })
                    most.left = max(most.left, r.puppet.pose.left.out)
                    most.right = max(most.right, r.puppet.pose.right.out)
                }
            }
            return most
        }
        let open = hands(true), shut = hands(false)
        check("play-bubble", open.right < 0.05 && open.left > 0.9 && shut.right > 0.9,
              String(format: "bubble open: right hand %.1f, left %.1f; closed: right %.1f", open.right, open.left, shut.right))

        var g = Rehearsal()
        g.puppet.learned.insert(two.lesson)
        g.run(3, { person($0) })
        let early = g.puppet.asks
        g.run(4, { person($0) })
        let asked = g.puppet.asks
        g.run(1, { person($0, right: (spot, .make([1, 2]))) })
        check("play-ask", early == nil && asked == two.lesson && g.puppet.matched == 1 && g.puppet.asks == nil,
              "hands down for 5 s: it asks for \"two\"; done by the person: \(g.puppet.matched) time")
    }

    // Finger shapes are the person's, not a stock picture: a half-bent index finger stays half bent
    do {
        var r = Rehearsal(delay: 0.03)
        let a = HandShape.make([1, 2]), b = HandShape.make([2])
        let bent = HandShape(points: zip(a.points, b.points).enumerated().map { i, p in (5 ... 8).contains(i) ? CGPoint(x: (p.0.x * 3 + p.1.x) / 4, y: (p.0.y * 3 + p.1.y) / 4) : p.0 })
        r.run(2, { person($0) })
        r.run(2.5, { person($0, right: (spot, bent)) })
        let off = zip(r.puppet.pose.right.shape.points, bent.points).map { hypot($0.x - $1.x, $0.y - $1.y) }.max() ?? 9
        check("play-fingers", off < 0.15, "largest joint error \(String(format: "%.2f", off)) of a palm's length")
    }

    // Standing up, walking, leaving, coming back, sitting down
    do {
        var r = Rehearsal(), log = ""
        r.run(3, { person($0) })
        let sat = r.puppet.pose.legs
        r.run(1.2, { person($0, y: 0.2) })
        let stood = r.puppet.pose.legs
        var steps: CGFloat = 0
        r.run(1.5, { t in person(t, x: 0.5 + CGFloat(min(1, (t - 4.2) / 1.2)) * 0.28, y: 0.2) }) { _, p in steps = max(steps, p.pose.walking) }
        let x = r.puppet.pose.x, want = 0.28 * 2 * 1.2 * r.puppet.range
        r.run(0.5, { t in person(t, x: 0.78 + CGFloat(t - 5.7) * 0.4, y: 0.2) })
        r.run(2.5, { BodyFrame(time: $0, aspect: 16.0 / 9) })
        let edge = r.puppet.pose.x
        r.run(1.5, { t in person(t, x: 0.7, y: 0.2) })
        let back = r.puppet.pose.x
        r.run(2.5, { person($0, x: 0.5) })
        log = "legs \(String(format: "%.1f→%.1f", sat, stood)), x \(Int(x)) (person \(Int(want))), edge \(Int(edge)) of \(Int(r.puppet.range)), back \(Int(back)), seated legs \(String(format: "%.1f", r.puppet.pose.legs)) x \(Int(r.puppet.pose.x))"
        check("play-walk", sat < 0.05 && stood > 0.9 && steps > 0.8 && abs(x - want) < 12 && edge > r.puppet.range * 0.9 && back < edge - 5 && r.puppet.pose.legs < 0.1 && abs(r.puppet.pose.x) < 3, log)
    }

    // The mouse
    do {
        var p = Puppet(), t = 0.0
        func go(_ s: Double, _ each: ((Double) -> Void)? = nil) { let e = t + s; while t < e { t += 1.0 / 60; each?(t); p.step(t) } }
        let mid = CGPoint(x: 50, y: 55)
        p.step(0); go(1)
        p.pointer = CGPoint(x: 160, y: 40); go(0.6)
        let right = p.pose.gaze.x
        p.press(at: mid); go(0.15)
        let flat = p.pose.stretch
        p.release()
        var high: CGFloat = 0
        go(1.5) { _ in high = max(high, p.pose.stretch) }
        check("play-click", right > 0.5 && flat < 0.9 && high > 1.05 && abs(p.pose.lift) < 1, "looks right \(String(format: "%.1f", right)), pressed \(String(format: "%.2f", flat)), bounces to \(String(format: "%.2f", high))")
        for _ in 0 ..< 5 { p.press(at: mid); go(0.07); p.release(); go(0.12) }
        let dizzy = p.pose.mood == .dizzy
        go(3)
        check("play-dizzy", dizzy && p.pose.mood == .calm, "five quick clicks")
        p.press(at: mid); var k: CGFloat = 0
        go(1) { _ in k += 1; p.drag(to: CGPoint(x: 50 + k * 1.2, y: 55 - k * 0.9)) }
        let held = p.pose
        p.release(); go(5)
        check("play-drag", held.x > 45 && held.lift > 30 && held.left.out > 0.8 && held.legs > 0.8 && abs(p.pose.x) < 1.5 && p.pose.legs < 0.05, "held at \(Int(held.x)),\(Int(held.lift)); home again \(String(format: "%.1f", p.pose.x))")
        go(45)
        let sleeps = p.pose.mood == .sleepy
        p.pointer = CGPoint(x: 90, y: 60); go(0.8)
        check("play-doze", sleeps && p.pose.mood != .sleepy, "asleep after 40 s alone, awake when the pointer comes")

        var q = Puppet(); q.calm = true; q.step(0)
        var u = 0.0, moved = 0
        for _ in 0 ..< 120 { u += 1.0 / 60; q.step(u) }
        let rest = q.pose
        for _ in 0 ..< 3600 { u += 1.0 / 60; q.step(u); if q.pose != rest { moved += 1 } }
        check("play-reduce-motion", moved == 0 && q.resting, "a minute with Reduce Motion: \(moved) frames differ")
    }

    // Nonsense must not break it: jumps, missing parts, hands on the wrong side, huge and tiny shapes, pauses
    do {
        var r = Rehearsal(), dice: UInt64 = 42, bad = 0
        func d() -> CGFloat { dice = dice &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(dice >> 33) / CGFloat(UInt32.max >> 1) }
        for i in 0 ..< 400 {
            let a = d(), b = d(), c = d(), n = Int(d() * 6)
            r.run(0.12, { t in
                if n == 0 { return nil }
                if n == 1 { return BodyFrame(time: t, aspect: 1.7) }
                var f = person(t, x: a * 1.4 - 0.2, y: b, roll: c * 200 - 100, eyes: d() * 0.5, mouth: d() * 3,
                               right: n > 3 ? (CGPoint(x: d() * 6 - 3, y: d() * 4 - 2), .make(Set((0 ..< 5).filter { _ in d() > 0.5 }), turned: d() * 360)) : nil)
                if n == 2 { f.left.shoulder = nil; f.face = nil }
                if n == 5 { f.hands.append(.init(points: Array(repeating: CGPoint(x: a, y: b), count: 21), side: nil)) }
                return f
            }) { _, p in
                let q = p.pose
                let all = [q.x, q.lift, q.tilt, q.stretch, q.yaw, q.pitch, q.eyeLeft, q.mouthOpen, q.sprout, q.left.hand.x, q.right.hand.y] + q.right.shape.points.flatMap { [$0.x, $0.y] }
                if !all.allSatisfy(\.isFinite) || abs(q.x) > 400 || abs(q.tilt) > 90 { bad += 1 }
            }
            if i % 20 == 0 { r.puppet.press(at: CGPoint(x: 50, y: 50)) } else if i % 20 == 3 { r.puppet.drag(to: CGPoint(x: a * 400, y: b * 300)) } else if i % 20 == 6 { r.puppet.release() }
        }
        check("play-nonsense", bad == 0, "48 s of random input: \(bad) broken frames")
    }
    selfTestGames()
    selfTestHands()
    selfTestPhone()
}

/// Rock paper scissors, high five, handshake (DESIGN.md §30)
private func selfTestGames() {
    /// A hand with its joints in space; `turned` = degrees around the upright axis, `scale` = the palm's length in the picture
    func hand(_ t: Double, _ side: ScreenSide, _ at: CGPoint, _ shape: HandShape, scale: CGFloat = 0.10, turned: Double = 0, face: Bool = true) -> BodyFrame {
        var f = person(t)
        let w = CGPoint(x: 0.5 + at.x * side.sign * 0.34 / f.aspect, y: 0.45 + 0.242 + at.y * 0.34)
        var h = BodyFrame.Hand(points: shape.points.map { CGPoint(x: w.x + $0.x * cos(turned * .pi / 180) * scale / f.aspect, y: w.y + $0.y * scale) }, side: side)
        h.world = shape.points.map { q in
            let x = Double(q.x) * 0.08, a = turned * .pi / 180
            return SIMD3(Float(x * cos(a)), Float(q.y) * 0.08, Float(-abs(x) * sin(a)))
        }
        f.hands = [h]
        if side == .left { f.left.wrist = w } else { f.right.wrist = w }
        if !face { f.face = nil }
        return f
    }
    /// Three strokes from `from`, the hand opening on the way down of the last one; then it stays a second and goes down
    func throwing(_ t: Double, _ from: Double, _ out: Set<Int>, _ side: ScreenSide = .right, beat: Double = 0.45, strokes: Int = 3, deep: CGFloat = 0.17,
                  at: CGPoint = CGPoint(x: 0.8, y: 0.1), first: Set<Int> = [], sway: CGFloat = 0) -> BodyFrame {
        let k = (t - from) / beat, end = Double(strokes) - 0.5
        if k > end + 1 / beat { return person(t) }
        let y = -deep * CGFloat(cos(2 * .pi * min(max(k, 0), end)))
        // A forearm turns around the elbow: the hand goes sideways as well
        return hand(t, side, CGPoint(x: at.x + sway * y / deep, y: at.y + y), .make(k > end - 0.2 ? out : first, side: side))
    }
    let signs: [(Throw, Set<Int>)] = [(.rock, []), (.scissors, [1, 2]), (.paper, [0, 1, 2, 3, 4])]

    // Every sign, either hand, quick and slow: read right, and shown by the islander when the person shows theirs
    do {
        var bad: [String] = [], late: [Double] = [], same = true
        for side in ScreenSide.allCases {
            for beat in [0.36, 0.45, 0.62] {
                var its: [Throw] = []
                for (sign, out) in signs {
                    var r = Rehearsal(delay: 0.09), shown: Double?
                    let from = 1.0, bottom = from + 2.5 * beat
                    r.run(6, { throwing($0, from, out, side, beat: beat) }) { t, p in if shown == nil, p.pose.arm(side).near > 0.15 { shown = t } }
                    guard let m = r.puppet.match ?? r.lastMatch, m.you == sign, let shown else {
                        bad.append("\(side) \(beat) \(sign)→\(r.lastMatch.map { "\($0.you!)" } ?? "nothing")")
                        continue
                    }
                    late.append(shown - bottom)
                    its.append(m.it!)
                }
                // The same dice, another hand of the person: it must have decided before
                if Set(its).count > 1 { same = false }
            }
        }
        let worst = late.map(abs).max() ?? 9
        check("play-rps", bad.isEmpty && worst < 0.20, bad.isEmpty ? "18 rounds read right; its hand opens \(Int((late.min() ?? 0) * 1000)) to \(Int((late.max() ?? 0) * 1000)) ms after the person's" : bad.joined(separator: ", "))
        check("play-rps-fair", same && late.count == 18, "whatever the person throws, it throws what it had decided on")
    }

    // A quick hand is a blur: it is lost on the way down of the last stroke. Where it was last isn't where it stopped
    do {
        var bad: [String] = []
        for side in ScreenSide.allCases {
            for (lost, back) in [(2.15, 2.45), (2.2, 2.6), (2.3, 2.75)] {
                for (sign, out) in signs {
                    var r = Rehearsal(delay: 0.09)
                    r.run(5, { t in
                        var f = throwing(t, 1, out, side)
                        if (lost ..< back).contains((t - 1) / 0.45) { f.hands = [] }
                        return f
                    })
                    let got = (r.puppet.match ?? r.lastMatch)?.you
                    if got != sign { bad.append("\(side) \(lost) \(sign)→\(got.map { "\($0)" } ?? "nothing")") }
                }
            }
        }
        check("play-rps-blur", bad.isEmpty, bad.isEmpty ? "18 rounds with the hand lost during the last stroke, read right" : bad.joined(separator: ", "))
    }

    // What must not start a game
    do {
        let near = CGPoint(x: 0.15, y: -0.7)
        let others: [(String, (Double) -> BodyFrame)] = [
            ("one stroke", { throwing($0, 1, [], strokes: 1) }),
            ("two strokes", { throwing($0, 1, [], strokes: 2) }),
            ("two, then rock", { throwing($0, 1, [], strokes: 2) }),
            ("a fist for a second and a half", { t in (1 ..< 2.5).contains(t) ? hand(t, .right, CGPoint(x: 0.8, y: 0), .make([])) : person(t) }),
            ("a fist, then something else", { t in hand(t, .right, CGPoint(x: 0.8, y: 0), .make((1 ..< 3.6).contains(t) ? [] : [0, 1, 2, 3, 4])) }),
            ("beside the face", { throwing($0, 1, [], strokes: 4, at: near) }),
            ("an open hand", { throwing($0, 1, [0, 1, 2, 3, 4], strokes: 5, first: [0, 1, 2, 3, 4]) }),
            ("a pointing hand", { throwing($0, 1, [1], strokes: 5, first: [1]) }),
            ("a wave", { t in hand(t, .right, CGPoint(x: 0.8, y: -0.2), HandShape.make([0, 1, 2, 3, 4], turned: CGFloat(sin(t * 13)) * 25)) }),
            ("looking away", { t in var f = throwing(t, 1, [], strokes: 4); f.face?.yaw = 55; return f }),
        ]
        var started: [String] = []
        for (name, who) in others {
            var r = Rehearsal(delay: 0.09), any = false
            r.run(8, who) { _, p in any = any || p.match != nil }
            if any { started.append(name) }
        }
        check("play-rps-calm", started.isEmpty, started.isEmpty ? "\(others.count) other ways of moving a hand: no game" : "started by: \(started.joined(separator: ", "))")
        // Two strokes and an open hand are enough when they are clear ones. If that was no game, it takes more for a minute
        var r = Rehearsal(delay: 0.09), again = false, three = false
        r.run(8, { throwing($0, 1, [0, 1, 2, 3, 4], strokes: 2) })
        let first = r.lastMatch != nil
        r.run(8, { person($0) })
        let over = r.puppet.match == nil
        r.run(8, { throwing($0, 17, [0, 1, 2, 3, 4], strokes: 2) }) { _, p in again = again || p.match != nil }
        r.run(8, { throwing($0, 25, [0, 1, 2, 3, 4], strokes: 4) }) { _, p in three = three || p.match != nil }
        check("play-rps-quiet", first && over && !again && three,
              "two clear strokes begin: \(first); left at one round, two more do nothing: \(!again), four do: \(three)")
    }

    // It counts: a fist held up, or the button, and whatever the person does with the fist meanwhile
    do {
        var bad: [String] = [], firsts: [Double] = [], its = Set<Throw>()
        /// How the hand moves until it is shown: not at all, up and down, sideways, too small, too slow
        let ways: [(String, (Double) -> CGPoint)] = [
            ("still", { _ in .zero }), ("up and down", { CGPoint(x: 0, y: 0.13 * sin($0 * 9)) }), ("sideways", { CGPoint(x: 0.12 * sin($0 * 7), y: 0) }),
            ("a little", { CGPoint(x: 0, y: 0.03 * sin($0 * 8)) }), ("slowly", { CGPoint(x: 0.1 * sin($0 * 3), y: 0.1 * cos($0 * 3)) }),
        ]
        for (way, move) in ways {
            for (sign, out) in signs {
                for side in ScreenSide.allCases {
                    var r = Rehearsal(delay: 0.09), third: Double?, words: [Int] = []
                    // Opens a fifth of a second after it has read the third word
                    r.run(9, { t in
                        if t < 1 { return person(t) }
                        let shown = third.map { t > $0 + 0.2 } ?? false, d = shown ? .zero : move(t)
                        if let third, t > third + 2 { return person(t) }
                        return hand(t, side, CGPoint(x: 0.85 + d.x, y: 0.1 + d.y), .make(shown ? out : [], side: side))
                    }) { t, p in
                        if case let .count(n) = p.says, words.last != n { words.append(n) }
                        if third == nil, p.says == .count(2) { third = t }
                    }
                    guard r.lastMatch?.you == sign, words == [0, 1, 2], let third else {
                        bad.append("\(way) \(side) \(sign)→\(r.lastMatch?.you.map { "\($0)" } ?? "nothing") \(words)")
                        continue
                    }
                    firsts.append(third - 1)
                    if let it = r.lastMatch?.it { its.insert(it) }
                }
            }
        }
        check("play-rps-counts", bad.isEmpty, bad.isEmpty ? "30 rounds, the fist still, shaken any way or not at all: all read right; the third word \(String(format: "%.1f to %.1f", firsts.min()!, firsts.max()!)) s after the fist came up" : bad.joined(separator: ", "))
        // Held out at the camera, and late: the fist rests until up to 0.8 s after the word, then it is thrust forward. The
        // scissors' two fingers are seen end-on, so many pictures show one of them or none (as in the owner's film)
        var off: [String] = []
        let ends: [(Throw, [Set<Int>])] = [(.rock, [[]]), (.scissors, [[1], [1, 2, 3], [], [1, 2], [1], [], [1, 2], [1, 2]]), (.paper, [[0, 1, 2, 3, 4], [1, 2, 3, 4], [0, 1, 2, 3, 4]])]
        for (sign, seen) in ends {
            for late in [0.2, 0.5, 0.8] {
                for side in ScreenSide.allCases {
                    var r = Rehearsal(delay: 0.09), third: Double?
                    r.run(9, { t in
                        if t < 1 { return person(t) }
                        guard let third, t > third + late else { return hand(t, side, CGPoint(x: 0.85, y: -0.4), .make([], side: side)) }
                        if t > third + 2.6 { return person(t) }
                        let shape = seen[Int((t - third - late) * 15) % seen.count]
                        return hand(t, side, CGPoint(x: 0.6, y: -0.4 + min(0.45, (t - third - late) * 3)), .make(shape, side: side))
                    }) { t, p in if third == nil, p.says == .count(2) { third = t } }
                    if r.lastMatch?.you != sign { off.append("\(sign) \(late) \(side)→\(r.lastMatch?.you.map { "\($0)" } ?? "nothing")") }
                }
            }
        }
        check("play-rps-late", off.isEmpty, off.isEmpty ? "18 rounds, shown 0.2 to 0.8 s late, pointed at the camera: all read right" : off.joined(separator: ", "))
        // The button: any hand will do. Nobody there: it asks once more and gives up
        var b = Rehearsal(delay: 0.09), third: Double?
        b.run(1, { person($0) })
        b.puppet.offer()
        b.run(6, { t in hand(t, .left, CGPoint(x: 0.85, y: 0), .make(third.map { t > $0 + 0.15 } ?? false ? [1, 2] : [0, 1, 2, 3, 4], side: .left)) }) { t, p in if third == nil, p.says == .count(2) { third = t } }
        var e = Rehearsal(delay: 0.09)
        e.run(1, { person($0) })
        e.puppet.offer()
        let asks = e.puppet.says == .offer
        e.run(9, { person($0) })
        check("play-rps-button", b.lastMatch?.you == .scissors && asks && e.puppet.says == nil && e.lastMatch == nil, "with an open hand up it counts and reads \(b.lastMatch?.you.map { "\($0)" } ?? "nothing"); without a hand it asks and stops")
    }

    // How it ends, and that a second round needs no more than another beat
    do {
        var r = Rehearsal(delay: 0.09)
        r.run(4, { throwing($0, 1, [], sway: 0.14) })
        r.run(4, { throwing($0, 5, [1, 2], sway: 0.14) })
        let two = r.puppet.match.map { $0.yours + $0.its + $0.draws } ?? 0
        r.run(3, { person($0) })
        let still = r.puppet.match != nil
        r.run(5.5, { person($0) })
        let gone = r.puppet.match == nil
        var w = Rehearsal(delay: 0.09)
        w.run(4, { throwing($0, 1, []) })
        let began = w.puppet.match != nil
        w.run(1.5, { t in hand(t, .right, CGPoint(x: 0.8, y: -0.2), HandShape.make([0, 1, 2, 3, 4], turned: CGFloat(sin(t * 13)) * 25)) })
        check("play-rps-end", two == 2 && still && gone && began && w.puppet.match == nil, "\(two) rounds; over 8 s after the last one: \(gone); a wave ends it: \(w.puppet.match == nil)")
    }

    // With the mouse, no camera
    do {
        var bad = 0, seen = Set<Throw>()
        for (i, (sign, _)) in signs.enumerated() {
            var p = Puppet(), t = 0.0
            p.shuffle(UInt64(i * 7919 + 13))
            p.step(0)
            p.play(sign)
            var before = false
            for _ in 0 ..< 60 { t += 1.0 / 60; p.step(t); before = before || p.match != nil }
            for _ in 0 ..< 30 { t += 1.0 / 60; p.step(t) }
            if before || p.match?.you != sign { bad += 1 }
            if let it = p.match?.it { seen.insert(it) }
        }
        check("play-rps-mouse", bad == 0, "three picks, each answered after a beat of three")
    }

    // Better with practice, by habits alone: against someone without any it can't win more than a third
    do {
        func rate(_ rounds: Int, _ last: Int, _ next: (Throw?, Int, () -> Double) -> Throw) -> Double {
            var d: UInt64 = 88172645463325252, won = 0.0, all = 0.0
            let dice: () -> Double = { d ^= d << 13; d ^= d >> 7; d ^= d << 17; return Double(d % 100_000) / 100_000 }
            for _ in 0 ..< 60 {
                var r = Rival(), before: Throw?, ended = 2
                for i in 0 ..< rounds {
                    let it = r.choose(dice), you = next(before, ended, dice)
                    r.learn(you, against: it)
                    ended = you.prey == it ? 0 : it.prey == you ? 1 : 2
                    before = you
                    if i >= rounds - last { all += 1; if ended == 1 { won += 1 } }
                }
            }
            return won / all
        }
        let luck = rate(60, 40) { _, _, d in Throw(rawValue: Int(d() * 3) % 3)! }
        // Keeps a winning sign, moves on after losing, three times out of four
        let shifty: (Throw?, Int, () -> Double) -> Throw = { b, e, d in
            guard let b, d() < 0.75 else { return Throw(rawValue: Int(d() * 3) % 3)! }
            return e == 0 ? b : e == 1 ? b.hunter : Throw(rawValue: Int(d() * 3) % 3)!
        }
        let rocky: (Throw?, Int, () -> Double) -> Throw = { _, _, d in let v = d(); return v < 0.5 ? .rock : v < 0.75 ? .scissors : .paper }
        let start = rate(4, 4, shifty), later = rate(80, 40, shifty), rock = rate(80, 40, rocky)
        func p(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }
        check("play-rps-learns", abs(luck - 1.0 / 3) < 0.03 && later > 0.42 && later > start + 0.04 && rock > 0.40,
              "it wins \(p(luck)) against pure chance; \(p(start)) → \(p(later)) against someone with habits, \(p(rock)) against one who likes rock")
    }

    // A hand that comes closer: an open palm is a high five, a hand held out sideways a handshake, a fist nothing
    do {
        let open: Set<Int> = [0, 1, 2, 3, 4]
        func grow(_ t: Double, by k: CGFloat) -> CGFloat { 0.10 * (1 + (k - 1) * CGFloat(min(1, max(0, (t - 1.5) / 0.5)) - min(1, max(0, (t - 3) / 0.4)))) }
        func out(_ side: ScreenSide) -> HandShape {
            // Fingers across, thumb on top; turned towards the camera it points at it
            let p = HandShape.make(open, turned: -90, side: .right)
            var q = p.points
            for i in 1 ... 4 { q[i] = CGPoint(x: -0.22 * CGFloat(i), y: -0.24 * CGFloat(i)) }
            return HandShape(points: side == .right ? q : q.map { CGPoint(x: -$0.x, y: $0.y) })
        }
        let cases: [(String, String, (Double, ScreenSide) -> BodyFrame)] = [
            ("palm comes closer", "击掌", { t, s in hand(t, s, CGPoint(x: 0.7, y: -0.1), .make(open, side: s), scale: grow(t, by: 1.7)) }),
            ("hand held out", "握手", { t, s in hand(t, s, CGPoint(x: 0.5, y: 0.4), out(s), scale: grow(t, by: 1.7), turned: 65) }),
            ("arm lowered", "", { t, s in
                var f = hand(t, s, CGPoint(x: 0.5, y: -0.1 + 1.6 * CGFloat(min(1, max(0, t - 1.5)))), out(s), scale: grow(t, by: 1.7), turned: 65)
                // Out of the picture
                if t > 2.15 { f.hands = [] }
                return f
            }),
            ("palm stays", "", { t, s in hand(t, s, CGPoint(x: 0.7, y: -0.1), .make(open, side: s)) }),
            ("back of the hand", "", { t, s in hand(t, s, CGPoint(x: 0.7, y: -0.1), .make(open, side: s == .left ? .right : .left), scale: grow(t, by: 1.7)) }),
            ("fist comes closer", "", { t, s in hand(t, s, CGPoint(x: 0.7, y: 0.2), .make([], side: s), scale: grow(t, by: 1.7)) }),
            ("scissors come closer", "", { t, s in hand(t, s, CGPoint(x: 0.7, y: 0.1), .make([1, 2], side: s), scale: grow(t, by: 1.7)) }),
        ]
        var bad: [String] = [], reach: CGFloat = 0
        for side in ScreenSide.allCases {
            for (name, want, who) in cases {
                var r = Rehearsal(delay: 0.09), near: CGFloat = 0
                r.run(5, { who($0, side) }) { _, p in near = max(near, p.pose.arm(side).near) }
                let got = r.said.contains { $0.hasPrefix("击掌") } ? "击掌" : r.said.contains { $0.hasPrefix("握手") } ? "握手" : ""
                // It may start to reach for an arm that is on its way down, but doesn't take it for an offer
                if got != want || want.isEmpty && near > (name == "arm lowered" ? 0.8 : 0.45) { bad.append("\(side) \(name): “\(got)” near \(near)") }
                if !want.isEmpty { reach = max(reach, near) }
                if r.puppet.pose.arm(side).near > 0.05, !want.isEmpty { bad.append("\(side) \(name): doesn't let go") }
            }
        }
        check("play-meet", bad.isEmpty && reach > 0.9, bad.isEmpty ? "high five and handshake, both hands; still palm, back, fist, scissors and a lowered arm do nothing" : bad.joined(separator: "; "))
    }
}
