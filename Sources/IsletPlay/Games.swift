import CoreGraphics
import Foundation

// MARK: - Rock paper scissors, high five, handshake: what the person's hands are up to (DESIGN.md §30)
//
// There is no game mode. A mistake must cost nothing: until the third stroke the islander only bobs along, and whatever
// isn't clear is nothing. Whoever doesn't shake a fist three times holds one up, and the islander counts (§32).

public enum Throw: Int, CaseIterable, Codable, Sendable {
    case rock, scissors, paper

    /// What this one beats
    public var prey: Throw { Throw(rawValue: (rawValue + 1) % 3)! }
    public var hunter: Throw { Throw(rawValue: (rawValue + 2) % 3)! }

    /// The thumb doesn't matter: people hold it any way
    public init?(_ s: HandSign) {
        guard !s.pinch else { return nil }
        switch s.fingers >> 1 {
        case 0: self = .rock
        case 0b0011: self = .scissors
        case 0b1111: self = .paper
        default: return nil
        }
    }
}

public struct HandGames: Sendable {
    public enum Touch: Equatable, Sendable { case five, shake }
    public enum Event: Equatable, Sendable {
        /// A fist went down for the first, second... time in a steady beat (seconds from one to the next)
        case bob(Int, ScreenSide, beat: Double)
        /// The third stroke has begun: whoever plays shows theirs at the bottom of it
        case last(ScreenSide)
        /// It came to nothing: no third stroke, or no clear sign
        case off
        case thrown(Throw, ScreenSide)
        /// A hand is coming closer to be met; 0...1
        case reach(Touch, ScreenSide, CGFloat)
        case touch(Touch, ScreenSide)
        case letGo
    }

    /// Someone is playing already, or was asked to: then a round needs no more than a stroke and a clear sign
    public var warm = false
    /// The last game was one nobody wanted: only the full beat of three starts another
    public var wary = false
    /// Off during a game: there the islander counts
    public var beating = true { didSet { if !beating { (beats, busy) = ([:], nil) } } }
    /// What was counted and what wasn't, for the log
    public private(set) var notes: [String] = []
    public mutating func takeNotes() -> [String] { defer { notes = [] }; return notes }

    private var beats: [ScreenSide: Beat] = [:]
    private var reaches: [ScreenSide: Reach] = [:]
    private var busy: ScreenSide?
    private var faceSeen = -9.0

    public init() {}

    public mutating func read(_ s: MirrorState) -> [Event] {
        var out: [Event] = []
        if s.hasFace { faceSeen = s.time }
        for side in ScreenSide.allCases {
            if beating, busy == nil || busy == side { readBeat(side, sample(side, s), s, &out) }
            readReach(side, s.hand(side), s, &out)
        }
        return out
    }

    /// This side's hand, if it is really in the picture. A quick fist is easily taken for the other hand: then the one that is
    /// where this one must be by now
    private func sample(_ side: ScreenSide, _ s: MirrorState) -> MirrorState.Hand? {
        func fresh(_ q: ScreenSide) -> MirrorState.Hand? { s.hand(q).flatMap { $0.seen == s.time && $0.palm > 0.01 ? $0 : nil } }
        if let h = fresh(side) { return h }
        let other: ScreenSide = side == .left ? .right : .left
        guard let b = beats[side], !b.hits.isEmpty, beats[other]?.hits.isEmpty != false, let last = b.last, let h = fresh(other) else { return nil }
        return (h.spot - last.at).length < b.palm * (1 + CGFloat(s.time - last.t) * 14) ? h : nil
    }

    // MARK: The beat: one, two, and the hand is shown

