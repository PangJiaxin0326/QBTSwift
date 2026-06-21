import Foundation

enum TransferFormatters {
    static func byteCount(_ bytes: Int64) -> String {
        let bytes = max(0, bytes)
        if bytes == 0 {
            return "0 KB"
        }

        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func rate(_ bytesPerSecond: Int64) -> String {
        "\(byteCount(bytesPerSecond))/s"
    }

    static func progress(_ progress: Double) -> String {
        let normalizedProgress = progress.isFinite ? min(max(progress, 0), 1) : 0
        return normalizedProgress.formatted(.percent.precision(.fractionLength(0)))
    }

    static func ratio(_ ratio: Double) -> String {
        let normalizedRatio = ratio.isFinite ? max(0, ratio) : 0
        return normalizedRatio.formatted(.number.precision(.fractionLength(2)))
    }

    static func eta(_ eta: TimeInterval?) -> String {
        guard let eta, eta.isFinite else {
            return "Infinity"
        }

        let totalSeconds: Int
        if eta <= 0 {
            totalSeconds = 0
        } else if eta >= Double(Int.max) {
            totalSeconds = Int.max
        } else {
            totalSeconds = Int(eta.rounded())
        }
        let hours = totalSeconds / 3_600
        let minutes = (totalSeconds % 3_600) / 60
        let seconds = totalSeconds % 60

        if hours > 0 {
            return "\(hours)h \(minutes)m"
        }

        if minutes > 0 {
            return "\(minutes)m \(seconds)s"
        }

        return "\(seconds)s"
    }
}
