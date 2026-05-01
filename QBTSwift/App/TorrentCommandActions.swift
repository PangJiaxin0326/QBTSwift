import SwiftUI

struct TorrentCommandActions {
    var addTorrentFile: () -> Void
    var addTorrentLink: () -> Void
    var start: () -> Void
    var forceStart: () -> Void
    var pause: () -> Void
    var remove: () -> Void
    var openDestination: () -> Void
    var copy: (TransferCopyPayload) -> Void
    var rename: () -> Void
    var setLocation: () -> Void
    var recheck: () -> Void
    var reannounce: () -> Void
    var moveQueue: (TorrentQueueMove) -> Void
    var setSpeedLimits: () -> Void
    var setShareLimits: () -> Void
    var canStart: Bool
    var canForceStart: Bool
    var canPause: Bool
    var canRemove: Bool
    var hasSelection: Bool
    var canRename: Bool
    var canSetLocation: Bool
    var canQueue: Bool
    var canApplyTransferRules: Bool
}

private struct TorrentCommandActionsKey: FocusedValueKey {
    typealias Value = TorrentCommandActions
}

extension FocusedValues {
    var torrentCommandActions: TorrentCommandActions? {
        get { self[TorrentCommandActionsKey.self] }
        set { self[TorrentCommandActionsKey.self] = newValue }
    }
}