    /// All of it in picture heights, measured in this person's palms: sitting close, the shoulders are seldom in the picture, and
    /// whatever is measured from them jumps
    private struct Beat: Sendable {
        /// The palm's length lately
        var palms: [CGFloat] = []
        var palm: CGFloat = 0
        /// The turning points
        var top: (t: Double, y: CGFloat)?
        var low: (t: Double, y: CGFloat)?
        var falling = false
        /// When each stroke hit the bottom, and for how many of them the hand was clearly a fist, and the stroke a proper one
        var hits: [Double] = [], proper = 0
        /// The four fingers lately, picture by picture
        var fingers: [(t: Double, v: [CGFloat])] = []
        var last: (t: Double, at: CGPoint)?
        var speed: CGFloat = 0
        /// The quickest it went in this stroke, and in the last one
        var quickest: CGFloat = 0, pace: CGFloat = 0
        var stillSince: Double?
        /// The fingers since it has been still
        var shown: [[CGFloat]] = []
    }

    /// A stroke in palm lengths: less is fidgeting, more is an arm that is put down
    static let stroke: ClosedRange<CGFloat> = 0.5 ... 4.2
    static let beat = 0.20 ... 1.05
    /// So little is no change of direction
    private static let slack: CGFloat = 0.22

    private mutating func readBeat(_ side: ScreenSide, _ h: MirrorState.Hand?, _ s: MirrorState, _ out: inout [Event]) {
        let t = s.time
        guard let h else {
            // Lost for a few pictures (a quick hand is a blur): the beat goes on
            if let l = beats[side]?.last, t - l.t > 0.5 { end(side, &out) }
            return
        }
        var b = beats[side] ?? Beat()
        defer { beats[side] = b }
        b.palms.append(h.palm)
        if b.palms.count > 15 { b.palms.removeFirst() }
        b.palm = b.palms.sorted()[b.palms.count / 2]
        let k = max(0.01, b.palm), y = h.spot.y, four = h.fingers.count == 5 ? Array(h.fingers[1...]) : nil
        var gap = 0.0
        if let last = b.last {
            gap = t - last.t
            b.speed = (h.spot - last.at).length / k / CGFloat(max(0.001, gap))
        }
        let before = b.last
        b.last = (t, h.spot)
        b.fingers.removeAll { t - $0.t > 1 }
        if let four { b.fingers.append((t, four)) }

        if b.falling {
            // It was lost on the way down and is higher now: the bottom was somewhere in between
            if gap > 0.05, let before, let low = b.low, y < before.at.y, before.at.y >= low.y {
                b.low = ((before.t + t) / 2, before.at.y + min(0.3, CGFloat(gap)) * b.quickest * k * 0.25)
            }
            if y > b.low?.y ?? -9 { b.low = (t, y) }
            b.quickest = max(b.quickest, b.speed)
            if let low = b.low, low.y - y > Self.slack * k || (t - low.t > 0.10 && low.y - y > -0.02 * k) { bottom(side, low, s, h, k, &b, &out) }
        } else {
            // A hand that waits at the top starts its stroke when it leaves, not when it got there
            if let top = b.top, y > top.y + 0.06 * k {} else { b.top = (t, min(y, b.top?.y ?? y)) }
            if let top = b.top, y - top.y > Self.slack * k {
                b.falling = true
                b.low = (t, y)
                b.quickest = b.speed
                if b.hits.count == 2, busy == side { out.append(.last(side)) }
            }
        }
        guard let hit = b.hits.last else { return }

        // The hand stays, and shows something. How still is still depends on how quick this person's strokes are
        if b.speed < max(1.2, b.pace * 0.22), !(b.falling && y - (b.top?.y ?? y) > Self.stroke.lowerBound * k) {
            b.stillSince = b.stillSince ?? t
            if h.fingers.count == 5 { b.shown.append(Array(h.fingers[1...])) }
            if b.shown.count > 6 { b.shown.removeFirst() }
        } else {
            (b.stillSince, b.shown) = (nil, [])
        }
        if let still = b.stillSince, let (sign, clear) = Self.reading(b.shown) {
            // A fist looks the same before the next stroke: without the full three it has to stay for a while
            let n = b.hits.count, full = n >= 3 && (warm || b.proper >= (wary ? 3 : 2))
            let wait: Double? = if full { clear ? 0.09 : 0.25 } else if sign != .rock, clear, warm || n >= 2 && b.proper >= 2 && !wary && t - hit < 0.75 { warm ? 0.12 : 0.18 } else if sign == .rock, warm, n >= 2 { 0.42 } else { nil }
            if let wait, t - still >= wait {
                notes.append("出\(sign) \(n) 下 停 \(Self.f(t - still))\(clear ? "" : " 不太清楚")") // l10n-ignore: log only
                out.append(.thrown(sign, side))
                let palms = b.palms
                b = Beat()
                (b.palms, b.last) = (palms, (t, h.spot))
                b.palm = k
                busy = nil
                return
            }
        }
        if t - hit > 1.25 {
            notes.append("\(b.hits.count) 下以后没有下文 手指 \(h.fingers.map { Self.f(Double($0)) }.joined(separator: "/"))") // l10n-ignore: log only
            (b.hits, b.proper) = ([], 0)
            if busy == side {
                busy = nil
                out.append(.off)
            }
        }
    }

