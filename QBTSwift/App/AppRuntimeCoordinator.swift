import Foundation

@MainActor
final class AppRuntimeCoordinator {
    private var isStarted = false
    private var startupAndImportTask: Task<Void, Never>?
    private var statusUpdateTask: Task<Void, Never>?
    private var platformIntegrationTask: Task<Void, Never>?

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
