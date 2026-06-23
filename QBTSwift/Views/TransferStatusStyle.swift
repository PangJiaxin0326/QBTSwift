import SwiftUI

/// Beam-style per-status visual vocabulary for a transfer.
///
/// Centralizes the tint / glyph / label logic that the card row, the inspector
/// pill, and the progress bars all share, so the palette stays consistent.
extension TorrentSnapshot {
    /// One semantic accent color per status (guide §13 — status pill / progress tint).
    var statusTint: Color {
        if isErrored {
            return .red
        }

        if state.isChecking || state == .moving {
            return .orange
        }

        if isDone {
            return .green
        }

        if state.isUploading {
            return .green
        }

        if state.isStopped || state.isStalled || isQueued {
            return .secondary
        }

        if state.isDownloading && isRunning {
            return .blue
        }

        return .secondary
    }

    /// SF Symbol shown inside the row's status chip.
    var statusGlyph: String {
        if isErrored {
            return "xmark.circle"
        }

        if isDone {
            return "checkmark.circle"
        }

        return state.systemImage
    }

    /// Done-aware status label ("Completed" for a finished, idle torrent).
    var statusLabel: String {
        isDone && state.isUploading == false
            ? TorrentState.stoppedUploading.displayName
            : state.displayName
    }

    /// Right-aligned headline metric in a row — the dominant live rate, or a dash.
    var rightMeta: String {
        if state.isDownloading && downloadRateBytesPerSecond > 0 {
            return "↓ " + TransferFormatters.rate(downloadRateBytesPerSecond)
        }

        if (state.isUploading || isDone) && uploadRateBytesPerSecond > 0 {
            return "↑ " + TransferFormatters.rate(uploadRateBytesPerSecond)
        }

        return "—"
    }

    /// Secondary context line shown beneath the status label.
    var subMeta: String {
        if state.isDownloading && isRunning && isDone == false {
            let progress = "\(TransferFormatters.byteCount(completedBytes)) of \(TransferFormatters.byteCount(originalSizeBytes))"
            if let eta, eta.isFinite {
                return progress + " · " + TransferFormatters.eta(eta)
            }

            return progress
        }

        if state.isUploading || isDone {
            return "ratio " + TransferFormatters.ratio(ratio) + " · " + TransferFormatters.byteCount(originalSizeBytes)
        }

        return TransferFormatters.byteCount(originalSizeBytes)
    }

    private var isQueued: Bool {
        state == .queuedDownloading || state == .queuedUploading
    }
}