    /// At the bottom. A stroke, if it was long and quick enough, by a fist
    private mutating func bottom(_ side: ScreenSide, _ low: (t: Double, y: CGFloat), _ s: MirrorState, _ h: MirrorState.Hand, _ k: CGFloat, _ b: inout Beat, _ out: inout [Event]) {
        b.falling = false
        let top = b.top ?? low, fall = (low.y - top.y) / k, took = low.t - top.t
        b.top = (s.time, h.spot.y)
        // Small movements between two strokes are nothing, and end nothing
        guard Self.stroke.contains(fall), took < 0.65 else { return }
        // The last third is when the hand opens
        let early = b.fingers.filter { $0.t > top.t - 0.12 && $0.t < top.t + took * 0.67 + 0.02 }.map(\.v)
        // One finger that is out most of the way makes it a pointing hand, not a fist
        let fist = early.isEmpty ? 0.5 : 1 - (0 ..< 4).map { i in early.reduce(0) { $0 + $1[i] } / CGFloat(early.count) }.max()!
        let away = s.head.map { (h.at - $0.at).length > $0.height * 0.75 } ?? false
        let looks = s.time - faceSeen < 0.5 && abs(s.yaw.value) < 40
        let gap = b.hits.last.map { low.t - $0 }
        let steady = gap.map { g in Self.beat.contains(g) && even(b.hits, g) } ?? true
        // The first one, and without an invitation the second one, by a fist. After that the hand may be open already
        let byFist = fist > 0.45 || b.hits.count >= (warm ? 1 : 2)
        guard away, looks, byFist else {
            if fist > 0.3, !b.hits.isEmpty || fist > 0.45 { notes.append("不算：握拳 \(Self.f(Double(fist))) 离头\(away ? "够远" : "太近") \(looks ? "" : "没看镜头 ")落 \(Self.f(Double(fall)))") } // l10n-ignore: log only
            if !byFist, b.hits.count < 2 { (b.hits, b.proper) = ([], 0) }
            return
        }
        if !steady { (b.hits, b.proper) = ([], 0) }
        b.hits.append(low.t)
        if fist > 0.62, fall > 0.7, gap ?? 0 < 0.9 { b.proper += 1 }
        b.pace = b.quickest
        notes.append("第 \(b.hits.count) 下 落 \(Self.f(Double(fall))) 掌 用 \(Self.f(took)) 隔 \(Self.f(gap ?? 0)) 握拳 \(Self.f(Double(fist)))") // l10n-ignore: log only
        busy = side
        out.append(.bob(b.hits.count, side, beat: steady ? gap ?? 0.45 : 0.45))
    }

    private static func f(_ v: Double) -> String { String(format: "%.2f", v) }

