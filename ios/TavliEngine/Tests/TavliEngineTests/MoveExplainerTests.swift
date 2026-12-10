import Foundation
import XCTest
@testable import TavliEngine

final class MoveExplainerTests: XCTestCase {
    struct Dec: Decodable { let id: String; let stacks_before: [[String]]; let mover: String; let roll: [Int]; let played: [[Int]]; let best: [[Int]] }
    struct Fx: Decodable { let decisions: [Dec] }

    func decisions(_ variant: String = "plakoto") throws -> [Dec] {
        try JSONDecoder().decode(Fx.self, from: ExplainParityTests.loadData(variant)).decisions
    }

    /// Fevga (#333): its own explainer explains a fixture decision in every language,
    /// without any Plakoto vocabulary (pins) and with the Fevga roll kinds only.
    func testExplainsAFevgaDecisionInAllLanguages() throws {
        let explainer = try XCTUnwrap(MoveExplainer.bundled(variant: GameVariants.fevga.id,
                                                            settings: .init(rolloutPairs: 60)))
        XCTAssertEqual(explainer.vocabulary.variant, GameVariants.fevga.id)
        XCTAssertTrue(explainer.fevga)
        var explained = 0
        for d in try decisions("fevga").prefix(4) {
            let you: Color = d.mover == "W" ? .white : .black
            let before = ExplainParityTests.board(d.stacks_before, "fevga")
            let stacks = before.captureStacks()
            let p = try explainer.explain(before: before, mover: you, die1: d.roll[0], die2: d.roll[1],
                                          played: d.played, best: d.best, gapPP: 4.0, seed: 7)
            XCTAssertEqual(before.captureStacks(), stacks, "explaining must not touch the board")
            XCTAssertEqual(p.vocabulary, explainer.vocabulary.version)
            XCTAssertTrue(p.rolls.allSatisfy { ["block", "pass", "point", "win"].contains($0.kind) }, "\(p.rolls)")
            for e in p.events { XCTAssertTrue(ExplainPlay.fevgaEventNames.contains(e.event), e.event) }
            for lang in ExplanationText.languages {
                let r = ExplanationText.render(p, vocabulary: explainer.vocabulary, language: lang)
                XCTAssertFalse(r.body.contains("{"), "\(lang): unfilled placeholder in \(r.body)")
                if lang == "en" {
                    XCTAssertFalse(r.body.lowercased().contains("pin"), r.body)
                    print("[fevga en] \(r.headline)\n  \(r.body)")
                }
                let h = ExplanationHints.hints(p, language: lang)
                XCTAssertFalse(h.problems.joined().contains(p.bestText), "\(lang): hint leaks the best move")
            }
            explained += 1
        }
        XCTAssertGreaterThan(explained, 0)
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
        for name in ExplainPlay.eventNames + ExplainPlay.fevgaEventNames + ExplainPlay.stdEventNames
                    + ExplainPlay.portesEventNames {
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
        XCTAssertTrue(MoveExplainer.supports(GameConfig(variant: GameVariants.fevga)))
        XCTAssertTrue(MoveExplainer.supports(GameConfig(variant: GameVariants.plakotoStandard)))
        XCTAssertTrue(MoveExplainer.supports(GameConfig(variant: GameVariants.portes)))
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
