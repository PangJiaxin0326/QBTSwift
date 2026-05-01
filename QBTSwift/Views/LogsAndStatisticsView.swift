import SwiftUI

struct LogsAndStatisticsView: View {
    @Bindable var viewModel: LogsAndStatisticsViewModel
    let summary: SessionSummary

    var body: some View {
        VStack(spacing: 0) {
            StatisticsOverviewView(snapshot: viewModel.statisticsSnapshot)
                .padding(12)

            Divider()

            HSplitView {
                logsPane
                    .frame(minWidth: 480)

                diagnosticsPane
                    .frame(minWidth: 320, idealWidth: 380)
            }
        }
        .navigationTitle("Logs & Statistics")
        .searchable(text: $viewModel.logSearchText, placement: .toolbar, prompt: "Search logs")
        .toolbar {
            ToolbarItemGroup {
                Picker("Level", selection: $viewModel.selectedLogLevel) {
                    Text("All Levels")
                        .tag(AppLogLevel?.none)

                    ForEach(AppLogLevel.allCases, id: \.self) { level in
                        Text(level.displayName)
                            .tag(Optional(level))
                    }
                }
                .pickerStyle(.menu)
                .frame(width: 150)

                Button {
                    Task {
                        await viewModel.refresh(summary: summary)
                    }
                } label: {
                    Label("Refresh Diagnostics", systemImage: "arrow.clockwise")
                }

                Button {
                    viewModel.copyDiagnostics()
                } label: {
                    Label("Copy Diagnostics", systemImage: "doc.on.doc")
                }
                .disabled(viewModel.diagnosticsText.isEmpty)

                Button(role: .destructive) {
                    Task {
                        await viewModel.clearLogs(summary: summary)
                    }
                } label: {
                    Label("Clear Logs", systemImage: "trash")
                }
                .disabled(viewModel.logEntries.isEmpty)
            }
        }
        .task {
            await viewModel.observeLogEvents()
        }
        .task(id: summary) {
            await viewModel.refresh(summary: summary)
        }
    }

    @ViewBuilder
    private var logsPane: some View {
        if viewModel.filteredLogEntries.isEmpty {
            ContentUnavailableView("No Log Entries", systemImage: "text.badge.xmark")
        } else {
            Table(viewModel.filteredLogEntries) {
                TableColumn("Time") { entry in
                    Text(entry.timestamp, format: .dateTime.hour().minute().second())
                        .monospacedDigit()
                }
                .width(min: 74, ideal: 84)

                TableColumn("Level") { entry in
                    LogLevelBadge(level: entry.level)
                }
                .width(min: 86, ideal: 100)

                TableColumn("Subsystem") { entry in
                    Text(subsystemTitle(for: entry))
                        .lineLimit(1)
                }
                .width(min: 100, ideal: 140)

                TableColumn("Message") { entry in
                    Text(entry.message)
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
            }
        }
    }

    private func subsystemTitle(for entry: AppLogEntry) -> String {
        guard let subsystem = entry.subsystem?.trimmingCharacters(in: .whitespacesAndNewlines), subsystem.isEmpty == false else {
            return "App"
        }

        return subsystem
    }

    private var diagnosticsPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Diagnostics")
                .font(.headline)

            if let message = viewModel.diagnosticsStatusMessage {
                Label(message, systemImage: "checkmark.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ScrollView {
                Text(viewModel.diagnosticsText)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
    }
}

private struct StatisticsOverviewView: View {
    let snapshot: SessionStatisticsSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Session")
                    .font(.headline)

                Spacer()

                Text("\(snapshot.sampleCount) samples")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 18, verticalSpacing: 8) {
                GridRow {
                    StatisticValueView(title: "Torrents", value: "\(snapshot.summary.torrentCount)", systemImage: "tray.full")
                    StatisticValueView(title: "Active", value: "\(snapshot.summary.activeCount)", systemImage: "bolt.circle")
                    StatisticValueView(title: "Down Now", value: TransferFormatters.rate(snapshot.currentDownloadRateBytesPerSecond), systemImage: "arrow.down.circle", tint: .green)
                    StatisticValueView(title: "Up Now", value: TransferFormatters.rate(snapshot.currentUploadRateBytesPerSecond), systemImage: "arrow.up.circle", tint: .blue)
                }

                GridRow {
                    StatisticValueView(title: "Down Peak", value: TransferFormatters.rate(snapshot.peakDownloadRateBytesPerSecond), systemImage: "chart.line.uptrend.xyaxis", tint: .green)
                    StatisticValueView(title: "Up Peak", value: TransferFormatters.rate(snapshot.peakUploadRateBytesPerSecond), systemImage: "chart.line.uptrend.xyaxis", tint: .blue)
                    StatisticValueView(title: "Down Avg", value: TransferFormatters.rate(snapshot.averageDownloadRateBytesPerSecond), systemImage: "gauge.medium", tint: .green)
                    StatisticValueView(title: "Up Avg", value: TransferFormatters.rate(snapshot.averageUploadRateBytesPerSecond), systemImage: "gauge.medium", tint: .blue)
                }
            }

            LogsStatisticsSpeedGraph(samples: snapshot.samples)
                .frame(height: 120)
        }
    }
}

private struct StatisticValueView: View {
    let title: String
    let value: String
    let systemImage: String
    var tint: Color = .secondary

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Text(value)
                    .font(.callout)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct LogLevelBadge: View {
    let level: AppLogLevel

    var body: some View {
        Label(level.displayName, systemImage: systemImage)
            .foregroundStyle(color)
            .lineLimit(1)
    }

    private var systemImage: String {
        switch level {
        case .debug:
            "curlybraces"
        case .info:
            "info.circle"
        case .notice:
            "bell"
        case .warning:
            "exclamationmark.triangle"
        case .error:
            "xmark.octagon"
        }
    }

    private var color: Color {
        switch level {
        case .debug:
            .secondary
        case .info:
            .primary
        case .notice:
            .purple
        case .warning:
            .orange
        case .error:
            .red
        }
    }
}

private struct LogsStatisticsSpeedGraph: View {
    let samples: [SpeedHistorySample]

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

                speedPath(in: size, values: samples.map(\.downloadRateBytesPerSecond))
                    .stroke(.green, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))

                speedPath(in: size, values: samples.map(\.uploadRateBytesPerSecond))
                    .stroke(.blue, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Session speed graph")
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