    /// Which of the three it is most likely, from the four fingers over a few pictures; `clear` = none of the others comes near.
    /// Only three signs are possible here, so one misread finger doesn't matter
    static func reading(_ shown: [[CGFloat]]) -> (Throw, clear: Bool)? {
        guard shown.count >= 3 else { return nil }
        let v = (0 ..< 4).map { i in shown.reduce(0) { $0 + $1[i] } / CGFloat(shown.count) }
        let off = Throw.allCases.map { sign -> CGFloat in
            let want: [CGFloat] = switch sign { case .rock: [0, 0, 0, 0]; case .scissors: [1, 1, 0, 0]; case .paper: [1, 1, 1, 1] }
            return zip(v, want).reduce(0) { $0 + abs($1.0 - $1.1) }
        }
        let best = off.indices.min { off[$0] < off[$1] }!, next = off.indices.filter { $0 != best }.map { off[$0] }.min()!
        return (Throw(rawValue: best)!, off[best] < 1.1 && next - off[best] > 0.8)
    }

    private func even(_ hits: [Double], _ gap: Double) -> Bool {
        guard hits.count >= 2 else { return true }
        let before = hits[hits.count - 1] - hits[hits.count - 2]
        return gap / before < 2.2 && before / gap < 2.2
    }

    private mutating func end(_ side: ScreenSide, _ out: inout [Event]) {
        if let n = beats[side]?.hits.count, n > 0 { notes.append("\(n) 下以后看不见手了") } // l10n-ignore: log only
        beats[side] = nil
        if busy == side {
            busy = nil
            out.append(.off)
        }
    }

    // MARK: A hand that comes closer

    private struct Reach: Sendable {
        var sizes: [(t: Double, v: CGFloat, at: CGPoint)] = []
        var kind: Touch?
        var since = 0.0
        var from: CGFloat = 0
        var met = false
        var lost = 0.0
        /// Held out without moving since then
        var still: Double?
        /// Close to the camera and pointing at it, and open, picture by picture
        var points: [(t: Double, here: Bool, open: Bool)] = []
        var pointsHere: Bool {
            guard let a = points.first, let b = points.last, b.t - a.t > 0.45, points.count >= 8, b.here else { return false }
            let n = Double(points.count)
            return Double(points.filter(\.here).count) > n * 0.75 && Double(points.filter(\.open).count) > n * 0.35
        }
    }

    /// What a hand would be, if it came closer. In between is nothing
    public static func offer(_ h: MirrorState.Hand) -> Touch? {
        guard let g = h.sign, g.fingers >> 1 & 0b0111 == 0b0111 else { return nil }
        if h.facing > 0.75, h.aim < 0.75 { return g.fingers >> 1 == 0b1111 ? .five : nil }
        // Seen from the front, the little finger of a hand held out sideways is behind the others
        return abs(h.facing) < 0.55 && h.aim > 0.55 && h.thumbUp ? .shake : nil
    }

    /// How much bigger the hand has to get
    static let closer: CGFloat = 1.30

