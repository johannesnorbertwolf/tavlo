import Foundation

// Real-time online play (#280): the turn holder's **hand** — the checker it has picked up
// and, while dragging, where its finger is — shown live on the waiting player's board.
// Ephemeral: relayed by the server over the match socket, never stored in the payload.

/// A spot on the board in **canonical unit coordinates**: (0, 0) top-left … (1, 1)
/// bottom-right of the board square as White sees it (an unflipped board). The board view
/// converts to and from its own (possibly flipped) screen space (`BoardGeometry`).
public struct HandPoint: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = min(1, max(0, x))
        self.y = min(1, max(0, y))
    }
}

/// What this device's board reports while it is the local player's turn (#280).
public struct LocalHand: Equatable, Sendable {
    /// Display slot (`BoardLayout`, 0…27) of the picked checker; `nil` = empty hand.
    public var slot: Int?
    /// The finger while dragging; `nil` = picked by a tap (or nothing picked).
    public var location: HandPoint?
    /// Let go on a legal target: the half-move follows in the live-turn write.
    public var dropped: Bool

    public init(slot: Int?, location: HandPoint? = nil, dropped: Bool = false) {
        self.slot = slot
        self.location = slot == nil ? nil : location
        self.dropped = slot != nil && dropped
    }

    public static let empty = LocalHand(slot: nil)
}

/// The opponent's hand as this device shows it (`GameSession.remoteHand`).
public struct RemoteHand: Equatable, Sendable {
    /// Display slot of the checker in the opponent's hand.
    public var slot: Int
    /// Where it is being dragged; `nil` = only picked (the source is ringed).
    public var location: HandPoint?
    /// Let go on a target: the checker waits there until its half-move arrives.
    public var dropped: Bool
    /// The ply the opponent's turn will become (`record.plies.count` while it is shown).
    public var plyIndex: Int
}

/// The wire form (`server/src/api.ts` `LiveHand`), one per hand change.
public struct LiveHand: Codable, Equatable, Sendable {
    public var gameIndex: Int
    public var plyIndex: Int
    public var seq: Int
    public var slot: Int?
    public var x: Double?
    public var y: Double?
    public var dropped: Bool?

    public init(gameIndex: Int, plyIndex: Int, seq: Int, hand: LocalHand) {
        self.gameIndex = gameIndex
        self.plyIndex = plyIndex
        self.seq = seq
        slot = hand.slot
        x = hand.location?.x
        y = hand.location?.y
        dropped = hand.dropped ? true : nil
    }

    private enum CodingKeys: String, CodingKey { case gameIndex, plyIndex, seq, slot, x, y, dropped }

    /// `slot` is always written, as `null` for an empty hand: the server's schema requires the
    /// key (`nullable`, not `optional`), so a missing one would drop every "put it back".
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(gameIndex, forKey: .gameIndex)
        try c.encode(plyIndex, forKey: .plyIndex)
        try c.encode(seq, forKey: .seq)
        try c.encode(slot, forKey: .slot)
        try c.encodeIfPresent(x, forKey: .x)
        try c.encodeIfPresent(y, forKey: .y)
        try c.encodeIfPresent(dropped, forKey: .dropped)
    }

    /// The hand this message describes.
    public var local: LocalHand {
        let location: HandPoint? = {
            guard let x, let y, x.isFinite, y.isFinite else { return nil }
            return HandPoint(x: x, y: y)
        }()
        return LocalHand(slot: slot, location: location, dropped: dropped ?? false)
    }
}
