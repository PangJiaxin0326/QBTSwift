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
                        if let position = torrent.queue.position {
                            Text(position, format: .number)
                                .monospacedDigit()
                        } else {
                            Text("-")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .width(min: 42, ideal: 48)
                }

                if visibleColumns.contains(.name) {
                    TableColumn("Name", value: \TorrentSnapshot.name) { torrent in
                        HStack(spacing: 8) {
                            Image(systemName: torrent.state.systemImage)
                                .foregroundStyle(.secondary)

                            Text(torrent.name)
                                .lineLimit(1)
                        }
                    }
                    .width(min: 260, ideal: 360)
                }

                if visibleColumns.contains(.size) {
                    TableColumn("Size", value: \TorrentSnapshot.sizeBytes) { torrent in
                        Text(TransferFormatters.byteCount(torrent.sizeBytes))
                            .monospacedDigit()
                    }
                    .width(min: 90, ideal: 110)
                }

                if visibleColumns.contains(.progress) {
                    TableColumn("Done", value: \TorrentSnapshot.progress) { torrent in
                        Text(TransferFormatters.progress(torrent.progress))
                            .monospacedDigit()
                    }
                    .width(min: 70, ideal: 80)
                }

                if visibleColumns.contains(.status) {
                    TableColumn("Status", value: \TorrentSnapshot.stateSortName) { torrent in
                        Text(torrent.state.displayName)
                    }
                    .width(min: 90, ideal: 110)
                }
            }

            Group {
                if visibleColumns.contains(.downloadSpeed) {
                    TableColumn("Down Speed", value: \TorrentSnapshot.downloadRateBytesPerSecond) { torrent in
                        Text(TransferFormatters.rate(torrent.downloadRateBytesPerSecond))
                            .monospacedDigit()
                    }
                    .width(min: 100, ideal: 120)
                }

                if visibleColumns.contains(.uploadSpeed) {
                    TableColumn("Up Speed", value: \TorrentSnapshot.uploadRateBytesPerSecond) { torrent in
                        Text(TransferFormatters.rate(torrent.uploadRateBytesPerSecond))
                            .monospacedDigit()
                    }
                    .width(min: 100, ideal: 120)
                }

                if visibleColumns.contains(.ratio) {
                    TableColumn("Ratio", value: \TorrentSnapshot.ratio) { torrent in
                        Text(TransferFormatters.ratio(torrent.ratio))
                            .monospacedDigit()
                    }
                    .width(min: 64, ideal: 72)
                }

                if visibleColumns.contains(.eta) {
                    TableColumn("ETA", value: \TorrentSnapshot.etaSortValue) { torrent in
                        Text(TransferFormatters.eta(torrent.eta))
                            .monospacedDigit()
                    }
                    .width(min: 80, ideal: 92)
                }

                if visibleColumns.contains(.category) {
                    TableColumn("Category", value: \TorrentSnapshot.category) { torrent in
                        Text(torrent.category.isEmpty ? "None" : torrent.category)
                            .foregroundStyle(torrent.category.isEmpty ? .secondary : .primary)
                    }
                    .width(min: 90, ideal: 120)
                }

                if visibleColumns.contains(.tags) {
                    TableColumn("Tags") { torrent in
                        Text(torrent.tags.sorted().joined(separator: ", "))
                            .foregroundStyle(torrent.tags.isEmpty ? .secondary : .primary)
                            .lineLimit(1)
                    }
                    .width(min: 90, ideal: 140)
                }
            }
        }
    }
}
