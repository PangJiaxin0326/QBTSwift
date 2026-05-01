import SwiftUI

struct RSSView: View {
    @Bindable var viewModel: RSSViewModel

    var body: some View {
        NavigationSplitView {
            List(selection: $viewModel.selectedSidebarSelection) {
                Section {
                    Label("All Feeds", systemImage: "tray.full")
                        .badge(viewModel.library.feeds.count)
                        .tag(RSSSidebarSelection.all)

                    Label("Unread", systemImage: "envelope.badge")
                        .badge(viewModel.totalUnreadCount)
                        .tag(RSSSidebarSelection.unread)
                }

                Section("Folders") {
                    ForEach(viewModel.folders) { folder in
                        DisclosureGroup {
                            ForEach(viewModel.feeds(in: folder.id)) { feed in
                                RSSFeedRow(feed: feed)
                                    .tag(RSSSidebarSelection.feed(feed.id))
                            }
                        } label: {
                            Label(folder.title, systemImage: "folder")
                                .badge(viewModel.unreadCount(for: folder))
                        }
                        .tag(RSSSidebarSelection.folder(folder.id))
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 260)
        } detail: {
            VSplitView {
                RSSArticleTable(viewModel: viewModel)
                    .frame(minHeight: 240)

                RSSArticleDetailView(article: viewModel.selectedArticle)
                    .frame(minHeight: 220, idealHeight: 280)
            }
            .navigationTitle("RSS")
            .searchable(text: $viewModel.articleSearchText, placement: .toolbar, prompt: "Filter articles")
        }
        .sheet(isPresented: $viewModel.isAddFeedSheetPresented) {
            RSSAddFeedSheetView(viewModel: viewModel)
        }
        .sheet(isPresented: $viewModel.isAddFolderSheetPresented) {
            RSSAddFolderSheetView(viewModel: viewModel)
        }
        .sheet(isPresented: $viewModel.isAutoDownloaderSheetPresented) {
            RSSAutoDownloaderSheetView(viewModel: viewModel)
        }
        .task {
            await viewModel.load()
        }
        .onChange(of: viewModel.selectedSidebarSelection) { _, selection in
            if let selection {
                viewModel.selectSidebar(selection)
            }
        }
        .onChange(of: viewModel.articleSearchText) {
            viewModel.selectSidebar(viewModel.selectedSidebarSelection ?? .all)
        }
        .toolbar {
            ToolbarItemGroup {
                Button {
                    viewModel.presentAddFeedSheet()
                } label: {
                    Label("Add Feed", systemImage: "plus")
                }

                Button {
                    viewModel.presentAddFolderSheet()
                } label: {
                    Label("New Folder", systemImage: "folder.badge.plus")
                }

                Button {
                    Task {
                        await viewModel.refreshSelectedFeeds()
                    }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(viewModel.isRefreshing)

                Button {
                    Task {
                        await viewModel.markSelectedArticleRead()
                    }
                } label: {
                    Label("Mark Read", systemImage: "envelope.open")
                }
                .disabled(viewModel.selectedArticle == nil)

                Button {
                    Task {
                        await viewModel.addSelectedArticleToTransfers()
                    }
                } label: {
                    Label("Add Link", systemImage: "link.badge.plus")
                }
                .disabled(viewModel.canAddSelectedArticleToTransfers == false)

                Button {
                    viewModel.presentAutoDownloaderSheet()
                } label: {
                    Label("RSS Downloader", systemImage: "tray.and.arrow.down")
                }
            }
        }
    }
}

private struct RSSFeedRow: View {
    var feed: RSSFeedSubscription

    var body: some View {
        Label(feed.title, systemImage: "dot.radiowaves.left.and.right")
            .badge(feed.unreadCount)
    }
}

private struct RSSArticleTable: View {
    @Bindable var viewModel: RSSViewModel

    var body: some View {
        VStack(spacing: 0) {
            Table(viewModel.visibleArticles, selection: $viewModel.selectedArticleID) {
                TableColumn("Title") { item in
                    HStack(spacing: 6) {
                        Circle()
                            .fill(item.article.isRead ? Color.clear : Color.accentColor)
                            .frame(width: 6, height: 6)
                        Text(item.article.title)
                            .fontWeight(item.article.isRead ? .regular : .semibold)
                    }
                }

                TableColumn("Feed") { item in
                    Text(item.feedTitle)
                        .foregroundStyle(.secondary)
                }
                .width(min: 120, ideal: 160)

                TableColumn("Date") { item in
                    Text(item.article.publishedAt?.formatted(date: .abbreviated, time: .shortened) ?? "")
                        .foregroundStyle(.secondary)
                }
                .width(min: 120, ideal: 160)
            }

            RSSStatusStrip(
                statusMessage: viewModel.statusMessage,
                errorMessage: viewModel.errorMessage,
                isRefreshing: viewModel.isRefreshing
            )
        }
    }
}

private struct RSSStatusStrip: View {
    var statusMessage: String?
    var errorMessage: String?
    var isRefreshing: Bool

    var body: some View {
        HStack(spacing: 8) {
            if isRefreshing {
                ProgressView()
                    .controlSize(.small)
            }

            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            } else if let statusMessage {
                Text(statusMessage)
                    .foregroundStyle(.secondary)
            } else {
                Text(" ")
            }

            Spacer()
        }
        .font(.caption)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.bar)
    }
}

private struct RSSArticleDetailView: View {
    var article: RSSArticle?

