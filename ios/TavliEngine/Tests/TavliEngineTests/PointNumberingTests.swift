import Foundation
import XCTest
@testable import TavliEngine

/// #347: the point numbers engraved in the board frame, and the points an explanation names.
final class PointNumberingTests: XCTestCase {

    /// The frame numbers are the explainer's own numbering (`toYou`) — what the texts say.
    func testNumbersMatchTheExplainerNumbering() {
        for (variant, fevga) in [(GameVariants.plakoto as any GameVariant, false),
                                 (GameVariants.fevga as any GameVariant, true)] {
            for color in [Color.white, .black] {
                for i in 1...24 {
                    XCTAssertEqual(MoveNotation.number(ofPoint: i, mover: color, variant: variant),
                                   ExplainPosition.toYou(i, you: color, fevga: fevga),
                                   "\(variant.id) \(color) point \(i)")
                }
            }
        }
    }

    /// Every variant numbers 1…24 exactly once per side, and a side's start is 24.
    func testEveryVariantNumbersEachPointOnce() {
        for variant in [GameVariants.plakoto, GameVariants.plakotoStandard, GameVariants.fevga,
                        GameVariants.portes] as [any GameVariant] {
            for color in [Color.white, .black] {
                let numbers = (1...24).map { MoveNotation.number(ofPoint: $0, mover: color, variant: variant) }
                XCTAssertEqual(Set(numbers), Set(1...24), "\(variant.id) \(color)")
            }
        }
        XCTAssertEqual(MoveNotation.number(ofPoint: 1, mover: .white, variant: GameVariants.plakoto), 24)
        XCTAssertEqual(MoveNotation.number(ofPoint: 24, mover: .black, variant: GameVariants.plakoto), 24)
    }

    private func packet(segments: String, rolls: String, edit: String) throws -> ExplanationPacket {
        let json = """
        {"version":1,"vocabulary":"v","playedMove":[],"bestMove":[],"die1":6,"die2":5,
         "playedText":"a","bestText":"b","staticPP":5,"segments":\(segments),"reasons":[],
         "unnamedPP":0,"rolls":\(rolls),"events":[],"edit":\(edit),"top3Sufficiency":0,
         "namedSufficiency":0,"rolloutPairs":0}
        """
        return try JSONDecoder().decode(ExplanationPacket.self, from: Data(json.utf8))
    }

    func testMentionedPointsHideTheSolutionUntilShown() throws {
        let p = try packet(
            segments: #"[{"played":true,"from":24,"to":19,"pp":4},{"played":false,"from":13,"to":8,"pp":3}]"#,
            rolls: #"[{"kind":"pinOn","point":12,"played":10,"best":2},{"kind":"pin","played":9,"best":3}]"#,
            edit: #"{"from":24,"to":18,"recovers":0.5}"#)
        XCTAssertEqual(p.mentionedPoints(solution: false), [24, 19, 12])
        XCTAssertEqual(p.mentionedPoints(solution: true), [24, 19, 13, 8, 12, 18])
    }

    func testMentionedPointsDropOffAndNothing() throws {
        let p = try packet(segments: #"[{"played":true,"from":6,"to":0,"pp":2}]"#, rolls: "[]", edit: "null")
        XCTAssertEqual(p.mentionedPoints(solution: true), [6])
        let q = try packet(segments: "[]", rolls: "[]", edit: "null")
        XCTAssertTrue(q.mentionedPoints(solution: true).isEmpty)
    }
}
