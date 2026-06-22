# TorrentKit — Design Document

> **Status:** Authoritative. Implementor subagents build from this; the Reviewer
> gates against it. This document is the contract. If reality forces a deviation,
> the deviation is recorded here first (PR to `DESIGN.md`), then implemented.

TorrentKit is a from-scratch, **pure-Swift** BitTorrent engine packaged as a
standalone SwiftPM package. It replaces a C++/Obj-C++ bridge to Homebrew
libtorrent inside the macOS app **QBTSwift**. No libtorrent, no boost, no C++.

- **Toolchain:** Swift 6.4 / Xcode 27 / macOS 27 SDK, deployment target macOS 26.
- **Language mode:** Swift 6 (full data-race safety) on every target.
- **First-party APIs only:** `Network.framework` (`NWConnection`/`NWListener`)
  for TCP peers + UDP tracker/DHT; `URLSession` for HTTP(S) trackers; `CryptoKit`
  (`Insecure.SHA1`) for hashing; Swift Concurrency (actors, `AsyncStream`,
  structured concurrency, typed throws) throughout.
- **No deprecated APIs.** Where an API's currency is uncertain it is flagged
  inline as a **[VERIFY]** item for the Implementor to confirm against the SDK
  headers / release notes / WebSearch before use.

## Engine scope (confirmed)

**In scope:**
- Native TCP peer wire protocol — **BEP-3**.
- HTTP(S) tracker announce — **BEP-3** + **BEP-23** (compact peers).
- UDP tracker announce — **BEP-15**.
- DHT for magnet peer discovery — **BEP-5**.
- Extension protocol — **BEP-10** — carrying `ut_metadata` — **BEP-9** — for
  fetching metadata from peers when starting from a magnet.
- Torrent **creation** + **seeding** (needed for the loopback self-test).

**Out of scope (explicitly NOT built):** uTP, message-stream encryption (MSE/PE),
PEX (`ut_pex`), Local Service Discovery (LSD), NAT-PMP / UPnP / port mapping,
WebSeeds (BEP-19), BitTorrent v2 (BEP-52), super-seeding, IPv6-only edge cases
beyond best-effort. The incoming listen socket is **best-effort only**: downloads
must work purely via **outbound** TCP to peers from trackers + DHT.

---

## 1. Module map

All modules live in one SwiftPM target `TorrentKit` (slices are a build/test
*sequencing*, not separate targets — this keeps cross-module access `internal`
and avoids premature API churn). The public surface is what the app adapter sees;
everything else is `internal`. The `Core` module holds the shared public value
types so every other module and the app adapter can depend on them without cycles.

Directory: `Sources/TorrentKit/<Module>/`.

> **File-naming rule (build-system constraint):** the Xcode 27 / SwiftPM build
> system requires **unique filenames across the whole target**. Do **not** create
> two files named e.g. `Errors.swift` in different module folders. Prefix files
> with the module name when a generic name would otherwise collide
> (`BencodeErrors.swift`, `PeerWireErrors.swift`). The scaffold placeholders
> already follow this (`BencodePlaceholder.swift`, etc.).

### 1.1 `Core` — shared public value types

**Responsibility.** The vocabulary the whole engine and the app adapter share:
identifiers, the public status snapshot, file/peer/tracker info, configuration,
and the event enum. Pure value types, no I/O, no networking. Every field the C++
bridge emitted (see §2) has a home here so the adapter mapping is total and
lossless.

