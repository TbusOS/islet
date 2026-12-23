import CoreGraphics
import Foundation

// MARK: - What this person's hand looks like (DESIGN.md §32)
//
// The trained reader knows hands in general. This knows one person's: while they copy the islander's gestures it keeps a few
// readings of their joints for each, and later a hand that looks like one of those is taken for it. It only speaks up near
// something it remembers, so everything else stays as it was, and it is only used if it does better than without (`judge`).
// Numbers about finger joints, no pictures. They stay on this device and go with “Forget What It Learned”.

public struct HandMemory: Codable, Equatable, Sendable {
    /// Of `FingerNet.measures`, the part that doesn't change when the hand is turned: the joints along the hand's own axes
    static let size = 80
    /// About twice the usual distance between one person's two hands making the same gesture (0.07), and as far as the nearest
    /// other gesture usually is (0.16)
    private static let reach: Float = 0.16
    /// Nothing further away than this is taken for what it remembers, and it takes about three that are near. Chosen on one
    /// person's film (learned with one hand, tried with the other) and on 14 films of other people, where it must keep quiet
    private static let close: Float = 0.13, enough: Float = 2.0
    /// Readings kept from one time, and times kept for one gesture
    static let each = 12, times = 4

    struct Sample: Codable, Equatable, Sendable {
        /// Thousandths, two bytes each
        var x: Data
        var sign: Int
        /// Which time it was, and what the reader alone made of it
        var time: Int
        var plain: Int

        init(_ v: [Float], sign: Int, time: Int, plain: Int) {
            x = v.prefix(HandMemory.size).map { Int16(max(-32000, min(32000, $0 * 1000))).littleEndian }.withUnsafeBytes { Data($0) }
            (self.sign, self.time, self.plain) = (sign, time, plain)
        }

