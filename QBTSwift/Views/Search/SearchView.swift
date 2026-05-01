import AppKit
import SwiftUI

struct SearchView: View {
    @Bindable var viewModel: SearchViewModel

    var body: some View {
        NavigationSplitView {
            List(selection: $viewModel.selectedJobID) {
                Section("Searches") {
                    ForEach(viewModel.jobs) { job in
                        SearchJobRow(job: job)
                            .tag(job.id)
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 260)
        } detail: {
            VStack(spacing: 0) {
                SearchControlsView(viewModel: viewModel)
                    .padding(.horizontal)
                    .padding(.vertical, 10)

                Divider()

                SearchResultsTable(viewModel: viewModel)

                SearchStatusStrip(
                    statusMessage: viewModel.statusMessage,
                    errorMessage: viewModel.errorMessage,
                    compatibilitySummary: viewModel.compatibilitySummary,
                    isSearching: viewModel.isSearching,
                    resultCount: viewModel.visibleResults.count
                )
            }
            .navigationTitle("Search")
        }
        .task {
            if viewModel.hasLoaded == false {
                await viewModel.load()
            }
        }
    }
}

private struct SearchControlsView: View {
    @Bindable var viewModel: SearchViewModel

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) {
            GridRow {
                TextField("Search", text: $viewModel.query)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 280)
                    .onSubmit {
                        Task {
                            await viewModel.startSearch()
                        }
                    }

                Picker("Category", selection: $viewModel.selectedCategory) {
                    ForEach(viewModel.categories, id: \.self) { category in
                        Text(category == SearchCategory.all ? "All" : category.capitalized)
                            .tag(category)
                    }
                }
                .labelsHidden()
                .frame(width: 140)

                Menu {
                    ForEach(viewModel.plugins) { plugin in
                        Button {
                            viewModel.togglePlugin(plugin.id)
                        } label: {
                            if viewModel.selectedPluginIDs.contains(plugin.id) {
                                Label(plugin.name, systemImage: "checkmark")
                            } else {
                                Text(plugin.name)
                            }
                        }
                    }
                } label: {
                    Label(viewModel.selectedPluginSummary, systemImage: "puzzlepiece.extension")
                }
                .frame(minWidth: 160)

                Button {
                    Task {
                        await viewModel.startSearch()
                    }
                } label: {
                    Label("Search", systemImage: "magnifyingglass")
                }
                .disabled(viewModel.isSearching)

                Button {
                    viewModel.stopSearch()
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                }
                .disabled(viewModel.isSearching == false)

                Button {
                    Task {
                        await viewModel.refreshSelectedJob()
                    }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(viewModel.selectedJob == nil || viewModel.isSearching)

                Button {
                    Task {
                        await viewModel.addSelectedResultToTransfers()
                    }
                } label: {
                    Label("Add Result", systemImage: "link.badge.plus")
                }
                .disabled(viewModel.canAddSelectedResult == false)
            }

            GridRow {
                TextField("Filter results", text: $viewModel.resultFilterText)
                    .textFieldStyle(.roundedBorder)

                TextField("Min seeders", text: $viewModel.minimumSeedersText)
                    .textFieldStyle(.roundedBorder)

                TextField("Max seeders", text: $viewModel.maximumSeedersText)
                    .textFieldStyle(.roundedBorder)

                TextField("Min MiB", text: $viewModel.minimumSizeMiBText)
                    .textFieldStyle(.roundedBorder)

                TextField("Max MiB", text: $viewModel.maximumSizeMiBText)
                    .textFieldStyle(.roundedBorder)

                Picker("Sort", selection: $viewModel.sort) {
                    ForEach(SearchResultSort.allCases) { sort in
                        Text(sort.title).tag(sort)
                    }
                }
                .labelsHidden()

                Toggle("Asc", isOn: $viewModel.isSortAscending)
                    .toggleStyle(.checkbox)
            }
        }
    }
}

private struct SearchJobRow: View {
    var job: SearchJobSnapshot

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(job.request.query)
                    .lineLimit(1)
                Text("\(job.results.count) results")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: systemImage)
                .foregroundStyle(color)
        }
    }

    private var systemImage: String {
        switch job.status {
        case .queued:
            "clock"
        case .running:
            "magnifyingglass"
        case .finished:
            "checkmark.circle"
        case .failed:
            "exclamationmark.triangle"
        case .cancelled:
            "xmark.circle"
        }
    }

    private var color: Color {
        switch job.status {
        case .failed:
            .red
        case .cancelled:
            .secondary
        default:
            .secondary
        }
    }
}

private struct SearchResultsTable: View {
    @Bindable var viewModel: SearchViewModel

    var body: some View {
        Table(viewModel.visibleResults, selection: $viewModel.selectedResultID) {
            TableColumn("Name") { result in
                Text(result.title)
                    .lineLimit(1)
            }
            .width(min: 260, ideal: 420)

            TableColumn("Size") { result in
                Text(TransferFormatters.byteCount(result.sizeBytes))
                    .monospacedDigit()
            }
            .width(min: 90, ideal: 110)

            TableColumn("Seeders") { result in
                Text(Self.countText(result.seeders))
                    .monospacedDigit()
            }
            .width(min: 80, ideal: 90)

            TableColumn("Leechers") { result in
                Text(Self.countText(result.leechers))
                    .monospacedDigit()
            }
            .width(min: 80, ideal: 90)

            TableColumn("Engine") { result in
                Text(result.pluginName.isEmpty ? result.pluginID : result.pluginName)
            }
            .width(min: 110, ideal: 140)

            TableColumn("Published") { result in
                Text(result.publishedAt?.formatted(date: .abbreviated, time: .omitted) ?? "")
                    .foregroundStyle(.secondary)
            }
            .width(min: 110, ideal: 130)
        }
        .contextMenu {
            Button("Add to Transfers") {
                Task {
                    await viewModel.addSelectedResultToTransfers()
                }
            }
            .disabled(viewModel.canAddSelectedResult == false)

            Button("Copy Download Link") {
                copy(viewModel.selectedResult?.downloadURL.absoluteString)
            }
            .disabled(viewModel.selectedResult == nil)

            if let descriptionURL = viewModel.selectedResult?.descriptionURL {
                Link("Open Description", destination: descriptionURL)
            }
        }
    }

    private static func countText(_ value: Int) -> String {
        value < 0 ? "Unknown" : value.formatted()
    }

    private func copy(_ string: String?) {
        guard let string else {
            return
        }

        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }
}

private struct SearchStatusStrip: View {
    var statusMessage: String?
    var errorMessage: String?
    var compatibilitySummary: String
    var isSearching: Bool
    var resultCount: Int

    var body: some View {
        HStack(spacing: 8) {
            if isSearching {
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
                Text(resultCount == 1 ? "1 result" : "\(resultCount) results")
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Text(compatibilitySummary)
                .foregroundStyle(.secondary)
        }
        .font(.caption)
        .padding(.horizontal)
        .padding(.vertical, 6)
        .background(.bar)
    }
}
