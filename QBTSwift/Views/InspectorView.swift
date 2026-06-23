import SwiftUI

/// Trailing inspector for the selected transfer (guide §8): a Beam summary
/// (status pill, rate sparkline, stat grid, details, actions) plus a segmented
/// picker into the deeper data — Files / Trackers / Peers / Pieces / Web Seeds.
struct InspectorView: View {
    @Bindable var viewModel: MainWindowViewModel
    @State private var section: InspectorSection = .summary

    var body: some View {
        if let torrent = viewModel.inspectorTorrent, let details = viewModel.selectedTorrentDetails {
            content(torrent: torrent, details: details)
        } else {
            ContentUnavailableView(
                "No Selection",
                systemImage: "sidebar.right",
                description: Text("Select a transfer to see its details.")
            )
        }
    }

    @ViewBuilder
    private func content(torrent: TorrentSnapshot, details: TorrentDetailsState) -> some View {
        let available = InspectorSection.available(for: details)
        let effective = available.contains(section) ? section : .summary

        VStack(alignment: .leading, spacing: 12) {
            header(torrent: torrent)

            Picker("Section", selection: $section) {
                ForEach(available) { item in
                    Image(systemName: item.systemImage)
                        .accessibilityLabel(item.title)
                        .tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Divider()

            switch effective {
            case .summary:
                InspectorSummary(viewModel: viewModel, torrent: torrent, details: details)
            case .files:
                InspectorFiles(files: details.files)
            case .trackers:
                InspectorTrackers(trackers: details.trackers)
            case .peers:
                InspectorPeers(peers: details.peers)
            case .pieces:
                InspectorPieces(pieceAvailability: details.pieceAvailability)
            case .webSeeds:
                InspectorWebSeeds(webSeeds: details.webSeeds)
            }

            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func header(torrent: TorrentSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(torrent.name)
                .font(.headline)
                .lineLimit(2)
                .textSelection(.enabled)

            Text(torrent.statusLabel)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 9)
                .padding(.vertical, 2)
                .background(torrent.statusTint.opacity(0.15), in: Capsule())
                .foregroundStyle(torrent.statusTint)
        }
    }
}

private enum InspectorSection: String, CaseIterable, Identifiable {
    case summary, files, trackers, peers, pieces, webSeeds

    var id: String { rawValue }

    var title: String {
        switch self {
        case .summary: "Summary"
        case .files: "Files"
        case .trackers: "Trackers"
        case .peers: "Peers"
        case .pieces: "Pieces"
        case .webSeeds: "Web Seeds"
        }
    }

    var systemImage: String {
        switch self {
        case .summary: "info.circle"
        case .files: "doc.on.doc"
        case .trackers: "dot.radiowaves.left.and.right"
        case .peers: "person.2"
        case .pieces: "square.grid.3x3"
        case .webSeeds: "globe"
        }
    }

    /// Web Seeds only appears when the torrent actually advertises any.
    static func available(for details: TorrentDetailsState) -> [InspectorSection] {
        allCases.filter { $0 != .webSeeds || details.webSeeds.isEmpty == false }
    }
}

// MARK: - Summary

private struct InspectorSummary: View {
    @Bindable var viewModel: MainWindowViewModel
    let torrent: TorrentSnapshot
    let details: TorrentDetailsState

    private static let gridLabels: Set<String> = [
        "Name", "Status", "Progress", "Completed", "Remaining",
        "Down Speed", "Up Speed", "Ratio", "ETA"
    ]

    private var detailRows: [TorrentDetailRow] {
        details.generalRows.filter { Self.gridLabels.contains($0.label) == false }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GroupBox {
                    if details.speedSamples.isEmpty {
                        Text("No rate samples yet.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 64)
                    } else {
                        RateChart(samples: details.speedSamples)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: details.progress)
                        .progressViewStyle(.linear)
                        .tint(torrent.statusTint)
                        .animation(.easeInOut(duration: 0.6), value: details.progress)

                    Text(TransferFormatters.progress(details.progress))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                Grid(horizontalSpacing: 10, verticalSpacing: 12) {
                    GridRow {
                        stat("Downloaded", TransferFormatters.byteCount(torrent.completedBytes))
                        stat("Remaining", TransferFormatters.byteCount(torrent.remainingBytes))
                        stat("Ratio", TransferFormatters.ratio(torrent.ratio))
                    }

                    GridRow {
                        stat("Down", TransferFormatters.rate(torrent.downloadRateBytesPerSecond))
                        stat("Up", TransferFormatters.rate(torrent.uploadRateBytesPerSecond))
                        stat("ETA", torrent.isDone ? "—" : TransferFormatters.eta(torrent.eta))
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    ForEach(detailRows) { row in
                        LabeledContent(row.label) {
                            Text(row.value)
                                .multilineTextAlignment(.trailing)
                                .lineLimit(2)
                                .textSelection(.enabled)
                        }
                        .font(.callout)
                    }
                }

                actions
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .textCase(.uppercase)

            Text(value)
                .font(.callout)
                .monospacedDigit()
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: 8) {
            if torrent.isRunning {
                Button {
                    Task { await viewModel.pauseSelectedTorrent() }
                } label: {
                    Label("Pause", systemImage: "pause.fill")
                }
                .disabled(viewModel.canPauseSelectedTorrent == false)
            } else {
                Button {
                    Task { await viewModel.startSelectedTorrent() }
                } label: {
                    Label("Resume", systemImage: "play.fill")
                }
                .disabled(viewModel.canStartSelectedTorrent == false)
            }

            Button {
                viewModel.openSelectedTorrentDestinations()
            } label: {
                Label("Show in Finder", systemImage: "folder")
            }

            Spacer()

            Button(role: .destructive) {
                Task { await viewModel.removeSelectedTorrentRespectingPreferences() }
            } label: {
                Image(systemName: "trash")
            }
            .disabled(viewModel.canRemoveSelectedTorrent == false)
        }
        .buttonStyle(.bordered)
        .padding(.top, 2)
    }
}

// MARK: - Deep sections

private struct InspectorFiles: View {
    let files: [TorrentFileDetailState]

    var body: some View {
        if files.isEmpty {
            ContentUnavailableView("No Files", systemImage: "doc.on.doc")
        } else {
            Table(files) {
                TableColumn("Path") { file in
                    Text(file.path)
                        .lineLimit(1)
                        .textSelection(.enabled)
                }

                TableColumn("Size") { file in
                    Text(file.size).monospacedDigit()
                }
                .width(min: 70, ideal: 84)

                TableColumn("Done") { file in
                    Text(file.progress).monospacedDigit()
                }
                .width(min: 56, ideal: 64)
            }
        }
    }
}

private struct InspectorTrackers: View {
    let trackers: [TrackerDetailState]

    var body: some View {
        if trackers.isEmpty {
            ContentUnavailableView("No Trackers", systemImage: "dot.radiowaves.left.and.right")
        } else {
            Table(trackers) {
                TableColumn("Status") { Text($0.status) }
                    .width(min: 72, ideal: 90)

                TableColumn("Seeds") { Text($0.seeds, format: .number).monospacedDigit() }
                    .width(min: 50, ideal: 58)

                TableColumn("Peers") { Text($0.peers, format: .number).monospacedDigit() }
                    .width(min: 50, ideal: 58)

                TableColumn("URL") { tracker in
                    Text(tracker.url)
                        .lineLimit(1)
                        .textSelection(.enabled)
                }
            }
        }
    }
}

private struct InspectorPeers: View {
    let peers: [PeerDetailState]

    var body: some View {
        if peers.isEmpty {
            ContentUnavailableView("No Peers", systemImage: "person.2")
        } else {
            Table(peers) {
                TableColumn("Address") { peer in
                    Text(peer.address)
                        .lineLimit(1)
                        .textSelection(.enabled)
                }

                TableColumn("Client") { Text($0.client).lineLimit(1) }

                TableColumn("Down") { Text($0.downSpeed).monospacedDigit() }
                    .width(min: 72, ideal: 86)

                TableColumn("Up") { Text($0.upSpeed).monospacedDigit() }
                    .width(min: 72, ideal: 86)
            }
        }
    }
}

private struct InspectorWebSeeds: View {
    let webSeeds: [WebSeedDetailState]

    var body: some View {
        if webSeeds.isEmpty {
            ContentUnavailableView("No Web Seeds", systemImage: "globe")
        } else {
            Table(webSeeds) {
                TableColumn("Status") { Text($0.status) }
                    .width(min: 80, ideal: 100)

                TableColumn("URL") { webSeed in
                    Text(webSeed.url)
                        .lineLimit(1)
                        .textSelection(.enabled)
                }
            }
        }
    }
}

private struct InspectorPieces: View {
    let pieceAvailability: PieceAvailabilityDetailState?

    var body: some View {
        if let pieceAvailability {
            VStack(alignment: .leading, spacing: 14) {
                ProgressView(value: pieceAvailability.availability)
                    .progressViewStyle(.linear)

                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 18, verticalSpacing: 8) {
                    GridRow {
                        Text("Available Pieces")
                            .foregroundStyle(.secondary)
                            .gridColumnAlignment(.leading)

                        Text(pieceAvailability.availablePieces).monospacedDigit()
                    }

                    GridRow {
                        Text("Distributed Copies")
                            .foregroundStyle(.secondary)

                        Text(pieceAvailability.distributedCopies).monospacedDigit()
                    }
                }

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            ContentUnavailableView("No Piece Data", systemImage: "square.grid.3x3")
        }
    }
}

#Preview {
    InspectorView(viewModel: AppEnvironment.preview.makeMainWindowViewModel())
        .frame(width: 322, height: 640)
}
