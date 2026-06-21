//
//  Output.swift
//  torrentkit-cli
//
//  Terminal output helpers: byte/rate/duration formatting and a single-line,
//  in-place status renderer for the `download`/`seed` commands.
//

import Foundation
import TorrentKit

/// Stateless rendering helpers shared by the subcommands.
enum Output {
    /// Writes a line to standard error (diagnostics / progress), flushed.
    static func note(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }

    /// Writes a line to standard output (results), flushed.
    static func line(_ message: String) {
        FileHandle.standardOutput.write(Data((message + "\n").utf8))
    }

    /// Rewrites the current terminal line in place with `text` (carriage return,
    /// no newline) so a live status updates without scrolling.
    static func status(_ text: String) {
        FileHandle.standardError.write(Data(("\r\u{1B}[2K" + text).utf8))
    }

    /// Ends an in-place status region with a newline.
    static func endStatus() {
        FileHandle.standardError.write(Data("\n".utf8))
    }

    // MARK: - Formatting

    /// Human-readable byte count (binary units), e.g. `4.0 MiB`.
    static func bytes(_ value: Int64) -> String {
        let units = ["B", "KiB", "MiB", "GiB", "TiB", "PiB"]
        var amount = Double(max(0, value))
        var unit = 0
        while amount >= 1024, unit < units.count - 1 {
            amount /= 1024
            unit += 1
        }
        if unit == 0 {
            return "\(Int(amount)) \(units[unit])"
        }
        return String(format: "%.1f %@", amount, units[unit])
    }

    /// Human-readable transfer rate, e.g. `2.4 MiB/s`.
    static func rate(_ bytesPerSecond: Int64) -> String {
        "\(bytes(bytesPerSecond))/s"
    }

    /// Percentage with one decimal, e.g. `73.4%`.
    static func percent(_ fraction: Double) -> String {
        let clamped = min(max(fraction, 0), 1)
        return String(format: "%.1f%%", clamped * 100)
    }

    /// A coarse ETA string (`--` when unknown), e.g. `3m12s`.
    static func eta(totalDone: Int64, totalWanted: Int64, downloadRate: Int64) -> String {
        guard totalWanted > totalDone, downloadRate > 0 else { return "--" }
        let remaining = Double(totalWanted - totalDone) / Double(downloadRate)
        return duration(seconds: remaining)
    }

    /// Formats a `Duration` as a compact human string.
    static func duration(_ duration: Duration) -> String {
        let seconds = Double(duration.components.seconds)
            + Double(duration.components.attoseconds) / 1e18
        return self.duration(seconds: seconds)
    }

    /// Formats a seconds count as `1h02m`, `3m12s`, or `0.85s`.
    static func duration(seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "--" }
        if seconds < 1 {
            return String(format: "%.2fs", seconds)
        }
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%dh%02dm", hours, minutes)
        }
        if minutes > 0 {
            return String(format: "%dm%02ds", minutes, secs)
        }
        return "\(secs)s"
    }

    /// Renders the live one-line status for an active transfer.
    static func transferLine(_ status: TorrentStatus) -> String {
        let name = status.name.isEmpty ? status.infoHash.hex : status.name
        let truncated = name.count > 40 ? String(name.prefix(39)) + "…" : name
        let etaText = eta(
            totalDone: status.totalDone,
            totalWanted: status.totalWanted,
            downloadRate: status.downloadRate
        )
        return """
        \(truncated) │ \(percent(status.progress)) │ \
        ↓\(rate(status.downloadRate)) ↑\(rate(status.uploadRate)) │ \
        peers \(status.numPeers) (seeds \(status.numSeeds)) │ \
        ETA \(etaText)
        """
    }
}
