import XCTest
@testable import TavliEngine

/// #189 — level 1…4 → search config, and the one-time settings migrations.
final class AILevelTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "AILevelTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    func testLevel4IsFullStrengthTwoPlyNoNoise() {
        let c = AILevel.searchConfig(for: 4)
        XCTAssertEqual(c.maxDepth, 2)
        XCTAssertEqual(c.selectionNoise, 0)
    }

    func testLevels3To1AreOnePlyWithOldParameters() {
        // New 1/2/3 keep the old 1/3/5 parameters exactly.
        for (level, sigma) in [(3, Float(0.020)), (2, 0.050), (1, 0.100)] {
            let c = AILevel.searchConfig(for: level)
            XCTAssertEqual(c.maxDepth, 1, "level \(level)")
            XCTAssertEqual(c.selectionNoise, sigma, "level \(level)")
        }
        XCTAssertEqual(AILevel.selectionNoise(for: 1), AILevel.legacySigmaMax)
    }

    func testOnlyDifficultyKnobsChange() {
        let base = SearchConfig.standard
        for level in AILevel.range {
            var c = AILevel.searchConfig(for: level)
            c.maxDepth = base.maxDepth
            c.selectionNoise = base.selectionNoise
            XCTAssertEqual(c, base, "level \(level)")
        }
    }

    func testOutOfRangeLevelsClamp() {
        XCTAssertEqual(AILevel.searchConfig(for: 0), AILevel.searchConfig(for: 1))
        XCTAssertEqual(AILevel.searchConfig(for: 99), AILevel.searchConfig(for: 4))
    }

    func testFromEightLevel() {
        let expected = [1: 1, 2: 1, 3: 2, 4: 2, 5: 3, 6: 3, 7: 4, 8: 4, 0: 1, 99: 4]
        for (old, new) in expected { XCTAssertEqual(AILevel.fromEightLevel(old), new, "old \(old)") }
    }

    func testNearestLevelToLegacyStrength() {
        XCTAssertEqual(AILevel.nearest(toLegacyStrength: 1.0), 4)
        XCTAssertEqual(AILevel.nearest(toLegacyStrength: 0.999), 4)   // old 7
        XCTAssertEqual(AILevel.nearest(toLegacyStrength: 0.9), 3)     // old 6
        XCTAssertEqual(AILevel.nearest(toLegacyStrength: 0.75), 3)    // old 5
        XCTAssertEqual(AILevel.nearest(toLegacyStrength: 0.6), 2)     // old 4
        XCTAssertEqual(AILevel.nearest(toLegacyStrength: 0.5), 2)     // old 3
        XCTAssertEqual(AILevel.nearest(toLegacyStrength: 0.3), 1)     // old 2
        XCTAssertEqual(AILevel.nearest(toLegacyStrength: 0.0), 1)
        XCTAssertEqual(AILevel.nearest(toLegacyStrength: -1), 1)
    }

    func testLoadDefaultsToFullStrength() {
        XCTAssertEqual(AILevel.load(from: defaults), 4)
        defaults.set(3, forKey: AILevel.storageKey)
        XCTAssertEqual(AILevel.load(from: defaults), 3)
        defaults.set(42, forKey: AILevel.storageKey)
        XCTAssertEqual(AILevel.load(from: defaults), 4)
    }

    func testMigrateMapsOldEightLevelAndDropsOldKeys() {
        defaults.set(5, forKey: AILevel.legacyLevelKey)
        AILevel.migrate(defaults)
        XCTAssertEqual(defaults.object(forKey: AILevel.storageKey) as? Int, 3)
        XCTAssertNil(defaults.object(forKey: AILevel.legacyLevelKey))
        AILevel.migrate(defaults)   // idempotent
        XCTAssertEqual(AILevel.load(from: defaults), 3)
    }

    func testMigrateOldSliderStillWorks() {
        defaults.set(0.5, forKey: AILevel.legacyStrengthKey)
        AILevel.migrate(defaults)
        XCTAssertEqual(AILevel.load(from: defaults), 2)
        XCTAssertNil(defaults.object(forKey: AILevel.legacyStrengthKey))
    }

    func testMigrateKeepsAnExistingLevel() {
        defaults.set(2, forKey: AILevel.storageKey)
        defaults.set(8, forKey: AILevel.legacyLevelKey)
        defaults.set(0.0, forKey: AILevel.legacyStrengthKey)
        AILevel.migrate(defaults)
        XCTAssertEqual(AILevel.load(from: defaults), 2)
        XCTAssertNil(defaults.object(forKey: AILevel.legacyStrengthKey))
        XCTAssertNil(defaults.object(forKey: AILevel.legacyLevelKey))
    }

    func testMigrateWithoutOldValuesLeavesDefault() {
        AILevel.migrate(defaults)
        XCTAssertNil(defaults.object(forKey: AILevel.storageKey))
        XCTAssertEqual(AILevel.load(from: defaults), 4)
    }

    func testPlayAsAskMigratesToRandom() {
        defaults.set("ask", forKey: PlayAsPreference.storageKey)
        PlayAsPreference.migrate(defaults)
        XCTAssertEqual(defaults.string(forKey: PlayAsPreference.storageKey), "random")
    }

    func testPlayAsOtherValuesUntouched() {
        defaults.set("black", forKey: PlayAsPreference.storageKey)
        PlayAsPreference.migrate(defaults)
        XCTAssertEqual(defaults.string(forKey: PlayAsPreference.storageKey), "black")
        defaults.removeObject(forKey: PlayAsPreference.storageKey)
        PlayAsPreference.migrate(defaults)
        XCTAssertNil(defaults.string(forKey: PlayAsPreference.storageKey))
    }
}
