import CoreGraphics
import Foundation

// MARK: - Small numeric tools shared by the recognition and the character

func clamp<T: Comparable>(_ v: T, _ low: T, _ high: T) -> T { min(high, max(low, v)) }

extension CGPoint {
    static func + (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x + b.x, y: a.y + b.y) }
    static func - (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x - b.x, y: a.y - b.y) }
    static func * (a: CGPoint, k: CGFloat) -> CGPoint { CGPoint(x: a.x * k, y: a.y * k) }
    var length: CGFloat { hypot(x, y) }
    func rotated(_ degrees: CGFloat, around c: CGPoint = .zero) -> CGPoint {
        let a = degrees * .pi / 180, d = self - c
        return CGPoint(x: c.x + d.x * cos(a) - d.y * sin(a), y: c.y + d.x * sin(a) + d.y * cos(a))
    }
}

/// A value with its speed. The camera and the recognition take tens of milliseconds; whoever draws asks
/// for the value a little later than it was measured, so a steady movement shows no lag
public struct Track: Equatable, Sendable {
    public var value: CGFloat = 0
    /// Units per second
    public var rate: CGFloat = 0
    public init(_ value: CGFloat = 0, rate: CGFloat = 0) { self.value = value; self.rate = rate }
    /// The value `seconds` later. `most` softly limits how far it is carried on: someone who stops dead was
    /// still moving in the last picture, and the character must not swing far past them
    public func ahead(_ seconds: Double, most: CGFloat) -> CGFloat { value + most * tanh(rate * CGFloat(seconds) / most) }
}

/// One-Euro filter (Casiez et al., 2012): steady when the signal is still, quick when it moves
struct OneEuro: Sendable {
    var steady: Double
    var quick: Double
    private(set) var track = Track()
    private var time: Double?

    init(steady: Double, quick: Double) { self.steady = steady; self.quick = quick }

    private static func share(_ cutoff: Double, _ dt: Double) -> CGFloat {
        CGFloat(1 / (1 + 1 / (2 * .pi * cutoff * dt)))
    }

    @discardableResult
    mutating func add(_ v: CGFloat, _ t: Double) -> Track {
        guard let last = time, t > last, t - last < 0.4 else {
            track = Track(v)
            time = t
            return track
        }
        let dt = t - last
        time = t
        let before = track.value
        let speed = (v - before) / CGFloat(dt)
        let k = Self.share(steady + quick * Double(abs(track.rate + (speed - track.rate) * 0.5)), dt)
        track.value = before + (v - before) * k
        track.rate += ((track.value - before) / CGFloat(dt) - track.rate) * Self.share(14, dt)
        return track
    }

    mutating func reset() { time = nil; track = Track() }
}

/// Damped spring; `hz` is how fast it answers, `damping` 1 = no overshoot
struct Spring: Equatable, Sendable {
    var x: CGFloat
    var v: CGFloat = 0
    init(_ x: CGFloat = 0) { self.x = x }

    mutating func step(to goal: CGFloat, hz: CGFloat, damping: CGFloat, _ dt: Double) {
        let w = 2 * .pi * hz, n = max(1, Int((dt * Double(w) * 2.5).rounded(.up))), h = CGFloat(dt) / CGFloat(n)
        for _ in 0 ..< n {
            v += (w * w * (goal - x) - 2 * damping * w * v) * h
            x += v * h
        }
        // Settled: exactly there, so that nothing is redrawn for an invisible change
        if abs(x - goal) < 0.0015, abs(v) < 0.01 { (x, v) = (goal, 0) }
    }

    func isStill(at goal: CGFloat, _ eps: CGFloat) -> Bool { abs(x - goal) < eps && abs(v) < eps * 6 }
}

/// Moves a value towards its goal, closing 63% of the gap every `tau` seconds
func ease(_ v: inout CGFloat, to goal: CGFloat, _ tau: Double, _ dt: Double) {
    v = abs(goal - v) < 0.0015 ? goal : v + (goal - v) * CGFloat(1 - exp(-dt / tau))
}
