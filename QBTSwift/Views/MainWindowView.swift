import SwiftUI
import UniformTypeIdentifiers

struct MainWindowView: View {
    @Bindable var viewModel: MainWindowViewModel

    var body: some View {
        Group {
            switch viewModel.selectedSection {
            case .transfers:
                transfersView
            case .logsAndStatistics:
                LogsAndStatisticsView(
                    viewModel: viewModel.logsAndStatisticsViewModel,
                    summary: viewModel.summary
                )
            }
        }
        .sheet(isPresented: $viewModel.isAddLinkSheetPresented) {
            AddLinkSheetView(viewModel: viewModel)
                .interactiveDismissDisabled(viewModel.isAddingMagnet)
                .onDisappear {
                    viewModel.addLinkSheetDidDisappear()
                }
        }
        .sheet(isPresented: $viewModel.isRemoveConfirmationPresented) {
            RemoveTorrentSheetView(viewModel: viewModel)
        }
        .sheet(isPresented: $viewModel.isRenameSheetPresented) {
            RenameTorrentSheetView(viewModel: viewModel)
        }
        .sheet(isPresented: $viewModel.isSetLocationSheetPresented) {
            SetLocationSheetView(viewModel: viewModel)
        }
        .sheet(isPresented: $viewModel.isSpeedLimitsSheetPresented) {
            SpeedLimitsSheetView(viewModel: viewModel)
        }
        .sheet(isPresented: $viewModel.isShareLimitsSheetPresented) {
            ShareLimitsSheetView(viewModel: viewModel)
        }
        .fileImporter(
            isPresented: $viewModel.isTorrentFileImporterPresented,
            allowedContentTypes: [.torrentFile],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case let .success(urls):
                guard let fileURL = urls.first else {
                    return
                }

                Task {
                    await viewModel.importTorrentFile(at: fileURL)
                }
            case let .failure(error):
                viewModel.addLinkErrorMessage = error.localizedDescription
            }
        }
        .onOpenURL { url in
            viewModel.handleExternalOpen(url)
        }
        .toolbar {
            sectionToolbar

            if viewModel.selectedSection == .transfers {
                transferToolbar
            }
        }
        .focusedValue(\.torrentCommandActions, torrentCommandActions)
        .focusedSceneValue(\.appNavigationActions, appNavigationActions)
    }

    private var transfersView: some View {
        NavigationSplitView {
            SidebarView(filters: viewModel.sidebarFilters, selection: $viewModel.selectedFilterID)
                .navigationSplitViewColumnWidth(min: 180, ideal: 220)
        } detail: {
            VStack(spacing: 0) {
                if viewModel.hasTorrents {
                    VSplitView {
                        TransferListView(
                            torrents: viewModel.filteredTorrents,
                            selection: $viewModel.selectedTorrentIDs,
                            sortOrder: $viewModel.sortOrder,
                            visibleColumns: viewModel.visibleTransferColumns
                        )
                        .contextMenu(forSelectionType: TorrentID.self) { _ in
                            transferContextMenu
                        } primaryAction: { torrentIDs in
                            guard let id = torrentIDs.first else {
                                return
                            }

                            Task {
                                await viewModel.toggleStartPauseFromRowDoubleClick(id)
                            }
                        }
                        .frame(minHeight: 220)

                        TorrentDetailsView(details: viewModel.selectedTorrentDetails)
                            .frame(minHeight: 220, idealHeight: 260)
                    }
                } else {
                    EmptyTorrentLibraryView(
                        onAddFile: {
                            viewModel.presentTorrentFileImporter()
                        },
                        onAddLink: {
                            viewModel.presentAddLinkSheet()
                        }
                    )
                }

                StatusBarView(
                    summary: viewModel.summary,
                    statusMessage: viewModel.transferActionStatusMessage,
                    errorMessage: viewModel.transferActionErrorMessage
                )
            }
            .navigationTitle("Transfers")
            .searchable(text: $viewModel.searchText, placement: .toolbar, prompt: "Filter torrents")
        }
    }

    @ToolbarContentBuilder
    private var sectionToolbar: some ToolbarContent {
        ToolbarItem {
            Picker("Section", selection: $viewModel.selectedSection) {
                ForEach(MainWindowSection.allCases) { section in
                    Label(section.title, systemImage: section.systemImage)
                        .tag(section)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 260)
        }
    }

    @ToolbarContentBuilder
    private var transferToolbar: some ToolbarContent {
        ToolbarItemGroup {
            Button {
                viewModel.presentTorrentFileImporter()
            } label: {
                Label("Add Torrent File", systemImage: "plus")
            }

            Button {
                viewModel.presentAddLinkSheet()
            } label: {
                Label("Add Torrent Link", systemImage: "link.badge.plus")
            }

            Divider()

            Button {
                Task {
                    await viewModel.startSelectedTorrent()
                }
            } label: {
                Label("Start", systemImage: "play.fill")
            }
            .disabled(viewModel.canStartSelectedTorrent == false)

            Button {
                Task {
                    await viewModel.pauseSelectedTorrent()
                }
            } label: {
                Label("Pause", systemImage: "pause.fill")
            }
            .disabled(viewModel.canPauseSelectedTorrent == false)

            Button {
                Task {
                    await viewModel.removeSelectedTorrentRespectingPreferences()
                }
            } label: {
                Label("Remove", systemImage: "trash")
            }
            .disabled(viewModel.canRemoveSelectedTorrent == false)
        }
    }

    private var appNavigationActions: AppNavigationActions {
        AppNavigationActions(
            showTransfers: {
                viewModel.showTransfers()
            },
            showLogsAndStatistics: {
                viewModel.showLogsAndStatistics()
            },
            selectedSection: viewModel.selectedSection
        )
    }

    private var torrentCommandActions: TorrentCommandActions {
        TorrentCommandActions(
            addTorrentFile: {
                viewModel.presentTorrentFileImporter()
            },
            addTorrentLink: {
                viewModel.presentAddLinkSheet()
            },
            start: {
                Task {
                    await viewModel.startSelectedTorrent()
                }
            },
            forceStart: {
                Task {
                    await viewModel.forceStartSelectedTorrents()
                }
            },
            pause: {
                Task {
                    await viewModel.pauseSelectedTorrent()
                }
            },
            remove: {
                Task {
                    await viewModel.removeSelectedTorrentRespectingPreferences()
                }
            },
            openDestination: {
                viewModel.openSelectedTorrentDestinations()
            },
            copy: { payload in
                viewModel.copySelectedTorrents(payload)
            },
            rename: {
                viewModel.presentRenameSelectedTorrent()
            },
            setLocation: {
                viewModel.presentSetLocationForSelectedTorrents()
            },
            recheck: {
                Task {
                    await viewModel.recheckSelectedTorrents()
                }
            },
            reannounce: {
                Task {
                    await viewModel.reannounceSelectedTorrents()
                }
            },
            moveQueue: { move in
                Task {
                    await viewModel.moveSelectedTorrentsInQueue(move)
                }
            },
            setSpeedLimits: {
                viewModel.presentSpeedLimitsForSelectedTorrents()
            },
            setShareLimits: {
                viewModel.presentShareRulesForSelectedTorrents()
            },
            canStart: viewModel.canStartSelectedTorrent,
            canForceStart: viewModel.canForceStartSelectedTorrent,
            canPause: viewModel.canPauseSelectedTorrent,
            canRemove: viewModel.canRemoveSelectedTorrent,
            hasSelection: viewModel.hasVisibleSelection,
            canRename: viewModel.canRenameSelectedTorrent,
            canSetLocation: viewModel.canSetLocationForSelectedTorrents,
            canQueue: viewModel.canQueueSelectedTorrents,
            canApplyTransferRules: viewModel.canApplyTransferRulesToSelectedTorrents
        )
    }

    @ViewBuilder
    private var transferContextMenu: some View {
        Button("Start") {
            Task {
                await viewModel.startSelectedTorrent()
            }
        }
        .disabled(viewModel.canStartSelectedTorrent == false)

        Button("Force Start") {
            Task {
                await viewModel.forceStartSelectedTorrents()
            }
        }
        .disabled(viewModel.canForceStartSelectedTorrent == false)

        Button("Pause") {
            Task {
                await viewModel.pauseSelectedTorrent()
            }
        }
        .disabled(viewModel.canPauseSelectedTorrent == false)

        Button("Remove") {
            Task {
                await viewModel.removeSelectedTorrentRespectingPreferences()
            }
        }
        .disabled(viewModel.canRemoveSelectedTorrent == false)

        Divider()

        Button("Open Destination") {
            viewModel.openSelectedTorrentDestinations()
        }
        .disabled(viewModel.hasVisibleSelection == false)

        Button("Rename...") {
            viewModel.presentRenameSelectedTorrent()
        }
        .disabled(viewModel.canRenameSelectedTorrent == false)

        Button("Set Location...") {
            viewModel.presentSetLocationForSelectedTorrents()
        }
        .disabled(viewModel.canSetLocationForSelectedTorrents == false)

        Button("Force Recheck") {
            Task {
                await viewModel.recheckSelectedTorrents()
            }
        }
        .disabled(viewModel.hasVisibleSelection == false)

        Button("Force Reannounce") {
            Task {
                await viewModel.reannounceSelectedTorrents()
            }
        }
        .disabled(viewModel.hasVisibleSelection == false)

        Menu("Queue") {
            ForEach(TorrentQueueMove.allCases) { move in
                Button(move.title) {
                    Task {
                        await viewModel.moveSelectedTorrentsInQueue(move)
                    }
                }
            }
        }
        .disabled(viewModel.canQueueSelectedTorrents == false)

        Button("Set Speed Limits...") {
            viewModel.presentSpeedLimitsForSelectedTorrents()
        }
        .disabled(viewModel.canApplyTransferRulesToSelectedTorrents == false)

        Button("Set Share Limits...") {
            viewModel.presentShareRulesForSelectedTorrents()
        }
        .disabled(viewModel.canApplyTransferRulesToSelectedTorrents == false)

        Menu("Copy") {
            ForEach(TransferCopyPayload.allCases) { payload in
                Button(payload.title) {
                    viewModel.copySelectedTorrents(payload)
                }
            }
        }
        .disabled(viewModel.hasVisibleSelection == false)
    }
}

