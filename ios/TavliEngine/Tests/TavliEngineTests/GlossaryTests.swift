import Foundation
import XCTest
@testable import TavliEngine

/// #348: the glossary behind the tappable terms in the explanation texts.
final class GlossaryTests: XCTestCase {

    private func ids(_ text: String, _ lang: String) -> [String] {
        Glossary.matches(in: text, terms: Glossary.ruleTerms(language: lang)).map { $0.term.id.replacingOccurrences(of: "rule.", with: "") }
    }
    private func words(_ text: String, _ lang: String) -> [String] {
        Glossary.matches(in: text, terms: Glossary.ruleTerms(language: lang)).map { String(text[$0.range]) }
    }

    func testEveryRuleHasHandWrittenTextInAllLanguages() {
        for lang in Glossary.languages {
            let terms = Glossary.ruleTerms(language: lang)
            XCTAssertEqual(terms.count, Glossary.rules.count)
            for (t, r) in zip(terms, Glossary.rules) {
                XCTAssertFalse(t.title.isEmpty, "\(lang) \(t.id)")
                XCTAssertGreaterThan(t.definition.count, 40, "\(lang) \(t.id)")
                XCTAssertFalse(t.patterns.isEmpty, "\(lang) \(t.id): no patterns")
                // a hand-written text per language, not the English fallback
                if lang != "en" {
                    XCTAssertNotEqual(t.definition, r.definitions["en"], "\(lang) \(t.id)")
                    XCTAssertNotEqual(t.title, r.titles["en"], "\(lang) \(t.id)")
                }
                // 1–2 sentences
                let sentences = t.definition.split(whereSeparator: { ".。".contains($0) }).count
                XCTAssertLessThanOrEqual(sentences, 3, "\(lang) \(t.id): \(t.definition)")
            }
            // every pattern compiles
            XCTAssertEqual(Glossary.matches(in: "x", terms: terms).count, 0)
        }
    }

    func testRuleWordsAreFoundInTheTexts() {
        XCTAssertEqual(ids("After your move the opponent pins one of your checkers with 12 of 36 rolls.", "en"), ["pin"])
        XCTAssertEqual(ids("Your checker on point 12 stands alone. Your opponent can pin it.", "en"), ["point", "blot", "pin"])
        XCTAssertEqual(ids("you are stuck behind a block of four or more points", "en"), ["prime"])
        XCTAssertEqual(ids("only your last checker on the starting point", "en"), ["start"])
        XCTAssertEqual(ids("you win a double game", "en"), ["mars"])
        XCTAssertEqual(ids("you bear off a first checker", "en"), ["bearoff"])
        // scores are not board points
        XCTAssertEqual(ids("The best move wins 4.1 percentage points more. (3.2 points)", "en"), [])
        XCTAssertEqual(words("your 12-point", "en"), ["point"])

        XCTAssertEqual(ids("Nach deinem Zug setzt der Gegner mit 12 von 36 Würfen einen deiner Steine fest.", "de"), ["pin"])
        XCTAssertEqual(ids("Dein Stein auf Feld 12 steht allein. Der Gegner kann ihn festsetzen.", "de"), ["point", "blot", "pin"])
        XCTAssertEqual(ids("hinter einer Mauer aus vier oder mehr Feldern", "de"), ["prime"])
        XCTAssertEqual(ids("Der beste Zug ist um 3,2 Punkte besser", "de"), [])

        XCTAssertEqual(ids("De tegenstander kan hem vastzetten met een paar worpen.", "nl"), ["pin"])
        XCTAssertEqual(ids("Je steen op punt 12 staat alleen.", "nl"), ["point", "blot"])
        XCTAssertEqual(ids("De beste zet wint 3,2 procentpunten meer (4,1 punten).", "nl"), [])

        XCTAssertEqual(ids("Το πούλι σου στη θέση 12 είναι μόνο του. Ο αντίπαλος μπορεί να το πλακώσει.", "el"), ["blot", "pin"])
        XCTAssertEqual(ids("πιάνεις τέσσερις πόρτες στη σειρά", "el"), ["prime"])
        XCTAssertEqual(ids("Με αυτή την κίνηση σύντομα θα πρέπει να χαλάσεις μια πόρτα σου.", "el"), ["point"])
        XCTAssertEqual(ids("σου μένει μόνο η μάνα στην αρχική θέση", "el"), ["start", "start"])

        XCTAssertEqual(ids("حریف با {rolls} می‌تواند آن را حبس کند.", "fa"), ["pin"])
        XCTAssertEqual(ids("مهره‌ات در خانهٔ ۱۲ تنهاست.", "fa"), ["point", "blot"])
        XCTAssertEqual(ids("گیر کرده‌اند پشت دیواری از چهار خانه یا بیشتر", "fa"), ["prime"])
    }

