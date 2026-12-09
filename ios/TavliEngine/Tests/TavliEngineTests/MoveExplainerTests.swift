import Foundation
import XCTest
@testable import TavliEngine

final class MoveExplainerTests: XCTestCase {
    struct Dec: Decodable { let id: String; let stacks_before: [[String]]; let mover: String; let roll: [Int]; let played: [[Int]]; let best: [[Int]] }
    struct Fx: Decodable { let decisions: [Dec] }

    func decisions() throws -> [Dec] {
        try JSONDecoder().decode(Fx.self, from: ExplainParityTests.loadData()).decisions
    }

    func testExplainsAFixtureDecisionInAllLanguages() throws {
        let explainer = try XCTUnwrap(MoveExplainer.bundled(settings: .init(rolloutPairs: 60)))
        let d = try decisions()[0]
        let you: Color = d.mover == "W" ? .white : .black
        let before = ExplainParityTests.board(d.stacks_before)
        let stacks = before.captureStacks()
        let p = try explainer.explain(before: before, mover: you, die1: d.roll[0], die2: d.roll[1],
                                      played: d.played, best: d.best, gapPP: 3.8, seed: 7)
        XCTAssertEqual(before.captureStacks(), stacks, "explaining must not touch the board")
        XCTAssertGreaterThan(p.staticPP, 0)
        XCTAssertFalse(p.segments.isEmpty)
        XCTAssertFalse(p.rolls.isEmpty)
        XCTAssertEqual(p.vocabulary, explainer.vocabulary.version)
        // deterministic for a seed
        let q = try explainer.explain(before: before, mover: you, die1: d.roll[0], die2: d.roll[1],
                                      played: d.played, best: d.best, gapPP: 3.8, seed: 7)
        XCTAssertEqual(p, q)
        // Codable round trip
        let data = try JSONEncoder().encode(p)
        XCTAssertEqual(try JSONDecoder().decode(ExplanationPacket.self, from: data), p)
        for lang in ExplanationText.languages {
            let r = ExplanationText.render(p, vocabulary: explainer.vocabulary, language: lang)
            XCTAssertFalse(r.headline.isEmpty)
            XCTAssertGreaterThanOrEqual(r.sentences.count, 3)
            XCTAssertFalse(r.body.contains("{"), "\(lang): unfilled placeholder in \(r.body)")
            print("[\(lang)] \(r.headline)\n  \(r.body)")
        }
    }

    func testEveryEventHasAPhraseInEveryLanguage() {
        for name in ExplainPlay.eventNames {
            for lang in ExplanationText.languages {
                XCTAssertNotNil(ExplanationText.eventPhrase(name, lang), "\(lang) \(name)")
                let base = String(name.split(separator: "@")[0])
                let side = base.hasPrefix("you_") ? "you" : base.hasPrefix("opp_") ? "opp" : ""
                if !side.isEmpty {
                    let key = "\(side).\(base.dropFirst(side.count + 1))"
                    XCTAssertNotNil(ExplanationText.events[lang]?[key], "\(lang) \(key)")
                }
            }
        }
        for lang in ExplanationText.languages {
            XCTAssertEqual(Set(ExplanationText.table[lang]!.keys), Set(ExplanationText.table["en"]!.keys), lang)
        }
    }

    func testUnsupportedConfigs() {
        XCTAssertTrue(MoveExplainer.supports(GameConfig(variant: GameVariants.plakoto)))
        XCTAssertFalse(MoveExplainer.supports(GameConfig(variant: GameVariants.plakotoStandard)))
        XCTAssertFalse(MoveExplainer.supports(GameConfig(variant: GameVariants.portes)))
    }

    /// Time per explained decision with the full 300 rollout pairs (run with `-c release`
    /// for device-like numbers; reported, not asserted).
    func testTimingFull() throws {
        let explainer = try XCTUnwrap(MoveExplainer.bundled())
        let ds = try decisions().prefix(3)
        let t0 = Date()
        for d in ds {
            let you: Color = d.mover == "W" ? .white : .black
            _ = try explainer.explain(before: ExplainParityTests.board(d.stacks_before), mover: you,
                                      die1: d.roll[0], die2: d.roll[1], played: d.played, best: d.best)
        }
        let per = Date().timeIntervalSince(t0) / Double(ds.count)
        print(String(format: "MoveExplainer: %.2f s per decision (300 pairs × 16 plies)", per))
    }
}
