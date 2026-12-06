import Foundation

/// The AI's playing level, 1…4 — replaces the #108 strength slider (#189 made it 8 levels;
/// reduced to 4). Each level maps onto the two `SearchConfig` difficulty knobs
/// (`maxDepth`, `selectionNoise`):
///
/// | Level | Search | Selection noise σ | Was (8-level scale) |
/// |---|---|---|---|
/// | 4 | 2-ply (full strength) | 0 | 8 |
/// | 3 | 1-ply | 0.020 | 5 |
/// | 2 | 1-ply | 0.050 | 3 |
/// | 1 | 1-ply | 0.100 (= the old slider's weakest, `legacySigmaMax`) | 1 |
///
/// σ is Gaussian noise on win-probability move scores, so a small σ only swaps near-equal
/// moves (barely weaker) while larger σ starts passing up clearly better ones. The noise
/// only touches `getBestMove`'s final 1-ply pick; analysis stays full-strength and
/// noise-free.
///
/// Migration (`fromEightLevel`): old 1,2 → 1; 3,4 → 2; 5,6 → 3; 7,8 → 4. Stored values
/// moved to new keys (`storageKey`, `GameRecord.aiLevel4`) so a 1…4 value is never mistaken
/// for an 8-level one.
public enum AILevel {
    /// The valid levels, weakest first.
    public static let range: ClosedRange<Int> = 1...4
    /// Full strength (the default).
    public static let max = 4
    public static let min = 1

    /// `UserDefaults` key of the stored level (an `Int`, 1…4).
    public static let storageKey = "settings.aiLevel4"
    /// The retired 8-level key (`Int` 1…8); read once by `migrate`.
    public static let legacyLevelKey = "settings.aiLevel"
    /// The retired #108 strength slider's key (`Double` 0…1); read once by `migrate`.
    public static let legacyStrengthKey = "settings.aiStrength"
    /// The old slider's largest σ (its weakest end) — level 1 keeps it.
    public static let legacySigmaMax: Float = 0.10

    /// Selection-noise σ per level (index = level − 1).
    static let noiseTable: [Float] = [0.100, 0.050, 0.020, 0]

    /// The old 8-level scale's σ per level (index = level − 1), used to place a legacy slider value.
    static let legacyEightNoise: [Float] = [0.100, 0.070, 0.050, 0.035, 0.020, 0.010, 0, 0]

    /// The new level for a level of the retired 8-level scale: 1,2→1; 3,4→2; 5,6→3; 7,8→4.
    public static func fromEightLevel(_ old: Int) -> Int {
        clamped((Swift.min(Swift.max(old, 1), 8) + 1) / 2)
    }

    /// `level` forced into `range`.
    public static func clamped(_ level: Int) -> Int {
        Swift.min(Swift.max(level, range.lowerBound), range.upperBound)
    }

    /// Search depth for `level`: 2-ply at full strength, else 1-ply.
    public static func maxDepth(for level: Int) -> Int {
        clamped(level) == max ? 2 : 1
    }

    /// Selection-noise σ for `level` (0 at full strength).
    public static func selectionNoise(for level: Int) -> Float {
        noiseTable[clamped(level) - 1]
    }

    /// The play search for `level`: `base` with only `maxDepth` / `selectionNoise` changed,
    /// so the analysis-facing fields stay standard.
    public static func searchConfig(for level: Int, base: SearchConfig = .standard) -> SearchConfig {
        var c = base
        c.maxDepth = maxDepth(for: level)
        c.selectionNoise = selectionNoise(for: level)
        return c
    }

    /// The level nearest a legacy slider value (0…1): 1.0 was full strength; below that the
    /// slider played 1-ply with σ = `legacySigmaMax`·(1 − strength), placed on the old
    /// 8-level scale (closest σ among its 1-ply levels, ties → the stronger) and then mapped
    /// with `fromEightLevel`.
    public static func nearest(toLegacyStrength strength: Double) -> Int {
        if strength >= 1.0 { return max }
        let s = Swift.max(0, strength)
        let sigma = legacySigmaMax * Float(1.0 - s)
        var best = 7
        var bestDistance = Float.infinity
        for level in stride(from: 7, through: 1, by: -1) {
            let d = abs(legacyEightNoise[level - 1] - sigma)
            if d < bestDistance - 1e-6 {
                best = level
                bestDistance = d
            }
        }
        return fromEightLevel(best)
    }

    /// Whether a computer at `level` can make mistakes worth flagging in a review
    /// (#231): below full strength it plays 1-ply and/or with selection noise, so it
    /// can; at full strength (4) — or an unknown level (`nil`, e.g. a pre-#231 log) —
    /// it plays the analysis's own 2-ply choice, so it can't.
    public static func canErr(level: Int?) -> Bool {
        guard let level else { return false }
        return clamped(level) < max
    }

    /// The stored level (default full strength), clamped.
    public static func load(from defaults: UserDefaults = .standard) -> Int {
        guard defaults.object(forKey: storageKey) != nil else { return max }
        return clamped(defaults.integer(forKey: storageKey))
    }

    /// One-time migration of the retired settings: when no 1…4 level is stored, take the old
    /// 8-level value (`fromEightLevel`) or else the older slider value (`nearest`), then drop
    /// both old keys. Idempotent.
    public static func migrate(_ defaults: UserDefaults = .standard) {
        if defaults.object(forKey: storageKey) == nil {
            if let old = defaults.object(forKey: legacyLevelKey) as? Int {
                defaults.set(fromEightLevel(old), forKey: storageKey)
            } else if let strength = defaults.object(forKey: legacyStrengthKey) as? Double {
                defaults.set(nearest(toLegacyStrength: strength), forKey: storageKey)
            }
        }
        defaults.removeObject(forKey: legacyLevelKey)
        defaults.removeObject(forKey: legacyStrengthKey)
    }
}

/// The human's side for new games (#189): `white`, `random` (a side drawn per new game)
/// or `black` ("Red" in the UI). Replaces #77's `ask`, which `migrate` rewrites to
/// `random`. The raw values are the persisted `UserDefaults` strings.
public enum PlayAsPreference {
    public static let storageKey = "settings.preferredColor"
    /// The retired "ask on the start screen" value.
    public static let legacyAsk = "ask"
    public static let random = "random"

    /// Rewrites a stored `ask` to `random`. Idempotent.
    public static func migrate(_ defaults: UserDefaults = .standard) {
        if defaults.string(forKey: storageKey) == legacyAsk {
            defaults.set(random, forKey: storageKey)
        }
    }
}