    /// The longest phrase wins and nothing overlaps: "starting point" is the start, not a point;
    /// "pinned and exposed" is a concept, not a pin.
    func testLongestMatchWinsWithoutOverlap() throws {
        XCTAssertEqual(words("on the starting point", "en"), ["starting point"])
        XCTAssertEqual(ids("on the starting point", "en"), ["start"])
        let voc = try XCTUnwrap(ExplainerVocabulary.bundled(variant: "plakoto"))
        let terms = Glossary.terms(vocabulary: voc, language: "en")
        let text = "The computer's key idea here: pinned and exposed."
        let found = Glossary.matches(in: text, terms: terms)
        XCTAssertEqual(found.map { String(text[$0.range]) }, ["pinned and exposed"])
        XCTAssertEqual(found.first?.term.kind, .concept)
        XCTAssertNotNil(found.first?.term.example)
        for (i, a) in found.enumerated() { for b in found[(i + 1)...] { XCTAssertFalse(a.range.overlaps(b.range)) } }
    }

    /// Real explanation texts: every language, both layers; the rule words are linked.
    func testLinksInRealExplanations() throws { try linksInRealExplanations("plakoto") }
    func testStdLinksInRealExplanations() throws { try linksInRealExplanations("plakoto_standard") }
    func testPortesLinksInRealExplanations() throws { try linksInRealExplanations("portes") }

    /// Portes rule words (#334): hits and the bar.
    func testPortesRuleWords() {
        XCTAssertEqual(ids("Your opponent can hit it with most of their rolls.", "en"), ["hit"])
        XCTAssertEqual(ids("you cannot enter from the bar", "en"), ["bar"])
        XCTAssertEqual(ids("Der Gegner kann ihn schlagen.", "de"), ["hit"])
        XCTAssertEqual(ids("du kannst von der Bar nicht einsteigen", "de"), ["bar", "bar"])
        XCTAssertEqual(ids("de tegenstander slaat een van je stenen", "nl"), ["hit"])
        XCTAssertEqual(ids("ο αντίπαλος χτυπά ένα πούλι σου", "el"), ["hit"])
        XCTAssertEqual(ids("حریف می‌تواند آن را بزند", "fa"), ["hit"])
    }

    func linksInRealExplanations(_ variant: String) throws {
        let explainer = try XCTUnwrap(MoveExplainer.bundled(variant: variant, settings: .init(rolloutPairs: 100)))
        let voc = explainer.vocabulary
        let ds = try JSONDecoder().decode(ExplanationHintsTests.Fx.self, from: ExplainParityTests.loadData(variant)).decisions.prefix(12)
        var linked = 0, texts = 0
        for d in ds {
            let p = try explainer.explain(before: ExplainParityTests.board(d.stacks_before, variant), mover: d.mover == "W" ? .white : .black,
                                          die1: d.roll[0], die2: d.roll[1], played: d.played, best: d.best, seed: 3)
            for lang in Glossary.languages {
                let terms = Glossary.terms(vocabulary: voc, language: lang)
                var lines = ExplanationHints.hints(p, language: lang).problems + ExplanationHints.hints(p, language: lang).nudges
                if let plain = ExplanationSimple.why(p, vocabulary: voc, language: lang) { lines.append(plain) }
                let r = ExplanationText.render(p, vocabulary: voc, language: lang)
                lines += [r.headline] + r.sentences
                for line in lines {
                    texts += 1
                    let m = Glossary.matches(in: line, terms: terms)
                    if !m.isEmpty { linked += 1 }
                    for x in m { XCTAssertFalse(String(line[x.range]).isEmpty) }
                }
            }
        }
        print("glossary links (\(variant)): \(linked) of \(texts) texts contain a term")
        XCTAssertGreaterThan(linked, texts / 3)
    }

    func testConceptTermsCarrySummaryAndExampleInAllLanguages() throws {
        for variant in ["plakoto", "plakoto_standard", "fevga", "portes"] {
            let voc = try XCTUnwrap(ExplainerVocabulary.bundled(variant: variant))
            for lang in Glossary.languages {
                let terms = Glossary.conceptTerms(voc, language: lang)
                XCTAssertEqual(terms.count, voc.concepts.count, "\(variant) \(lang)")
                for t in terms {
                    XCTAssertFalse(t.definition.isEmpty)
                    XCTAssertNotNil(t.example, "\(variant) \(lang) \(t.id)")
                }
            }
        }
        XCTAssertEqual(Glossary.conceptTermsOfAllVariants(language: "en").count, 22 + 14 + 17 + 16)
    }
}
