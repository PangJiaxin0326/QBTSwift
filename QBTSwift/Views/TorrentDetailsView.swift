import SwiftUI

struct TorrentDetailsView: View {
    let details: TorrentDetailsState?

    var body: some View {
        Group {
            if let details {
                TabView {
                    TorrentDetailsGeneralView(details: details)
                        .tabItem {
                            Label("General", systemImage: "info.circle")
                        }

                    TorrentDetailsSpeedView(samples: details.speedSamples)
                        .tabItem {
                            Label("Speed", systemImage: "speedometer")
                        }

                    TorrentDetailsTrackersView(trackers: details.trackers)
                        .tabItem {
                            Label("Trackers", systemImage: "dot.radiowaves.left.and.right")
                        }

                    TorrentDetailsFilesView(files: details.files)
                        .tabItem {
                            Label("Files", systemImage: "doc.on.doc")
                        }

                    TorrentDetailsPeersView(peers: details.peers)
                        .tabItem {
                            Label("Peers", systemImage: "person.2")
                        }

                    TorrentDetailsWebSeedsView(webSeeds: details.webSeeds)
                        .tabItem {
                            Label("Web Seeds", systemImage: "globe")
                        }

                    TorrentDetailsPiecesView(pieceAvailability: details.pieceAvailability)
                        .tabItem {
                            Label("Pieces", systemImage: "square.grid.3x3")
                        }
                }
            } else {
                ContentUnavailableView("No Torrent Selected", systemImage: "list.bullet.rectangle")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct TorrentDetailsGeneralView: View {
    let details: TorrentDetailsState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text(details.title)
                        .font(.headline)
                        .lineLimit(1)

                    Spacer()

                    Text(TransferFormatters.progress(details.progress))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                ProgressView(value: details.progress)
                    .progressViewStyle(.linear)

                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 18, verticalSpacing: 8) {
                    ForEach(details.generalRows) { row in
                        GridRow {
                            Text(row.label)
                                .foregroundStyle(.secondary)
                                .gridColumnAlignment(.trailing)

                            Text(row.value)
                                .textSelection(.enabled)
                                .lineLimit(2)
                                .gridColumnAlignment(.leading)
                        }
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct TorrentDetailsSpeedView: View {
    let samples: [SessionSpeedSampleState]

    private var latestSample: SessionSpeedSampleState? {
        samples.last
    }

    private var peakRateBytesPerSecond: Int64 {
        samples.reduce(0) { partialResult, sample in
            max(
                partialResult,
                sample.downloadRateBytesPerSecond,
                sample.uploadRateBytesPerSecond
            )
        }
    }

    var body: some View {
        if samples.isEmpty {
            ContentUnavailableView("No Speed Samples", systemImage: "speedometer")
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 16) {
                        SpeedLegendItem(
                            title: "Down",
                            value: TransferFormatters.rate(latestSample?.downloadRateBytesPerSecond ?? 0),
                            color: .green
                        )

                        SpeedLegendItem(
                            title: "Up",
                            value: TransferFormatters.rate(latestSample?.uploadRateBytesPerSecond ?? 0),
                            color: .blue
                        )

                        Spacer()

                        Text("Peak \(TransferFormatters.rate(peakRateBytesPerSecond))")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }

                    TorrentSpeedGraph(samples: samples)
                        .frame(height: 170)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }
}

private struct SpeedLegendItem: View {
    let title: String
    let value: String
    let color: Color

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)

            Text(title)
                .foregroundStyle(.secondary)

            Text(value)
                .monospacedDigit()
        }
    }
}

private struct TorrentSpeedGraph: View {
    let samples: [SessionSpeedSampleState]

    private var maximumRateBytesPerSecond: Int64 {
        max(
            1,
            samples.reduce(0) { partialResult, sample in
                max(
                    partialResult,
                    sample.downloadRateBytesPerSecond,
                    sample.uploadRateBytesPerSecond
                )
            }
        )
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size

            ZStack {
                ForEach(0..<4, id: \.self) { index in
                    gridLine(in: size, index: index, count: 4)
                        .stroke(.quaternary, lineWidth: 1)
                }

                speedPath(
                    in: size,
                    values: samples.map(\.downloadRateBytesPerSecond)
                )
                .stroke(.green, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))

                speedPath(
                    in: size,
                    values: samples.map(\.uploadRateBytesPerSecond)
                )
                .stroke(.blue, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Torrent speed graph")
    }

    private func gridLine(in size: CGSize, index: Int, count: Int) -> Path {
        Path { path in
            guard count > 1 else {
                return
            }

            let y = size.height * CGFloat(index) / CGFloat(count - 1)
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: size.width, y: y))
        }
    }

    private func speedPath(in size: CGSize, values: [Int64]) -> Path {
        Path { path in
            guard values.isEmpty == false else {
                return
            }

            for (index, value) in values.enumerated() {
                let x = xPosition(for: index, valueCount: values.count, width: size.width)
                let y = yPosition(for: value, height: size.height)
                let point = CGPoint(x: x, y: y)

                if index == values.startIndex {
                    path.move(to: point)
                    if values.count == 1 {
                        path.addLine(to: CGPoint(x: min(size.width, x + 1), y: y))
                    }
                } else {
                    path.addLine(to: point)
                }
            }
        }
    }

    private func xPosition(for index: Int, valueCount: Int, width: CGFloat) -> CGFloat {
        guard valueCount > 1 else {
            return width / 2
        }

        return width * CGFloat(index) / CGFloat(valueCount - 1)
    }

    private func yPosition(for value: Int64, height: CGFloat) -> CGFloat {
        let normalizedValue = Double(max(0, value)) / Double(maximumRateBytesPerSecond)
        return height - (height * CGFloat(normalizedValue))
    }
}

private struct TorrentDetailsFilesView: View {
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
                    Text(file.size)
                        .monospacedDigit()
                }
                .width(min: 90, ideal: 120)

                TableColumn("Done") { file in
                    Text(file.progress)
                        .monospacedDigit()
                }
                .width(min: 70, ideal: 80)

                TableColumn("Priority") { file in
                    Text(file.priority)
                }
                .width(min: 110, ideal: 140)
            }
        }
    }
}