    var body: some View {
        Group {
            if let article {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(article.title)
                            .font(.title3)
                            .fontWeight(.semibold)
                            .textSelection(.enabled)

                        HStack(spacing: 12) {
                            if let author = article.author, author.isEmpty == false {
                                Label(author, systemImage: "person")
                            }

                            if let publishedAt = article.publishedAt {
                                Label(publishedAt.formatted(date: .abbreviated, time: .shortened), systemImage: "calendar")
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)

                        if let source = article.torrentSource {
                            Link(source.absoluteString, destination: source)
                                .font(.caption)
                                .textSelection(.enabled)
                        }

                        if let summary = article.summary, summary.isEmpty == false {
                            Text(summary)
                                .textSelection(.enabled)
                        } else {
                            Text("No article preview is available.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                }
            } else {
                ContentUnavailableView("No Article Selected", systemImage: "newspaper")
            }
        }
    }
}

private struct RSSAddFeedSheetView: View {
    @Bindable var viewModel: RSSViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add RSS Feed")
                .font(.headline)

            TextField("Feed URL", text: $viewModel.pendingFeedURL)
                .textFieldStyle(.roundedBorder)

            TextField("Title", text: $viewModel.pendingFeedTitle)
                .textFieldStyle(.roundedBorder)

            TextField("Folder", text: $viewModel.pendingFolderTitle)
                .textFieldStyle(.roundedBorder)

            if let errorMessage = viewModel.errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }

            HStack {
                Spacer()

                Button("Cancel") {
                    viewModel.isAddFeedSheetPresented = false
                }

                Button("Add") {
                    Task {
                        await viewModel.addPendingFeed()
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 460)
        .padding()
    }
}

private struct RSSAddFolderSheetView: View {
    @Bindable var viewModel: RSSViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New RSS Folder")
                .font(.headline)

            TextField("Folder name", text: $viewModel.pendingNewFolderTitle)
                .textFieldStyle(.roundedBorder)

            if let errorMessage = viewModel.errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }

            HStack {
                Spacer()

                Button("Cancel") {
                    viewModel.isAddFolderSheetPresented = false
                }

                Button("Add") {
                    Task {
                        await viewModel.addPendingFolder()
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 360)
        .padding()
    }
}

private struct RSSAutoDownloaderSheetView: View {
    @Bindable var viewModel: RSSViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("RSS Downloader")
                    .font(.headline)

                Spacer()

                Toggle("Enable auto downloading", isOn: $viewModel.autoDownloadState.isProcessingEnabled)
                    .toggleStyle(.switch)
            }

            HSplitView {
                VStack(alignment: .leading, spacing: 8) {
                    List(selection: $viewModel.selectedAutoDownloadRuleID) {
                        ForEach(viewModel.autoDownloadState.rules) { rule in
                            HStack {
                                Text(rule.name)
                                Spacer()
                                Text("#\(rule.priority)")
                                    .foregroundStyle(.secondary)
                            }
                            .tag(rule.id)
                        }
                    }
                    .frame(minWidth: 180, idealWidth: 220)

                    HStack {
                        Button {
                            viewModel.addAutoDownloadRule()
                        } label: {
                            Label("Add Rule", systemImage: "plus")
                        }

                        Button {
                            viewModel.removeSelectedAutoDownloadRule()
                        } label: {
                            Label("Remove Rule", systemImage: "minus")
                        }
                        .disabled(viewModel.selectedAutoDownloadRuleID == nil)
                    }
                }

                Group {
                    if selectedRuleIndex != nil {
                        ruleEditor
                    } else {
                        ContentUnavailableView("No Rule Selected", systemImage: "tray.and.arrow.down")
                    }
                }
                .frame(minWidth: 520)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Import / Export JSON")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                TextEditor(text: $viewModel.autoDownloadRulesJSON)
                    .font(.system(.caption, design: .monospaced))
                    .frame(height: 110)
                    .overlay {
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(.quaternary)
                    }
            }

            if let errorMessage = viewModel.errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            } else if let statusMessage = viewModel.statusMessage {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Button("Import JSON") {
                    Task {
                        await viewModel.importAutoDownloadRulesFromText()
                    }
                }

                Button("Export JSON") {
                    viewModel.exportAutoDownloadRulesToText()
                }

                Button("Run Rules") {
                    Task {
                        await viewModel.runAutoDownloaderNow()
                    }
                }
                .disabled(viewModel.isAutoDownloading)

                Spacer()

                Button("Save") {
                    Task {
                        await viewModel.saveAutoDownloadState()
                    }
                }
                .keyboardShortcut(.defaultAction)

                Button("Close") {
                    viewModel.isAutoDownloaderSheetPresented = false
                }
            }
        }
        .frame(width: 820, height: 680)
        .padding()
    }