        /// Squared distance
        func off(_ v: [Float]) -> Float {
            guard x.count == HandMemory.size * 2 else { return .infinity }
            return x.withUnsafeBytes { raw in
                var sum: Float = 0
                for i in 0 ..< HandMemory.size {
                    let d = v[i] - Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))) / 1000
                    sum += d * d
                }
                return sum
            }
        }

        var numbers: [Float] {
            x.withUnsafeBytes { raw in (0 ..< raw.count / 2).map { Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self))) / 1000 } }
        }
    }

    private(set) var samples: [Sample] = []
    private var time = 0
    /// The gestures it knows better than the reader alone, by `HandSign.memo`. It only speaks up for those; the others are there
    /// to compare with
    private(set) var better: Set<Int> = []
    public var inUse: Bool { !better.isEmpty }
    /// Right out of a hundred, without and with it
    public private(set) var before = 0, after = 0

    public init() {}

    public var isEmpty: Bool { samples.isEmpty }
    /// How many different gestures it knows
    public var count: Int { Set(samples.map(\.sign)).count }

    /// One time somebody showed `sign`: what was measured, picture by picture, and what the reader made of each
    mutating func add(_ sign: HandSign, _ seen: [(x: [Float], plain: HandSign)]) {
        guard seen.count >= 3 else { return }
        time += 1
        let step = max(1, Double(seen.count) / Double(Self.each))
        for i in 0 ..< min(Self.each, seen.count) {
            let s = seen[min(seen.count - 1, Int(Double(i) * step))]
            samples.append(Sample(s.x, sign: sign.memo, time: time, plain: s.plain.memo))
        }
        // The oldest time goes when there are too many
        let mine = Set(samples.filter { $0.sign == sign.memo }.map(\.time)).sorted()
        if mine.count > Self.times { samples.removeAll { $0.sign == sign.memo && $0.time == mine[0] } }
    }

    /// The gesture this hand makes, if it is one that this memory knows better than the reader does
    func match(_ x: [Float]) -> HandSign? { nearest(x).flatMap { better.contains($0) ? HandSign(memo: $0) : nil } }

    /// What it takes this hand for; nil = like nothing it remembers, or in between
    private func nearest(_ x: [Float]) -> Int? {
        guard x.count >= Self.size else { return nil }
        // The five nearest, and how near they are
        var near: [(d: Float, sign: Int)] = []
        let far = Self.reach * Self.reach * 4 * Float(Self.size)
        for s in samples {
            let sum = s.off(x)
            guard sum < far else { continue }
            if near.count < 5 { near.append((sum, s.sign)) } else if let worst = near.indices.max(by: { near[$0].d < near[$1].d }), near[worst].d > sum { near[worst] = (sum, s.sign) }
        }
        var votes: [Int: Float] = [:]
        for n in near { votes[n.sign, default: 0] += exp(-n.d / Float(Self.size) / (Self.reach * Self.reach)) }
        guard let first = near.min(by: { $0.d < $1.d }), first.d < Self.close * Self.close * Float(Self.size),
              let best = votes.max(by: { $0.value < $1.value }), best.key == first.sign, best.value > Self.enough, best.value > 0.6 * votes.values.reduce(0, +) else { return nil }
        return best.key
    }

    /// Tries itself on what it remembers, each reading as if that half of that time had never been seen, and keeps to the gestures
    /// where that helps: at least a fifth more of the pictures right
    public mutating func judge() {
        (better, before, after) = ([], 0, 0)
        guard !samples.isEmpty else { return }
        var place: [Int: Int] = [:], halves: [Int] = []
        for s in samples { halves.append(place[s.time, default: 0]); place[s.time, default: 0] += 1 }
        let half = zip(samples, halves).map { s, n in s.time * 2 + (n * 2 >= place[s.time]! ? 1 : 0) }
        let got = samples.indices.map { i in
            var rest = self
            rest.samples = zip(samples, half).filter { $1 != half[i] }.map(\.0)
            return rest.nearest(samples[i].numbers)
        }
        var plain: [Int: Int] = [:], with: [Int: Int] = [:], all: [Int: Int] = [:]
        for (s, g) in zip(samples, got) {
            all[s.sign, default: 0] += 1
            if s.plain == s.sign { plain[s.sign, default: 0] += 1 }
            if (g ?? s.plain) == s.sign { with[s.sign, default: 0] += 1 }
        }
        better = Set(all.filter { k, n in Double(with[k, default: 0] - plain[k, default: 0]) >= 0.2 * Double(n) }.keys)
        // What a gesture it steps in for would take away from the others counts as well
        let right = zip(samples, got).filter { s, g in (g.flatMap { better.contains($0) ? $0 : nil } ?? s.plain) == s.sign }.count
        before = 100 * plain.values.reduce(0, +) / samples.count
        after = 100 * right / samples.count
        if after <= before { better = [] }
    }

    /// Whether somebody has shown it this gesture
    public func knows(_ sign: HandSign) -> Bool { samples.contains { $0.sign == sign.memo } }

    /// Whether it steps in for this gesture
    public func helps(_ sign: HandSign) -> Bool { better.contains(sign.memo) }

    public mutating func forget() { self = HandMemory() }
}

public extension HandSign {
    /// Gestures the reader has no name for: they exist once somebody has shown them
    enum Own: Int, CaseIterable, Sendable {
        /// Seven as it is counted in China: thumb, index and middle finger pinched together. Nine: the index finger a hook
        case seven = 1, nine
    }

    public init(own: Own) { self.init(fingers: own == .seven ? 0b00111 : 0b00010, pinch: false, way: nil, own: own) }

    /// In memory which way a finger points doesn't matter
    internal var memo: Int { own.map { 1000 + $0.rawValue } ?? Int(fingers) | (pinch ? 32 : 0) }

    internal init(memo: Int) {
        if memo >= 1000, let o = Own(rawValue: memo - 1000) { self.init(own: o) } else { self.init(fingers: UInt8(memo & 31), pinch: memo & 32 != 0, way: nil) }
    }
}