private struct AddLinkSheetView: View {
    @Bindable var viewModel: MainWindowViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add Torrent Link")
                .font(.headline)

            TextField("magnet: or https://...", text: $viewModel.pendingMagnetURI, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(4...8)
                .frame(width: 520)
                .disabled(viewModel.isAddingMagnet)

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text("Save path")
                        .foregroundStyle(.secondary)
                    TextField("Downloads folder", text: $viewModel.pendingSavePath)
                        .textFieldStyle(.roundedBorder)
                }

                GridRow {
                    Text("Category")
                        .foregroundStyle(.secondary)
                    TextField("Optional", text: $viewModel.pendingCategory)
                        .textFieldStyle(.roundedBorder)
                }

                GridRow {
                    Text("Tags")
                        .foregroundStyle(.secondary)
                    TextField("Comma separated", text: $viewModel.pendingTagsText)
                        .textFieldStyle(.roundedBorder)
                }
            }
            .frame(width: 520)
            .disabled(viewModel.isAddingMagnet)

            Toggle("Start paused", isOn: $viewModel.pendingStartPaused)
                .disabled(viewModel.isAddingMagnet)

            if let status = viewModel.addLinkStatusMessage {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let error = viewModel.addLinkErrorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }

            HStack {
                Spacer()

                Button(viewModel.isAddingMagnet ? "Cancel Download" : "Cancel") {
                    viewModel.cancelPendingAddLink()
                }

                Button("Add") {
                    viewModel.submitPendingAddLink()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(viewModel.isAddingMagnet)
            }
        }
        .padding()
    }
}

