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

    static func loadData() throws -> Data {
        let url = Bundle.module.url(forResource: "explain_fixtures", withExtension: "json", subdirectory: "ExplainFixtures")
            ?? Bundle.module.url(forResource: "explain_fixtures", withExtension: "json")
        return try Data(contentsOf: XCTUnwrap(url))
    }

    static func board(_ stacks: [[String]]) -> GameBoard {
        let b = GameBoard(config: GameConfig(variant: GameVariants.plakoto))
        for (i, s) in stacks.enumerated() { b.setPoint(i, pieces: s.map { $0 == "W" ? Color.white : .black }) }
        return b
    }

    func testNetActivationsValuesAndGradients() throws {
        let fx = try JSONDecoder().decode(Fx.self, from: Self.loadData())
        let net = try XCTUnwrap(ExplainerNet.bundled())
        XCTAssertEqual(net.hiddenSizes, [256, 128, 64])
        let config = GameConfig(variant: GameVariants.plakoto)
        let enc = config.variant.makeEncoder(config: config)
        for c in fx.net {
            let mover: Color = c.mover == "W" ? .white : .black
            let x = enc.encode(Self.board(c.stacks), isWhitesTurn: !mover.isWhite)
            let h = try net.activations(x, n: 1, upTo: 2)
            for (a, b) in zip(h, c.l2) { XCTAssertEqual(a, b, accuracy: 2e-3 * max(1, abs(b))) }
            let v = try net.values(x, n: 1)[0]
            XCTAssertEqual(v, c.value, accuracy: 1e-4)
            let (gv, g) = try net.gradientAtL2(h, n: 1)
            XCTAssertEqual(gv[0], c.value, accuracy: 1e-4)
            for (a, b) in zip(g, c.grad_l2) { XCTAssertEqual(a, b, accuracy: 1e-5) }
        }
    }

    func testBoardProgramsMatchPython() throws {
        let data = try Self.loadData()
        let fx = try JSONDecoder().decode(Fx.self, from: data)
        let raw = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let progs = try XCTUnwrap(raw["programs"] as? [String: [String: Any]])
        let positions = fx.program_positions.map { p -> ExplainPosition in
            ExplainPosition(board: Self.board(p.stacks), you: p.mover == "W" ? .white : .black)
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

    func testVocabularyLoads() throws {
        let fx = try JSONDecoder().decode(Fx.self, from: Self.loadData())
        let voc = try XCTUnwrap(ExplainerVocabulary.bundled())
        XCTAssertEqual(voc.version, fx.vocab_version)
        XCTAssertGreaterThanOrEqual(voc.concepts.count, 8)
        for c in voc.concepts {
            for lang in ["en", "de", "nl", "el", "fa"] { XCTAssertFalse(c.name(lang).isEmpty) }
        }
    }
}
