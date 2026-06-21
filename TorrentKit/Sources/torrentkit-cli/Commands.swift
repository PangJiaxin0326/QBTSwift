//
//  Commands.swift
//  torrentkit-cli
//
//  The subcommands (`selftest`, `download`, `seed`, `create`) implemented over the
//  public `TorrentKit.Session` API only. Arguments are parsed by hand to keep the
//  package dependency-free.
//

import Foundation
import TorrentKit

/// An error that aborts a command with a usage / runtime message.
struct CLIError: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}

/// A minimal positional + flag/option argument scanner for one subcommand.
struct ArgumentScanner {
    private var positionals: [String] = []
    private var options: [String: String] = [:]
    private var flags: Set<String> = []

    /// Parses `arguments` (already excluding the program + subcommand) given the
    /// set of options that take a value; everything else starting with `--` is a
    /// boolean flag, and bare tokens are positionals.
    init(_ arguments: [String], valueOptions: Set<String>) throws {
        var index = 0
        while index < arguments.count {
            let token = arguments[index]
            if token.hasPrefix("--") {
                let name = String(token.dropFirst(2))
                if valueOptions.contains(name) {
                    guard index + 1 < arguments.count else {
                        throw CLIError(message: "Option --\(name) requires a value.")
                    }
                    options[name] = arguments[index + 1]
                    index += 2
                } else {
                    flags.insert(name)
                    index += 1
                }
            } else {
                positionals.append(token)
                index += 1
            }
        }
    }

    func positional(_ at: Int) -> String? {
        at < positionals.count ? positionals[at] : nil
    }

    func option(_ name: String) -> String? { options[name] }
    func flag(_ name: String) -> Bool { flags.contains(name) }
}

/// Namespace for the subcommand entry points.
enum Commands {
    // MARK: - selftest

    /// Runs the loopback create→seed→download→verify self-test and prints a
    /// byte-verified report. Exits 0 on success, 1 on verification/timeout failure.
    static func selftest(_ arguments: [String]) async -> Int32 {
        let scanner: ArgumentScanner
        do {
            scanner = try ArgumentScanner(arguments, valueOptions: ["root", "timeout"])
        } catch {
            Output.note("error: \(error)")
            return 2
        }

        let root: URL
        if let rootPath = scanner.option("root") {
            root = URL(fileURLWithPath: rootPath, isDirectory: true)
        } else {
            root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        }
        let timeout = Duration.seconds(parseTimeout(scanner.option("timeout")) ?? 60)

        Output.note("Running TorrentKit self-test (loopback, offline)…")
        do {
            let session = try await Session(configuration: .default)
            let report = try await session.runSelfTest(root: root, timeout: timeout)
            await session.shutdown()

            Output.line("Self-test PASSED")
            Output.line("  info-hash:     \(report.infoHash.hex)")
            Output.line("  magnet:        \(report.magnet)")
            Output.line("  bytes verified: \(report.bytesVerified) (\(Output.bytes(report.bytesVerified)))")
            Output.line("  sha-256:       \(report.sha256Hex)")
            Output.line("  duration:      \(Output.duration(report.duration))")
            return 0
        } catch {
            Output.line("Self-test FAILED: \(describe(error))")
            return 1
        }
    }

    // MARK: - download

    /// Downloads a magnet or `.torrent`, printing a live status line until the
    /// transfer completes or the timeout elapses.
    static func download(_ arguments: [String]) async -> Int32 {
        let scanner: ArgumentScanner
        do {
            scanner = try ArgumentScanner(arguments, valueOptions: ["save", "timeout"])
        } catch {
            Output.note("error: \(error)")
            return 2
        }

        guard let source = scanner.positional(0) else {
            Output.note("usage: torrentkit-cli download <magnet|file.torrent> [--save <dir>] [--timeout <s>] [--no-dht]")
            return 2
        }

        let saveDirectory: URL
        if let savePath = scanner.option("save") {
            saveDirectory = URL(fileURLWithPath: savePath, isDirectory: true)
        } else {
            saveDirectory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
                .appendingPathComponent("downloads", isDirectory: true)
        }
        let timeoutSeconds = parseTimeout(scanner.option("timeout")) ?? 600
        let enableDHT = !scanner.flag("no-dht")

        do {
            try FileManager.default.createDirectory(at: saveDirectory, withIntermediateDirectories: true)
        } catch {
            Output.note("error: cannot create save directory: \(error.localizedDescription)")
            return 2
        }

        var config = SessionConfiguration.default
        config.enableDHT = enableDHT

        do {
            let session = try await Session(configuration: config)
            let handle = try await addSource(source, to: session, saveDirectory: saveDirectory)
            Output.note("Added \(handle.infoHash.hex); saving to \(saveDirectory.path)")
            if enableDHT == false {
                Output.note("DHT disabled (--no-dht); relying on trackers / embedded peers only.")
            }

            let succeeded = await awaitDownload(
                session: session,
                handle: handle,
                timeoutSeconds: Double(timeoutSeconds)
            )
            await session.shutdown()

            if succeeded {
                Output.line("Download complete.")
                return 0
            }
            Output.line("Download did not complete within \(timeoutSeconds)s.")
            return 1
        } catch {
            Output.line("Download FAILED: \(describe(error))")
            return 1
        }
    }

    // MARK: - seed

