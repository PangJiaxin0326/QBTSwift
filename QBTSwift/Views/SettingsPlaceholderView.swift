import SwiftUI
import UniformTypeIdentifiers

struct SettingsPlaceholderView: View {
    @Bindable var viewModel: PreferencesViewModel
    @State private var directorySelection: WatchedFolderDirectorySelection?

    var body: some View {
        VStack(spacing: 0) {
            TabView {
                downloadsForm
                    .tabItem {
                        Label("Downloads", systemImage: "arrow.down.circle")
                    }

                transferListForm
                    .tabItem {
                        Label("Transfers", systemImage: "tablecells")
                    }

                connectionForm
                    .tabItem {
                        Label("Connection", systemImage: "network")
                    }

                proxyForm
                    .tabItem {
                        Label("Proxy", systemImage: "point.3.connected.trianglepath.dotted")
                    }

                speedForm
                    .tabItem {
                        Label("Speed", systemImage: "speedometer")
                    }

                bitTorrentForm
                    .tabItem {
                        Label("BitTorrent", systemImage: "arrow.up.arrow.down.circle")
                    }

                advancedForm
                    .tabItem {
                        Label("Advanced", systemImage: "gearshape.2")
                    }

                integrationForm
                    .tabItem {
                        Label("macOS", systemImage: "macwindow")
                    }
            }
            .disabled(viewModel.isApplying)

            Divider()

            HStack {
                if let validationMessage = viewModel.validationMessage {
                    Text(validationMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }

                Spacer()

                Button("Reset") {
                    Task {
                        await viewModel.resetToDefaults()
                    }
                }
                .disabled(viewModel.isApplying)

                Button("Cancel") {
                    viewModel.cancel()
                }
                .disabled(viewModel.isApplying || viewModel.hasChanges == false)

                Button("Apply") {
                    Task {
                        await viewModel.apply()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(viewModel.isApplying || viewModel.hasChanges == false)
            }
            .padding()
        }
        .frame(width: 820, height: 660)
        .task {
            if viewModel.hasLoaded == false {
                await viewModel.load()
            }
        }
        .fileImporter(
            isPresented: Binding(
                get: { directorySelection != nil },
                set: { isPresented in
                    if isPresented == false {
                        directorySelection = nil
                    }
                }
            ),
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            guard let selection = directorySelection else {
                return
            }

            defer { directorySelection = nil }
            switch result {
            case let .success(urls):
                guard let url = urls.first else {
                    return
                }
                viewModel.setWatchedFolderDirectory(url, for: selection.ruleID, target: selection.target)
            case let .failure(error):
                viewModel.validationMessage = error.localizedDescription
            }
        }
    }

    private var downloadsForm: some View {
        Form {
            Section("Defaults") {
                TextField("Default save path", text: $viewModel.draft.downloads.defaultSavePath)
                Toggle("Start transfers after adding", isOn: $viewModel.draft.downloads.startTransfersAfterAdding)
                TextField("Default category", text: $viewModel.draft.downloads.defaultCategory)
                TextField("Default tags", text: $viewModel.defaultTagsText)
            }

            Section("Watched Folders") {
                ForEach($viewModel.draft.downloads.watchedFolders) { $rule in
                    watchedFolderRow(rule: $rule)
                }

                Button {
                    viewModel.addWatchedFolderRule()
                } label: {
                    Label("Add Watched Folder", systemImage: "folder.badge.plus")
                }
            }

            Section("Removal") {
                Toggle("Confirm before removing torrents", isOn: $viewModel.draft.confirmations.confirmTorrentRemoval)
                Toggle("Delete downloaded files by default", isOn: $viewModel.draft.confirmations.deleteDownloadedFilesByDefault)
            }
        }
        .formStyle(.grouped)
        .padding()
    }

    @ViewBuilder
    private func watchedFolderRow(rule: Binding<WatchedFolderRule>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Toggle("Enabled", isOn: rule.isEnabled)
                Toggle("Include subfolders", isOn: rule.isRecursive)

                Spacer()

                Button(role: .destructive) {
                    viewModel.removeWatchedFolderRule(id: rule.wrappedValue.id)
                } label: {
                    Label("Remove", systemImage: "trash")
                }
                .labelStyle(.iconOnly)
                .help("Remove watched folder")
            }

            TextField("Watched folder path", text: Binding(
                get: { rule.wrappedValue.folderURL.path },
                set: {
                    viewModel.setWatchedFolderPath($0, for: rule.wrappedValue.id, target: .watchedFolder)
                }
            ))
            .textFieldStyle(.roundedBorder)
            Button {
                directorySelection = WatchedFolderDirectorySelection(
                    ruleID: rule.wrappedValue.id,
                    target: .watchedFolder
                )
            } label: {
                Label("Choose Watched Folder", systemImage: "folder")
            }

            TextField("Save path", text: Binding(
                get: { rule.wrappedValue.saveDirectory.path },
                set: {
                    viewModel.setWatchedFolderPath($0, for: rule.wrappedValue.id, target: .saveDirectory)
                }
            ))
            .textFieldStyle(.roundedBorder)
            Button {
                directorySelection = WatchedFolderDirectorySelection(
                    ruleID: rule.wrappedValue.id,
                    target: .saveDirectory
                )
            } label: {
                Label("Choose Save Folder", systemImage: "folder")
            }

            HStack {
                TextField("Category", text: rule.category)
                TextField("Tags", text: Binding(
                    get: { viewModel.watchedFolderTagsText(for: rule.wrappedValue) },
                    set: { viewModel.setWatchedFolderTags($0, for: rule.wrappedValue.id) }
                ))
                Toggle("Start", isOn: rule.startImmediately)
                    .toggleStyle(.checkbox)
            }
        }
        .padding(.vertical, 4)
    }

    private var transferListForm: some View {
        Form {
            Toggle("Show categories and tags in sidebar", isOn: $viewModel.draft.transferList.showCategoriesAndTagsInSidebar)

            Section("Columns") {
                ForEach(TransferListColumn.allCases) { column in
                    Toggle(column.title, isOn: Binding(
                        get: { viewModel.draft.transferList.visibleColumns.contains(column) },
                        set: { viewModel.setTransferColumn(column, isVisible: $0) }
                    ))
                }
            }
        }
        .formStyle(.grouped)
        .padding()
    }

    private var connectionForm: some View {
        Form {
            Section("Listening") {
                Toggle("Allow incoming connections", isOn: $viewModel.draft.network.allowIncomingConnections)
                TextField("Listen port", value: $viewModel.draft.network.listenPort, format: .number)
                    .disabled(viewModel.draft.network.allowIncomingConnections == false)
                Toggle("Use UPnP / NAT-PMP port mapping", isOn: $viewModel.draft.network.portMappingEnabled)
            }

            Section("Limits") {
                TextField("Global maximum connections", value: $viewModel.draft.advanced.maximumConnections, format: .number)
                TextField("Maximum connections per torrent", value: $viewModel.draft.network.maximumConnectionsPerTorrent, format: .number)
            }
        }
        .formStyle(.grouped)
        .padding()
    }

    private var proxyForm: some View {
        Form {
            Picker("Type", selection: $viewModel.draft.network.proxyKind) {
                ForEach(TorrentProxyKind.allCases) { kind in
                    Text(kind.title).tag(kind)
                }
            }
            TextField("Host", text: $viewModel.draft.network.proxyHost)
                .disabled(viewModel.draft.network.proxyKind == .none)
            TextField("Port", value: $viewModel.draft.network.proxyPort, format: .number)
                .disabled(viewModel.draft.network.proxyKind == .none)

            Section("Use Proxy For") {
                Toggle("General downloads", isOn: $viewModel.draft.network.useProxyForGeneralRequests)
                Toggle("RSS", isOn: $viewModel.draft.network.useProxyForRSS)
                Toggle("BitTorrent", isOn: $viewModel.draft.network.useProxyForBitTorrent)
                Toggle("Peer connections", isOn: $viewModel.draft.network.proxyPeerConnections)
            }
            .disabled(viewModel.draft.network.proxyKind == .none)
        }
        .formStyle(.grouped)
        .padding()
    }

    private var speedForm: some View {
        Form {
            Section("Global Limits") {
                TextField("Download limit (KiB/s)", value: $viewModel.draft.speed.downloadLimitKiBPerSecond, format: .number)
                TextField("Upload limit (KiB/s)", value: $viewModel.draft.speed.uploadLimitKiBPerSecond, format: .number)
            }

            Section("Alternative Limits") {
                Toggle("Use alternative limits", isOn: $viewModel.draft.speed.isAlternativeLimitEnabled)
                TextField("Alternative download limit (KiB/s)", value: $viewModel.draft.speed.alternativeDownloadLimitKiBPerSecond, format: .number)
                TextField("Alternative upload limit (KiB/s)", value: $viewModel.draft.speed.alternativeUploadLimitKiBPerSecond, format: .number)
            }

            Section("Scheduler") {
                Toggle("Enable scheduler", isOn: $viewModel.draft.speed.scheduler.isEnabled)
                DatePicker(
                    "From",
                    selection: schedulerDateBinding(\.startMinuteOfDay),
                    displayedComponents: .hourAndMinute
                )
                .disabled(viewModel.draft.speed.scheduler.isEnabled == false)
                DatePicker(
                    "To",
                    selection: schedulerDateBinding(\.endMinuteOfDay),
                    displayedComponents: .hourAndMinute
                )
                .disabled(viewModel.draft.speed.scheduler.isEnabled == false)
                Picker("Days", selection: $viewModel.draft.speed.scheduler.days) {
                    ForEach(SpeedScheduleDays.allCases) { days in
                        Text(days.title).tag(days)
                    }
                }
                .disabled(viewModel.draft.speed.scheduler.isEnabled == false)
            }

            Section("Rate Accounting") {
                Toggle("Apply limits to uTP connections", isOn: $viewModel.draft.speed.limitUTPRate)
                Toggle("Include protocol overhead", isOn: $viewModel.draft.speed.includeProtocolOverhead)
                Toggle("Apply limits to local peers", isOn: $viewModel.draft.speed.limitLocalPeerRates)
            }
        }
        .formStyle(.grouped)
        .padding()
    }

    private var bitTorrentForm: some View {
        Form {
            Toggle("Enable DHT", isOn: $viewModel.draft.advanced.enableDHT)
            Toggle("Enable PeX", isOn: $viewModel.draft.advanced.enablePeX)
                .help("Peer Exchange changes apply to current and future transfers.")
            Toggle("Enable local peer discovery", isOn: $viewModel.draft.advanced.enableLSD)
        }
        .formStyle(.grouped)
        .padding()
    }

    private var advancedForm: some View {
        Form {
            Section("Libtorrent") {
                TextField("Outgoing connections per second", value: $viewModel.draft.advanced.connectionSpeed, format: .number)
                TextField("Request queue size", value: $viewModel.draft.advanced.requestQueueSize, format: .number)
                TextField("DHT bootstrap nodes", text: $viewModel.draft.advanced.dhtBootstrapNodes, axis: .vertical)
                    .lineLimit(2...4)
            }
        }
        .formStyle(.grouped)
        .padding()
    }

    private func schedulerDateBinding(_ keyPath: WritableKeyPath<SpeedSchedulerPreferences, Int>) -> Binding<Date> {
        Binding(
            get: {
                Self.date(forMinuteOfDay: viewModel.draft.speed.scheduler[keyPath: keyPath])
            },
            set: { date in
                viewModel.draft.speed.scheduler[keyPath: keyPath] = Self.minuteOfDay(from: date)
            }
        )
    }

    private static func date(forMinuteOfDay minuteOfDay: Int) -> Date {
        let clampedMinute = min(max(minuteOfDay, 0), 1_439)
        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.year = 2001
        components.month = 1
        components.day = 1
        components.hour = clampedMinute / 60
        components.minute = clampedMinute % 60
        return components.date ?? Date(timeIntervalSinceReferenceDate: 0)
    }

    private static func minuteOfDay(from date: Date) -> Int {
        let components = Calendar(identifier: .gregorian).dateComponents([.hour, .minute], from: date)
        return ((components.hour ?? 0) * 60) + (components.minute ?? 0)
    }

    private var integrationForm: some View {
        Form {
            Toggle("Show notifications", isOn: $viewModel.draft.macOSIntegration.notificationsEnabled)
            Toggle("Show Dock badge", isOn: $viewModel.draft.macOSIntegration.dockBadgeEnabled)
            Toggle("Show menu bar speed item", isOn: $viewModel.draft.macOSIntegration.menuBarSpeedItemEnabled)
            Toggle("Prevent sleep while transfers are active", isOn: $viewModel.draft.macOSIntegration.inhibitSleepWhileActive)
        }
        .formStyle(.grouped)
        .padding()
    }
}

private struct WatchedFolderDirectorySelection: Identifiable {
    var ruleID: WatchedFolderRule.ID
    var target: WatchedFolderDirectoryTarget

    var id: String {
        "\(ruleID.uuidString)-\(target)"
    }
}