private struct TorrentDetailsTrackersView: View {
    let trackers: [TrackerDetailState]

    var body: some View {
        if trackers.isEmpty {
            ContentUnavailableView("No Trackers", systemImage: "dot.radiowaves.left.and.right")
        } else {
            Table(trackers) {
                TableColumn("Tier") { tracker in
                    Text(tracker.tier, format: .number)
                        .monospacedDigit()
                }
                .width(min: 54, ideal: 60)

                TableColumn("Status") { tracker in
                    Text(tracker.status)
                }
                .width(min: 96, ideal: 120)

                TableColumn("Seeds") { tracker in
                    Text(tracker.seeds, format: .number)
                        .monospacedDigit()
                }
                .width(min: 60, ideal: 72)

                TableColumn("Peers") { tracker in
                    Text(tracker.peers, format: .number)
                        .monospacedDigit()
                }
                .width(min: 60, ideal: 72)

                TableColumn("Leeches") { tracker in
                    Text(tracker.leeches, format: .number)
                        .monospacedDigit()
                }
                .width(min: 70, ideal: 82)

                TableColumn("URL") { tracker in
                    Text(tracker.url)
                        .lineLimit(1)
                        .textSelection(.enabled)
                }

                TableColumn("Message") { tracker in
                    Text(tracker.message)
                        .lineLimit(1)
                        .foregroundStyle(tracker.message == "None" ? .secondary : .primary)
                }
            }
        }
    }
}

private struct TorrentDetailsPeersView: View {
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
                .width(min: 150, ideal: 180)

                TableColumn("Client") { peer in
                    Text(peer.client)
                        .lineLimit(1)
                }

                TableColumn("Done") { peer in
                    Text(peer.progress)
                        .monospacedDigit()
                }
                .width(min: 70, ideal: 80)

                TableColumn("Down") { peer in
                    Text(peer.downSpeed)
                        .monospacedDigit()
                }
                .width(min: 86, ideal: 100)

                TableColumn("Up") { peer in
                    Text(peer.upSpeed)
                        .monospacedDigit()
                }
                .width(min: 86, ideal: 100)

                TableColumn("Flags") { peer in
                    Text(peer.flags)
                }
                .width(min: 60, ideal: 76)

                TableColumn("Country") { peer in
                    Text(peer.country)
                }
                .width(min: 70, ideal: 90)
            }
        }
    }
}

private struct TorrentDetailsWebSeedsView: View {
    let webSeeds: [WebSeedDetailState]

    var body: some View {
        if webSeeds.isEmpty {
            ContentUnavailableView("No Web Seeds", systemImage: "globe")
        } else {
            Table(webSeeds) {
                TableColumn("Status") { webSeed in
                    Text(webSeed.status)
                }
                .width(min: 100, ideal: 120)

                TableColumn("URL") { webSeed in
                    Text(webSeed.url)
                        .lineLimit(1)
                        .textSelection(.enabled)
                }

                TableColumn("Message") { webSeed in
                    Text(webSeed.message)
                        .lineLimit(1)
                        .foregroundStyle(webSeed.message == "None" ? .secondary : .primary)
                }
            }
        }
    }
}

private struct TorrentDetailsPiecesView: View {
    let pieceAvailability: PieceAvailabilityDetailState?

    var body: some View {
        if let pieceAvailability {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Availability")
                        .font(.headline)

                    Spacer()

                    Text(pieceAvailability.availablePieces)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                ProgressView(value: pieceAvailability.availability)
                    .progressViewStyle(.linear)

                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 18, verticalSpacing: 8) {
                    GridRow {
                        Text("Available Pieces")
                            .foregroundStyle(.secondary)
                            .gridColumnAlignment(.trailing)

                        Text(pieceAvailability.availablePieces)
                            .monospacedDigit()
                    }

                    GridRow {
                        Text("Distributed Copies")
                            .foregroundStyle(.secondary)
                            .gridColumnAlignment(.trailing)

                        Text(pieceAvailability.distributedCopies)
                            .monospacedDigit()
                    }
                }

                Spacer()
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            ContentUnavailableView("No Piece Data", systemImage: "square.grid.3x3")
        }
    }
}

#Preview {
    TorrentDetailsView(details: TorrentDetailsState(snapshot: TorrentSnapshot.previewTorrents[0]))
        .frame(width: 720, height: 320)
}
