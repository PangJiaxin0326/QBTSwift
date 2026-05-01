import SwiftUI

struct QBTSwiftCommands: Commands {
    @FocusedValue(\.torrentCommandActions) private var torrentCommandActions
    @FocusedValue(\.appNavigationActions) private var appNavigationActions

    var body: some Commands {
        CommandMenu("Torrent") {
            Button("Add Torrent File...") {
                torrentCommandActions?.addTorrentFile()
            }
                .keyboardShortcut("o", modifiers: [.command])
                .disabled(torrentCommandActions == nil)

            Button("Add Torrent Link...") {
                torrentCommandActions?.addTorrentLink()
            }
                .keyboardShortcut("u", modifiers: [.command])
                .disabled(torrentCommandActions == nil)

            Divider()

            Button("Start") {
                torrentCommandActions?.start()
            }
                .keyboardShortcut("s", modifiers: [.command])
                .disabled(torrentCommandActions?.canStart != true)

            Button("Force Start") {
                torrentCommandActions?.forceStart()
            }
                .disabled(torrentCommandActions?.canForceStart != true)

            Button("Pause") {
                torrentCommandActions?.pause()
            }
                .keyboardShortcut("p", modifiers: [.command])
                .disabled(torrentCommandActions?.canPause != true)

            Button("Remove") {
                torrentCommandActions?.remove()
            }
                .keyboardShortcut(.delete, modifiers: [])
                .disabled(torrentCommandActions?.canRemove != true)

            Divider()

            Button("Open Destination") {
                torrentCommandActions?.openDestination()
            }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(torrentCommandActions?.hasSelection != true)

            Button("Rename...") {
                torrentCommandActions?.rename()
            }
                .keyboardShortcut(.return, modifiers: [])
                .disabled(torrentCommandActions?.canRename != true)

            Button("Set Location...") {
                torrentCommandActions?.setLocation()
            }
                .disabled(torrentCommandActions?.canSetLocation != true)

            Button("Force Recheck") {
                torrentCommandActions?.recheck()
            }
                .keyboardShortcut("r", modifiers: [.control])
                .disabled(torrentCommandActions?.hasSelection != true)

            Button("Force Reannounce") {
                torrentCommandActions?.reannounce()
            }
                .disabled(torrentCommandActions?.hasSelection != true)

            Menu("Queue") {
                ForEach(TorrentQueueMove.allCases) { move in
                    Button(move.title) {
                        torrentCommandActions?.moveQueue(move)
                    }
                }
            }
            .disabled(torrentCommandActions?.canQueue != true)

            Button("Set Speed Limits...") {
                torrentCommandActions?.setSpeedLimits()
            }
                .disabled(torrentCommandActions?.canApplyTransferRules != true)

            Button("Set Share Limits...") {
                torrentCommandActions?.setShareLimits()
            }
                .disabled(torrentCommandActions?.canApplyTransferRules != true)

            Menu("Copy") {
                ForEach(TransferCopyPayload.allCases) { payload in
                    Button(payload.title) {
                        torrentCommandActions?.copy(payload)
                    }
                }
            }
            .disabled(torrentCommandActions?.hasSelection != true)
        }

        CommandMenu("View") {
            Button("Show Transfers") {
                appNavigationActions?.showTransfers()
            }
                .keyboardShortcut("1", modifiers: [.command])
                .disabled(appNavigationActions == nil)

            Button("Show RSS") {
                appNavigationActions?.showRSS()
            }
                .keyboardShortcut("2", modifiers: [.command])
                .disabled(appNavigationActions == nil)

            Button("Show Search") {
                appNavigationActions?.showSearch()
            }
                .keyboardShortcut("3", modifiers: [.command])
                .disabled(appNavigationActions == nil)

            Button("Show Logs & Statistics") {
                appNavigationActions?.showLogsAndStatistics()
            }
                .keyboardShortcut("4", modifiers: [.command])
                .disabled(appNavigationActions == nil)
        }
    }
}
