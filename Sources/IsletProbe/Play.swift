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
}
