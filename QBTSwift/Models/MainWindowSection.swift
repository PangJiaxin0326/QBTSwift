import Foundation

enum MainWindowSection: String, CaseIterable, Identifiable, Sendable {
    case transfers
    case logsAndStatistics

    var id: String { rawValue }

    var title: String {
        switch self {
        case .transfers:
            "Transfers"
        case .logsAndStatistics:
            "Logs & Statistics"
        }
    }

    var systemImage: String {
        switch self {
        case .transfers:
            "arrow.up.arrow.down.circle"
        case .logsAndStatistics:
            "chart.line.uptrend.xyaxis"
        }
    }
}
