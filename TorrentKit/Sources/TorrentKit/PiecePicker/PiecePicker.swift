//
//  PiecePicker.swift
//  TorrentKit — PiecePicker
//
//  The selection brain: rarest-first piece choice, per-piece block tracking,
//  pipeline-depth limiting, duplicate-request avoidance, and endgame (broadcast
//  remaining blocks, cancel on first arrival). Holds no sockets and does no I/O.
//

/// Decides which blocks to request from which peers.
actor PiecePicker {
    private let pieceCount: Int
    private let pieceLength: Int
    private let totalLength: Int64
    private let blockLength: Int

    /// Per-piece availability counts across known peers (rarest-first input).
    private var availability: [Int]
    /// Pieces we already have (won't request).
    private var have: Bitfield
    /// Per-piece block state.
    private var pieceBlocks: [PieceProgress]
    /// Which peer currently holds each (piece, blockIndex) in-flight request.
    private var inFlight: [BlockKey: Set<PeerToken>] = [:]
    /// Per-peer count of outstanding in-flight requests.
    private var outstandingPerPeer: [PeerToken: Int] = [:]
    /// Threshold of remaining unowned pieces below which endgame engages.
    private let endgamePieceThreshold: Int

    private struct BlockKey: Hashable {
        let piece: Int
        let blockIndex: Int
    }

    private struct PieceProgress {
        /// Block has been received & written (not yet a verified piece).
        var received: [Bool]
        var blockCount: Int { received.count }
        var isFullyReceived: Bool { received.allSatisfy { $0 } }
    }

    /// Creates a picker for `pieceCount` pieces with the given geometry.
    init(
        pieceCount: Int,
        pieceLength: Int,
        totalLength: Int64,
        have: Bitfield,
        blockLength: Int = BlockRequest.standardBlockLength,
        endgamePieceThreshold: Int = 2
    ) {
        self.pieceCount = pieceCount
        self.pieceLength = pieceLength
        self.totalLength = totalLength
        self.blockLength = blockLength
        self.availability = Array(repeating: 0, count: pieceCount)
        self.have = have
        self.endgamePieceThreshold = endgamePieceThreshold
        self.pieceBlocks = (0..<pieceCount).map { index in
            let size = Self.pieceSize(index: index, pieceLength: pieceLength, totalLength: totalLength)
            let blocks = max(1, (size + blockLength - 1) / blockLength)
            return PieceProgress(received: Array(repeating: false, count: blocks))
        }
    }

    // MARK: - Availability

    /// Records that a peer advertised a whole bitfield (increments availability).
    func peerHas(_ bitfield: Bitfield, peer: PeerToken) {
        let upper = min(bitfield.count, pieceCount)
        for piece in 0..<upper where bitfield[piece] {
            availability[piece] += 1
        }
    }

    /// Records that a peer advertised a single new piece (a `have` message).
    func peerHas(piece: Int, peer: PeerToken) {
        guard piece >= 0, piece < pieceCount else { return }
        availability[piece] += 1
    }

    /// Removes a disconnected peer's availability and frees its in-flight slots.
    func removePeer(_ peer: PeerToken, peerHave: Bitfield) {
        let upper = min(peerHave.count, pieceCount)
        for piece in 0..<upper where peerHave[piece] {
            if availability[piece] > 0 { availability[piece] -= 1 }
        }
        // Release any in-flight blocks this peer held.
        for (key, var holders) in inFlight where holders.contains(peer) {
            holders.remove(peer)
            if holders.isEmpty { inFlight[key] = nil } else { inFlight[key] = holders }
        }
        outstandingPerPeer[peer] = nil
    }

    // MARK: - Selection

    /// Returns up to `pipelineDepth` block requests for `peer`, rarest-first,
    /// skipping owned and (outside endgame) in-flight blocks. Marks them in-flight.
    func nextRequests(for peer: PeerToken, peerHave: Bitfield, pipelineDepth: Int) -> [BlockRequest] {
        let outstanding = outstandingPerPeer[peer, default: 0]
        let budget = pipelineDepth - outstanding
        guard budget > 0 else { return [] }

        let endgame = isEndgame
        var picks: [BlockRequest] = []

        // Candidate pieces: not owned, peer has them, not fully received.
        var candidates: [(piece: Int, avail: Int)] = []
        let upper = min(peerHave.count, pieceCount)
        for piece in 0..<upper {
            guard peerHave[piece], !have[piece], !pieceBlocks[piece].isFullyReceived else { continue }
            candidates.append((piece, availability[piece]))
        }
        // Rarest-first: ascending availability, random tie-break to spread load.
        candidates.sort { lhs, rhs in
            if lhs.avail != rhs.avail { return lhs.avail < rhs.avail }
            return lhs.piece < rhs.piece
        }

        for candidate in candidates {
            if picks.count >= budget { break }
            let piece = candidate.piece
            let progress = pieceBlocks[piece]
            for blockIndex in 0..<progress.blockCount {
                if picks.count >= budget { break }
                if progress.received[blockIndex] { continue }
                let key = BlockKey(piece: piece, blockIndex: blockIndex)
                let holders = inFlight[key] ?? []
                if holders.contains(peer) { continue }
                // Outside endgame, skip blocks already requested from someone.
                if !endgame, !holders.isEmpty { continue }
                let req = blockRequest(piece: piece, blockIndex: blockIndex)
                picks.append(req)
                var updated = holders
                updated.insert(peer)
                inFlight[key] = updated
            }
        }
        outstandingPerPeer[peer, default: 0] += picks.count
        return picks
    }

    /// Whether the picker is in endgame (few unfinished pieces remain).
    var isEndgame: Bool {
        let remaining = (0..<pieceCount).reduce(0) { acc, piece in
            (!have[piece] && !pieceBlocks[piece].isFullyReceived) ? acc + 1 : acc
        }
        return remaining > 0 && remaining <= endgamePieceThreshold
    }

    // MARK: - Receipt

    /// Whether `block` is a legitimate, currently-outstanding request — i.e. it
    /// maps to a real (piece, blockIndex) we still need and that is in-flight from
    /// at least one peer. `receivingPeer` is honored outside endgame (the block
    /// must have been requested from *that* peer); during endgame the same block is
    /// broadcast to several peers, so a delivery from any holder is accepted.
    ///
    /// Used to reject unsolicited `.piece` blocks before they are written to disk
    /// or allowed to flip picker `received` state.
    func isExpected(_ block: BlockRequest, from receivingPeer: PeerToken) -> Bool {
        guard block.piece >= 0, block.piece < pieceCount,
              block.offset >= 0, block.offset % blockLength == 0 else {
            return false
        }
        let blockIndex = block.offset / blockLength
        guard blockIndex >= 0, blockIndex < pieceBlocks[block.piece].blockCount else {
            return false
        }
        // The delivered block must have the *exact* geometry we would have requested
        // for this `(piece, blockIndex)` — same offset and same length. This rejects
        // an oversized `.piece` whose length spills past the piece into an adjacent
        // (possibly already-verified) piece on disk: such a write would silently
        // corrupt the neighbour, since the per-piece SHA-1 gate only guards the
        // active piece. (Block-aligned offset is enforced above.)
        let expected = blockRequest(piece: block.piece, blockIndex: blockIndex)
        guard block.offset == expected.offset, block.length == expected.length else {
            return false
        }
        // Already have the whole piece: nothing is outstanding for it.
        if have[block.piece] { return false }
        let key = BlockKey(piece: block.piece, blockIndex: blockIndex)
        guard let holders = inFlight[key], !holders.isEmpty else { return false }
        return isEndgame || holders.contains(receivingPeer)
    }

    /// The result of atomically claiming a delivered block for writing.
    struct Claim {
        /// Endgame `(peer, request)` pairs to cancel now that the block has arrived
        /// (captured before the in-flight holders were cleared). Empty outside endgame.
        let cancellations: [(PeerToken, BlockRequest)]
    }

    /// Atomically validates a delivered block (same checks as ``isExpected``),
    /// captures any endgame cancellations, and *consumes* the block's in-flight
    /// holders — all in one actor hop with no suspension in between. This closes the
    /// reentrancy window where two same-block deliveries (e.g. from different holders
    /// during endgame) could both pass ``isExpected`` before either cleared the
    /// in-flight key, producing a redundant write. A second delivery now finds the
    /// in-flight key already empty and is rejected (returns `nil`). The receipt flag
    /// is *not* set here; call ``markWritten(_:)`` after the disk write succeeds so a
    /// failed write leaves the block re-requestable.
    func claimDelivery(_ block: BlockRequest, from receivingPeer: PeerToken) -> Claim? {
        guard isExpected(block, from: receivingPeer) else { return nil }
        let blockIndex = block.offset / blockLength
        let key = BlockKey(piece: block.piece, blockIndex: blockIndex)
        let cancels: [(PeerToken, BlockRequest)]
        if isEndgame, let holders = inFlight[key] {
            let req = blockRequest(piece: block.piece, blockIndex: blockIndex)
            cancels = holders.filter { $0 != receivingPeer }.map { ($0, req) }
        } else {
            cancels = []
        }
        // Consume the in-flight holders synchronously so a concurrent same-block
        // delivery fails `isExpected` (holders now empty) before its own write.
        if let holders = inFlight[key] {
            for holder in holders {
                if let count = outstandingPerPeer[holder], count > 0 {
                    outstandingPerPeer[holder] = count - 1
                }
            }
            inFlight[key] = nil
        }
        return Claim(cancellations: cancels)
    }

    /// Flips a claimed block's receipt flag after its disk write has succeeded.
    /// Returns whether the block was newly received (was not already set). Assumes
    /// the in-flight holders were already consumed by ``claimDelivery(_:from:)``.
    @discardableResult
    func markWritten(_ block: BlockRequest) -> Bool {
        let blockIndex = block.offset / blockLength
        guard block.piece >= 0, block.piece < pieceCount,
              blockIndex >= 0, blockIndex < pieceBlocks[block.piece].blockCount else {
            return false
        }
        let already = pieceBlocks[block.piece].received[blockIndex]
        pieceBlocks[block.piece].received[blockIndex] = true
        return !already
    }

    /// Marks a block received; clears its in-flight holders and decrements their
    /// outstanding counts. Returns whether the block was newly received.
    @discardableResult
    func markReceived(_ block: BlockRequest) -> Bool {
        let blockIndex = block.offset / blockLength
        guard block.piece >= 0, block.piece < pieceCount,
              blockIndex >= 0, blockIndex < pieceBlocks[block.piece].blockCount else {
            return false
        }
        let key = BlockKey(piece: block.piece, blockIndex: blockIndex)
        if let holders = inFlight[key] {
            for holder in holders {
                if let count = outstandingPerPeer[holder], count > 0 {
                    outstandingPerPeer[holder] = count - 1
                }
            }
            inFlight[key] = nil
        }
        let already = pieceBlocks[block.piece].received[blockIndex]
        pieceBlocks[block.piece].received[blockIndex] = true
        return !already
    }

    /// Whether every block of `piece` has been received (ready to verify).
    func isPieceFullyReceived(_ piece: Int) -> Bool {
        guard piece >= 0, piece < pieceCount else { return false }
        return pieceBlocks[piece].isFullyReceived
    }

    /// Marks a piece complete (verified) so it is never requested again.
    func markPieceComplete(_ index: Int) {
        guard index >= 0, index < pieceCount else { return }
        have[index] = true
        for i in pieceBlocks[index].received.indices {
            pieceBlocks[index].received[i] = true
        }
    }

    /// Re-arms a piece's blocks after a hash failure so they can be re-requested.
    func markPieceFailed(_ index: Int) {
        guard index >= 0, index < pieceCount else { return }
        for i in pieceBlocks[index].received.indices {
            pieceBlocks[index].received[i] = false
        }
        // Drop any stale in-flight holders for this piece.
        for blockIndex in 0..<pieceBlocks[index].blockCount {
            let key = BlockKey(piece: index, blockIndex: blockIndex)
            if let holders = inFlight[key] {
                for holder in holders where (outstandingPerPeer[holder] ?? 0) > 0 {
                    outstandingPerPeer[holder]! -= 1
                }
                inFlight[key] = nil
            }
        }
    }

    /// In endgame, the other (peer, request) pairs that should be cancelled now
    /// that `block` has arrived. The receiving peer is excluded.
    func cancellations(forReceived block: BlockRequest, receivingPeer: PeerToken) -> [(PeerToken, BlockRequest)] {
        guard isEndgame else { return [] }
        let blockIndex = block.offset / blockLength
        guard block.piece >= 0, block.piece < pieceCount,
              blockIndex >= 0, blockIndex < pieceBlocks[block.piece].blockCount else {
            return []
        }
        let key = BlockKey(piece: block.piece, blockIndex: blockIndex)
        guard let holders = inFlight[key] else { return [] }
        let req = blockRequest(piece: block.piece, blockIndex: blockIndex)
        return holders.filter { $0 != receivingPeer }.map { ($0, req) }
    }

    /// Whether all pieces are owned/verified.
    var isComplete: Bool {
        guard pieceCount > 0 else { return true }
        return (0..<pieceCount).allSatisfy { have[$0] }
    }

    // MARK: - Geometry

    private func blockRequest(piece: Int, blockIndex: Int) -> BlockRequest {
        let offset = blockIndex * blockLength
        let size = Self.pieceSize(index: piece, pieceLength: pieceLength, totalLength: totalLength)
        let length = min(blockLength, size - offset)
        return BlockRequest(piece: piece, offset: offset, length: length)
    }

    private static func pieceSize(index: Int, pieceLength: Int, totalLength: Int64) -> Int {
        let start = Int64(index) * Int64(pieceLength)
        let remaining = totalLength - start
        return Int(Swift.min(Int64(pieceLength), Swift.max(0, remaining)))
    }
}
