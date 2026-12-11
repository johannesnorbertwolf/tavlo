import Foundation
import XCTest
@testable import TavliEngine

/// Decision-level parity with `explain/attribution.py` + `explain/play.py`
/// (fixtures: `explain/export_device.py`).
final class ExplainDecisionParityTests: XCTestCase {
    struct Group: Decodable { let played: Int; let best: Int }
    struct EditFx: Decodable { let from: Int; let to: Int; let recovers: Float }
    struct SegFx: Decodable { let who: String; let path: String; let pp: Float }
    struct RolloutFx: Decodable { let dice: [[Int]]; let events: [Int] }
    struct Dec: Decodable {
        let id: String
        let stacks_before: [[String]]
        let mover: String
        let roll: [Int]
        let played: [[Int]]
        let best: [[Int]]
        let vA: Float
        let vB: Float
        let attr: [Float]
        let k70: Int?
        let recovered: [String: Float]
        let roll_groups: [String: Group]
        let pins_by_point: [String: Group]
        let roll_values: [[Float]]
        let edit_best: EditFx?
        let segments: [SegFx]
        let concepts: [String: [Float]]
        let rollouts: [RolloutFx]
    }
    struct Fx: Decodable { let decisions: [Dec] }

    func after(_ stacks: [[String]], _ move: [[Int]], _ c: Color, _ variant: String) -> GameBoard {
        let b = ExplainParityTests.board(stacks, variant)
        for h in move { ExplainPlay.applyHalf(b, HalfMove(from: b.points[h[0]], to: b.points[h[1]], color: c)) }
        return b
    }

    func testDecisions() throws { try decisions("plakoto") }
    func testFevgaDecisions() throws { try decisions("fevga") }
    func testStdDecisions() throws { try decisions("plakoto_standard") }
    func testPortesDecisions() throws { try decisions("portes") }

    func decisions(_ variant: String) throws {
        let fevga = variant == "fevga"
        let config = GameConfig(variant: ExplainParityTests.gameVariant(variant))
        let fx = try JSONDecoder().decode(Fx.self, from: ExplainParityTests.loadData(variant))
        let net = try XCTUnwrap(ExplainerNet.bundled(variant: variant))
        let voc = try XCTUnwrap(ExplainerVocabulary.bundled(variant: variant))
        let enc = config.variant.makeEncoder(config: config)
        XCTAssertFalse(fx.decisions.isEmpty)
        var eventMismatch = 0, eventTotal = 0
        for d in fx.decisions {
            let you: Color = d.mover == "W" ? .white : .black
            let bA = after(d.stacks_before, d.played, you, variant), bB = after(d.stacks_before, d.best, you, variant)
            let r = try ExplainAttribution.l2(net, xA: enc.encode(bA, isWhitesTurn: !you.isWhite),
                                              xB: enc.encode(bB, isWhitesTurn: !you.isWhite))
            XCTAssertEqual(r.vA, d.vA, accuracy: 1e-4, d.id)
            XCTAssertEqual(r.vB, d.vB, accuracy: 1e-4, d.id)
            for (a, b) in zip(r.attr, d.attr) { XCTAssertEqual(a, b, accuracy: 2e-5, d.id) }
            XCTAssertEqual(r.k70, d.k70, d.id)
            // a ratio over the gap: relative tolerance (a near-zero static gap amplifies float32 noise)
            XCTAssertEqual(r.recovered[2], d.recovered["3"]!, accuracy: 1e-3 * max(1, abs(d.recovered["3"]!)), d.id)
            // opponent-roll channel
            let rb = try ExplainAttribution.rollBreakdown(net, enc, played: bA, best: bB, you: you)
            for (k, g) in d.roll_groups {
                XCTAssertEqual(rb.groups[k], ExplainAttribution.RollGroup(played: g.played, best: g.best), "\(d.id) \(k)")
            }
            for (p, g) in d.pins_by_point {
                XCTAssertEqual(rb.pinsByPoint[Int(p)!], ExplainAttribution.RollGroup(played: g.played, best: g.best), "\(d.id) pin \(p)")
            }
            for (row, v) in zip(rb.rows, d.roll_values) {
                XCTAssertEqual(row.vA, v[0], accuracy: 1e-4, d.id)
                XCTAssertEqual(row.vB, v[1], accuracy: 1e-4, d.id)
            }
            // edits
            let ed = try ExplainAttribution.edits(net, enc, bA, you: you, vA: r.vA, vB: r.vB)
            if let e = d.edit_best {
                XCTAssertEqual(ed.best?.from, e.from, d.id)
                XCTAssertEqual(ed.best?.to, e.to, d.id)
                XCTAssertEqual(ed.best?.recovers ?? 0, e.recovers, accuracy: 1e-3 * max(1, abs(e.recovers)), d.id)
            } else {
                XCTAssertNil(ed.best, d.id)
            }
            // segments (sorted by pp to compare as multisets)
            let before = ExplainParityTests.board(d.stacks_before, variant)
            let segs = try ExplainAttribution.segments(net, enc, before: before, you: you, played: d.played, best: d.best)
            XCTAssertEqual(segs.count, d.segments.count, d.id)
            for (a, b) in zip(segs.map(\.pp).sorted(), d.segments.map(\.pp).sorted()) {
                XCTAssertEqual(a, b, accuracy: 0.02, d.id)
            }
            // concept programs on A′ / B′
            let pA = ExplainPosition(board: bA, you: you, fevga: fevga), pB = ExplainPosition(board: bB, you: you, fevga: fevga)
            for c in voc.concepts {
                let exp = try XCTUnwrap(d.concepts[c.id])
                XCTAssertEqual(try c.program.scalar(on: pA), exp[0], accuracy: 1e-3, "\(d.id) \(c.id)")
                XCTAssertEqual(try c.program.scalar(on: pB), exp[1], accuracy: 1e-3, "\(d.id) \(c.id)")
            }
            // rollouts under fixed dice: the event vectors
            for ro in d.rollouts {
                let traj = try ExplainPlay.rollout(net, enc, from: bA, you: you, dice: ro.dice.map { ($0[0], $0[1]) })
                let ev = ExplainPlay.eventVector(traj, you: you, s0: ExplainPlay.startSnaps(bA, you: you), grammar: ExplainPlay.grammar(bA))
                XCTAssertEqual(ev.count, ro.events.count)
                eventTotal += 1
                if ev.map({ $0 ? 1 : 0 }) != ro.events { eventMismatch += 1 }
            }
        }
        XCTAssertEqual(ExplainPlay.eventNames(ExplainPlay.grammar(ExplainParityTests.board([], variant))).count,
                       ["fevga": 124, "plakoto_standard": 160, "portes": 148][variant] ?? 140)
        // float32 ties between near-equal moves may rarely pick another move; allow ≤ 1 in 36
        XCTAssertLessThanOrEqual(eventMismatch, 1, "rollout event mismatches \(eventMismatch)/\(eventTotal)")
    }
}