    private var ruleEditor: some View {
        Form {
            Toggle("Enabled", isOn: ruleBinding(\.isEnabled, default: true))
            TextField("Name", text: ruleBinding(\.name, default: ""))
            TextField("Priority", value: ruleBinding(\.priority, default: 0), format: .number)
            Toggle("Use regular expressions", isOn: ruleBinding(\.useRegex, default: false))
            TextField("Must contain", text: ruleBinding(\.mustContain, default: ""))
            TextField("Must not contain", text: ruleBinding(\.mustNotContain, default: ""))
            TextField("Episode filter", text: ruleBinding(\.episodeFilter, default: ""))
            TextField("Feed URLs", text: feedURLsBinding)
            TextField("Ignore days", value: ruleBinding(\.ignoreDays, default: 0), format: .number)
            Toggle("Smart episode filter", isOn: ruleBinding(\.useSmartEpisodeFilter, default: false))
            Toggle("Allow REPACK/PROPER", isOn: ruleBinding(\.allowRepackOrProper, default: true))
            TextField("Save path", text: addOptionsBinding(\.savePath, default: ""))
            TextField("Category", text: addOptionsBinding(\.category, default: ""))
            TextField("Tags", text: tagsBinding)
            Toggle("Start immediately", isOn: addOptionsBinding(\.startImmediately, default: true))
        }
        .formStyle(.grouped)
    }

    private var selectedRuleIndex: Int? {
        guard let selectedAutoDownloadRuleID = viewModel.selectedAutoDownloadRuleID else {
            return nil
        }

        return viewModel.autoDownloadState.rules.firstIndex { $0.id == selectedAutoDownloadRuleID }
    }

    private func ruleBinding<Value>(
        _ keyPath: WritableKeyPath<RSSAutoDownloadRule, Value>,
        default defaultValue: Value
    ) -> Binding<Value> {
        Binding {
            guard let selectedRuleIndex else {
                return defaultValue
            }

            return viewModel.autoDownloadState.rules[selectedRuleIndex][keyPath: keyPath]
        } set: { newValue in
            guard let selectedRuleIndex else {
                return
            }

            viewModel.autoDownloadState.rules[selectedRuleIndex][keyPath: keyPath] = newValue
        }
    }

    private func addOptionsBinding<Value>(
        _ keyPath: WritableKeyPath<RSSAutoDownloadAddOptions, Value>,
        default defaultValue: Value
    ) -> Binding<Value> {
        Binding {
            guard let selectedRuleIndex else {
                return defaultValue
            }

            return viewModel.autoDownloadState.rules[selectedRuleIndex].addOptions[keyPath: keyPath]
        } set: { newValue in
            guard let selectedRuleIndex else {
                return
            }

            viewModel.autoDownloadState.rules[selectedRuleIndex].addOptions[keyPath: keyPath] = newValue
        }
    }

    private var feedURLsBinding: Binding<String> {
        Binding {
            guard let selectedRuleIndex else {
                return ""
            }

            return viewModel.autoDownloadState.rules[selectedRuleIndex].affectedFeedURLs
                .map(\.absoluteString)
                .joined(separator: ", ")
        } set: { newValue in
            guard let selectedRuleIndex else {
                return
            }

            viewModel.autoDownloadState.rules[selectedRuleIndex].affectedFeedURLs = newValue
                .split(separator: ",")
                .compactMap { URL(string: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
    }

    private var tagsBinding: Binding<String> {
        Binding {
            guard let selectedRuleIndex else {
                return ""
            }

            return viewModel.autoDownloadState.rules[selectedRuleIndex].addOptions.tags.sorted().joined(separator: ", ")
        } set: { newValue in
            guard let selectedRuleIndex else {
                return
            }

            viewModel.autoDownloadState.rules[selectedRuleIndex].addOptions.tags = Set(
                newValue
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { $0.isEmpty == false }
            )
        }
    }
}

#Preview {
    RSSView(
        viewModel: RSSViewModel(
            initialLibrary: RSSLibrarySnapshot(
                folders: RSSLibrarySnapshot.empty.folders,
                feeds: [
                    RSSFeedSubscription(
                        title: "Linux ISOs",
                        url: URL(string: "https://example.invalid/feed.xml")!,
                        folderID: RSSLibrarySnapshot.defaultFolderID,
                        articles: [
                            RSSArticle(
                                title: "Ubuntu 26.04",
                                link: URL(string: "magnet:?xt=urn:btih:2222222222222222222222222222222222222222"),
                                publishedAt: Date(),
                                summary: "A small release note."
                            )
                        ]
                    )
                ]
            )
        )
    )
}
