import CoreGraphics
import Foundation
import IsletPlay

/// What the islander does in a phone held in the hand (docs/IOS.md §3), without a phone: gravity and jolts are made up
func selfTestPhone() {
    /// Runs for `seconds`; `lean` gives the slope at each moment
    func run(_ seconds: Double, room: CGFloat = 95, _ lean: (Double) -> CGFloat, _ each: (Double, inout Puppet) -> Void = { _, _ in }) -> Puppet {
        var p = Puppet(), t = 0.0
        p.room = room
        p.range = 20
        while t < seconds {
            t += 1 / 60.0
            p.slope = lean(t)
            p.step(t)
            each(t, &p)
        }
        return p
    }

    do {
        var bad: [String] = []
        // Held a little askew: stays where it is
        var far: CGFloat = 0
        for s in [-0.17, 0.17] as [CGFloat] { _ = run(5, { _ in s }) { _, p in far = max(far, abs(p.pose.x)) } }
        if far > 1 { bad.append("moves \(far) when the phone is a little askew") }

        for way in [-1, 1] as [CGFloat] {
            // Leaning: slides to the lower side on its feet, and walks home when level again
            var most: CGFloat = 0, turned: CGFloat = 0, out: CGFloat = 0
            let a = run(9, { $0 > 1 && $0 < 3 ? 0.36 * way : 0 }) { _, p in
                most = max(most, p.pose.x * way); turned = max(turned, abs(p.pose.roll)); out = max(out, abs(p.pose.x))
            }
            if most < 30 || turned > 0 { bad.append("lean \(way): got \(most) far, rolled \(turned)°") }
            if abs(a.pose.x) > 3 || a.pose.legs > 0.05 { bad.append("lean \(way): not home, at \(a.pose.x)") }

            // Steep: falls over, rolls into the edge, and gets up
            var bumps: [Puppet.Bump] = [], dizzy = false
            turned = 0; most = 0
            let b = run(12, { $0 > 1 && $0 < 2.6 ? 0.8 * way : $0 > 2.6 && $0 < 4.4 ? -0.8 * way : 0 }) { _, p in
                bumps += p.takeBumps(); turned = max(turned, abs(p.pose.roll)); out = max(out, abs(p.pose.x)); dizzy = dizzy || p.pose.mood == .dizzy
                most = max(most, p.pose.x * way)
            }
            let hits = bumps.filter { if case .edge = $0 { true } else { false } }.count
            if turned < 80 || hits < 2 || !dizzy { bad.append("steep \(way): rolled \(turned)°, \(hits) bumps, dizzy \(dizzy)") }
            if abs(b.pose.x) > 3 || abs(b.pose.roll) > 0.5 || abs(b.pose.tilt) > 3 { bad.append("steep \(way): ends at \(b.pose.x), \(b.pose.roll)°") }
            if out > 95 - 34 { bad.append("leaves the screen: \(out)") }
        }
        check("phone-slope", bad.isEmpty, bad.isEmpty ? "slides, rolls, bumps into the edge, gets up and goes home, both ways" : bad.joined(separator: "; "))
    }

    do {
        var bad: [String] = []
        func shaken(_ n: Int, every: Double) -> (dizzy: Bool, end: Puppet) {
            var dizzy = false, next = 1.0, left = n
            let p = run(9, { _ in 0 }) { t, p in
                if left > 0, t >= next { p.shake(left % 2 == 0 ? 1 : -1, 1); next += every; left -= 1 }
                dizzy = dizzy || p.pose.mood == .dizzy
            }
            return (dizzy, p)
        }
        if !shaken(6, every: 0.2).dizzy { bad.append("not dizzy after a good shake") }
        if shaken(2, every: 0.2).dizzy { bad.append("dizzy after two jolts") }
        if shaken(6, every: 0.9).dizzy { bad.append("dizzy from walking about") }
        let e = shaken(12, every: 0.15).end
        if abs(e.pose.x) > 3 || abs(e.pose.lift) > 3 { bad.append("doesn't settle: \(e.pose.x), \(e.pose.lift)") }
        check("phone-shake", bad.isEmpty, bad.isEmpty ? "a good shake makes it dizzy, two jolts or a walk don't; it settles again" : bad.joined(separator: "; "))
    }

    do {
        // In bed the phone stays on its side: after a while that is level. Turning it then counts from there
        var l = Level(), t = 0.0, bed: CGFloat = 0, turned: CGFloat = 0, moving: CGFloat = 9
        while t < 14 { t += 1 / 60.0; bed = l.read(0.95, t) }
        turned = l.read(0.45, t + 0.1)
        var m = Level(); t = 0
        while t < 14 { t += 1 / 60.0; moving = m.read(0.5 * CGFloat(sin(t * 2)), t) }
        let want = 0.5 * CGFloat(sin(t * 2))
        let ok = abs(bed) < 0.03 && turned < -0.4 && abs(moving - want) < 0.02
        check("phone-level", ok, "on its side for a while \(String(format: "%.2f", bed)), then turned \(String(format: "%.2f", turned)); swinging changes nothing (\(String(format: "%.3f", moving - want)))")
    }

    do {
        let store = UserDefaults(suiteName: "islet.selftest.keepsake")!
        store.removePersistentDomain(forName: "islet.selftest.keepsake")
        var k = Keepsake(from: store)
        let fresh = k == Keepsake()
        k.name = Keepsake.tidy("  Bean\nthe second of that name ")
        k.asked = true
        k.learned.insert(0b00110)
        k.rival.learn(.rock, against: .paper)
        k.save(to: store)
        let same = Keepsake(from: store) == k
        let moved = (try? JSONEncoder().encode(k)).flatMap { try? JSONDecoder().decode(Keepsake.self, from: $0) } == k
        store.removePersistentDomain(forName: "islet.selftest.keepsake")
        check("keepsake", fresh && same && moved && k.name == "Bean the sec" && Keepsake.tidy(" \n ") == nil, "name, gestures and habits survive a restart and a move (\(k.name ?? "nil"))")
    }

    do {
        // The phone's front camera, upright: of these the squarer picture sees more to the sides. A Mac's rule stays as it was
        let list = [PlayCamera.Shape(1280, 720, 60), .init(1920, 1080, 60), .init(1440, 1080, 60), .init(1024, 768, 30), .init(640, 480, 60), .init(3840, 2160, 60)]
        let i = PlayCamera.bestUpright(list)
        check("phone-format", i == 2 && PlayCamera.best(list) == 0 && PlayCamera.bestUpright([]) == nil, "upright takes \(i.map { "\(list[$0].width)×\(list[$0].height)" } ?? "nothing")")
    }
}
