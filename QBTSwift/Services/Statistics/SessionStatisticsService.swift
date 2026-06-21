import Foundation

struct SpeedHistorySample: Equatable, Sendable {
    var timestamp: Date
    var downloadRateBytesPerSecond: Int64
    var uploadRateBytesPerSecond: Int64
}

struct SessionStatisticsSnapshot: Equatable, Sendable {
    var summary: SessionSummary
    var samples: [SpeedHistorySample]
    var currentDownloadRateBytesPerSecond: Int64
    var currentUploadRateBytesPerSecond: Int64
    var peakDownloadRateBytesPerSecond: Int64
    var peakUploadRateBytesPerSecond: Int64
    var averageDownloadRateBytesPerSecond: Int64
    var averageUploadRateBytesPerSecond: Int64

    static let empty = SessionStatisticsSnapshot(summary: .empty, samples: [])

    init(summary: SessionSummary, samples: [SpeedHistorySample]) {
        self.summary = summary
        self.samples = samples

        currentDownloadRateBytesPerSecond = summary.downloadRateBytesPerSecond
        currentUploadRateBytesPerSecond = summary.uploadRateBytesPerSecond
        peakDownloadRateBytesPerSecond = Self.peak(
            values: samples.map(\.downloadRateBytesPerSecond),
            fallback: currentDownloadRateBytesPerSecond
        )
        peakUploadRateBytesPerSecond = Self.peak(
            values: samples.map(\.uploadRateBytesPerSecond),
            fallback: currentUploadRateBytesPerSecond
        )
        averageDownloadRateBytesPerSecond = Self.average(
            values: samples.map(\.downloadRateBytesPerSecond),
            fallback: currentDownloadRateBytesPerSecond
        )
        averageUploadRateBytesPerSecond = Self.average(
            values: samples.map(\.uploadRateBytesPerSecond),
            fallback: currentUploadRateBytesPerSecond
        )
    }

    var sampleCount: Int {
        samples.count
    }

    private static func peak(values: [Int64], fallback: Int64) -> Int64 {
        values.max() ?? fallback
    }

    private static func average(values: [Int64], fallback: Int64) -> Int64 {
        guard values.isEmpty == false else {
            return fallback
        }

        let total = values.reduce(0.0) { partialResult, value in
            partialResult + Double(value)
        }
        let average = (total / Double(values.count)).rounded()
        if average >= Double(Int64.max) {
            return Int64.max
        }

        if average <= Double(Int64.min) {
            return Int64.min
        }

        return Int64(average)
    }
}

actor SessionStatisticsService {
    private var samples: [SpeedHistorySample] = []
    private let maximumSampleCount: Int

    init(maximumSampleCount: Int = 300) {
        self.maximumSampleCount = max(1, maximumSampleCount)
    }

    func record(summary: SessionSummary, at date: Date = Date()) {
        samples.append(
            SpeedHistorySample(
                timestamp: date,
                downloadRateBytesPerSecond: summary.downloadRateBytesPerSecond,
                uploadRateBytesPerSecond: summary.uploadRateBytesPerSecond
            )
        )

        if samples.count > maximumSampleCount {
            samples.removeFirst(samples.count - maximumSampleCount)
        }
    }

    func history() -> [SpeedHistorySample] {
        samples
    }

    func snapshot(summary: SessionSummary) -> SessionStatisticsSnapshot {
        SessionStatisticsSnapshot(summary: summary, samples: samples)
    }

    func diagnosticsExport(summary: SessionSummary, recentLogs: [AppLogEntry] = []) -> String {
        let snapshot = snapshot(summary: summary)
        var lines = [
            "Torrents: \(summary.torrentCount)",
            "Active: \(summary.activeCount)",
            "Current Download: \(TransferFormatters.rate(snapshot.currentDownloadRateBytesPerSecond))",
            "Current Upload: \(TransferFormatters.rate(snapshot.currentUploadRateBytesPerSecond))",
            "Peak Download: \(TransferFormatters.rate(snapshot.peakDownloadRateBytesPerSecond))",
            "Peak Upload: \(TransferFormatters.rate(snapshot.peakUploadRateBytesPerSecond))",
            "Average Download: \(TransferFormatters.rate(snapshot.averageDownloadRateBytesPerSecond))",
            "Average Upload: \(TransferFormatters.rate(snapshot.averageUploadRateBytesPerSecond))",
            "Samples: \(snapshot.sampleCount)",
            "",
            "Recent Logs:"
        ]

        if recentLogs.isEmpty {
            lines.append("None")
        } else {
            lines.append(contentsOf: recentLogs.map(Self.diagnosticsLine(for:)))
        }

        return lines.joined(separator: "\n")
    }

    private static func diagnosticsLine(for entry: AppLogEntry) -> String {
        if let subsystem = entry.subsystem?.trimmingCharacters(in: .whitespacesAndNewlines), subsystem.isEmpty == false {
            return "- [\(entry.level.rawValue)] \(subsystem): \(entry.message)"
        }

        return "- [\(entry.level.rawValue)] \(entry.message)"
    }
}
