//
//  PiecePickerTests.swift
//  TorrentKitTests
//
//  Picker logic: rarest-first preference, no in-flight/owned duplicates, pipeline
//  depth respected, and endgame producing cancels when few blocks remain.
//

import Testing
@testable import TorrentKit

@Suite("PiecePicker")
struct PiecePickerTests {
    /// A torrent with `pieceCount` pieces of `pieceLength` bytes (one block each
    /// when pieceLength == block length).
    static func makePicker(pieceCount: Int, pieceLength: Int = 16 * 1024, endgameThreshold: Int = 2) -> PiecePicker {
        PiecePicker(
            pieceCount: pieceCount,
            pieceLength: pieceLength,
            totalLength: Int64(pieceCount) * Int64(pieceLength),
            have: Bitfield(count: pieceCount),
            endgamePieceThreshold: endgameThreshold
        )
    }

    static func fullBitfield(_ count: Int) -> Bitfield {
        var field = Bitfield(count: count)
        for i in 0..<count { field[i] = true }
        return field
    }

    @Test("rarest-first prefers the least-available piece")
    func rarestFirst() async {
        let picker = Self.makePicker(pieceCount: 4)
        let peerA = PeerToken(1)
        let peerB = PeerToken(2)
        // Piece 0 available from both; piece 3 only from A → 3 is rarest.
        var aHas = Bitfield(count: 4)
        aHas[0] = true; aHas[3] = true
        var bHas = Bitfield(count: 4)
        bHas[0] = true
        await picker.peerHas(aHas, peer: peerA)
        await picker.peerHas(bHas, peer: peerB)

        // Ask A for a single block; it should choose the rarest piece (3).
        let requests = await picker.nextRequests(for: peerA, peerHave: aHas, pipelineDepth: 1)
        #expect(requests.count == 1)
        #expect(requests.first?.piece == 3)
    }

    @Test("never returns owned pieces")
    func skipsOwned() async {
        let picker = Self.makePicker(pieceCount: 3)
        let peer = PeerToken(1)
        let have = Self.fullBitfield(3)
        await picker.peerHas(have, peer: peer)
        await picker.markPieceComplete(0)
        await picker.markPieceComplete(1)
        let requests = await picker.nextRequests(for: peer, peerHave: have, pipelineDepth: 10)
        // Only piece 2 remains.
        #expect(requests.allSatisfy { $0.piece == 2 })
        #expect(!requests.isEmpty)
    }

    @Test("respects pipeline depth and avoids duplicate in-flight blocks")
    func pipelineAndDuplicates() async {
        // 1 piece, 4 blocks (pieceLength = 4 * 16KiB).
        let picker = Self.makePicker(pieceCount: 1, pieceLength: 4 * 16 * 1024)
        let peer = PeerToken(1)
        let have = Self.fullBitfield(1)
        await picker.peerHas(have, peer: peer)

        let first = await picker.nextRequests(for: peer, peerHave: have, pipelineDepth: 2)
        #expect(first.count == 2)
        // A second call (still depth 2) returns nothing new — pipeline is full.
        let second = await picker.nextRequests(for: peer, peerHave: have, pipelineDepth: 2)
        #expect(second.isEmpty)
        // After receiving one, one more slot frees up.
        await picker.markReceived(first[0])
        let third = await picker.nextRequests(for: peer, peerHave: have, pipelineDepth: 2)
        #expect(third.count == 1)
        // No block is requested twice.
        let allOffsets = (first + third).map(\.offset)
        #expect(Set(allOffsets).count == allOffsets.count)
    }