    private mutating func readReach(_ side: ScreenSide, _ h: MirrorState.Hand?, _ s: MirrorState, _ out: inout [Event]) {
        var r = reaches[side] ?? Reach()
        defer { reaches[side] = r }
        let t = s.time
        guard let h, h.seen == t, h.size > 0.05 else {
            if r.kind != nil, t - r.lost > (r.kind == .shake && r.met ? 0.7 : 0.35) { r = Reach(); out.append(.letGo) }
            return
        }
        r.lost = t
        // Against the head, not the shoulders: those get narrower when someone turns, and the hand would seem to come closer.
        // Next to the head a palm's length is about 0.45 of the head's height
        guard let head = s.head else { return }
        let near = h.size / max(0.05, head.height)
        r.sizes.removeAll { t - $0.t > 0.9 }
        // A hand held straight out at the camera: single fingers, how long it is and where the thumb points change from picture
        // to picture then. That it points here with its edge down doesn't, so that is what counts, over half a second
        r.points.removeAll { t - $0.t > 0.6 }
        r.points.append((t, h.aim > 0.8 && abs(h.facing) < 0.55 && near > 0.7, h.fingers.count == 5 && h.fingers[1...].filter { $0 > 0.5 }.count >= 3))
        let kind = Self.offer(h)
        // Only a hand that is open already can come closer: one that opens looks bigger as well. Fingers held out to shake hands
        // point at the camera and can't be told so well
        if kind != .shake, h.fingers.count == 5, h.fingers[1...].min()! < 0.5 { r.sizes = [] } else { r.sizes.append((t, near, h.at)) }
        let small = r.sizes.map(\.v).min() ?? near, grown = near / max(0.01, small)
        if r.kind == nil {
            if r.pointsHere, s.hasFace {
                (r.kind, r.since, r.from) = (.shake, t, min(small, near / Self.closer))
                beats[side] = nil
                if busy == side { busy = nil }
                out.append(.reach(.shake, side, 1))
            } else {
                guard let kind, s.hasFace, beats[side]?.hits.isEmpty != false, grown > 1.12, near > (kind == .five ? 0.55 : 0.42) else { return }
                (r.kind, r.since, r.from) = (kind, t, small)
            }
        }
        if !r.met, s.hasFace, r.pointsHere {
            (r.met, r.since) = (true, t)
            out.append(.touch(.shake, side))
            return
        }
        let progress = clamp((near / max(0.01, r.from) - 1) / (Self.closer - 1), 0, 1)
        if !r.met {
            out.append(.reach(r.kind!, side, progress))
            // Held out and left there. A palm for a high five may still be on its way, an arm that is only being lowered passes by
            let old = r.sizes.count > 3 ? r.sizes[r.sizes.count - 4] : nil
            let speed = old.map { (near - $0.v) / near } ?? 1
            let held = kind == .shake && abs(speed) < 0.1 && old.map { hypot(h.at.x - $0.at.x, h.at.y - $0.at.y) < h.size * 0.18 } ?? false
            r.still = held ? r.still ?? t : nil
            let still = r.kind == .five || r.still.map { t - $0 > 0.09 } ?? false
            // A hand that points at the camera looks shorter
            if progress >= 1, near > (r.kind == .five ? 0.7 : 0.55), kind == r.kind, speed < 0.06, still {
                r.met = true
                r.since = t
                out.append(.touch(r.kind!, side))
            } else if t - r.since > 1.5 {
                r = Reach()
                out.append(.letGo)
            }
        } else if r.kind == .shake ? !r.points.contains { $0.here && t - $0.t < 0.45 } && near < r.from * 1.3 : near < r.from * 1.12 || t - r.since > 4 {
            r = Reach()
            out.append(.letGo)
        }
    }
}

extension HandGames {
    /// A fist held up towards the camera, not one the chin rests on, by someone who looks here
    public static func fist(_ s: MirrorState, _ side: ScreenSide) -> Bool {
        guard let h = s.hand(side), h.seen == s.time, h.fingers.count == 5, h.fingers[1...].max()! < 0.4,
              let head = s.head, s.hasFace, abs(s.yaw.value) < 35 else { return false }
        return (h.at - head.at).length > head.height * 0.75 && h.size > head.height * 0.3
    }
}

/// The islander counts for both, and the person only has to show a hand in time. People shake their fist up and down, sideways,
/// hardly at all, or not (§32), and that can't be told from other movements; a hand that is there on the third word can
public struct HandCall: Sendable {
    /// From one word to the next, seconds. Quicker, and people who hear it for the first time come late
    public static let beat = 0.56
    /// Its hand opens at the bottom of the third stroke
    public static let shows = beat * 2.5
    public enum Answer: Equatable, Sendable {
        case thrown(Throw, ScreenSide)
        /// `seen` = there was a hand, but no clear sign
        case nothing(seen: Bool)
    }

    public let from: Double
    /// The hand that began it
    public let side: ScreenSide
    private struct Look: Sendable { var t: Double; var v: [CGFloat]; var y: CGFloat; var palm: CGFloat; var aim: CGFloat }
    /// Everything seen since the count began
    private var hands: [ScreenSide: [Look]] = [:]