    /// Creates a torrent from `path` and seeds it on a loopback-capable session,
    /// printing the magnet and a live seeding status line until interrupted.
    static func seed(_ arguments: [String]) async -> Int32 {
        let scanner: ArgumentScanner
        do {
            scanner = try ArgumentScanner(arguments, valueOptions: ["tracker"])
        } catch {
            Output.note("error: \(error)")
            return 2
        }

        guard let path = scanner.positional(0) else {
            Output.note("usage: torrentkit-cli seed <path> [--tracker <url>]")
            return 2
        }
        let contentURL = URL(fileURLWithPath: path)
        let trackers = scanner.option("tracker").map { [$0] } ?? []

        do {
            let creator = TorrentCreator(contentURL: contentURL, trackers: trackers)
            let created = try await creator.create()

            var config = SessionConfiguration.default
            config.allowIncomingConnections = true
            let session = try await Session(configuration: config)

            // Seed from the content's parent directory so the engine finds the
            // existing bytes on disk.
            let saveDirectory = contentURL.deletingLastPathComponent()
            let handle = try await session.addTorrent(
                metainfoBytes: created.bencoded,
                saveDirectory: saveDirectory,
                displayName: created.metainfo.name,
                start: true,
                resumeData: nil
            )
            // Verify the existing bytes so the session reports as a complete seed.
            try await session.forceRecheck(handle)

            Output.line("Seeding \(created.metainfo.name) (\(Output.bytes(created.metainfo.totalLength)))")
            Output.line("  info-hash: \(created.metainfo.infoHash.hex)")
            Output.line("  magnet:    \(created.magnet.rawURI)")
            Output.note("Press Ctrl-C to stop seeding.")

            // Keep seeding, refreshing the status line, until interrupted.
            while !Task.isCancelled {
                let status = try await session.status(for: handle)
                Output.status(Output.transferLine(status))
                try? await Task.sleep(for: .seconds(1))
            }
            await session.shutdown()
            return 0
        } catch {
            Output.line("Seed FAILED: \(describe(error))")
            return 1
        }
    }

    // MARK: - create

    /// Creates a `.torrent` from `path` and writes it to `--out` (or `<name>.torrent`).
    static func create(_ arguments: [String]) async -> Int32 {
        let scanner: ArgumentScanner
        do {
            scanner = try ArgumentScanner(arguments, valueOptions: ["out", "tracker"])
        } catch {
            Output.note("error: \(error)")
            return 2
        }

        guard let path = scanner.positional(0) else {
            Output.note("usage: torrentkit-cli create <path> [--out <file>] [--tracker <url>]")
            return 2
        }
        let contentURL = URL(fileURLWithPath: path)
        let trackers = scanner.option("tracker").map { [$0] } ?? []

        let outURL: URL
        if let out = scanner.option("out") {
            outURL = URL(fileURLWithPath: out)
        } else {
            outURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
                .appendingPathComponent(contentURL.lastPathComponent)
                .appendingPathExtension("torrent")
        }

        do {
            let creator = TorrentCreator(contentURL: contentURL, trackers: trackers)
            let created = try await creator.create()
            try Data(created.bencoded).write(to: outURL, options: [.atomic])

            Output.line("Created \(outURL.path)")
            Output.line("  name:      \(created.metainfo.name)")
            Output.line("  info-hash: \(created.metainfo.infoHash.hex)")
            Output.line("  size:      \(Output.bytes(created.metainfo.totalLength))")
            Output.line("  pieces:    \(created.metainfo.pieceCount) × \(Output.bytes(Int64(created.metainfo.pieceLength)))")
            Output.line("  magnet:    \(created.magnet.rawURI)")
            return 0
        } catch {
            Output.line("Create FAILED: \(describe(error))")
            return 1
        }
    }

    // MARK: - Helpers

    /// Adds a magnet URI or `.torrent` file path to the session.
    private static func addSource(
        _ source: String,
        to session: Session,
        saveDirectory: URL
    ) async throws -> TorrentHandle {
        if source.lowercased().hasPrefix("magnet:") {
            let magnet = try MagnetLink(uri: source)
            return try await session.addMagnet(
                magnet,
                saveDirectory: saveDirectory,
                displayName: nil,
                start: true,
                resumeData: nil
            )
        }
        let fileURL = URL(fileURLWithPath: source)
        return try await session.addTorrentFile(
            at: fileURL,
            saveDirectory: saveDirectory,
            displayName: nil,
            start: true,
            resumeData: nil
        )
    }

    /// Polls status until the torrent is a complete seed or the timeout elapses,
    /// rendering a live status line. Returns `true` on completion.
    private static func awaitDownload(
        session: Session,
        handle: TorrentHandle,
        timeoutSeconds: Double
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(timeoutSeconds))
        var completed = false
        while clock.now < deadline, !Task.isCancelled {
            guard let status = try? await session.status(for: handle) else { break }
            Output.status(Output.transferLine(status))
            if status.isSeed && status.progress >= 1.0 {
                completed = true
                break
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        Output.endStatus()
        return completed
    }

    /// Parses a timeout token (seconds) tolerantly.
    private static func parseTimeout(_ token: String?) -> Int? {
        guard let token, let value = Int(token), value > 0 else { return nil }
        return value
    }

    /// Renders an error for terminal output, preferring TorrentKit's typed messages.
    private static func describe(_ error: any Error) -> String {
        if let kitError = error as? TorrentKitError {
            return String(describing: kitError)
        }
        return error.localizedDescription
    }
}