private struct RemoveTorrentSheetView: View {
    @Bindable var viewModel: MainWindowViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Remove Torrent")
                .font(.headline)

            Text(viewModel.selectedTorrentRemovalMessage)
                .fixedSize(horizontal: false, vertical: true)

            Toggle("Delete downloaded files", isOn: $viewModel.deleteDownloadedFilesOnRemoval)

            if let error = viewModel.removeTorrentErrorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }

            HStack {
                Spacer()

                Button("Cancel") {
                    viewModel.isRemoveConfirmationPresented = false
                }
                .disabled(viewModel.isRemovingTorrent)

                Button("Remove") {
                    Task {
                        await viewModel.removeSelectedTorrent(
                            deletingFiles: viewModel.deleteDownloadedFilesOnRemoval
                        )
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(viewModel.isRemovingTorrent)
            }
        }
        .frame(width: 420)
        .padding()
    }
}

private struct RenameTorrentSheetView: View {
    @Bindable var viewModel: MainWindowViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rename Torrent")
                .font(.headline)

            TextField("Name", text: $viewModel.pendingTorrentName)
                .textFieldStyle(.roundedBorder)

            if let error = viewModel.transferActionErrorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }

            HStack {
                Spacer()

                Button("Cancel") {
                    viewModel.isRenameSheetPresented = false
                }

                Button("Rename") {
                    Task {
                        await viewModel.renameSelectedTorrent()
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 420)
        .padding()
    }
}