    public init(from: Double, side: ScreenSide) { (self.from, self.side) = (from, side) }

    /// What one picture speaks for, 0...1 each. A hand held out at the camera shows its fingers end-on: often only one of the
    /// scissors' two is seen, or a folded one looks half out
    private static func votes(_ v: [CGFloat]) -> [CGFloat] {
        let two = max(v[0], v[1]), rest = max(v[2], v[3]), out = v.filter { $0 > 0.5 }.count
        if out == 4 { return [0, 0, 1] }
        if out == 3 { return [0, 0.5, 0.5] }
        if rest < 0.5 { return two > 0.5 ? [0, 1, 0] : [1, 0, 0] }
        return [0, 0, 0]
    }

    public mutating func read(_ s: MirrorState) -> Answer? {
        let t = s.time - from, word = Self.beat * 2
        for q in ScreenSide.allCases {
            if let h = s.hand(q), h.seen == s.time, h.fingers.count == 5 {
                hands[q, default: []].append(Look(t: t, v: Array(h.fingers[1...]), y: h.at.y, palm: h.palm, aim: h.aim))
            }
        }
        guard t >= word + 0.10 else { return nil }
        for q in [side, side == .left ? .right : .left] {
            if let all = hands[q], let last = all.last, last.t == t, let sign = Self.shown(all, t, late: false) { return .thrown(sign, q) }
        }
        guard t > Self.shows + 1.5 else { return nil }
        // Time is up: what most of the pictures say
        for q in [side, side == .left ? .right : .left] {
            if let all = hands[q], let sign = Self.shown(all, t, late: true) { return .thrown(sign, q) }
        }
        return .nothing(seen: hands.values.contains { $0.filter { $0.t > word }.count >= 3 })
    }

    /// What this hand shows, once that is certain enough
    private static func shown(_ all: [Look], _ t: Double, late: Bool) -> Throw? {
        let word = beat * 2, near = all.filter { t - $0.t < 0.15 }, before = all.filter { $0.t < word }
        // The same for a moment, not on the way from one to another
        let calm: Throw? = {
            guard near.count >= 3, (0 ..< 4).allSatisfy({ i in near.map { $0.v[i] }.max()! - near.map { $0.v[i] }.min()! < 0.4 }),
                  let (sign, clear) = HandGames.reading(near.map(\.v)), clear else { return nil }
            return sign
        }()
        // What was held up before the third word already may still change
        let early = HandGames.reading(before.suffix(4).map(\.v)).flatMap { $0.clear ? $0.0 : nil }
        if let calm, calm != .rock, !late, t >= (calm == early ? shows + 0.25 : word + 0.10) { return calm }

        // A fist is what everyone holds until they show theirs, and some are late. So: since when has it been something else?
        // Fingers came out, or the still fist was thrust forward
        func middle(_ v: [CGFloat]) -> CGFloat { v.isEmpty ? 0 : v.sorted()[v.count / 2] }
        let rest = before.suffix(12), y = middle(rest.map(\.y)), palm = middle(rest.map(\.palm)), aim = middle(rest.map(\.aim))
        let still = rest.count >= 5 && rest.map(\.y).max()! - rest.map(\.y).min()! < 0.2
        let after = all.filter { $0.t >= word - 0.05 }
        let open = after.first { votes($0.v)[0] < 0.5 }?.t
        let thrust = still ? after.first { abs($0.y - y) > 0.25 || $0.palm > palm * 1.3 || abs($0.aim - aim) > 0.45 }?.t : word
        guard let since = [open, thrust].compactMap({ $0 }).min() else {
            // Not moved at all: it stays a fist, but not before the slowest have shown theirs
            return calm == .rock && t >= shows + 1.1 ? .rock : nil
        }
        let seen = after.filter { $0.t >= since + 0.05 }, n = CGFloat(seen.count)
        guard seen.count >= 5 else { return nil }
        let sum = seen.reduce([0, 0, 0]) { a, b in zip(a, votes(b.v)).map { $0 + $1 } }.map { $0 / n }
        // A fist thrust at the camera never shows a finger; scissors held like that look like a fist now and then
        if open == nil { return calm == .rock && t >= max(shows + 0.42, since + 0.40) ? .rock : nil }
        guard t >= since + 0.45, late || near.count >= 2 else { return nil }
        if sum[1] > 0.45, sum[1] > sum[2] + 0.15 { return .scissors }
        if sum[2] > 0.5, sum[2] > sum[1] + 0.15 { return .paper }
        // Shaken quickly a fist is blurred, and a finger may seem to be out for a picture or two
        if sum[0] > 0.75, calm == .rock, t >= shows + 0.42 { return .rock }
        guard late else { return nil }
        return sum[1] > 0.3 && sum[1] > sum[2] ? .scissors : sum[2] > 0.3 && sum[2] > sum[1] ? .paper : nil
    }
}

