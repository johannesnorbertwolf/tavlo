import Foundation
import XCTest
@testable import TavliEngine

/// The drill hints (#327): what's wrong + a nudge, never the solution.
final class ExplanationHintsTests: XCTestCase {
    struct Dec: Decodable { let id: String; let stacks_before: [[String]]; let mover: String; let roll: [Int]; let played: [[Int]]; let best: [[Int]] }
    struct Fx: Decodable { let decisions: [Dec] }

    static var packets: [String: [ExplanationPacket]] = [:]

    func packets(_ variant: String = "plakoto") throws -> [ExplanationPacket] {
        if let ps = Self.packets[variant] { return ps }
        let explainer = try XCTUnwrap(MoveExplainer.bundled(variant: variant, settings: .init(rolloutPairs: 100)))
        let ds = try JSONDecoder().decode(Fx.self, from: ExplainParityTests.loadData(variant)).decisions
        let ps = try ds.map { d in
            try explainer.explain(before: ExplainParityTests.board(d.stacks_before, variant), mover: d.mover == "W" ? .white : .black,
                                  die1: d.roll[0], die2: d.roll[1], played: d.played, best: d.best, seed: 3)
        }
        Self.packets[variant] = ps
        return ps
    }

    func testHintsNeverGiveAwayTheSolution() throws { try hintsNeverGiveAwayTheSolution("plakoto", minProblems: 10) }
    func testPortesHintsNeverGiveAwayTheSolution() throws { try hintsNeverGiveAwayTheSolution("portes", minProblems: 6) }

