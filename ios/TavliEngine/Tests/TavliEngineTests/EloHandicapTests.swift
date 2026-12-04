import XCTest
@testable import TavliEngine

/// Elo ↔ shared slider (#282). Pinned to the Python reference cases in
/// `server/test/data/elo-handicap-cases.json` (`ios/scripts/make_slider_calibration.py`) —
/// the same file the server's vitest suite checks — and to the app's `HandicapTable.json`.
final class EloHandicapTests: XCTestCase {
    private struct Cases: Decodable {
        struct Elo: Decodable { let eloDiff: Double; let winChance: Double; let logOdds: Double }
        struct Match: Decodable { let gameWinChance: Double; let gamesToWin: Int; let matchWinChance: Double }
        struct Rec: Decodable {
            let variant: String; let eloDiff: Double; let gamesToWin: Int
            let level: Int; let gameWinChanceA: Double; let adjustedGameWinChanceA: Double
        }
        let calibration: [String: [Double]]
        let elo: [Elo]
        let match: [Match]
        let recommend: [Rec]
    }

    private static let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    private func cases() throws -> Cases {
        let url = Self.repo.appendingPathComponent("server/test/data/elo-handicap-cases.json")
        return try JSONDecoder().decode(Cases.self, from: Data(contentsOf: url))
    }

    private func bundledTable() throws -> HandicapTable {
        let url = Self.repo.appendingPathComponent("ios/TavliApp/TavliApp/Resources/HandicapTable.json")
        return try XCTUnwrap(HandicapTable.decode(try Data(contentsOf: url)))
    }

    func testEloWinChanceAndLogOdds() throws {
        XCTAssertEqual(EloHandicap.winChance(eloDiff: 0), 0.5)
        XCTAssertEqual(EloHandicap.winChance(eloDiff: 400), 10.0 / 11.0, accuracy: 1e-12)
        for c in try cases().elo {
            XCTAssertEqual(EloHandicap.winChance(eloDiff: c.eloDiff), c.winChance, accuracy: 1e-12)
            XCTAssertEqual(EloHandicap.logOdds(eloDiff: c.eloDiff), c.logOdds, accuracy: 1e-12)
            XCTAssertEqual(EloHandicap.eloDiff(winChance: c.winChance), c.eloDiff, accuracy: 1e-7)
        }
    }

    func testMatchAndGameWinChance() throws {
        for c in try cases().match {
            XCTAssertEqual(EloHandicap.matchWinChance(gameWinChance: c.gameWinChance, gamesToWin: c.gamesToWin),
                           c.matchWinChance, accuracy: 1e-12)
            XCTAssertEqual(EloHandicap.gameWinChance(matchWinChance: c.matchWinChance, gamesToWin: c.gamesToWin),
                           c.gameWinChance, accuracy: 1e-9)
        }
    }

    /// The app table's slider cells are the fixture's calibration, for every online variant.
    func testBundledTableCarriesTheCalibration() throws {
        let fixture = try cases()
        let table = try bundledTable()
        XCTAssertEqual(Set(fixture.calibration.keys), ["plakoto", "plakoto_standard", "portes", "fevga"])
        for (id, expected) in fixture.calibration {
            XCTAssertEqual(EloHandicap.sliderLogOdds(table: table, variantID: id), expected, id)
        }
    }

    func testRecommendationsMatchThePythonReference() throws {
        let fixture = try cases()
        for c in fixture.recommend {
            let table = try XCTUnwrap(fixture.calibration[c.variant])
            let r = EloHandicap.recommend(eloDiff: c.eloDiff, levelLogOdds: table, gamesToWin: c.gamesToWin)
            let tag = "\(c.variant) \(c.eloDiff) k=\(c.gamesToWin)"
            XCTAssertEqual(r.level, c.level, tag)
            XCTAssertEqual(r.gameWinChanceA, c.gameWinChanceA, accuracy: 1e-9, tag)
            XCTAssertEqual(r.adjustedGameWinChanceA, c.adjustedGameWinChanceA, accuracy: 1e-9, tag)
        }
    }

    func testRecommendationFavoursTheWeakerPlayer() {
        let table = [0, 0.2, 0.4, 0.7, 1.0]
        XCTAssertEqual(EloHandicap.recommend(eloDiff: 0, levelLogOdds: table).level, 0)
        let strongA = EloHandicap.recommend(eloDiff: 120, levelLogOdds: table)
        XCTAssertLessThan(strongA.level, 0, "A stronger → the slider favours B")
        XCTAssertEqual(EloHandicap.recommend(eloDiff: -120, levelLogOdds: table).level, -strongA.level)
        XCTAssertLessThan(abs(strongA.adjustedGameWinChanceA - 0.5), abs(strongA.gameWinChanceA - 0.5))
        let huge = EloHandicap.recommend(eloDiff: 1000, levelLogOdds: table)
        XCTAssertEqual(huge.level, -EloHandicap.levels)
        XCTAssertGreaterThan(huge.adjustedGameWinChanceA, 0.5, "the top level cannot cancel 1000 Elo")
        XCTAssertNil(EloHandicap.sliderLogOdds(table: .unmeasured, variantID: "portes"))
    }
}
