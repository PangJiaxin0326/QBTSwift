import SwiftUI

struct TransferListView: View {
    let torrents: [TorrentSnapshot]
    @Binding var selection: Set<TorrentID>
    @Binding var sortOrder: [KeyPathComparator<TorrentSnapshot>]
    let visibleColumns: Set<TransferListColumn>

    var body: some View {
        Table(torrents, selection: $selection, sortOrder: $sortOrder) {
            Group {
                if visibleColumns.contains(.queue) {
                    TableColumn("#", value: \TorrentSnapshot.queueSortValue) { torrent in
                        actionCell(for: torrent) {
                            if let position = torrent.queue.position {
                                Text(position, format: .number)
                                    .monospacedDigit()
                            } else {
                                placeholderText
                            }
                        }
                    }
                    .width(min: 42, ideal: 48)
                }

                if visibleColumns.contains(.name) {
                    TableColumn("Name", value: \TorrentSnapshot.name) { torrent in
                        actionCell(for: torrent) {
                            HStack(spacing: 8) {
                                Image(systemName: iconName(for: torrent))
                                    .foregroundStyle(iconStyle(for: torrent))

                                Text(torrent.name)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .width(min: 260, ideal: 360)
                }

                if visibleColumns.contains(.size) {
                    TableColumn("Size", value: \TorrentSnapshot.originalSizeBytes) { torrent in
                        actionCell(for: torrent) {
                            Text(TransferFormatters.byteCount(torrent.originalSizeBytes))
                                .monospacedDigit()
                        }
                    }
                    .width(min: 90, ideal: 110)
                }

                if visibleColumns.contains(.progress) {
                    TableColumn("Done", value: \TorrentSnapshot.displayProgress) { torrent in
                        actionCell(for: torrent) {
                            Text(TransferFormatters.progress(torrent.displayProgress))
                                .monospacedDigit()
                        }
                    }
                    .width(min: 70, ideal: 80)
                }

                if visibleColumns.contains(.status) {
                    TableColumn("Status", value: \TorrentSnapshot.stateSortName) { torrent in
                        actionCell(for: torrent) {
                            Text(statusText(for: torrent))
                        }
                    }
                    .width(min: 90, ideal: 110)
                }
            }

            Group {
                if visibleColumns.contains(.downloadSpeed) {
                    TableColumn("Down Speed", value: \TorrentSnapshot.downloadRateBytesPerSecond) { torrent in
                        actionCell(for: torrent) {
                            rateText(
                                torrent.downloadRateBytesPerSecond,
                                isUseful: torrent.state.isDownloading || torrent.downloadRateBytesPerSecond > 0
                            )
                        }
                    }
                    .width(min: 100, ideal: 120)
                }

                if visibleColumns.contains(.uploadSpeed) {
                    TableColumn("Up Speed", value: \TorrentSnapshot.uploadRateBytesPerSecond) { torrent in
                        actionCell(for: torrent) {
                            rateText(
                                torrent.uploadRateBytesPerSecond,
                                isUseful: torrent.state.isUploading || torrent.uploadRateBytesPerSecond > 0
                            )
                        }
                    }
                    .width(min: 100, ideal: 120)
                }

                if visibleColumns.contains(.ratio) {
                    TableColumn("Ratio", value: \TorrentSnapshot.ratio) { torrent in
                        actionCell(for: torrent) {
                            Text(TransferFormatters.ratio(torrent.ratio))
                                .monospacedDigit()
                        }
                    }
                    .width(min: 64, ideal: 72)
                }

                if visibleColumns.contains(.eta) {
                    TableColumn("ETA", value: \TorrentSnapshot.etaSortValue) { torrent in
                        actionCell(for: torrent) {
                            if torrent.isDone {
                                placeholderText
                            } else {
                                Text(TransferFormatters.eta(torrent.eta))
                                    .monospacedDigit()
                            }
                        }
                    }
                    .width(min: 80, ideal: 92)
                }

                if visibleColumns.contains(.category) {
                    TableColumn("Category", value: \TorrentSnapshot.category) { torrent in
                        actionCell(for: torrent) {
                            Text(torrent.category.isEmpty ? "None" : torrent.category)
                                .foregroundStyle(torrent.category.isEmpty ? .secondary : .primary)
                        }
                    }
                    .width(min: 90, ideal: 120)
                }

                if visibleColumns.contains(.tags) {
                    TableColumn("Tags") { torrent in
                        actionCell(for: torrent) {
                            let tags = TagListFormatter.displayText(from: torrent.tags)
                            Text(tags.isEmpty ? "None" : tags)
                                .foregroundStyle(torrent.tags.isEmpty ? .secondary : .primary)
                                .lineLimit(1)
                        }
                    }
                    .width(min: 90, ideal: 140)
                }
            }
        }
    }

    private var placeholderText: some View {
        Text("-")
            .foregroundStyle(.secondary)
            .monospacedDigit()
    }

    private func actionCell<Content: View>(
        for _: TorrentSnapshot,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
    }

    private func iconName(for torrent: TorrentSnapshot) -> String {
        if torrent.isErrored {
            return "xmark.circle"
        }

        if torrent.state.isUploading {
            return torrent.state.systemImage
        }

        if torrent.isDone {
            return "checkmark.circle"
        }

        return torrent.state.systemImage
    }

    private func iconStyle(for torrent: TorrentSnapshot) -> Color {
        if torrent.isErrored {
            return .red
        }

        if torrent.isDone {
            return .green
        }

        return .secondary
    }

    private func statusText(for torrent: TorrentSnapshot) -> String {
        torrent.isDone && torrent.state.isUploading == false
            ? TorrentState.stoppedUploading.displayName
            : torrent.state.displayName
    }

    @ViewBuilder
    private func rateText(_ bytesPerSecond: Int64, isUseful: Bool) -> some View {
        if isUseful {
            Text(TransferFormatters.rate(bytesPerSecond))
                .monospacedDigit()
        } else {
            placeholderText
        }
    }
}