    func hintsNeverGiveAwayTheSolution(_ variant: String, minProblems: Int) throws {
        var withProblems = 0, withNudges = 0
        for p in try packets(variant) {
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
        XCTAssertGreaterThanOrEqual(withProblems, minProblems, "most mistakes should get a 'what's wrong'")
        print("with problems \(withProblems), with nudges \(withNudges) of \(try packets(variant).count)")
    }

    /// The plain layer (what the drill shows first): no numbers, no "%", no placeholders,
    /// never the solution before it is shown, and something to say for most mistakes.
    func testSimpleTextsArePlainAndHideTheSolution() throws { try simpleTextsArePlain("plakoto", minimum: 10) }
    func testPortesSimpleTextsArePlainAndHideTheSolution() throws { try simpleTextsArePlain("portes", minimum: 6) }

    func simpleTextsArePlain(_ variant: String, minimum: Int) throws {
        var withProblem = 0, withWhy = 0
        let voc = try XCTUnwrap(ExplainerVocabulary.bundled(variant: variant))
        for p in try packets(variant) {
            for lang in ExplanationText.languages {
                let h = ExplanationHints.hints(p, language: lang)
                let before = ([h.simpleProblem ?? ""] + h.nudges).joined(separator: " ")
                let why = ExplanationSimple.why(p, language: lang) ?? ""
                for text in [before, why] {
                    XCTAssertFalse(text.contains("{"), "\(lang): placeholder in \(text)")
                    XCTAssertFalse(text.contains("%") || text.contains("٪"), "\(lang): percentage in \(text)")
                    XCTAssertFalse(text.contains("36"), "\(lang): roll count in \(text)")
                    for c in voc.concepts { XCTAssertFalse(text.contains(c.name(lang)), "\(lang): concept name in \(text)") }
                }
                XCTAssertFalse(before.contains(p.bestText), "\(lang): best move named: \(before)")
                for s in p.segments where !s.played {
                    XCTAssertFalse(before.contains(ExplanationText.part(s)), "\(lang): best move's part named: \(before)")
                }
            }
            let h = ExplanationHints.hints(p, language: "en")
            let why = ExplanationSimple.why(p, language: "en")
            if h.simpleProblem != nil { withProblem += 1 }
            if why != nil { withWhy += 1 }
            print("[\(p.playedText) vs \(p.bestText)]\n  PLAIN WRONG: \(h.simpleProblem ?? "—")\n  HINT: \(h.nudges.joined(separator: " / "))\n  PLAIN WHY: \(why ?? "—")")
        }
        XCTAssertGreaterThanOrEqual(withProblem, minimum)
        XCTAssertGreaterThanOrEqual(withWhy, minimum)
    }

    /// Portes (#334): its own words — hits and the bar, never pins — and amounts in points
    /// of equity (a 2-point game), as the review shows them.
    func testPortesTextsSayHitAndPoints() throws {
        let voc = try XCTUnwrap(ExplainerVocabulary.bundled(variant: "portes"))
        for p in try packets("portes") {
            let r = ExplanationText.render(p, vocabulary: voc, language: "en")
            let h = ExplanationHints.hints(p, language: "en")
            let all = ([r.headline] + r.sentences + h.problems + h.nudges + [h.simpleProblem ?? "",
                       ExplanationSimple.why(p, vocabulary: voc, language: "en") ?? ""]).joined(separator: " ")
            XCTAssertFalse(all.lowercased().contains("pin"), "pin in a Portes text: \(all)")
            XCTAssertFalse(r.body.contains("percentage"), r.body)
            XCTAssertTrue(r.sentences[0].contains(" points more than "), r.sentences[0])
            print("[portes] \(r.headline)\n  \(r.body)\n  PLAIN: \(h.simpleProblem ?? "—")")
        }
    }

    /// Every 2-point variant (standard Plakoto, Fevga, Portes) states amounts in points of
    /// equity, exactly as the review: value 0.5 + E/4, so a gap of x pp of value = x·2/50
    /// points. House Plakoto keeps percentage points.
    func testEquityTextsMatchTheReviewScale() throws {
        for v in ["plakoto_standard", "fevga", "portes"] {
            let voc = try XCTUnwrap(ExplainerVocabulary.bundled(variant: v))
            for p in try packets(v).prefix(5) {
                let r = ExplanationText.render(p, vocabulary: voc, language: "en")
                let want = ExplanationText.num(abs(p.displayGapPP) * 2 / 50, 2, "en")
                XCTAssertTrue(r.sentences[0].contains("is worth \(want) points more than "),
                              "\(v): \(r.sentences[0]) (gap \(p.displayGapPP) pp)")
                XCTAssertFalse(r.body.contains("percentage"), "\(v): \(r.body)")
            }
        }
        let voc = try XCTUnwrap(ExplainerVocabulary.bundled())
        let p = try XCTUnwrap(packets().first)
        XCTAssertTrue(ExplanationText.render(p, vocabulary: voc, language: "en").sentences[0]
            .contains(" percentage points more than "))
    }

    /// Round 2 (#336): every concept has a beginner name + example in every language, and the
    /// plain "why" names the key concept by its beginner name (never the expert name).
    func testPlainConceptNames() throws {
        let voc = try XCTUnwrap(ExplainerVocabulary.bundled())
        for c in voc.concepts {
            for lang in ExplanationText.languages {
                XCTAssertFalse((c.plainNames[lang] ?? "").isEmpty, "\(c.id) \(lang): plain name")
                XCTAssertFalse((c.examples[lang] ?? "").isEmpty, "\(c.id) \(lang): example")
            }
        }
        var withIdea = 0
        for p in try packets() {
            guard let key = ExplanationSimple.keyConcept(p, voc) else { continue }
            withIdea += 1
            for lang in ExplanationText.languages {
                let why = try XCTUnwrap(ExplanationSimple.why(p, vocabulary: voc, language: lang))
                XCTAssertTrue(why.contains(key.plainName(lang)!), "\(lang): \(why)")
                XCTAssertFalse(why.contains("{"), "\(lang): placeholder in \(why)")
                XCTAssertFalse(why.contains("%") || why.contains("٪"), "\(lang): percentage in \(why)")
                if key.name(lang) != key.plainName(lang) { XCTAssertFalse(why.contains(key.name(lang)), "\(lang): expert name in \(why)") }
            }
            print("[\(p.playedText) vs \(p.bestText)] PLAIN WHY+IDEA: \(ExplanationSimple.why(p, vocabulary: voc, language: "en") ?? "—")")
        }
        print("key concept in \(withIdea) of \(try packets().count)")
        XCTAssertGreaterThanOrEqual(withIdea, 1)
    }

    func testSimpleTableComplete() {
        let keys = Set(ExplanationSimple.table["en"]!.keys)
        for lang in ExplanationText.languages { XCTAssertEqual(Set(ExplanationSimple.table[lang]!.keys), keys, lang) }
        for k in ExplanationSimple.eventProblem.values { XCTAssertNotNil(ExplanationSimple.table["en"]![k], k) }
        for k in ExplanationSimple.eventMissed.values { XCTAssertNotNil(ExplanationSimple.table["en"]![k], k) }
        for t in ["safer", "pin", "keepPin", "wall", "timing", "together", "block", "start", "trap"] {
            XCTAssertNotNil(ExplanationSimple.table["en"]!["why_" + t], t)
            XCTAssertNotNil(ExplanationSimple.table["en"]!["nudge_" + t], t)
        }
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