    @Test("a second peer does not duplicate an in-flight block outside endgame")
    func noCrossPeerDuplicateOutsideEndgame() async {
        // 4 pieces so we are NOT in endgame (threshold 2).
        let picker = Self.makePicker(pieceCount: 4, endgameThreshold: 2)
        let peerA = PeerToken(1)
        let peerB = PeerToken(2)
        let have = Self.fullBitfield(4)
        await picker.peerHas(have, peer: peerA)
        await picker.peerHas(have, peer: peerB)

        let aReqs = await picker.nextRequests(for: peerA, peerHave: have, pipelineDepth: 4)
        let bReqs = await picker.nextRequests(for: peerB, peerHave: have, pipelineDepth: 4)
        // Disjoint pieces (no shared block) since not in endgame.
        let aBlocks = Set(aReqs.map { "\($0.piece):\($0.offset)" })
        let bBlocks = Set(bReqs.map { "\($0.piece):\($0.offset)" })
        #expect(aBlocks.isDisjoint(with: bBlocks))
    }

    @Test("endgame allows duplicate requests and produces cancels")
    func endgameCancels() async {
        // 2 pieces, threshold 2 → endgame from the start.
        let picker = Self.makePicker(pieceCount: 2, endgameThreshold: 2)
        #expect(await picker.isEndgame)
        let peerA = PeerToken(1)
        let peerB = PeerToken(2)
        let have = Self.fullBitfield(2)
        await picker.peerHas(have, peer: peerA)
        await picker.peerHas(have, peer: peerB)

        let aReqs = await picker.nextRequests(for: peerA, peerHave: have, pipelineDepth: 2)
        let bReqs = await picker.nextRequests(for: peerB, peerHave: have, pipelineDepth: 2)
        #expect(!aReqs.isEmpty && !bReqs.isEmpty)
        // In endgame both peers may hold the same block.
        let shared = Set(aReqs.map(\.piece)).intersection(Set(bReqs.map(\.piece)))
        #expect(!shared.isEmpty)

        // When A delivers a block both hold, B gets a cancel for it. Cancels are
        // computed before `markReceived` clears the in-flight holders (the order
        // `ManagedTorrent.peerDelivered` uses).
        let block = aReqs.first { req in bReqs.contains { $0.piece == req.piece && $0.offset == req.offset } }!
        let cancels = await picker.cancellations(forReceived: block, receivingPeer: peerA)
        await picker.markReceived(block)
        #expect(cancels.contains { $0.0 == peerB && $0.1.piece == block.piece && $0.1.offset == block.offset })
    }

    // MARK: - M-1 (round 1): unsolicited blocks must not be accepted

    @Test("an unrequested block is not expected and never flips received state")
    func unsolicitedBlockRejected() async {
        let picker = Self.makePicker(pieceCount: 3)
        let peer = PeerToken(1)
        let have = Self.fullBitfield(3)
        await picker.peerHas(have, peer: peer)

        // Nothing has been requested yet: a block for any piece is unsolicited.
        let unsolicited = BlockRequest(piece: 2, offset: 0, length: 16 * 1024)
        #expect(await picker.isExpected(unsolicited, from: peer) == false)
        // It must not become "received" — the piece stays incomplete/needed.
        #expect(await picker.isPieceFullyReceived(2) == false)

        // Now actually request a block, then prove the requested one *is* expected
        // (from the requesting peer) while a different, unrequested block is not.
        let reqs = await picker.nextRequests(for: peer, peerHave: have, pipelineDepth: 1)
        let requested = reqs[0]
        #expect(await picker.isExpected(requested, from: peer))
        // Outside endgame, a delivery from a peer we did NOT request from is rejected.
        let otherPeer = PeerToken(2)
        #expect(await picker.isExpected(requested, from: otherPeer) == false)
    }

    @Test("a block for an already-owned piece is not expected")
    func ownedPieceBlockRejected() async {
        let picker = Self.makePicker(pieceCount: 2)
        let peer = PeerToken(1)
        let have = Self.fullBitfield(2)
        await picker.peerHas(have, peer: peer)
        await picker.markPieceComplete(0)
        // Even a syntactically valid block for a completed piece is unsolicited.
        #expect(await picker.isExpected(BlockRequest(piece: 0, offset: 0, length: 16 * 1024), from: peer) == false)
    }

    // MARK: - N-7 (round 2): claimDelivery consumes a block atomically (no re-claim)

