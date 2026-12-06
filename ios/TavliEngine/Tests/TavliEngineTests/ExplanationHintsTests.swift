import Foundation
import XCTest
@testable import TavliEngine

/// The drill hints (#327): what's wrong + a nudge, never the solution.
final class ExplanationHintsTests: XCTestCase {
    struct Dec: Decodable { let id: String; let stacks_before: [[String]]; let mover: String; let roll: [Int]; let played: [[Int]]; let best: [[Int]] }
    struct Fx: Decodable { let decisions: [Dec] }

    static var packets: [ExplanationPacket] = []

    func packets() throws -> [ExplanationPacket] {
        if !Self.packets.isEmpty { return Self.packets }
        let explainer = try XCTUnwrap(MoveExplainer.bundled(settings: .init(rolloutPairs: 100)))
        let ds = try JSONDecoder().decode(Fx.self, from: ExplainParityTests.loadData()).decisions
        Self.packets = try ds.map { d in
            try explainer.explain(before: ExplainParityTests.board(d.stacks_before), mover: d.mover == "W" ? .white : .black,
                                  die1: d.roll[0], die2: d.roll[1], played: d.played, best: d.best, seed: 3)
        }
        return Self.packets
    }

    func testHintsNeverGiveAwayTheSolution() throws {
        var withProblems = 0, withNudges = 0
        for p in try packets() {
            for lang in ExplanationText.languages {
                let h = ExplanationHints.hints(p, language: lang)
                let all = (h.problems + h.nudges).joined(separator: " ")
                XCTAssertFalse(all.contains("{"), "\(lang): placeholder in \(all)")
                XCTAssertFalse(all.contains(p.bestText), "\(lang): best move named: \(all)")
                for s in p.segments where !s.played {
                    XCTAssertFalse(all.contains(ExplanationText.part(s)), "\(lang): best move's part named: \(all)")
                }
                if let e = p.edit { XCTAssertFalse(all.contains("\(e.to) instead of"), all) }
                XCTAssertLessThanOrEqual(h.problems.count, 3)
                XCTAssertLessThanOrEqual(h.nudges.count, 2)
            }
            let en = ExplanationHints.hints(p, language: "en")
            if !en.problems.isEmpty { withProblems += 1 }
            if !en.nudges.isEmpty { withNudges += 1 }
            print("[\(p.playedText) vs \(p.bestText)]\n  WRONG: \(en.problems.joined(separator: " "))\n  NUDGE: \(en.nudges.joined(separator: " "))")
        }
        XCTAssertGreaterThanOrEqual(withProblems, 10, "most mistakes should get a 'what's wrong'")
        print("with problems \(withProblems), with nudges \(withNudges) of \(try packets().count)")
    }

    func testEveryLanguageHasEveryKey() {
        let keys = Set(ExplanationHints.table["en"]!.keys)
        for lang in ExplanationText.languages { XCTAssertEqual(Set(ExplanationHints.table[lang]!.keys), keys, lang) }
    }

    func testEventPolarity() {
        XCTAssertEqual(ExplanationHints.eventPolarity("you_pins_a_checker@4"), 1)
        XCTAssertEqual(ExplanationHints.eventPolarity("opp_pins_a_checker@4"), -1)
        XCTAssertEqual(ExplanationHints.eventPolarity("you_has_3plus_blots@2"), -1)
        XCTAssertEqual(ExplanationHints.eventPolarity("opp_passes@2"), 1)
        XCTAssertNil(ExplanationHints.eventPolarity("race_reached@8"))
    }
}
