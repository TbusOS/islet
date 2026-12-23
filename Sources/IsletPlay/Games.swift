import CoreGraphics
import Foundation

// MARK: - Rock paper scissors, high five, handshake: what the person's hands are up to (DESIGN.md §30)
//
// There is no game mode. A mistake must cost nothing: until the third stroke the islander only bobs along, and whatever
// isn't clear is nothing.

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

    /// Someone is playing already: then a new round needs no pause after a false start
    public var playing = false

    private var bobs: [ScreenSide: Bob] = [:]
    private var reaches: [ScreenSide: Reach] = [:]
    private var quietUntil = 0.0
    private var busy: ScreenSide?

    public init() {}

    public mutating func read(_ s: MirrorState) -> [Event] {
        var out: [Event] = []
        for side in ScreenSide.allCases {
            let h = s.hand(side)
            if busy == nil || busy == side { readBob(side, h, s, &out) }
            readReach(side, h, s, &out)
        }
        return out
    }

    // MARK: The beat: one, two, and the hand is shown

    private struct Bob: Sendable {
        /// The turning points: the hand's height at the top and at the bottom, in palm lengths
        var top: (t: Double, y: CGFloat)?
        var low: (t: Double, y: CGFloat)?
        var falling = false
        /// When each stroke hit the bottom
        var hits: [Double] = []
        var fists = 0, frames = 0
        var last: (t: Double, y: CGFloat)?
        var stillSince: Double?
        /// The hand opened although the third stroke hadn't begun
        var openSince: Double?
        var shown: (sign: Throw, since: Double)?
    }

    /// A stroke is at least this long, in palm lengths
    static let stroke: CGFloat = 0.55
    static let beat = 0.22 ... 0.95

    private mutating func readBob(_ side: ScreenSide, _ h: MirrorState.Hand?, _ s: MirrorState, _ out: inout [Event]) {
        guard let h, h.seen == s.time, h.size > 0.05, s.time > quietUntil else {
            // Lost for a few pictures (a quick hand is a blur): the beat goes on
            if let b = bobs[side], let l = b.last, s.time - l.t > 0.35 { end(side, s.time, &out) }
            return
        }
        var b = bobs[side] ?? Bob()
        defer { if bobs[side] != nil || b.last != nil { bobs[side] = b } }
        let y = h.at.y / h.size, t = s.time
        let speed = b.last.map { abs(y - $0.y) / CGFloat(max(0.001, t - $0.t)) } ?? 0
        b.last = (t, y)
        let fist = h.sign.map { $0.fingers >> 1 == 0 } ?? false
        b.frames += 1
        if fist { b.fists += 1 }

        // Turning points
        if b.falling {
            if y > b.low?.y ?? -9 { b.low = (t, y) }
            if let low = b.low, low.y - y > Self.stroke * 0.35 || (t - low.t > 0.10 && low.y - y > -0.02) {
                // At the bottom. A stroke, if it was long and quick enough, by a fist
                b.falling = false
                let fall = low.y - (b.top?.y ?? low.y), took = low.t - (b.top?.t ?? low.t)
                let gap = b.hits.last.map { low.t - $0 }
                let fists = CGFloat(b.fists) / CGFloat(max(1, b.frames))
                if fall > Self.stroke, took < 0.5, b.hits.count >= 2 || fists > 0.6 {
                    if let gap, !Self.beat.contains(gap) || !even(b.hits, gap) { b.hits = [] }
                    let away = s.head.map { (h.at - $0.at).length > $0.height * 0.75 } ?? false
                    if away, s.hasFace, abs(s.yaw.value) < 35 {
                        b.hits.append(low.t)
                        if b.hits.count <= 2 || busy == side {
                            busy = side
                            out.append(.bob(b.hits.count, side, beat: gap ?? 0.45))
                        }
                    }
                } else if b.hits.count < 2 {
                    b.hits = []
                }
                b.top = (t, y)
                (b.fists, b.frames) = (0, 0)
            }
        } else {
            // A hand that waits at the top starts its stroke when it leaves, not when it got there
            if let top = b.top, y > top.y + 0.06 {} else { b.top = (t, min(y, b.top?.y ?? y)) }
            if let top = b.top, y - top.y > Self.stroke * 0.35 {
                b.falling = true
                b.low = (t, y)
                if b.hits.count == 2, busy == side { out.append(.last(side)) }
            }
        }

        // After the third stroke the hand stays, and shows something
        if speed < 1.6 { b.stillSince = b.stillSince ?? t } else { b.stillSince = nil }
        if let sign = h.sign.flatMap(Throw.init) {
            if b.shown?.sign != sign { b.shown = (sign, t) }
        } else {
            b.shown = nil
        }
        guard let hit = b.hits.last else { return }
        if b.hits.count < 3, !b.falling, h.sign != nil, !fist { b.openSince = b.openSince ?? t } else { b.openSince = nil }
        let gaveUp = b.openSince.map { t - $0 > 0.25 } ?? false
        if b.hits.count >= 3, let still = b.stillSince, let shown = b.shown, t - max(still, shown.since) > 0.09, t - hit < 0.8 {
            out.append(.thrown(shown.sign, side))
            b = Bob()
            b.last = (t, y)
            busy = nil
        } else if t - hit > 1.0 || gaveUp {
            let began = b.hits.count >= 2
            b.hits = []
            if busy == side {
                busy = nil
                out.append(.off)
            }
            if began, !playing { quietUntil = t + 60 }
        }
    }

    private func even(_ hits: [Double], _ gap: Double) -> Bool {
        guard hits.count >= 2 else { return true }
        let before = hits[hits.count - 1] - hits[hits.count - 2]
        return gap / before < 1.8 && before / gap < 1.8
    }

    private mutating func end(_ side: ScreenSide, _ t: Double, _ out: inout [Event]) {
        if let b = bobs[side], b.hits.count >= 2, !playing { quietUntil = t + 60 }
        bobs[side] = nil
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
    }

    /// What a hand would be, if it came closer. In between is nothing
    public static func offer(_ h: MirrorState.Hand) -> Touch? {
        guard let g = h.sign, g.fingers >> 1 == 0b1111 else { return nil }
        if h.facing > 0.75, h.aim < 0.75 { return .five }
        return abs(h.facing) < 0.55 && h.aim > 0.55 && h.thumbUp ? .shake : nil
    }

    /// How much bigger the hand has to get
    static let closer: CGFloat = 1.30

    private mutating func readReach(_ side: ScreenSide, _ h: MirrorState.Hand?, _ s: MirrorState, _ out: inout [Event]) {
        var r = reaches[side] ?? Reach()
        defer { reaches[side] = r }
        let t = s.time
        guard let h, h.seen == t, h.size > 0.05 else {
            if r.kind != nil, t - r.lost > 0.35 { r = Reach(); out.append(.letGo) }
            return
        }
        r.lost = t
        // Against the head, not the shoulders: those get narrower when someone turns, and the hand would seem to come closer.
        // Next to the head a palm's length is about 0.45 of the head's height
        guard let head = s.head else { return }
        let near = h.size / max(0.05, head.height)
        r.sizes.removeAll { t - $0.t > 0.9 }
        r.sizes.append((t, near, h.at))
        let kind = Self.offer(h)
        let small = r.sizes.map(\.v).min() ?? near, grown = near / max(0.01, small)
        if r.kind == nil {
            guard let kind, s.hasFace, bobs[side]?.hits.isEmpty != false, grown > 1.12, near > (kind == .five ? 0.55 : 0.42) else { return }
            (r.kind, r.since, r.from) = (kind, t, small)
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
        } else if near < r.from * 1.12 || t - r.since > 4 {
            r = Reach()
            out.append(.letGo)
        }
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