    @Test("claimDelivery accepts a block once and rejects a same-block re-delivery")
    func claimDeliveryIsSingleShot() async {
        // 2 pieces, threshold 2 → endgame from the start, so a block is broadcast to
        // both peers and both can pass `isExpected` — the window N-7 describes.
        let picker = Self.makePicker(pieceCount: 2, endgameThreshold: 2)
        #expect(await picker.isEndgame)
        let peerA = PeerToken(1)
        let peerB = PeerToken(2)
        let have = Self.fullBitfield(2)
        await picker.peerHas(have, peer: peerA)
        await picker.peerHas(have, peer: peerB)
        let aReqs = await picker.nextRequests(for: peerA, peerHave: have, pipelineDepth: 2)
        let bReqs = await picker.nextRequests(for: peerB, peerHave: have, pipelineDepth: 2)
        // A block both peers hold in-flight.
        let block = aReqs.first { req in bReqs.contains { $0.piece == req.piece && $0.offset == req.offset } }!

        // Both deliveries individually pass isExpected (endgame, both are holders).
        #expect(await picker.isExpected(block, from: peerA))
        #expect(await picker.isExpected(block, from: peerB))

        // First claim succeeds and yields a cancel for the other holder (peer B).
        let firstClaim = await picker.claimDelivery(block, from: peerA)
        #expect(firstClaim != nil)
        #expect(firstClaim?.cancellations.contains { $0.0 == peerB } == true)
        // The second, same-block delivery is now refused — in-flight was consumed.
        #expect(await picker.claimDelivery(block, from: peerB) == nil)
        #expect(await picker.isExpected(block, from: peerB) == false)

        // After the (single) write, the receipt flag flips exactly once.
        #expect(await picker.markWritten(block) == true)
        #expect(await picker.markWritten(block) == false)
    }

    // MARK: - B/N-6 (round 2): an oversized / misaligned block is not expected

    @Test("an oversized or misaligned block is rejected by isExpected")
    func oversizedBlockRejected() async {
        // 1 piece, 4 blocks of 16 KiB.
        let picker = Self.makePicker(pieceCount: 1, pieceLength: 4 * 16 * 1024)
        let peer = PeerToken(1)
        let have = Self.fullBitfield(1)
        await picker.peerHas(have, peer: peer)
        let reqs = await picker.nextRequests(for: peer, peerHave: have, pipelineDepth: 4)
        let requested = reqs[0]
        // The exact requested geometry is expected.
        #expect(await picker.isExpected(requested, from: peer))
        // Same (piece, offset) but an oversized length (would spill into adjacent
        // blocks / the next piece on disk) is NOT expected — this is the B/N-6 gate.
        let oversized = BlockRequest(piece: requested.piece, offset: requested.offset, length: 32 * 1024)
        #expect(await picker.isExpected(oversized, from: peer) == false)
        // A length far past the piece is likewise rejected.
        let huge = BlockRequest(piece: requested.piece, offset: requested.offset, length: 1 << 20)
        #expect(await picker.isExpected(huge, from: peer) == false)
        // A non-block-aligned offset (off by one) is rejected too.
        let misaligned = BlockRequest(piece: requested.piece, offset: requested.offset + 1, length: 16 * 1024)
        #expect(await picker.isExpected(misaligned, from: peer) == false)
    }

    @Test("a failed piece re-arms its blocks for re-request")
    func failedPieceReArms() async {
        let picker = Self.makePicker(pieceCount: 1, pieceLength: 2 * 16 * 1024)
        let peer = PeerToken(1)
        let have = Self.fullBitfield(1)
        await picker.peerHas(have, peer: peer)
        let reqs = await picker.nextRequests(for: peer, peerHave: have, pipelineDepth: 2)
        for req in reqs { await picker.markReceived(req) }
        #expect(await picker.isPieceFullyReceived(0))
        // Hash failed: re-arm and re-request.
        await picker.markPieceFailed(0)
        #expect(!(await picker.isPieceFullyReceived(0)))
        let again = await picker.nextRequests(for: peer, peerHave: have, pipelineDepth: 2)
        #expect(again.count == 2)
    }
}
