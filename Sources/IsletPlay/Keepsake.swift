import Foundation

/// What makes this islander somebody's own: its name, the gestures it worked out, how its person plays. Kept on the device;
/// the same bundle can move with it to another device of the same person (docs/IOS.md §2).
/// Finger combinations and counts; once somebody has taught it their hand, how its joints lie in each gesture too. No pictures
public struct Keepsake: Codable, Equatable, Sendable {
    public var name: String?
    /// The name was asked for once, and declined
    public var asked = false
    public var learned: Set<Int> = [HandSign.open.lesson]
    public var rival = Rival()
    public var hand = HandMemory()

    public static let nameLength = 12

    public init() {}

    /// A typed name made fit: one line, no blanks around it, not too long. nil = nothing left
    public static func tidy(_ raw: String) -> String? {
        let n = String(raw.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces).prefix(nameLength))
        return n.isEmpty ? nil : n
    }

    // The keys the Mac app has used since 0.3
    private enum Key { static let learned = "play.learnedGestures.2", name = "play.name", asked = "play.nameAsked", rival = "play.rival", hand = "play.hand" }

    public init(from store: UserDefaults) {
        name = store.string(forKey: Key.name)
        asked = store.bool(forKey: Key.asked)
        if let saved = store.array(forKey: Key.learned) as? [Int] { learned.formUnion(saved) }
        if let saved = store.data(forKey: Key.rival), let r = try? JSONDecoder().decode(Rival.self, from: saved) { rival = r }
        if let saved = store.data(forKey: Key.hand), let h = try? PropertyListDecoder().decode(HandMemory.self, from: saved) { hand = h }
    }

    public func save(to store: UserDefaults) {
        store.set(name, forKey: Key.name)
        store.set(asked, forKey: Key.asked)
        store.set(learned.sorted(), forKey: Key.learned)
        if let d = try? JSONEncoder().encode(rival) { store.set(d, forKey: Key.rival) }
        saveHand(to: store)
    }

    /// Up to about 100 KB, so it is only written when it has changed
    private func saveHand(to store: UserDefaults) {
        guard !hand.isEmpty else { return store.removeObject(forKey: Key.hand) }
        let e = PropertyListEncoder()
        e.outputFormat = .binary
        if let d = try? e.encode(hand), d != store.data(forKey: Key.hand) { store.set(d, forKey: Key.hand) }
    }
}

/// Which way is down for the islander. Nobody holds a phone quite straight, and in bed not at all: a slope that stays the
/// same for a while becomes the new level
public struct Level: Sendable {
    private var base: CGFloat = 0
    private var steady: (since: Double, at: CGFloat)?
    static let patience = 5.0

    public init() {}

    /// `sideways` = gravity's part along the screen's width, -1...1, positive to the right. Returns the slope, about 0 = level
    public mutating func read(_ sideways: CGFloat, _ t: Double) -> CGFloat {
        if let s = steady, abs(sideways - s.at) < 0.07 {
            if t - s.since > Self.patience { base += (sideways - base) * 0.04 }
        } else {
            steady = (t, sideways)
        }
        return max(-1, min(1, sideways - base))
    }
}
