import SwiftUI

/// A single Beam-style transfer card: status chip, name, live rate, a tinted
/// progress bar, and a `status · context` sub-line (guide §6).
struct TransferRow: View {
    let torrent: TorrentSnapshot

    var body: some View {
        HStack(spacing: 13) {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(torrent.statusTint.opacity(0.15))
                .frame(width: 34, height: 34)
                .overlay {
                    Image(systemName: torrent.statusGlyph)
                        .foregroundStyle(torrent.statusTint)
                }

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(torrent.name)
                        .fontWeight(.semibold)
                        .lineLimit(1)

                    Spacer(minLength: 8)

                    Text(torrent.rightMeta)
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(torrent.statusTint)
                        .monospacedDigit()
                }

                ProgressView(value: torrent.displayProgress)
                    .progressViewStyle(.linear)
                    .tint(torrent.statusTint)
                    .animation(.easeInOut(duration: 0.6), value: torrent.displayProgress)

                HStack(spacing: 6) {
                    Text(torrent.statusLabel)
                        .foregroundStyle(torrent.statusTint)
                        .fontWeight(.semibold)

                    Text("·")

                    Text(torrent.subMeta)
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(torrent.name)
        .accessibilityValue("\(torrent.statusLabel), \(TransferFormatters.progress(torrent.displayProgress)), \(torrent.subMeta)")
    }
}

#Preview {
    List {
        ForEach(TorrentSnapshot.previewTorrents) { torrent in
            TransferRow(torrent: torrent)
        }
    }
    .frame(width: 420, height: 220)
}
