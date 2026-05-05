import Foundation
import AppKit
import Testing
@testable import QBTSwift

@MainActor
struct AppRuntimeCoordinatorTests {
    @Test func startInstallsExternalOpenHandlerAndIsIdempotent() throws {
        let coordinator = AppRuntimeCoordinator()
        let delegate = MacOSApplicationDelegate()
        let viewModel = MainWindowViewModel(torrentListService: InMemoryTorrentListService(snapshots: []))
        let magnetURL = try #require(URL(string: "magnet:?xt=urn:btih:coordinator"))

        coordinator.start(mainWindowViewModel: viewModel, applicationDelegate: delegate)
        coordinator.start(mainWindowViewModel: viewModel, applicationDelegate: delegate)
        delegate.application(NSApplication.shared, open: [magnetURL])

        #expect(viewModel.isAddLinkSheetPresented)
        #expect(viewModel.pendingMagnetURI == magnetURL.absoluteString)
        #expect(delegate.pendingExternalOpenURLCount == 0)

        coordinator.stop()
    }
}
