import Foundation
import XCTest
@testable import TavliEngine

/// Parity of the on-device explainer with the Python research code (`explain/`):
/// fixtures from `explain/export_device.py` (bear-off DB off, as on device).
final class ExplainParityTests: XCTestCase {
    struct Fx: Decodable {
        struct NetCase: Decodable { let stacks: [[String]]; let mover: String; let value: Float; let l2: [Float]; let grad_l2: [Float] }
        struct Pos: Decodable { let stacks: [[String]]; let mover: String }
        struct Prog: Decodable { let values: [Float] }
        let vocab_version: String
        let net: [NetCase]
        let program_positions: [Pos]
        let programs: [String: Prog]
    }

    /// Fixtures per variant: `explain_fixtures.json` (house Plakoto), `explain_fixtures_<variant>.json`.
    static func loadData(_ variant: String = "plakoto") throws -> Data {
        let name = variant == "plakoto" ? "explain_fixtures" : "explain_fixtures_\(variant)"
        let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "ExplainFixtures")
            ?? Bundle.module.url(forResource: name, withExtension: "json")
        return try Data(contentsOf: XCTUnwrap(url))
    }

    static func gameVariant(_ variant: String) -> any GameVariant {
        GameVariants.variant(forID: variant) ?? GameVariants.plakoto
    }

    static func board(_ stacks: [[String]], _ variant: String = "plakoto") -> GameBoard {
        let b = GameBoard(config: GameConfig(variant: gameVariant(variant)))
        for (i, s) in stacks.enumerated() { b.setPoint(i, pieces: s.map { $0 == "W" ? Color.white : .black }) }
        return b
    }

    func testNetActivationsValuesAndGradients() throws { try netParity("plakoto") }
    func testFevgaNetActivationsValuesAndGradients() throws { try netParity("fevga") }
    func testBoardProgramsMatchPython() throws { try programParity("plakoto") }
    func testFevgaBoardProgramsMatchPython() throws { try programParity("fevga") }
    func testVocabularyLoads() throws { try vocabularyLoads("plakoto") }
    func testFevgaVocabularyLoads() throws { try vocabularyLoads("fevga") }
    func testStdNetActivationsValuesAndGradients() throws { try netParity("plakoto_standard") }
    func testStdBoardProgramsMatchPython() throws { try programParity("plakoto_standard") }
    func testStdVocabularyLoads() throws { try vocabularyLoads("plakoto_standard") }
    func testPortesNetActivationsValuesAndGradients() throws { try netParity("portes") }
    func testPortesBoardProgramsMatchPython() throws { try programParity("portes") }
    func testPortesVocabularyLoads() throws { try vocabularyLoads("portes") }

    func netParity(_ variant: String) throws {
        let fx = try JSONDecoder().decode(Fx.self, from: Self.loadData(variant))
        let net = try XCTUnwrap(ExplainerNet.bundled(variant: variant))
        XCTAssertEqual(net.hiddenSizes.count, 3)
        let config = GameConfig(variant: Self.gameVariant(variant))
        let enc = config.variant.makeEncoder(config: config)
        for c in fx.net {
            let mover: Color = c.mover == "W" ? .white : .black
            let x = enc.encode(Self.board(c.stacks, variant), isWhitesTurn: !mover.isWhite)
            let h = try net.activations(x, n: 1, upTo: 2)
            for (a, b) in zip(h, c.l2) { XCTAssertEqual(a, b, accuracy: 2e-3 * max(1, abs(b))) }
            let v = try net.values(x, n: 1)[0]
            XCTAssertEqual(v, c.value, accuracy: 1e-4)
            let (gv, g) = try net.gradientAtL2(h, n: 1)
            XCTAssertEqual(gv[0], c.value, accuracy: 1e-4)
            for (a, b) in zip(g, c.grad_l2) { XCTAssertEqual(a, b, accuracy: 1e-5) }
        }
    }

    func programParity(_ variant: String) throws {
        let data = try Self.loadData(variant)
        let fx = try JSONDecoder().decode(Fx.self, from: data)
        let raw = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let progs = try XCTUnwrap(raw["programs"] as? [String: [String: Any]])
        let positions = fx.program_positions.map { p -> ExplainPosition in
            ExplainPosition(board: Self.board(p.stacks, variant), you: p.mover == "W" ? .white : .black,
                            fevga: variant == "fevga")
        }
        var mismatches: [String] = []
        for (name, entry) in progs.sorted(by: { $0.key < $1.key }) {
            let program = try BoardProgram(json: try XCTUnwrap(entry["program"]))
            let expected = try XCTUnwrap(fx.programs[name]).values
            for (k, pos) in positions.enumerated() {
                let v = try program.scalar(on: pos)
                if abs(v - expected[k]) > 1e-3 * max(1, abs(expected[k])) {
                    mismatches.append("\(name)[\(k)]: swift \(v) python \(expected[k])")
                }
            }
        }
        XCTAssertTrue(mismatches.isEmpty, mismatches.prefix(10).joined(separator: "\n"))
    }

    func vocabularyLoads(_ variant: String) throws {
        let fx = try JSONDecoder().decode(Fx.self, from: Self.loadData(variant))
        let voc = try XCTUnwrap(ExplainerVocabulary.bundled(variant: variant))
        XCTAssertEqual(voc.version, fx.vocab_version)
        XCTAssertEqual(voc.variant, variant)
        XCTAssertGreaterThanOrEqual(voc.concepts.count, 8)
        for c in voc.concepts {
            for lang in ["en", "de", "nl", "el", "fa"] { XCTAssertFalse(c.name(lang).isEmpty) }
        }
    }
}