/// The islander goes through the gestures one by one, and the person does each after it
public struct HandClass: Sendable {
    /// A fist, one to nine, OK, thumb up, the horns: what is counted with and played with. One hand is enough: the other looks alike
    public static let list: [HandSign] = {
        func s(_ fingers: UInt8, pinch: Bool = false, way: Int? = nil) -> HandSign { HandSign(fingers: fingers, pinch: pinch, way: way) }
        return [s(0), s(0b00010, way: 0), s(0b00110), s(0b01110), s(0b11110), s(0b11111), s(0b10001), HandSign(own: .seven), s(0b00011), HandSign(own: .nine),
                s(0b11100, pinch: true), s(0b00001, way: 0), s(0b10010)]
    }()

    public private(set) var at = 0
    public var count: Int { Self.list.count }
    public var sign: HandSign { Self.list[min(at, count - 1)] }
    /// 0...1 while the hand is held still
    public private(set) var progress: CGFloat = 0
    public private(set) var done = 0
    /// Nothing came for this many gestures in a row
    private(set) var missed = 0
    private var since: Double
    private var seen: [(t: Double, x: [Float], plain: HandSign)] = []
    /// The hand as it was for the gesture before
    private var last: [Float]?

    /// The first one gets a second longer: whoever pressed the button has to raise a hand first
    init(_ t: Double) { since = t + 1 }

    enum Step { case none, learned, skipped }

    /// One picture. People do what they see with a second's delay, and the hand of the gesture before is still up then
    mutating func read(_ s: MirrorState, _ memory: inout HandMemory) -> Step {
        let t = s.time
        guard at < count else { return .none }
        if t - since > 12 { return next(t, .skipped) }
        guard t - since > 0.4, let h = ScreenSide.allCases.compactMap({ s.hand($0) }).filter({ $0.seen == t && $0.measures.count >= HandMemory.size }).min(by: { $0.at.y < $1.at.y }) else {
            if let l = seen.last, t - l.t > 0.3 { (seen, progress) = ([], 0) }
            return .none
        }
        func apart(_ a: [Float], _ b: [Float]) -> Float {
            var sum: Float = 0
            for i in 0 ..< HandMemory.size { sum += (a[i] - b[i]) * (a[i] - b[i]) }
            return (sum / Float(HandMemory.size)).squareRoot()
        }
        // Still = like it was a moment ago
        if let l = seen.last, apart(l.x, h.measures) > 0.11 { seen = [] }
        seen.append((t, h.measures, h.plain ?? HandSign(memo: 0)))
        let right = seen.filter { $0.plain.memo == sign.memo }.count * 2 > seen.count
        // Not what the reader expects: then it may still be the gesture before, or a hand that isn't doing anything yet. A misread
        // gesture is off by a finger or two, not by more
        let far = seen.filter { ($0.plain.fingers ^ sign.fingers).nonzeroBitCount > 2 }.count * 2 > seen.count
        let old = !right && (far || last.map { apart($0, h.measures) < 0.12 } ?? false)
        let need = right ? 0.8 : 1.4, held = t - seen[0].t
        progress = old ? 0 : clamp(CGFloat(held / need), 0, 1)
        guard held > need, !old, seen.count >= 8 else { return .none }
        let use = seen.filter { t - $0.t < 0.7 }
        memory.add(sign, use.map { ($0.x, $0.plain) })
        last = h.measures
        done += 1
        return next(t, .learned)
    }

    var over: Bool { at >= count }

    private mutating func next(_ t: Double, _ was: Step) -> Step {
        at += 1
        missed = was == .learned ? 0 : missed + 1
        (since, seen, progress) = (t, [], 0)
        return was
    }

    mutating func skip(_ t: Double) {
        _ = next(t, .skipped)
        missed = 0
    }
}