**Public types.**
- `struct InfoHash: Hashable, Sendable, CustomStringConvertible` — wraps the
  20-byte SHA-1 v1 info-hash. `init?(hex:)`, `init(bytes:)` (validates length 20),
  `var hex: String` (lowercase, matches the bridge's `to_hex`), `var bytes: [UInt8]`.
- `struct PeerID: Hashable, Sendable` — 20-byte local/remote peer id. Factory
  `PeerID.makeLocal()` produces an Azureus-style id, prefix **`-TK0001-`** + 12
  random bytes. **[VERIFY]** the prefix is fine; just keep it stable.
- `struct PeerAddress: Hashable, Sendable` — host (`String`, may be IPv4/IPv6
  literal) + `UInt16` port. `var displayString` renders `host:port` (IPv6 wrapped
  in `[]`) to exactly match the bridge's endpoint formatting used by the adapter.
- `enum TorrentRunState: Sendable` — the engine's native state machine, values
  named to map 1:1 onto the bridge's libtorrent state strings (§2.3):
  `.queuedForChecking, .checkingFiles, .downloadingMetadata, .downloading,
  .finished, .seeding, .allocating, .checkingResumeData`. Plus engine-only
  `.stopped`, `.error(String)`. Adapter maps these to the app's `TorrentState`.
- `struct TorrentStatus: Sendable` — the native status type. **Carries every
  field the bridge emitted** (§2.2). Fields:
  `name, infoHash, progress (Double 0…1), downloadRate (Int64 B/s),
  uploadRate (Int64 B/s), totalDone (Int64), totalWanted (Int64), numPeers (Int),
  numSeeds (Int), state (TorrentRunState), isSeed (Bool), hasMetadata (Bool),
  isPaused (Bool), isAutoManaged (Bool), isForcedStart (Bool),
  queuePosition (Int), availablePieces (Int), distributedCopies (Double),
  savePath (String), pieceCount (Int), files ([FileEntry]),
  downloadLimit (Int B/s, 0 = unlimited), uploadLimit (Int B/s, 0 = unlimited),
  maxConnections (Int), trackers ([TrackerInfo]), peers ([PeerInfo]),
  ratio (Double), uploadedBytes/downloadedBytes (Int64, for ratio)`.
- `struct FileEntry: Sendable` — `path (String, torrent-relative),
  sizeBytes (Int64), completedBytes (Int64), progress (Double), priority`.
- `enum FilePriority: Sendable` — `.doNotDownload, .low, .normal, .high, .maximum`
  (maps to app `TorrentContentPriority`). Slice A may treat all files `.normal`;
  selective download is a later enhancement (see Open Questions).
- `struct PeerInfo: Sendable` — `address (PeerAddress), clientName (String),
  progress (Double), downloadRate (Int64), uploadRate (Int64),
  flags (PeerFlags), isSeed (Bool)`.
- `struct PeerFlags: OptionSet, Sendable` — `interested, choked, interesting,
  choking, incoming, ...` rendered to a short string by the adapter.
- `struct TrackerInfo: Sendable` — `url (String), tier (Int), status,
  message (String?), seeds (Int), leeches (Int), peers (Int),
  nextAnnounce (Date?)`.
- `enum TrackerStatus: Sendable` — `.disabled, .notContacted, .working,
  .updating, .warning, .error` (maps to app `TrackerStatus`).
- `struct SessionConfiguration: Sendable` — full mapping of the bridge's
  `apply_session_settings` (§3 of API surface). Value type; applied to the live
  `Session` actor.
- `enum SessionEvent: Sendable` — what `Session.events()` streams (§ API surface).
- `struct TorrentHandle: Hashable, Sendable` — opaque, stable identity for a
  managed torrent. Backed by `InfoHash`. The app keys torrents by this. (For a
  magnet with no metadata yet, identity is still the info-hash from the URI.)
- `enum TorrentKitError: Error, Sendable` — typed error tree:
  `.invalidMagnet(String), .invalidMetainfo(String), .duplicate(InfoHash),
  .notFound(InfoHash), .io(String), .bencode(BencodeError),
  .verificationFailed, .timedOut, .cancelled, .network(String)`.

### 1.2 `Bencode` — bencode encode/decode

**Responsibility.** A correct, allocation-conscious bencode reader/writer.
Bencode is the substrate for metainfo, tracker responses, resume data, DHT KRPC,
and the extension-protocol handshake, so this is the foundation everything else
sits on. Decoding must preserve **byte ranges** so the SHA-1 of the raw `info`
dictionary can be computed from the *original* bytes (re-encoding is lossy for
hashing — keys must be re-sorted and we must not depend on that). Decoder keeps
**dictionary keys as raw bytes** (strings may be non-UTF-8) but offers UTF-8
convenience accessors.

**Public types.**
- `enum BencodeValue: Sendable, Equatable` — `.integer(Int64),
  .bytes([UInt8]), .list([BencodeValue]), .dictionary([BencodeDictEntry])`.
  Dictionary preserves insertion/byte order; lookups by key are provided.
- `struct BencodeDictEntry: Sendable, Equatable` — `key: [UInt8], value: BencodeValue`.
- `enum BencodeError: Error, Sendable` — `.unexpectedEnd, .invalidInteger,
  .leadingZero, .negativeZero, .invalidLength, .unsortedKeys (strict mode),
  .trailingData, .depthExceeded`.
- `enum Bencode` (namespace):
  - `static func decode(_ bytes: some Collection<UInt8>) throws(BencodeError) -> BencodeValue`
  - `static func decodeWithSpans(_ bytes: [UInt8]) throws(BencodeError) -> (value: BencodeValue, infoRange: Range<Int>?)`
    — returns the byte range of the top-level `info` dictionary if present, used
    by Metainfo to hash the *exact* source bytes.
  - `static func encode(_ value: BencodeValue) -> [UInt8]` — canonical
    (keys sorted as raw byte strings, as BEP-3 requires for re-serialization).
- **[VERIFY]** parsing hot path: prefer `RawSpan`/`Span` (WWDC 2025) over
  `[UInt8]` slices where it cleanly avoids copies. Functional correctness with
  `[UInt8]`/`ArraySlice` is acceptable for Slice A; `Span` is an optimization,
  not a gate.

### 1.3 `Hashing` — SHA-1 over CryptoKit

**Responsibility.** Thin wrapper around `CryptoKit.Insecure.SHA1` for info-hash
and piece-hash verification. Centralized so the (intentional, protocol-mandated)
use of SHA-1 is in one auditable place. SHA-1 is required by BEP-3; this is not a
security choice.

**Public types.**
- `enum SHA1`:
  - `static func hash(_ bytes: some DataProtocol) -> InfoHash`-shaped 20-byte digest
    returned as `[UInt8]` (20) / convenience `InfoHash`.
  - `static func digest(_ bytes: some DataProtocol) -> [UInt8]` (20 bytes).
- Used by: Metainfo (info-hash), PeerWire/Storage (piece verification), Creation
  (piece hashes), DHT node-id distance is XOR not SHA-1 (no dependency there).

### 1.4 `Metainfo` — `.torrent` parsing & model

**Responsibility.** Parse a `.torrent` file (or the `info` dict reconstructed
from ut_metadata) into a typed, validated model, and compute its info-hash from
the **raw** `info` bytes. Knows single-file vs multi-file layout, piece length,
the concatenated 20-byte piece-hash table, trackers, name, private flag.

**Public types.**
- `struct TorrentMetainfo: Sendable, Hashable` —
  `infoHash: InfoHash, name: String, pieceLength: Int,
  pieces: [PieceHash] (each 20 bytes), totalLength: Int64,
  files: [MetainfoFile], announce: String?, announceList: [[String]],
  creationDate: Date?, comment: String?, createdBy: String?, isPrivate: Bool,
  rawInfoBytes: [UInt8]` (kept so we can build resume/seed `add_torrent`-equivalent
  and re-serve metadata via ut_metadata).
- `struct MetainfoFile: Sendable, Hashable` — `path: [String]
  (path components), length: Int64, offset: Int64` (absolute offset into the
  concatenated torrent byte-stream; precomputed for piece↔file mapping).
- `struct PieceHash: Sendable, Hashable` — 20 bytes.
- `init(decoding bytes: [UInt8]) throws(TorrentKitError)` — full parse + validate
  (piece table length divisible by 20; sizes consistent; name sane).
- `init(infoDictionaryBytes: [UInt8]) throws(TorrentKitError)` — build from just
  the `info` dict bytes (the ut_metadata path), verifying SHA-1 matches the
  expected info-hash.
- `var pieceCount: Int`, `func pieceSize(at index: Int) -> Int` (last piece is
  short), `func fileRanges(forPiece index: Int) -> [(file: Int, range: Range<Int64>)]`.

### 1.5 `Magnet` — magnet URI parsing

**Responsibility.** Parse `magnet:?…` URIs into an info-hash + display name +
tracker list. Tolerant of both hex (40 char) and Base32 (32 char) `btih`
encodings, multiple `tr=` trackers, URL-encoding. This is the entry point for
the magnet-download path; the test magnet in `MagnetForTesting.md` is the
canonical fixture.

**Public types.**
- `struct MagnetLink: Sendable, Hashable` — `infoHash: InfoHash,
  displayName: String?, trackers: [String], rawURI: String`.
- `init(uri: String) throws(TorrentKitError)` — `.invalidMagnet` on failure.
  Must accept the repo test magnet
  (`xt=urn:btih:5F342628F28F63FBF2F962E17FF6E8AFF035D8BA`, 18 trackers, mixed
  `udp://` + `http://`).
- Decodes `xt=urn:btih:<hex|base32>`; lowercases hex; Base32→bytes per RFC 4648.
- **[VERIFY]** use `URLComponents`/`percent-decoding`; do not hand-roll
  percent-decoding if a first-party path exists.

### 1.6 `Storage` — on-disk piece store

**Responsibility.** Own the bytes on disk. Maps the torrent's logical
piece/block space onto one or more real files in a save directory, allocates them
sparsely, reads/writes blocks at correct offsets across file boundaries, and
verifies pieces by SHA-1. This is the only module that touches the user's files;
it is an actor to serialize disk access and make rate/ordering reasoning local.

**Public types.**
- `actor PieceStore` —
  - `init(metainfo: TorrentMetainfo, saveDirectory: URL) throws`
  - `func prepare() async throws` — create the save subtree, sparse-allocate
    files (truncate to final size; rely on APFS sparse files — do **not** write
    zeros). **[VERIFY]** `FileManager`/`FileHandle` truncate semantics vs
    `ftruncate`; APFS gives sparse regions for free.
  - `func writeBlock(piece: Int, offset: Int, bytes: [UInt8]) async throws` —
    splits the block across files as needed, positions with `FileHandle.seek`/
    pwrite-style writes. Bounds the write to the *single* target piece
    (`offset + bytes.count <= pieceSize(at: piece)`) and throws on a block that
    would cross into an adjacent piece, so a hostile oversized `.piece` cannot
    silently corrupt an already-verified neighbour.
  - `func readBlock(piece: Int, offset: Int, length: Int) async throws -> [UInt8]`
    — for serving data to peers (seeding) and re-hashing.
  - `func verifyPiece(_ index: Int) async throws -> Bool` — read full piece,
    SHA-1, compare to `metainfo.pieces[index]`.
  - `func recheckAll() async throws -> Bitfield` — verify every piece (for
    `forceRecheck` and resume validation); reports progress via a callback/stream.
  - `func fileProgress() async -> [Int64]` — completed bytes per file
    (drives `FileEntry.completedBytes`, matching the bridge's `file_progress()`).
  - `func relocate(to newDirectory: URL) async throws` — move files
    (`setTorrentLocation`).
  - `func deleteFiles() async throws` — for `removeTorrent(deletingFiles: true)`.
- `struct Bitfield: Sendable, Equatable` — fixed-length bit set over pieces.
  `init(count:)`, `subscript`, `setBit`, `count` (set bits), `isComplete`,
  `var bytes: [UInt8]` (BEP-3 wire format: MSB-first, spare high bits in the last
  byte are zero), `init(bytes:count:)` (validate spare bits are zero per BEP-3).
- `struct BlockRequest: Sendable, Hashable` — `piece: Int, offset: Int,
  length: Int` (the canonical 16 KiB block coordinate; reused by PeerWire +
  PiecePicker).

**Disk model details** are in §6.

### 1.7 `Resume` — fast-resume read/write

**Responsibility.** Persist and restore enough state to resume a torrent without
a full recheck: which pieces are complete, save path, limits, paused/auto-managed
flags, upload/download totals (for ratio), trackers. The app stores these opaque
bytes (`TorrentSnapshot.resumeData`) and hands them back on add. Format is our own
bencode dictionary (we are not bound to libtorrent's resume format — the app
treats it as opaque `Data`), but it must round-trip every field the engine needs.

**Public types.**
- `struct ResumeData: Sendable` — typed view:
  `infoHash, savePath, bitfield (pieces complete), totalUploaded, totalDownloaded,
  isPaused, isAutoManaged, isForcedStart, queuePosition,
  downloadLimit, uploadLimit, maxConnections, addedTrackers, name,
  metainfoBytes ([UInt8]?)` (present for `.torrent` adds so a resume alone can
  reconstruct the torrent; absent/optional for magnet-before-metadata).
- `func encoded() -> Data` — bencode serialization (versioned: top-level key
  `tk-version`).
- `init(decoding data: Data) throws(TorrentKitError)` — tolerant of missing
  optional keys; rejects version mismatch.
- **Atomicity:** writes go through `Data.write(to:options: [.atomic])` (temp +
  rename). The `Session` owns *when* to snapshot resume (on pause, on completion,
  on interval, on shutdown).

### 1.8 `Creation` — build a `.torrent` from a file/dir

**Responsibility.** The seed side of the self-test (and a genuinely useful
feature): take a file or directory, choose a piece length, hash every piece, and
emit a valid `.torrent` (bencoded) plus its `TorrentMetainfo`. Must produce a
`.torrent` whose info-hash and pieces are byte-identical to what a standard client
would compute, so a `Session` seeding it can satisfy a `Session` downloading from
the corresponding magnet.

**Public types.**
- `struct TorrentCreator` —
  - `init(contentURL: URL, pieceLength: Int = 16 * 1024, trackers: [String] = [], isPrivate: Bool = false)`
  - `func create() async throws -> CreatedTorrent`
- `struct CreatedTorrent: Sendable` — `metainfo: TorrentMetainfo,
  bencoded: [UInt8] (the .torrent file bytes), magnet: MagnetLink`.
- Mirrors the C++ self-test: 16 KiB piece length, `add_files`-equivalent,
  `set_piece_hashes`-equivalent, then `generate()` → bencode. Single-file MVP for
  the self-test; multi-file support follows the same offset math as Metainfo.

### 1.9 `Trackers` — HTTP(S) + UDP announce

**Responsibility.** Discover peers from trackers. Two transports behind one
protocol: HTTP(S) announce via `URLSession` (BEP-3 + BEP-23 compact), and UDP
announce via `NWConnection` (BEP-15 connect→announce handshake). Manages announce
timing (interval, `min interval`, event=started/stopped/completed), back-off on
error, and surfaces `TrackerInfo` for status. Trackers are *advisory* peer
sources; failure of any one is non-fatal.

**Public types.**
- `protocol TrackerClient: Sendable` — `func announce(_ request: AnnounceRequest)
  async throws -> AnnounceResponse`.
- `struct AnnounceRequest: Sendable` — `infoHash, peerID, port (UInt16, our
  listen port or 0), uploaded, downloaded, left (Int64), event (.started/.stopped/
  .completed/.none), numWant (Int), key (UInt32)`.
- `struct AnnounceResponse: Sendable` — `interval (Int), minInterval (Int?),
  seeders (Int?), leechers (Int?), peers ([PeerAddress]), warning/failure
  (String?)`.
- `struct HTTPTrackerClient: TrackerClient` — builds the announce URL
  (info_hash + peer_id are raw-byte percent-encoded — **[VERIFY]** must
  byte-encode, not UTF-8), parses a bencoded response, supports **compact**
  (BEP-23) 6-byte (IPv4) / 18-byte (IPv6) peer entries and the legacy dict form.
- `struct UDPTrackerClient: TrackerClient` — implements BEP-15: connect request
  (magic `0x41727101980`), connection id, announce request/response, transaction
  ids, 15·2ⁿ retransmit back-off, 60 s connection-id expiry. Wire layout in §
  Protocol details.
- `actor TrackerCoordinator` — given a torrent's tracker tiers, schedules
  announces across all trackers (the bridge set `announce_to_all_trackers/tiers`),
  dedupes returned peers, and feeds them to the torrent's peer pool. Emits
  `TrackerInfo` updates.

### 1.10 `DHT` — Kademlia mainline DHT (BEP-5)

**Responsibility.** Find peers for an info-hash without a tracker (essential for
magnets). Implements the mainline DHT over UDP via `NWConnection`: KRPC messages
(`ping`, `find_node`, `get_peers`, `announce_peer`), a Kademlia routing table of
160-bit-keyed buckets, bootstrap from well-known nodes, and an iterative
`get_peers` lookup that converges on the nodes closest to the info-hash and
collects `values` (peers). We are a read-mostly participant: we look up peers and
optionally `announce_peer` so others find us; we are not required to be a stellar
DHT citizen.

**Public types.**
- `actor DHTNode` —
  - `init(nodeID: DHTNodeID = .random(), bootstrapNodes: [String], port: UInt16)`
  - `func start() async throws` — bind UDP, bootstrap (`find_node` for self).
  - `func getPeers(for infoHash: InfoHash) -> AsyncStream<PeerAddress>` — iterative
    lookup; yields peers as they arrive; caller cancels when satisfied.
  - `func announce(infoHash:port:) async` — best-effort `announce_peer`.
  - `func stop() async`.
- `struct DHTNodeID: Hashable, Sendable` — 160-bit id; XOR-distance metric.
- `struct RoutingTable` — 160 buckets (or split-bucket variant), k=8 per bucket,
  LRU eviction with liveness ping. Internal.
- `enum KRPCMessage` — `query(QueryName, transactionID, args)`,
  `response(transactionID, returnValues)`, `error(code, message)`; bencode
  encode/decode. Compact node info parsing (26 bytes/node IPv4: 20 id + 4 ip +
  2 port). Wire details in § Protocol details.
- **Bootstrap nodes** default to the same set the bridge used:
  `router.bittorrent.com:6881, dht.transmissionbt.com:6881,
  dht.libtorrent.org:25401` (configurable via `SessionConfiguration`).

### 1.11 `PeerWire` — peer connections (handshake / messages / BEP-10 / BEP-9)

**Responsibility.** The heart of data transfer. One `PeerConnection` actor per
peer over an `NWConnection` TCP socket: performs the BEP-3 handshake, exchanges
the length-prefixed message stream (choke/unchoke/interested/have/bitfield/
request/piece/cancel), drives choking + request pipelining, and verifies it talks
to the right peer (info-hash match). When metadata is absent (magnet), it
negotiates **BEP-10** extended handshake and runs **BEP-9** `ut_metadata` to fetch
the `info` dict. Both **outbound** (we dial peers) and **inbound** (best-effort
listen accept) connections funnel through the same connection type.

**Public types.**
- `actor PeerConnection` —
  - `init(connection: NWConnection, role: Role, context: PeerContext)` where
    `Role = .outbound(PeerAddress) | .inbound`.
  - `func run() async` — owns the connection lifecycle until close/cancel; surfaces
    events to its delegate (the torrent's peer-pool actor) via an async channel.
  - `func enqueue(_ message: PeerMessage) async` — outbound (request, piece, have…).
- `enum PeerMessage: Sendable` — `.keepAlive, .choke, .unchoke, .interested,
  .notInterested, .have(Int), .bitfield([UInt8]), .request(BlockRequest),
  .piece(index:Int, begin:Int, block:[UInt8]), .cancel(BlockRequest),
  .extended(id:UInt8, payload:[UInt8])` (BEP-10 carrier; `.port` for DHT is
  parsed-and-ignored). Codec: `encode() -> [UInt8]` (4-byte big-endian length
  prefix + id + payload), and a streaming `PeerMessageDecoder` that handles
  partial reads across `NWConnection.receive` callbacks.
- `struct Handshake` — encode/decode the 68-byte BEP-3 handshake; exposes a
  `reserved` 8-byte field with the **BEP-10 extension bit** set (bit 20 from the
  right, i.e. `reserved[5] |= 0x10`). Validates the protocol string and that the
  remote info-hash matches; captures remote peer-id + reserved bits.
- `struct ExtensionHandshake` — BEP-10: bencoded `{m: {ut_metadata: 1}, metadata_size, v, ...}`.
  Maps our local extended-message ids and learns the peer's.
- `actor MetadataExchange` — BEP-9 `ut_metadata`: request metadata in 16 KiB
  pieces, reassemble, SHA-1 the assembled `info` dict against the expected
  info-hash, hand the bytes to `Metainfo`. Also serves metadata to peers when we
  *have* it (the seed side of the self-test).
- `struct PeerContext: Sendable` — `infoHash, localPeerID, metainfo
  (TorrentMetainfo?, nil before metadata), pieceStore (PieceStore?),
  rateLimiter, config, encryptionPolicy`. Connections share immutable context;
  mutable per-peer state lives in the actor.

**MSE/PE (BEP-8) integration.** For outbound peers, when `encryptionPolicy ≠
.disabled`, `PeerConnection.performHandshake()` runs an `MSEHandshake` initiator
over the **raw** transport *before* the BEP-3 handshake; the BT handshake is sent
as the MSE **IA** (so it is not re-sent). On success the negotiated RC4 cipher is
installed into `PeerTransport` and the rest of the wire is transparently
encrypted. A `handshakeComplete` gate ensures the periodic driver
(interest/requests/haves) cannot inject a BT message into the raw MSE stream
mid-handshake (which would corrupt it). Inbound connections are peeked in
`Session.handleInbound`: a `\x13BitTorrent…` prefix routes plaintext, otherwise
the `MSEHandshake` responder runs against all served info-hashes. See §1.15 and
§4.6.

### 1.15 `Crypto` — MSE/PE Message Stream Encryption (BEP-8)

**Responsibility.** The obfuscation/encryption layer that makes
encrypted-only / encryption-preferring peers reachable (many real peers RST a
plaintext handshake). Pure first-party crypto — no third-party bignum.

**Files / types.**
- `struct MSEBignum` — a minimal fixed-purpose unsigned big-integer (little-endian
  `UInt32` limbs) supporting exactly what DH needs: 96-byte big-endian
  decode/encode and `modPow(exponent:modulus:)` (square-and-multiply with
  schoolbook multiply + bit-at-a-time long-division reduction). **Total** on all
  inputs — never traps on attacker-controlled `Yb` (including 0, 1, P-1).
- `enum MSECrypto` — the DH group and key derivation. The **canonical 768-bit MSE
  prime** `P` (taken from libtorrent's `pe_crypto.cpp`, verified 192 hex chars =
  768 bits — *not* the 1024-bit MODP-2 prime, a common confusion), `G = 2`.
  Keypair generation (160-bit private exponent), `sharedSecret(peerPublicKey:…)`
  → **zero-padded 96-byte big-endian `S`** (the classic interop pitfall: a trimmed
  `S` derives different keys than the peer; we always pad to 96). SHA-1 `keyA`/
  `keyB`/`req1`/`req2`/`req3` helpers.
- `final class RC4` — stateful per-direction KSA+PRGA stream cipher, with the
  mandated **1024-byte keystream discard** at init. XOR-symmetric (encrypt =
  decrypt). Verified against the public RC4 KATs ("Key"→"Plaintext", etc.).
- `struct MSEHandshake` (in `PeerWire`) — drives the initiator and responder
  flows over a `PeerTransport`. **Hostile-input safe**: bounded reads, a bounded
  VC/req1 search window (≤640/1024 bytes), capped PadC/PadD (≤512) and IA (≤68)
  lengths, an 8 KiB total-buffer cap, and a wall-clock timeout (cancellation-safe
  via a `withThrowingTaskGroup` race). Malformed input throws `MSEError`/
  `PeerWireError` — never traps, hangs, or allocates unboundedly.

**Cipher seam.** `PeerTransport` gains `sendRaw`/`receiveRaw` (used by the
handshake), `installCipher(send:recv:leftover:)`, and a pushback buffer so
already-decrypted leftover payload bytes are returned by the next `receive()`
ahead of new socket bytes. After install, `send`/`receive` encrypt/decrypt
transparently.

### 1.12 `PiecePicker` — what to request next

**Responsibility.** Decide which blocks to ask which peer for. Implements
rarest-first piece selection, per-piece block tracking, request pipelining depth,
duplicate-request avoidance, and **endgame** mode (broadcast remaining blocks to
all peers, cancel on first arrival). It is the policy brain; it holds no sockets
and does no I/O, so it's a plain actor/struct driven by the torrent coordinator.

**Public types.**
- `actor PiecePicker` —
  - `init(pieceCount: Int, have: Bitfield)`
  - `func peerHas(_ bitfield: Bitfield, peer: PeerToken)` / `func peerHas(piece: Int, peer:)`
    (updates availability counts).
  - `func nextRequests(for peer: PeerToken, peerHave: Bitfield, pipelineDepth: Int) -> [BlockRequest]`
    — rarest-first, skipping in-flight/owned blocks; enters endgame when only a
    few blocks remain.
  - `func markReceived(_ block: BlockRequest)` / `func markPieceComplete(_ index: Int)`
    / `func markPieceFailed(_ index: Int)` (re-arm blocks on hash failure).
  - `func cancellations(forReceived block: BlockRequest) -> [(PeerToken, BlockRequest)]`
    — endgame cancels.
- `struct PeerToken: Hashable, Sendable` — lightweight per-connection key.
- Availability is a `[Int]` count per piece; rarest-first sorts candidate pieces
  by ascending availability with random tie-breaking to spread load.

### 1.13 `Session` — the actor orchestrator (public façade)

**Responsibility.** The single public entry point the app adapter talks to. Owns
the set of managed torrents, the global `SessionConfiguration`, the shared DHT
node, the listen socket (best-effort), global rate limits, and the event stream.
Each torrent is supervised by an internal `ManagedTorrent` actor that wires
together Storage + Trackers + DHT lookups + PeerConnections + PiecePicker and
produces a `TorrentStatus`. `Session` is where add/start/stop/remove/queue/limits/
recheck/reannounce/relocate/rename live, and where the self-test entry point
lives.

**Public types.**
- `actor Session` — the API surface in § below. Constructed with a
  `SessionConfiguration`. Exposes `events() -> AsyncStream<SessionEvent>`,
  `addMagnet`, `addTorrentFile`, `addTorrent(metainfoBytes:)`, all lifecycle
  methods, `status(for:)`, `allStatuses()`, `refreshStatuses()`, `resumeData(for:)`,
  and `runSelfTest(root:timeout:)`.
- `internal actor ManagedTorrent` — per-torrent supervisor; runs a structured
  task tree (announce loop, DHT lookup, peer dialer, peer connections, status
  ticker). Owns the `TorrentStatus` of record and snapshots resume data.
- `struct SessionConfiguration` (defined in `Core`) — see API surface.
- `enum SessionEvent` (defined in `Core`) — see API surface.

### 1.14 `torrentkit-cli` — debug/driver executable

**Responsibility.** A thin command-line front-end over `Session` for manual
testing, CI smoke tests, and the self-test, independent of the app. Subcommands:
- `torrentkit-cli selftest [--root <dir>] [--timeout <s>]` — runs
  `Session.runSelfTest`, prints progress, exits 0 on byte-verified success.
- `torrentkit-cli download <magnet|file.torrent> --save <dir> [--timeout <s>]` —
  real download (network); prints status lines.
- `torrentkit-cli seed <file.torrent> --content <dir>` — seed an existing torrent.
- `torrentkit-cli create <path> [--tracker <url>]…` — create a `.torrent`.
Uses `swift-argument-parser`? **No** — to keep TorrentKit dependency-free, the CLI
parses `CommandLine.arguments` by hand (small surface). **[VERIFY]** if a
first-party arg parser is acceptable, otherwise hand-roll.

---

## 2. The contract being replaced (reference)

### 2.1 Protocol methods (app → engine)

From `TorrentEngineServicing` (the seam; the adapter implements this against
`Session`):
`addMagnet, addTorrentFile, startTorrent, forceStartTorrent, stopTorrent,
removeTorrent(deletingFiles:), renameTorrent, setTorrentLocation,
forceRecheckTorrent, forceReannounceTorrent, moveTorrentInQueue, setTorrentLimits,
setTorrentShareRules, snapshot(for:), snapshots(), refreshSnapshots(),
events() -> AsyncStream<TorrentEngineEvent>`.

### 2.2 Status fields the bridge emitted (every one has a `TorrentStatus` home)

`name, progress(0..1), download_rate, upload_rate, total_done, total_wanted,
num_peers, num_seeds, state, is_seed, has_metadata, is_paused, is_auto_managed,
is_forced_start, queue_position, available_pieces, distributed_copies,
info_hash(hex), save_path, piece_count,
files[{path,size_bytes,completed_bytes,progress,priority}],
download_limit, upload_limit, max_connections`, plus `resume_data`.

### 2.3 State machine (bridge names → `TorrentRunState`)

`queued_for_checking→.queuedForChecking, checking_files→.checkingFiles,
downloading_metadata→.downloadingMetadata, downloading→.downloading,
finished→.finished, seeding→.seeding, allocating→.allocating,
checking_resume_data→.checkingResumeData`. The adapter further maps these +
paused/forced/rate flags to the app's richer `TorrentState` (e.g. `downloading`
+ rate 0 → `.stalledDownloading`; forced+complete → `.forcedUploading`), exactly
as `LibtorrentEventMapper.torrentState` does today.

### 2.4 Behavior semantics to preserve

- **Normal add/start:** auto-managed = true, paused = false (`is_forced_start`
  = false). `is_forced_start` is derived as `!isAutoManaged && !isPaused`.
- **Force-start:** auto-managed = false, paused = false → `is_forced_start` = true.
  Adapter sets `.forced*` states.
- **Pause/stop:** clears auto-managed, sets paused; rates reported as 0.
- **Queue moves:** `top/up/down/bottom` reorder `queue_position`
  (0-based engine; adapter presents 1-based as today).
- **Per-torrent + session speed limits:** `setTorrentLimits` (per torrent),
  `SessionConfiguration` download/upload caps (global). `0`/`nil` = unlimited.
- **Session settings:** `apply_session_settings` (§ API → `SessionConfiguration`).
  Note: DHT/PeX/LSD toggles exist in the config for app-compat, but **PeX/LSD are
  no-ops** in TorrentKit (out of scope) — they are accepted and ignored, never
  rejected, so the Preferences UI keeps working.
- **Self-test:** create a torrent from a temp file, seed it on one `Session`,
  download it on another over `127.0.0.1`, verify bytes (SHA-256 match), all
  offline. TorrentKit must do this natively.

---

## 3. Public API surface (exact signatures the adapter calls)

> The adapter `TorrentKitTorrentEngine: TorrentEngineServicing` (written in the
> **app** target in Slice D) maps TorrentKit types ⇄ app types. TorrentKit
> **never** imports app types. These signatures are the API contract; Slice B/C
> Implementors must land them as written (names may be refined only via a
> `DESIGN.md` PR).

### 3.1 `Session` lifecycle & queries

```swift
public actor Session {
    public init(configuration: SessionConfiguration) async throws

    // Configuration (maps apply_session_settings; idempotent, live).
    public func apply(_ configuration: SessionConfiguration) async throws

    // Events — one shared multicast stream of engine state changes.
    public func events() -> AsyncStream<SessionEvent>

    // Adds. Each returns the handle + an initial status synchronously-after-add.
    // `start` mirrors startImmediately; `forced` mirrors force-start semantics.
    public func addMagnet(
        _ magnet: MagnetLink,
        saveDirectory: URL,
        displayName: String?,
        start: Bool,
        resumeData: Data?
    ) async throws -> TorrentHandle

    public func addTorrentFile(
        at fileURL: URL,
        saveDirectory: URL,
        displayName: String?,
        start: Bool,
        resumeData: Data?
    ) async throws -> TorrentHandle

    public func addTorrent(
        metainfoBytes: [UInt8],
        saveDirectory: URL,
        displayName: String?,
        start: Bool,
        resumeData: Data?
    ) async throws -> TorrentHandle

    // Lifecycle.
    public func start(_ handle: TorrentHandle) async throws
    public func forceStart(_ handle: TorrentHandle) async throws
    public func stop(_ handle: TorrentHandle) async throws
    public func remove(_ handle: TorrentHandle, deletingFiles: Bool) async throws

    // Mutations.
    public func rename(_ handle: TorrentHandle, to name: String) async throws
    public func setLocation(_ handle: TorrentHandle, to directory: URL) async throws
    public func forceRecheck(_ handle: TorrentHandle) async throws
    public func forceReannounce(_ handle: TorrentHandle) async throws
    public func move(_ handle: TorrentHandle, _ move: QueueMove) async throws
    public func setLimits(_ handle: TorrentHandle,
                          downloadBytesPerSecond: Int?,    // nil = unlimited
                          uploadBytesPerSecond: Int?) async throws
    public func setShareRules(_ handle: TorrentHandle, _ rules: ShareRules) async throws

    // Status.
    public func status(for handle: TorrentHandle) async throws -> TorrentStatus
    public func allStatuses() async -> [TorrentStatus]          // ordered by queue
    public func refreshStatuses() async throws -> [TorrentStatus]

    // Resume.
    public func resumeData(for handle: TorrentHandle) async throws -> Data

    // Self-test (offline loopback create→seed→download→verify).
    public func runSelfTest(root: URL, timeout: Duration) async throws -> SelfTestReport

    public func shutdown() async   // graceful: snapshot resume, close sockets.
}

public enum QueueMove: Sendable { case top, up, down, bottom }

public struct ShareRules: Sendable, Equatable {
    public var ratioLimit: Double?          // nil = unlimited
    public var seedingTimeLimit: Duration?  // nil = unlimited
    public var stopAction: StopAction
    public enum StopAction: Sendable { case none, pause, remove }
}

public struct SelfTestReport: Sendable {
    public var infoHash: InfoHash
    public var magnet: String
    public var bytesVerified: Int64
    public var sha256Hex: String
    public var duration: Duration
}
```

> **Adapter mapping notes.** `renameTorrent`/`setTorrentLocation`/
> `forceRecheck`/`forceReannounce`/`setTorrentShareRules` are **unimplemented**
> in the current libtorrent engine (they `throw .unimplemented`). TorrentKit
> **should** implement rename/setLocation/forceRecheck/forceReannounce for real
> (they are cheap given Storage), and may treat ShareRules as stored-and-enforced
> at the session level. The adapter returns a fresh `TorrentSnapshot` from the
> resulting `TorrentStatus` for each.

### 3.2 `SessionConfiguration` (maps `apply_session_settings`)

Every field from `QBTLibtorrentSessionSettings` / app `TorrentSessionSettings`
has a 1:1 home. Out-of-scope toggles are **accepted and ignored**, never rejected.

```swift
public struct SessionConfiguration: Sendable, Equatable {
    // Connection
    public var allowIncomingConnections: Bool   // best-effort listen; outbound always on
    public var listenPort: UInt16               // 0 = ephemeral
    public var enablePortMapping: Bool          // IGNORED (no UPnP/NAT-PMP); kept for app compat
    public var maximumConnections: Int          // global; <=0 = unlimited
    public var maximumConnectionsPerTorrent: Int// <=0 = unlimited

    // Speed (global rate limits, bytes/sec; 0 = unlimited)
    public var downloadLimitBytesPerSecond: Int
    public var uploadLimitBytesPerSecond: Int
    public var limitUTPRate: Bool               // IGNORED (no uTP)
    public var includeProtocolOverhead: Bool    // affects accounting only
    public var limitLocalPeerRates: Bool        // local peers exempt from limits when false

    // BitTorrent toggles
    public var enableDHT: Bool                  // honored
    public var enableLSD: Bool                  // IGNORED (no LSD)
    public var enablePeX: Bool                  // IGNORED (no PeX)

    // Proxy — kept in the type for app compat. v1 supports `.none` fully;
    // SOCKS5/HTTP proxying of peer/tracker connections is BEST-EFFORT / may be
    // a later enhancement. See Open Questions.
    public var proxy: ProxyConfiguration

    // Advanced
    public var connectionSpeed: Int             // new outbound conns per tick
    public var requestQueueSize: Int            // max outstanding block requests/peer
    public var dhtBootstrapNodes: [String]      // host:port

    public var userAgent: String                // tracker UA / extended-handshake `v`

    // Encryption (MSE/PE, BEP-8)
    public var encryptionPolicy: EncryptionPolicy   // default .enabled

    public static let `default`: SessionConfiguration
}

public enum EncryptionPolicy: Sendable, Equatable {
    case disabled   // plaintext only (pre-MSE behavior)
    case enabled    // try MSE outbound, fall back to plaintext (DEFAULT)
    case required   // MSE only; drop plaintext-only peers
}

public struct ProxyConfiguration: Sendable, Equatable {
    public enum Kind: Sendable { case none, http, socks5 }
    public var kind: Kind
    public var host: String
    public var port: UInt16
    public var proxyPeerConnections: Bool
    public var proxyHostnames: Bool
}
```

The app's `TorrentSessionSettings` (connection/proxy/speed/bitTorrent/advanced)
maps field-by-field; the *adapter* does this conversion. The default `listenPort`
should mirror the bridge default `49889`, `maximumConnections` default `500`,
`maximumConnectionsPerTorrent` default `100`, bootstrap nodes the three above.

### 3.3 `SessionEvent` (the event stream)

```swift
public enum SessionEvent: Sendable {
    case added(TorrentStatus)
    case started(TorrentStatus)
    case stopped(TorrentStatus)
    case updated(TorrentStatus)        // periodic + on meaningful change
    case metadataReceived(TorrentStatus)
    case finished(TorrentStatus)       // download complete (now seeding)
    case removed(InfoHash, deletingFiles: Bool)
    case error(InfoHash?, TorrentKitError)
}
```

The adapter maps: `.added→.added`, `.started→.started`, `.stopped→.stopped`,
`.updated/.metadataReceived/.finished→.updated`, `.removed→.removed`,
`.error→.rejected(...)` where it corresponds to a rejection, else surfaced via the
log. The stream is **multicast**: every `events()` caller gets its own
`AsyncStream` continuation, buffered newest-N (mirror the app's
`.bufferingNewest(100)`), all fed from the `Session` actor.

### 3.4 Resume API

- Write: `Session.resumeData(for:) -> Data` returns the current
  `ResumeData.encoded()`; the `Session` also embeds the latest resume bytes into
  each emitted `TorrentStatus`'s associated data so the adapter can populate
  `TorrentSnapshot.resumeData` (matching the bridge, which attached `resume_data`
  to every status payload). **[Decision]** `TorrentStatus` carries an optional
  `resumeData: Data?` field so status emission and resume snapshot are one path.
- Read: pass `resumeData:` to any `add*` call. On add, the `Session` decodes it,
  pre-seeds the bitfield (skips recheck if the bitfield + file sizes are
  consistent — a quick metadata check, not a full hash), restores limits/flags/
  queue position, and resumes the torrent.

---

## 4. Protocol details per BEP

### 4.1 Peer wire protocol (BEP-3)

- **Handshake (68 bytes):** `pstrlen=19` (1 byte) ‖ `pstr="BitTorrent protocol"`
  (19) ‖ `reserved` (8) ‖ `info_hash` (20) ‖ `peer_id` (20). Set the BEP-10
  extension bit: `reserved[5] |= 0x10`. We send ours first on outbound; on
  inbound we read theirs, validate the info-hash is a torrent we serve, then send
  ours. Drop the connection if `pstr` or info-hash mismatch.
- **Message stream:** each message = 4-byte big-endian length prefix ‖ optional
  1-byte id ‖ payload. Length 0 = keep-alive (no id). IDs:
  `0 choke, 1 unchoke, 2 interested, 3 not interested, 4 have (4-byte piece
  index), 5 bitfield (one bit per piece, MSB-first, high spare bits zero),
  6 request (index, begin, length — three 4-byte ints), 7 piece (index, begin,
  block bytes), 8 cancel (index, begin, length), 9 port (DHT — parse & ignore),
  20 extended (BEP-10)`.
- **Blocks:** request length is **16 KiB (16384)**; a piece is split into
  ceil(pieceLength/16384) blocks (last block of last piece is short). Reject
  requests > 16 KiB when seeding. Pipeline depth = `requestQueueSize`
  (default ~ up to 500 across peers; per-peer in-flight cap e.g. 16–32 outstanding).
- **Choking:** start choked + not-interested. Send `interested` when the peer has
  a piece we want; on `unchoke`, start requesting. As a seed, run a simple tit-
  for-tat / round-robin unchoke (≤ N unchoked + one optimistic). For the loopback
  self-test the seed simply unchokes the single leecher.
- **Piece verification:** when all blocks of a piece arrive, SHA-1 the assembled
  piece (via Storage) and compare to `metainfo.pieces[i]`. On match: write-through
  is already done; mark have, broadcast `have`, update PiecePicker. On mismatch:
  discard, re-arm blocks, optionally penalize the contributing peer.

### 4.2 Compact peers (BEP-23)

- HTTP tracker `peers` value may be a **byte string**: IPv4 peers as 6-byte
  records (4-byte IP big-endian + 2-byte port big-endian); IPv6 in `peers6` as
  18-byte records (16 + 2). Parse both; fall back to the legacy list-of-dicts
  (`{ip, port, peer id}`) form if `peers` is a list. We always send
  `compact=1`.

### 4.3 UDP tracker (BEP-15)

- **Connect:** client→ `protocol_id=0x41727101980` (8) ‖ `action=0` (4) ‖
  `transaction_id` (4 random). Server→ `action=0` ‖ `transaction_id` ‖
  `connection_id` (8). Connection id valid 60 s.
- **Announce:** client→ `connection_id` (8) ‖ `action=1` (4) ‖ `transaction_id`
  (4) ‖ `info_hash` (20) ‖ `peer_id` (20) ‖ `downloaded` (8) ‖ `left` (8) ‖
  `uploaded` (8) ‖ `event` (4: 0 none/1 completed/2 started/3 stopped) ‖ `ip` (4,
  0) ‖ `key` (4) ‖ `num_want` (4, -1 = default) ‖ `port` (2). Server→ `action=1`
  ‖ `transaction_id` ‖ `interval` (4) ‖ `leechers` (4) ‖ `seeders` (4) ‖ then
  N×(IPv4 4 + port 2). `action=3` = error (message string follows).
- **Retransmit:** timeout `15 * 2^n` seconds, n=0…8, per BEP-15. Validate
  `transaction_id` on every response; re-connect if connection id expired.
- Transport: one `NWConnection(host:port:using:.udp)` per tracker host; bounded
  lifetime per announce.

### 4.4 DHT (BEP-5)

- **KRPC over UDP**, bencoded dicts: queries `{t, y:"q", q:<name>, a:{...}}`,
  responses `{t, y:"r", r:{...}}`, errors `{t, y:"e", e:[code, msg]}`. `t` is a
  short transaction id we generate and match.
- **Queries we send:** `ping {id}`, `find_node {id, target}`,
  `get_peers {id, info_hash}`, `announce_peer {id, info_hash, port, token,
  implied_port}`.
- **Responses we parse:** `find_node`/`get_peers` return `nodes` = compact node
  info (26 bytes each: 20-byte node id + 4-byte IPv4 + 2-byte port); `get_peers`
  may return `values` = list of 6-byte compact peer records + a `token` for later
  `announce_peer`.
- **Queries we answer (best-effort, to be a valid participant):** `ping`,
  `find_node`, `get_peers` (return closest nodes; tokens), `announce_peer`. This
  is optional for *downloading* but cheap and improves reachability. Slice C MVP
  may answer only `ping` and ignore inbound queries otherwise — **[Decision]**
  answering is best-effort; lookups are the priority.
- **Routing table:** Kademlia, 160-bit keyspace, k=8 buckets, XOR distance,
  bucket split on the bucket containing our own id, LRU + liveness ping eviction.
- **Bootstrap:** resolve + `find_node(target=self)` against the configured
  bootstrap hosts; populate buckets from returned nodes; iterate.
- **`get_peers` lookup:** iterative, α=3 concurrency, query the closest unqueried
  nodes to the info-hash, collect `values`, converge when the closest set
  stabilizes or peers suffice. Yield peers via `AsyncStream` as they arrive.
- **Node id:** random 160-bit on first run; **[Decision]** persist it in resume/
  session state so we keep table-friendly identity across launches (optional;
  random-per-launch is acceptable for v1).

### 4.5 Extension protocol (BEP-10) + ut_metadata (BEP-9)

- After the BEP-3 handshake (with extension bit set), send an **extended
  handshake**: extended message id `0`, payload = bencoded
  `{ "m": { "ut_metadata": 1 }, "metadata_size": <if known>, "v": <userAgent>,
  "p": <listenPort?>, "reqq": <requestQueueSize> }`. Learn the peer's `m`
  mapping (their id for `ut_metadata`).
- **ut_metadata (BEP-9):** the `info` dict is transferred in **16 KiB pieces**
  (note: *metadata* pieces, independent of torrent pieces). Messages are extended
  messages whose payload = bencoded control dict immediately followed by raw data
  (for `data` type):
  - `request`: `{ "msg_type": 0, "piece": i }`
  - `data`:    `{ "msg_type": 1, "piece": i, "total_size": n }` ‖ raw 16 KiB chunk
  - `reject`:  `{ "msg_type": 2, "piece": i }`
  Number of metadata pieces = ceil(`metadata_size` / 16384). On receiving all
  pieces, concatenate, **SHA-1 the result, require it equals the expected
  info-hash**, then hand to `Metainfo.init(infoDictionaryBytes:)`. The seed side
  answers `request` with `data` from its `rawInfoBytes`.
- This is the magnet → metadata path: addMagnet connects to peers (from DHT +
  trackers), does the extended handshake, pulls metadata, then becomes a normal
  download.

### 4.6 Message Stream Encryption / Protocol Encryption (BEP-8 / MSE/PE)

- **Group:** Diffie–Hellman over the canonical **768-bit MSE prime** `P`
  (libtorrent's `pe_crypto.cpp` value — *not* MODP-1024), `G = 2`. Private
  exponent `Xa` is 160-bit random; `Ya = G^Xa mod P` and `S = Yb^Xa mod P` are
  encoded as **96-byte big-endian, zero-padded** (the `S` form is the classic
  interop pitfall — a trimmed `S` mismatches libtorrent's keys; we always pad).
- **Initiator (outbound):**
  1. `Ya ‖ PadA` (PadA 0–512 random).
  2. Recv `Yb` (first 96 bytes) `‖ PadB`(discard); compute `S`.
  3. `HASH('req1',S)` (20) `‖ (HASH('req2',SKEY) xor HASH('req3',S))` (20)
     `‖ ENCRYPT_A( VC ‖ crypto_provide ‖ len(PadC) ‖ PadC ‖ len(IA) ‖ IA )`.
     `SKEY` = 20-byte info-hash; `crypto_provide` = `00000003` (RC4|plaintext) for
     `.enabled`, `00000002` (RC4 only) for `.required`; PadC = 0; **IA = the
     68-byte BT handshake** sent as the initial payload. `ENCRYPT_A` is RC4 with
     `keyA = HASH('keyA',S,SKEY)`.
  4. Recv B's reply, **resync on the keyB-encrypted VC** (= first 8 bytes of the
     keyB keystream after the 1024-byte discard) by searching a **bounded** window
     (≤640 bytes; fail cleanly if absent). Advance the recv cipher 8 bytes past the
     VC, then decrypt `crypto_select` (4) `‖ len(PadD)` (2) `‖ PadD`, then the
     ongoing payload, with `keyB = HASH('keyB',S,SKEY)`.
  5. `crypto_select == 0x02` → RC4 both ways (encrypt keyA, decrypt keyB);
     `0x01` → plaintext after the handshake; anything else → reject.
- **Responder (inbound):** mirrors the flow. Inbound connections are peeked
  (`Session.handleInbound`): a `\x13BitTorrent…` prefix → plaintext route;
  otherwise the responder reads `Ya`, replies `Yb ‖ PadB`, searches for
  `HASH('req1',S)`, matches the `req2 xor req3` selector against **all served
  info-hashes** to pick the SKEY, decrypts the keyA blob (recovering the IA = the
  peer's BT handshake), and replies `ENCRYPT_B( VC ‖ crypto_select ‖ len(PadD) )`.
  Under `.required` a plaintext-only offer is rejected.
- **RC4:** standard KSA+PRGA; **discard the first 1024 keystream bytes** of each
  key (keyA, keyB) before use. State is per-direction and applied to the exact
  in-order byte stream.
- **Policy & fallback.** `.disabled` = plaintext only. `.enabled` = try MSE
  outbound; on failure (timeout / VC-not-found / RST) record the address and redial
  **once** in plaintext (bounded — one fallback per address, via the
  `ManagedTorrent` dialer redial seam). `.required` = MSE only; no fallback, drop
  plaintext-only peers.
- **Hostile-input safety.** Every length/loop is bounded: VC/req1 search windows
  capped; `len(PadC)`/`len(PadD)` ≤ 512; `len(IA)` ≤ 68; `Yb` read exactly 96
  bytes under an 8 KiB total-buffer cap; the bignum `modPow` is total for any
  96-byte `Yb` (0, 1, P-1 included). The whole handshake runs under a
  cancellation-safe wall-clock timeout. Malformed input throws — never traps,
  hangs, or allocates unboundedly.

---

## 5. Concurrency model

- **Actors (serialize mutable state):** `Session` (top-level orchestrator,
  registry of torrents, config, event continuations), `ManagedTorrent`
  (per-torrent state of record + status), `PieceStore` (disk), `PeerConnection`
  (per-socket state), `PiecePicker` (selection state), `DHTNode`
  (routing table + in-flight lookups), `TrackerCoordinator`, `MetadataExchange`.
- **Sendable value types (immutable, freely shared):** everything in `Core`
  (`InfoHash`, `TorrentStatus`, `FileEntry`, `PeerInfo`, `TrackerInfo`,
  `SessionConfiguration`, `SessionEvent`, `TorrentMetainfo`, `MagnetLink`,
  `BlockRequest`, `Bitfield`, `PeerMessage`, `ResumeData`). All `: Sendable`.
- **Structured supervision.** `ManagedTorrent.run()` opens a
  `withTaskGroup`/`withThrowingTaskGroup` (or `withDiscardingTaskGroup` where
  results are not collected — **[VERIFY]** preferred) with child tasks:
  (1) tracker announce loop, (2) DHT peer-lookup loop (magnets/when peers low),
  (3) peer dialer (consumes discovered `PeerAddress`es, respects connection
  caps + `connectionSpeed`), (4) one task per live `PeerConnection`, (5) status
  ticker (~1 Hz, emits `.updated`), (6) resume snapshotter (on events/interval).
  Stopping a torrent cancels the group; cancellation propagates to
  `NWConnection`s (which are explicitly `.cancel()`-ed in `defer`/on cancel).
- **Cancellation discipline.** Every `NWConnection`/`NWListener` is owned by a
  task that `cancel()`s it on exit. `Session.shutdown()` cancels all managed
  torrents' groups, snapshots resume data, then returns. No detached tasks that
  outlive `Session`.
- **Back-pressure.** Peer→coordinator events flow over a bounded
  `AsyncStream`/`AsyncChannel` (newest-or-bounded buffering). Block writes to
  `PieceStore` are awaited (the actor serializes), naturally bounding in-flight
  disk work. Outbound request pipelining is capped per peer (`requestQueueSize` /
  per-peer cap) so we never enqueue unbounded requests.
- **Rate limiting.** A token-bucket `RateLimiter` (actor) per direction, global +
  optional per-torrent. Before a peer sends a `piece` (upload) or accepts a
  `piece` (download accounting), it `await limiter.consume(byteCount)` which
  suspends until tokens are available (refilled by a timer at the configured
  B/s). `0` = unlimited (fast path: no await). Local peers bypass when
  `limitLocalPeerRates == false` — relevant to the loopback self-test (keep it
  fast). **[VERIFY]** use `ContinuousClock`/`Duration` for refill timing.
- **No locks, no `DispatchQueue`, no `@unchecked Sendable`** except, if
  unavoidable, a single well-documented spot (none expected). `NWConnection`
  callbacks are bridged to async via `withCheckedContinuation` /
  `AsyncStream` adapters.

---

## 6. Disk storage model

- **Layout.** Single-file torrent → `saveDirectory/<name>`. Multi-file →
  `saveDirectory/<name>/<file path components…>`. Paths are validated to stay
  within the save directory (reject `..`/absolute components — security).
- **Sparse allocation.** On `prepare()`, create the directory tree and create
  each file at its final length via truncate (`FileHandle.truncate(atOffset:)`
  **[VERIFY]** API name) — APFS makes the unwritten regions sparse, so we don't
  pre-zero. No fallocate needed.
- **Piece ↔ file mapping.** The torrent is a single logical byte stream of length
  `totalLength`; piece *i* spans `[i*pieceLength, i*pieceLength + pieceSize(i))`.
  `MetainfoFile.offset` (precomputed) gives each file's absolute start. A block
  write/read at a global offset is split at file boundaries into per-file
  `(fileIndex, fileOffset, length)` slices; `PieceStore` opens a `FileHandle` per
  file (cached) and pread/pwrites each slice. The last piece and last file are
  short; the math handles partial final piece.
- **Partial-file allocation.** Files are full-size sparse from `prepare()`;
  "partial" is expressed by the bitfield + per-file completed-byte accounting, not
  by file size. `fileProgress()` computes completed bytes per file by intersecting
  completed pieces with each file's byte range (matches the bridge's
  `file_progress()` semantics feeding `FileEntry.completedBytes`/`progress`).
- **Recheck / verify.** `recheckAll()` reads every piece and SHA-1s it, building
  a fresh `Bitfield`; used by `forceRecheck` and to validate resume when the
  bitfield is suspect. Emits `.checkingFiles`/`.checkingResumeData` states +
  progress while running. A consistent resume bitfield skips this.
- **Atomic resume writes.** `ResumeData.encoded()` → `Data.write(to:[.atomic])`
  (temp file + rename) so a crash never leaves a torn resume file. The `Session`
  decides cadence (on pause, on completion, every ~30 s while active, on
  shutdown).
- **Relocate (`setLocation`).** Close handles, move the file subtree
  (`FileManager.moveItem`), reopen, update save path; no re-hash needed.
- **Delete (`removeTorrent(deletingFiles:true)`).** Remove the file subtree;
  `deletingFiles:false` leaves content, removes only resume/partfile bookkeeping.

---

## 7. Test plan

> Framework: **Swift Testing** (`import Testing`, `@Test`, `#expect`/
> `#require`, `@Suite`). All Slice A/B/C tests are **offline and deterministic**
> (no internet). Tag networked-localhost tests with a `.loopback` trait so CI can
> select them. The one real-network probe (the repo test magnet) is **manual /
> opt-in**, never in the default suite.

### 7.1 Offline deterministic unit tests

**Bencode**
- Round-trip: decode→encode of canonical fixtures yields identical bytes for
  already-sorted inputs; encode sorts keys; rejects leading-zero ints, `-0`,
  premature EOF, trailing data, bad lengths.
- `decodeWithSpans` returns the exact `info` byte range for a known `.torrent`.

**Hashing / InfoHash**
- **Known-answer:** SHA-1 of `"abc"` == `a9993e364706816aba3e25717850c26c9cd0d89d`.
- **Real info-hash:** build a tiny `.torrent` (via Creation), assert its
  `infoHash.hex` equals the SHA-1 of its raw `info` bytes computed independently;
  and assert `MagnetLink(uri: <repo test magnet>).infoHash.hex ==
  "5f342628f28f63fbf2f962e17ff6e8aff035d8ba"` (the published value from
  `MagnetForTesting.md`, lowercased). This pins parse + hashing to a real-world
  value without any network.

**Metainfo**
- Parse a committed fixture `.torrent` (single-file and multi-file): assert name,
  pieceLength, pieceCount, totalLength, file offsets, info-hash. Reject malformed
  (pieces length not %20, missing keys).

**Magnet**
- Parse the repo test magnet: 18 trackers, correct info-hash, display name
  decoded. Parse Base32 `btih`. Reject non-magnet / missing `xt`.

**Storage / piece map**
- For a synthetic 3-file torrent with known piece length, assert
  `fileRanges(forPiece:)` and the block-split-at-boundary logic produce correct
  `(file, offset, length)` slices, including the short last piece.
- `Bitfield` wire round-trip (bytes↔bits, spare-bit zeroing, `init(bytes:)`
  rejects nonzero spare bits).
- Write blocks for a small payload, `verifyPiece` passes; corrupt a byte,
  `verifyPiece` fails; `recheckAll` returns the right bitfield.

**Resume round-trip**
- `ResumeData` → `encoded()` → decode yields an equal value across every field
  (bitfield, limits, flags, queue position, trackers, metainfoBytes).
- Add-with-resume on a fully-complete store skips recheck and reports
  `.seeding`/100%.

**Creation → verify**
- `TorrentCreator` on a deterministic temp payload (mirror the bridge: 262144
  bytes, `mt19937` seed 42 — or any fixed bytes) produces a `.torrent` that
  `Metainfo` re-parses to the same info-hash; piece hashes match a `PieceStore`
  recheck of the same bytes. This is the create↔verify equivalence the self-test
  depends on.

**PiecePicker**
- Rarest-first: given availability counts, `nextRequests` prefers the rarest
  piece; never returns in-flight or owned blocks; respects pipeline depth;
  enters endgame and produces cancels when few blocks remain.

**PeerWire codecs (no sockets)**
- `Handshake` encode/decode round-trip, extension bit set, info-hash mismatch
  rejected.
- `PeerMessage` encode/decode round-trip for every id; `PeerMessageDecoder`
  reassembles messages from arbitrarily chunked byte streams (fuzz the split
  points).
- BEP-10 extended handshake + ut_metadata control-dict parsing (request/data/
  reject) round-trips; assembled metadata SHA-1 gate works.

**Trackers (no network)**
- BEP-23 compact-peer parsing: 6-byte and 18-byte records → correct
  `PeerAddress`es; legacy dict form parsed; failure/warning surfaced.
- BEP-15 UDP packet builders/parsers: connect & announce request bytes match the
  spec byte-for-byte (golden vectors); response parsing extracts interval/
  seeders/leechers/peers; transaction-id validation rejects mismatches.

**DHT (no network)**
- KRPC encode/decode for ping/find_node/get_peers/announce_peer (golden bencode).
- Compact node info (26B) + compact peer (6B) parsing.
- XOR distance + routing-table insert/closest-k ordering correctness.
- Iterative lookup convergence against an **in-memory mock transport** (a fake
  DHT cloud of nodes) — deterministic, no UDP.

### 7.2 Loopback integration test (no internet)

**`selfTest_loopback`** (tagged `.loopback`):
1. Write a fixed-bytes payload to a temp dir; `TorrentCreator.create()` →
   `.torrent` + magnet.
2. `Session A` (seed): `addTorrent(metainfoBytes:)` pointing at the source dir,
   `start: true`. It binds a listen socket on `127.0.0.1:<ephemeral>` and seeds.
3. `Session B` (leech): `addMagnet(magnet, saveDirectory: downloadDir,
   start: true)`. Feed B the seed's `127.0.0.1:<port>` peer directly (the
   self-test injects the peer, mirroring the bridge's `ConnectPeer`), so the test
   needs **no DHT/tracker network**.
4. Await completion (poll `status(for:)` / consume `events()` for `.finished`)
   within `timeout`.
5. Assert: B's downloaded bytes SHA-256 == source SHA-256; B reports `.seeding`/
   `progress==1`/`isSeed==true`; piece count and file layout match.

This is exactly the C++ `run_self_test` contract, native. `Session.runSelfTest`
wraps this so the CLI and the app can both invoke it; the test calls the same
code path and additionally asserts the byte equality.

**Magnet→metadata loopback** (`.loopback`): same as above but B starts from the
magnet with **no** injected metadata, only the injected peer; assert B fetches
metadata via ut_metadata (`.metadataReceived`) before downloading, then verifies
bytes. This exercises BEP-10/BEP-9 end-to-end offline.

**DHT loopback** (`.loopback`, best-effort): two `DHTNode`s on `127.0.0.1` with
one bootstrapping off the other; node A `announce_peer`s an info-hash, node B
`getPeers` finds A's advertised peer. If localhost-only DHT proves flaky, the
in-memory mock-transport lookup test (7.1) is the gating coverage and this is
marked non-gating.

### 7.3 Real-network smoke (manual, opt-in only)

`download_repoMagnet` (disabled by default, run by a human/CI flag): add the
`MagnetForTesting.md` magnet, expect metadata within N seconds. Never in the
default `swift test` run — it depends on public swarms.

---

## 8. Phased build slices

Each slice is a coherent, independently buildable+testable unit. An Implementor
takes one slice, lands all its files + tests, and the slice's **definition of
done** (DoD) command must pass. Slices share the single `TorrentKit` target;
later slices add files and may extend (not break) earlier public types.

### Slice A — Offline core (no networking)

**Modules:** `Core`, `Bencode`, `Hashing`, `Metainfo`, `Magnet`, `Storage`,
`Resume`, `Creation`.

**Files to create** (replace the matching placeholders):
- `Core/`: `InfoHash.swift`, `PeerID.swift`, `PeerAddress.swift`,
  `TorrentRunState.swift`, `TorrentStatus.swift`, `FileEntry.swift`,
  `PeerInfo.swift`, `TrackerInfo.swift`, `SessionConfiguration.swift`,
  `SessionEvent.swift`, `TorrentHandle.swift`, `TorrentKitError.swift`,
  `Bitfield.swift`, `BlockRequest.swift`.
- `Bencode/`: `BencodeValue.swift`, `BencodeDecoder.swift`,
  `BencodeEncoder.swift`, `BencodeErrors.swift`.
- `Hashing/`: `SHA1.swift`.
- `Metainfo/`: `TorrentMetainfo.swift`, `MetainfoFile.swift`,
  `MetainfoParser.swift`.
- `Magnet/`: `MagnetLink.swift`.
- `Storage/`: `PieceStore.swift`, `PieceFileMap.swift`.
- `Resume/`: `ResumeData.swift`.
- `Creation/`: `TorrentCreator.swift`.
- Tests under `Tests/TorrentKitTests/` per §7.1 (one suite file per module,
  e.g. `BencodeTests.swift`, `MetainfoTests.swift`, …) + committed fixtures under
  `Tests/TorrentKitTests/Fixtures/` (a small single-file and multi-file
  `.torrent`, the repo magnet string).

**Public types introduced:** all of `Core`, plus `Bencode`, `SHA1`,
`TorrentMetainfo`/`MetainfoFile`, `MagnetLink`, `PieceStore`/`Bitfield`,
`ResumeData`, `TorrentCreator`/`CreatedTorrent`.

**Tests:** §7.1 entirety except the PeerWire/Trackers/DHT subsections (those land
in B/C). Includes the info-hash known-answer pinned to the repo magnet, and the
create→reparse→recheck equivalence.

**DoD:** `cd TorrentKit && swift test` is fully green with **zero** networking
code and **zero** warnings under Swift 6 mode. No placeholder files remain for
Slice-A modules.

**Depends on:** nothing (the placeholders/scaffold only).

---

### Slice B — Peers + trackers + session (loopback self-test passes)

**Modules:** `PeerWire`, `Trackers`, `PiecePicker`, `Session` (TCP-wired, no DHT).

**Files to create:**
- `PeerWire/`: `Handshake.swift`, `PeerMessage.swift`,
  `PeerMessageDecoder.swift`, `PeerConnection.swift`, `ExtensionHandshake.swift`,
  `MetadataExchange.swift`, `PeerContext.swift`, `PeerFlags.swift` (if not in Core).
- `Trackers/`: `TrackerClient.swift`, `AnnounceRequest.swift`,
  `HTTPTrackerClient.swift`, `UDPTrackerClient.swift`, `TrackerCoordinator.swift`.
- `PiecePicker/`: `PiecePicker.swift`, `PeerToken.swift`.
- `Session/`: `Session.swift`, `ManagedTorrent.swift`, `PeerDialer.swift`,
  `RateLimiter.swift`, `ListenSocket.swift` (best-effort `NWListener`),
  `SelfTest.swift`.
- Tests: `PeerWireCodecTests.swift`, `TrackerCodecTests.swift`,
  `PiecePickerTests.swift`, `SelfTestLoopbackTests.swift` (the
  `selfTest_loopback` + magnet→metadata loopback, both `.loopback`-tagged).

**Public types introduced:** `Session` (full API surface §3), `SessionEvent`
already in Core, `QueueMove`, `ShareRules`, `SelfTestReport`. `PeerWire`,
`Trackers`, `PiecePicker` are mostly `internal`.

**Tests:** PeerWire/Tracker/PiecePicker offline codec tests (§7.1) + the
**loopback self-test** (§7.2) which is the headline gate: create→seed→download on
`127.0.0.1` with an injected peer, bytes verified. The magnet→metadata loopback
exercises BEP-10/BEP-9 without DHT (peer injected).

**DoD:** `cd TorrentKit && swift test` green including `.loopback` tests;
`swift run torrentkit-cli selftest` (after Slice D wires the CLI — for Slice B,
the loopback **test** is the gate) exits 0. Concretely for B:
`swift test --filter SelfTestLoopback` passes deterministically (run it ~10×; it
must not flake).

**Depends on:** Slice A (Core/Bencode/Metainfo/Magnet/Storage/Resume/Creation).

**Slice B implementation notes (as-built).**
- `Session` public API landed exactly as §3.1 (no deviation).
- Added one small Slice-A helper, `Bencode.decodePrefix(_:) -> (value, consumed)`,
  needed to split the trailing raw chunk from a BEP-9 `ut_metadata` `data`
  control dict (a bencoded dict immediately followed by raw bytes). Additive;
  existing Bencode tests stay green.
- **Liveness mechanisms** (so the loopback transfer can never wedge on a single
  raced wire message): optimistic `interested` (express interest as soon as we
  lack a piece, even before the peer's bitfield arrives), an extension-handshake
  *convergence* reply (a seed re-answers any re-received BEP-10 handshake so a
  magnet leech always learns `metadata_size`), a ~250 ms per-torrent request
  driver that re-pumps interest/requests (and re-drives BEP-9 metadata) so a lost
  wakeup never stalls, and bounded outbound-dial redial with backoff. The
  peer-feeding seam is `ManagedTorrent.offerPeers([PeerAddress])` (fed by
  trackers, the injected self-test peer, and—Slice C—DHT); the magnet metadata
  entry point is the BEP-10/BEP-9 path that, on assembly + SHA-1 match, calls
  `ManagedTorrent.metadataReceived(_:)`.
- **Loopback test execution:** `SelfTestLoopbackTests` is `@Suite(..., .serialized)`.
  The three integration tests each stand up multiple `Session`s with their own
  `NWListener`/`NWConnection` sockets; running them in parallel saturates the
  cooperative pool / Network.framework queues and can starve a receive callback.
  Serializing the suite (not weakening any assertion — each test still does a full
  real-TCP transfer + byte verification) makes the gate deterministic. Verified
  non-flaky over 40+ full-suite runs and 25+ `--filter SelfTestLoopback` runs.

---

### Slice C — DHT + magnet metadata (magnets resolve peers + metadata for real)

**Modules:** `DHT`, plus wiring ut_metadata/BEP-10 into the live magnet path in
`Session` (the codecs landed in B; C makes the *networked* magnet path real).

**Files to create:**
- `DHT/`: `DHTNode.swift`, `DHTNodeID.swift`, `RoutingTable.swift`,
  `KRPCMessage.swift`, `DHTTransport.swift` (protocol + `NWConnection` impl + an
  in-memory mock for tests), `DHTLookup.swift` (iterative get_peers).
- `Session/`: extend `ManagedTorrent` to start a DHT `getPeers` loop for magnets
  / low-peer torrents and feed the `PeerDialer`; share one `DHTNode` per `Session`.
- Tests: `DHTCodecTests.swift`, `DHTRoutingTableTests.swift`,
  `DHTLookupMockTests.swift` (iterative lookup over mock transport — gating),
  `DHTLoopbackTests.swift` (two nodes on localhost — best-effort, non-gating).

**Public types introduced:** `DHTNode`, `DHTNodeID` (public if the app wants DHT
status; otherwise internal — **[Decision]** keep `DHTNode` internal to `Session`,
expose only DHT *enablement* via `SessionConfiguration`).

**Tests:** §7.1 DHT subsection (all offline/mock, gating) + §7.2 DHT loopback
(best-effort). After C, the magnet→metadata loopback can additionally run with
DHT discovery instead of peer injection on localhost (best-effort).

**DoD:** `cd TorrentKit && swift test` green (DHT codec/routing/mock-lookup
gating; localhost DHT loopback may be skipped/non-gating if flaky). Optionally,
the manual `swift run torrentkit-cli download <repo-magnet>` resolves metadata
against the real swarm (manual, not CI).

**Depends on:** Slice B (Session/PeerWire — DHT feeds peers into the existing
peer path).

---

### Slice D — CLI + app integration (delete the C++ bridge)

**Two parts:** (D1) finish `torrentkit-cli`; (D2) wire TorrentKit into the
QBTSwift app and delete libtorrent.

**Files to create:**
- `Sources/torrentkit-cli/`: `main.swift` (replace placeholder),
  `Commands.swift` (selftest/download/seed/create subcommands), `Output.swift`
  (status line rendering). Uses `Session` only.
- **App target** (`QBTSwift/QBTSwift/TorrentEngine/`):
  - `TorrentKit/TorrentKitTorrentEngine.swift` — `actor` or `final class`
    implementing `TorrentEngineServicing` + `TorrentSessionSettingsApplying` by
    delegating to a `TorrentKit.Session`. Holds the torrent registry the way
    `LibtorrentTorrentEngine` does (order, removed set, continuations), but the
    heavy lifting is in `Session`.
  - `TorrentKit/TorrentKitMapping.swift` — pure functions mapping
    `TorrentKit.TorrentStatus → TorrentSnapshot`, `SessionEvent →
    TorrentEngineEvent`, app `TorrentSessionSettings → SessionConfiguration`,
    `TorrentID ⇄ InfoHash`, `TorrentContentPriority ⇄ FilePriority`,
    `TorrentQueueMove → QueueMove`, `TorrentShareRuleSnapshot → ShareRules`.
    Mirrors `LibtorrentEventMapper` field-for-field (state derivation, forced
    states, ETA, ratio, queue 1-based, etc.).
- **Tests (app target):** `TorrentKitTorrentEngineTests.swift`,
  `TorrentKitMappingTests.swift` (replace/augment the libtorrent ones), covering
  the same behaviors `LibtorrentTorrentEngineTests` covered (add/start/force/
  stop/remove/queue/limits/snapshot/refresh/events). Add a real loopback
  self-test test that runs `Session.runSelfTest` through the engine.

**Public types introduced:** none in TorrentKit (CLI uses existing API). App gets
`TorrentKitTorrentEngine`.

**Integration & teardown checklist (exact):**

*Delete (app target):*
- `QBTSwift/QBTSwift/TorrentEngine/Libtorrent/CBridge/QBTLibtorrentCBridge.h`
- `QBTSwift/QBTSwift/TorrentEngine/Libtorrent/CBridge/QBTLibtorrentCBridge.cpp`
- `QBTSwift/QBTSwift/TorrentEngine/Libtorrent/CBridge/module.modulemap`
- `QBTSwift/QBTSwift/TorrentEngine/Libtorrent/LibtorrentNativeBridge.swift`
- `QBTSwift/QBTSwift/TorrentEngine/Libtorrent/LibtorrentTorrentEngine.swift`
- `QBTSwift/QBTSwift/TorrentEngine/Libtorrent/LibtorrentDownloader.swift`
- Remove the now-dead `LibtorrentDownloading` protocol + `LibtorrentEventMapper`
  (both live in `LibtorrentTorrentEngine.swift`) and the
  `LibtorrentBridgeError`/`QBTLibtorrentCBridge` import sites.
- Delete the matching tests:
  `QBTSwift/QBTSwiftTests/TorrentEngine/LibtorrentTorrentEngineTests.swift`,
  `QBTSwift/QBTSwiftTests/TorrentEngine/LibtorrentDownloaderTests.swift`.
- (The `.DS_Store` under `Libtorrent/` and the empty `Libtorrent/` dir go too.)

*Strip from `QBTSwift.xcodeproj/project.pbxproj`* (4 XCBuildConfiguration blocks:
QBTSwift Debug/Release at the **target** level — ids `17B42837…`/`17B42838…` —
and both QBTSwiftTests configs `17B4283A…`/`17B4283B…`):
- `HEADER_SEARCH_PATHS`: remove the three libtorrent/boost entries
  (`/opt/homebrew/include`, `/opt/homebrew/opt/libtorrent-rasterbar/include`,
  `/opt/homebrew/opt/boost/include`). If only `$(inherited)` remains, drop the
  key.
- `LIBRARY_SEARCH_PATHS`: remove `/opt/homebrew/opt/libtorrent-rasterbar/lib`;
  drop the key if only `$(inherited)` remains.
- `OTHER_LDFLAGS`: remove `-ltorrent-rasterbar`; drop the key if only
  `$(inherited)` remains.
- `SWIFT_INCLUDE_PATHS`: remove
  `$(SRCROOT)/QBTSwift/TorrentEngine/Libtorrent/CBridge` from the QBTSwift target
  configs **and** both QBTSwiftTests configs (all four set it).
- Leave `CLANG_CXX_LANGUAGE_STANDARD`, `ENABLE_*_NETWORK_CONNECTIONS`,
  `ENABLE_APP_SANDBOX`, entitlements untouched (TorrentKit needs outbound network;
  the app already grants it).

*Add the local SwiftPM package to the Xcode project.* This project uses
`PBXFileSystemSynchronizedRootGroup` (objectVersion 100, Xcode 27). To add a
**local** package, the modern, correct mechanism is an
**`XCLocalSwiftPackageReference`** object plus an `XCSwiftPackageProductDependency`
and a `PBXBuildFile` linking the `TorrentKit` library product into the app
target's `Frameworks` build phase. Precise edits:
1. Add a `PBXFileReference`/group entry is *not* needed for the package itself;
   instead add to `PBXProject.packageReferences` an
   `XCLocalSwiftPackageReference` with `relativePath = TorrentKit` (the package
   sits at `QBTSwift/TorrentKit`, sibling of `QBTSwift/QBTSwift`).
2. Add an `XCSwiftPackageProductDependency` `{ productName = TorrentKit; }`
   (no `package` field is required for local refs, but Xcode writes one pointing
   at the `XCLocalSwiftPackageReference` — match Xcode's output).
3. Add a `PBXBuildFile` `{ productRef = <the XCSwiftPackageProductDependency>; }`
   and list it in the QBTSwift target's `PBXFrameworksBuildPhase`
   (`17B42810…` files array).
4. Add the product dependency to the QBTSwift `PBXNativeTarget`'s
   `packageProductDependencies` array.
- **Recommended approach:** do this **through Xcode's UI** (File → Add Package
  Dependencies → Add Local… → select `TorrentKit`, then add the `TorrentKit`
  library to the QBTSwift target's "Frameworks, Libraries, and Embedded Content").
  Xcode writes the four objects above correctly for objectVersion 100. Hand-
  editing the pbxproj is error-prone with the synchronized-root-group format;
  prefer the UI, commit, and the Reviewer diffs the resulting pbxproj. If the UI
  is unavailable to an Implementor, **[VERIFY]** the exact object shapes against a
  scratch project before hand-editing. The deployment target (macOS 26.5) ≥ the
  package's (macOS 26), so resolution is compatible.

*Rewire `AppEnvironment.live`* (`QBTSwift/QBTSwift/App/AppEnvironment.swift`):
- Replace `let torrentEngine = LibtorrentTorrentEngine(downloader: LibtorrentDownloader())`
  with `let torrentEngine = TorrentKitTorrentEngine(configuration: .default)`
  (or an async factory — `AppEnvironment.live` is a static let; if engine init
  becomes `async`, introduce an `async` factory and adjust the call site;
  **[VERIFY]** whether `Session.init` should be `async`). Keep
  `sessionSettingsApplier: torrentEngine`.
- `import TorrentKit` where the adapter/mapping live; remove
  `import QBTLibtorrentCBridge` everywhere.

**DoD:**
- `cd TorrentKit && swift test` green (unchanged).
- `swift run torrentkit-cli selftest` exits 0 (byte-verified).
- App builds with no libtorrent/boost linkage:
  `xcodebuild -project QBTSwift/QBTSwift.xcodeproj -scheme QBTSwift
  -destination 'platform=macOS' build` succeeds; `otool -L` on the built app
  shows **no** `libtorrent-rasterbar`/boost dylibs.
- App test suite green: `xcodebuild test -scheme QBTSwift
  -destination 'platform=macOS'` (the new `TorrentKitTorrentEngineTests` +
  existing non-libtorrent tests).
- Grep proves removal: `grep -ri 'libtorrent\|torrent-rasterbar\|boost' QBTSwift/`
  returns nothing in source/build settings.

**Depends on:** Slices A–C (the full engine + CLI).

---

## 9. Risks & open questions (for the orchestrator)

1. **`Session.init` sync vs async.** Binding a listen socket / DHT may want
   `async`. `AppEnvironment.live` is a `static let` (sync). **Question:** OK to
   introduce an async engine factory (defer socket/DHT start to first use, keep
   `init` sync), or restructure `AppEnvironment.live` to async? *Recommendation:*
   keep `init` sync, lazily start networking on first add/`apply`.

2. **Selective file download / priorities.** The app models `FilePriority`
   (`doNotDownload`…`maximum`) and the bridge reported per-file priority (always
   `"normal"` in practice). **Question:** is real selective download required for
   parity, or is "all files, priority echoed as normal" acceptable for v1?
   *Recommendation:* v1 downloads all files; store+echo priority; implement
   `.doNotDownload` skipping as a fast-follow. Flagging this so the Reviewer
   doesn't treat missing selective-download as a defect.

3. **Proxy support.** The config carries SOCKS5/HTTP proxy (app Preferences UI).
   Honoring proxies for `NWConnection` peer/DHT/UDP-tracker traffic and
   `URLSession` HTTP trackers is real work. **Question:** must v1 proxy peer
   traffic, or is `.none` fully supported + proxy accepted-but-best-effort
   acceptable? *Recommendation:* full `URLSession` proxy for HTTP trackers is
   easy; proxying raw `NWConnection`/UDP is a later enhancement — accept the
   setting, document the limitation.

4. **Incoming connections under App Sandbox.** The app is sandboxed with
   `ENABLE_INCOMING_NETWORK_CONNECTIONS = YES`, but no port mapping (we dropped
   UPnP/NAT-PMP). Inbound peers are best-effort and irrelevant to downloads.
   **Confirm** that's acceptable (it matches the stated scope).

5. **Resume-data format ownership.** We define our own bencode resume format
   (libtorrent's is gone). Existing users' stored `resumeData` (libtorrent
   format) will be **unreadable** by TorrentKit. **Question:** is a one-time
   "ignore old resume, recheck from files" fallback acceptable on first launch
   after the swap? *Recommendation:* yes — on undecodable resume, fall back to
   recheck-from-disk; never crash.

6. **Self-test payload determinism.** The C++ self-test uses `mt19937` seed 42 →
   262144 bytes. TorrentKit's self-test can use **any** fixed payload (we only
   need internal create↔download equivalence, not byte-compat with libtorrent).
   *Decision needed only if* you want byte-identical artifacts to the old self-
   test (we don't think you do). *Recommendation:* use a simple deterministic
   pattern; don't reproduce mt19937.

7. **CLI argument parsing dependency.** TorrentKit is dependency-free. The CLI
   can hand-roll arg parsing. **Question:** acceptable, or do you want
   `swift-argument-parser` as an executable-only dependency? *Recommendation:*
   hand-roll (keeps the package self-contained).

8. **Per-torrent vs global rate limiting interaction.** `setTorrentLimits`
   (per torrent) + `SessionConfiguration` (global) compose. *Recommendation:*
   hierarchical token buckets (peer → torrent → session); document precedence
   (most-restrictive wins). Confirm this matches the app's mental model.

9. **`distributed_copies` fidelity.** The bridge reported libtorrent's
   `distributed_copies`. TorrentKit can compute an approximation
   (min piece availability + fractional), or report `progress`-derived as the
   adapter already falls back to. *Recommendation:* compute real availability-
   based distributed copies from peer bitfields; acceptable to approximate in v1.

10. **pbxproj editing mechanism.** Strong recommendation to add the local package
    via **Xcode UI** (Slice D) rather than hand-editing the
    `PBXFileSystemSynchronizedRootGroup`-format pbxproj. **Question:** will an
    Implementor have interactive Xcode access in Slice D, or must this be
    scripted? If scripted, allocate extra review time and a scratch-project
    reference for the exact object shapes.
```