private struct SetLocationSheetView: View {
    @Bindable var viewModel: MainWindowViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Set Location")
                .font(.headline)

            TextField("Download location", text: $viewModel.pendingLocationPath)
                .textFieldStyle(.roundedBorder)

            if let error = viewModel.transferActionErrorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }

            HStack {
                Spacer()

                Button("Cancel") {
                    viewModel.isSetLocationSheetPresented = false
                }

                Button("Apply") {
                    Task {
                        await viewModel.setLocationOfSelectedTorrents()
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 480)
        .padding()
    }
}

private struct SpeedLimitsSheetView: View {
    @Bindable var viewModel: MainWindowViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Set Speed Limits")
                .font(.headline)

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text("Download")
                        .foregroundStyle(.secondary)

                    TextField("Unlimited", text: $viewModel.pendingDownloadLimitKiB)
                        .textFieldStyle(.roundedBorder)

                    Text("KiB/s")
                        .foregroundStyle(.secondary)
                }

                GridRow {
                    Text("Upload")
                        .foregroundStyle(.secondary)

                    TextField("Unlimited", text: $viewModel.pendingUploadLimitKiB)
                        .textFieldStyle(.roundedBorder)

                    Text("KiB/s")
                        .foregroundStyle(.secondary)
                }
            }

            Text("Leave a field blank or enter 0 for unlimited.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let error = viewModel.transferActionErrorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }

            HStack {
                Spacer()

                Button("Cancel") {
                    viewModel.isSpeedLimitsSheetPresented = false
                }

                Button("Apply") {
                    Task {
                        await viewModel.applyPendingSpeedLimits()
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 420)
        .padding()
    }
}

private struct ShareLimitsSheetView: View {
    @Bindable var viewModel: MainWindowViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Set Share Limits")
                .font(.headline)

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text("Ratio")
                        .foregroundStyle(.secondary)

                    TextField("Unlimited", text: $viewModel.pendingShareRatioLimit)
                        .textFieldStyle(.roundedBorder)
                }

                GridRow {
                    Text("Seeding time")
                        .foregroundStyle(.secondary)

                    TextField("Unlimited", text: $viewModel.pendingSeedingTimeLimitMinutes)
                        .textFieldStyle(.roundedBorder)

                    Text("minutes")
                        .foregroundStyle(.secondary)
                }

                GridRow {
                    Text("Then")
                        .foregroundStyle(.secondary)

                    Picker("Stop condition", selection: $viewModel.pendingStopCondition) {
                        ForEach(TorrentStopCondition.allCases, id: \.self) { condition in
                            Text(condition.displayName)
                                .tag(condition)
                        }
                    }
                    .labelsHidden()
                }
            }

            Text("Leave ratio or time blank, or enter 0, for unlimited.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let error = viewModel.transferActionErrorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }

            HStack {
                Spacer()

                Button("Cancel") {
                    viewModel.isShareLimitsSheetPresented = false
                }

                Button("Apply") {
                    Task {
                        await viewModel.applyPendingShareRules()
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 460)
        .padding()
    }
}

#Preview("Empty") {
    MainWindowView(viewModel: AppEnvironment.live.makeMainWindowViewModel())
}

#Preview("Preview Data") {
    MainWindowView(viewModel: AppEnvironment.preview.makeMainWindowViewModel())
}

private extension UTType {
    static var torrentFile: UTType {
        UTType(filenameExtension: "torrent") ?? .data
    }
}
