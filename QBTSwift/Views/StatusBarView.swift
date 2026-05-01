import SwiftUI

struct StatusBarView: View {
    let summary: SessionSummary
    let statusMessage: String?
    let errorMessage: String?

    init(summary: SessionSummary, statusMessage: String? = nil, errorMessage: String? = nil) {
        self.summary = summary
        self.statusMessage = statusMessage
        self.errorMessage = errorMessage
    }

    var body: some View {
        HStack(spacing: 16) {
            Label("\(summary.torrentCount) torrents", systemImage: "tray.full")
            Label("\(summary.activeCount) active", systemImage: "bolt")

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else if let statusMessage {
                Label(statusMessage, systemImage: "checkmark.circle")
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer()

            Label(TransferFormatters.rate(summary.downloadRateBytesPerSecond), systemImage: "arrow.down")
            Label(TransferFormatters.rate(summary.uploadRateBytesPerSecond), systemImage: "arrow.up")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
    }
}
