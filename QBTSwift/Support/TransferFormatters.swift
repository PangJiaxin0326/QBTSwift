import Foundation

enum TransferFormatters {
    static func byteCount(_ bytes: Int64) -> String {
        if bytes == 0 {
            return "0 KB"
        }

        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func rate(_ bytesPerSecond: Int64) -> String {
        "\(byteCount(bytesPerSecond))/s"
    }

    static func progress(_ progress: Double) -> String {
        progress.formatted(.percent.precision(.fractionLength(0)))
    }

    static func ratio(_ ratio: Double) -> String {
        ratio.formatted(.number.precision(.fractionLength(2)))
    }

    static func eta(_ eta: TimeInterval?) -> String {
        guard let eta else {
            return "Infinity"
        }

        let totalSeconds = max(0, Int(eta.rounded()))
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