// MARK: - Its side of the game

/// Decides what to throw before the person's hand is seen, and gets better only by knowing this person's habits.
/// It is kept on this device
public struct Rival: Codable, Equatable, Sendable {
    /// Seen so far, newer ones count more: in general, as the first throw, after each of their own throws, and which way they
    /// change after winning, losing or a draw
    private var all = [1.0, 1, 1]
    private var first = [1.0, 1, 1]
    private var after = [[1.0, 1, 1], [1.0, 1, 1], [1.0, 1, 1]]
    private var turn = [[1.0, 1, 1], [1.0, 1, 1], [1.0, 1, 1]]
    /// How well each of those four has guessed lately
    private var trust = [0.25, 0.25, 0.25, 0.25]
    private var last: Throw?
    /// 0 they won, 1 they lost, 2 a draw
    private var ended = 2
    public private(set) var rounds = 0

    public init() {}

    private func guesses() -> [[Double]] {
        func share(_ v: [Double]) -> [Double] { let s = v.reduce(0, +); return v.map { $0 / s } }
        guard let last else { return [share(all), share(first), share(all), share(first)] }
        var moved = [0.0, 0, 0]
        for (i, p) in share(turn[ended]).enumerated() { moved[(last.rawValue + i) % 3] = p }
        return [share(all), share(all), share(after[last.rawValue]), moved]
    }

    /// `dice` gives numbers in 0..<1. Now and then it throws at random, or it could be read itself
    public func choose(_ dice: () -> Double) -> Throw {
        if dice() < 0.12 { return Throw(rawValue: Int(dice() * 3) % 3)! }
        let g = guesses(), all = trust.reduce(0, +)
        let p = (0 ..< 3).map { i in zip(g, trust).reduce(0) { $0 + $1.0[i] * $1.1 } / all }
        let worth = Throw.allCases.map { p[$0.prey.rawValue] - p[$0.hunter.rawValue] + dice() * 0.06 }
        return Throw(rawValue: worth.indices.max { worth[$0] < worth[$1] }!)!
    }

    /// After a round. `theirs` = the person's throw
    public mutating func learn(_ theirs: Throw, against mine: Throw) {
        let g = guesses()
        for i in 0 ..< 4 { trust[i] = max(0.02, trust[i] * pow(g[i][theirs.rawValue] * 3, 0.35)) }
        let sum = trust.reduce(0, +)
        trust = trust.map { $0 / sum }
        func count(_ v: inout [Double], _ i: Int) { v = v.map { 1.0 / 3 + ($0 - 1.0 / 3) * 0.93 }; v[i] += 1 }
        count(&all, theirs.rawValue)
        if let last {
            count(&after[last.rawValue], theirs.rawValue)
            count(&turn[ended], (theirs.rawValue - last.rawValue + 3) % 3)
        } else {
            count(&first, theirs.rawValue)
        }
        last = theirs
        ended = theirs.prey == mine ? 0 : mine.prey == theirs ? 1 : 2
        rounds += 1
    }

    /// The game is over: the next throw is a first one again
    public mutating func rest() { (last, ended) = (nil, 2) }
}
