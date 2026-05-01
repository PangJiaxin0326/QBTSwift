import Foundation

enum MainWindowSection: String, CaseIterable, Identifiable, Sendable {
    case transfers
    case rss
    case search
    case logsAndStatistics

    var id: String { rawValue }

    var title: String {
        switch self {
        case .transfers:
            "Transfers"
        case .rss:
            "RSS"
        case .search:
            "Search"
        case .logsAndStatistics:
            "Logs & Statistics"
        }
    }

    var systemImage: String {
        switch self {
        case .transfers:
            "arrow.up.arrow.down.circle"
        case .rss:
            "dot.radiowaves.left.and.right"
        case .search:
            "magnifyingglass"
        case .logsAndStatistics:
            "chart.line.uptrend.xyaxis"
        }
    }
}
