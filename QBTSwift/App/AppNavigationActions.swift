import SwiftUI

struct AppNavigationActions {
    var showTransfers: () -> Void
    var showRSS: () -> Void
    var showSearch: () -> Void
    var showLogsAndStatistics: () -> Void
    var selectedSection: MainWindowSection
}

private struct AppNavigationActionsKey: FocusedValueKey {
    typealias Value = AppNavigationActions
}

extension FocusedValues {
    var appNavigationActions: AppNavigationActions? {
        get { self[AppNavigationActionsKey.self] }
        set { self[AppNavigationActionsKey.self] = newValue }
    }
}
