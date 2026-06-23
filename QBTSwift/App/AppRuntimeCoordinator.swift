import Foundation

#if os(iOS)
import UIKit
#endif

@MainActor
final class AppRuntimeCoordinator {
    private var isStarted = false
    private var startupAndImportTask: Task<Void, Never>?
    private var statusUpdateTask: Task<Void, Never>?
    private var platformIntegrationTask: Task<Void, Never>?

    #if os(macOS)
    func start(
        mainWindowViewModel: MainWindowViewModel,
        applicationDelegate: MacOSApplicationDelegate
    ) {
        guard isStarted == false else {
            return
        }

        isStarted = true
        applicationDelegate.installExternalOpenHandler { url in
            mainWindowViewModel.handleExternalOpen(url)
        }
        applicationDelegate.installTerminationHandler { [weak self] in
            self?.stop()
        }

        startTasks(mainWindowViewModel: mainWindowViewModel)
    }
    #else
    func start(mainWindowViewModel: MainWindowViewModel) {
        guard isStarted == false else {
            return
        }

        isStarted = true
        startTasks(mainWindowViewModel: mainWindowViewModel)
    }

    /// iOS suspends the app shortly after backgrounding and tears down peer
    /// connections; there is no background P2P. Persistence already happens
    /// incrementally while running, so this only holds a brief background-task
    /// assertion to let any in-flight writes settle before suspension.
    func applicationDidEnterBackground() {
        let application = UIApplication.shared
        var identifier: UIBackgroundTaskIdentifier = .invalid
        identifier = application.beginBackgroundTask(withName: "SettleTorrentState") {
            application.endBackgroundTask(identifier)
            identifier = .invalid
        }

        guard identifier != .invalid else {
            return
        }

        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            application.endBackgroundTask(identifier)
        }
    }
    #endif

    private func startTasks(mainWindowViewModel: MainWindowViewModel) {
        startupAndImportTask = Task {
            guard await mainWindowViewModel.loadPreferences() else {
                return
            }
            await mainWindowViewModel.restorePersistedTorrentSessions()
            await mainWindowViewModel.runWatchedFolderImports()
        }

        statusUpdateTask = Task {
            await mainWindowViewModel.runStatusUpdates()
        }

        platformIntegrationTask = Task {
            while Task.isCancelled == false {
                await mainWindowViewModel.applyMacOSPlatformIntegration()

                do {
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                } catch {
                    return
                }
            }
        }
    }

    func stop() {
        startupAndImportTask?.cancel()
        startupAndImportTask = nil
        statusUpdateTask?.cancel()
        statusUpdateTask = nil
        platformIntegrationTask?.cancel()
        platformIntegrationTask = nil
        isStarted = false
    }
}
