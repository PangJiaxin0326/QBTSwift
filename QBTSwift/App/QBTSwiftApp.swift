import SwiftData
import SwiftUI

@main
struct QBTSwiftApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(MacOSApplicationDelegate.self) private var appDelegate
    #else
    @Environment(\.scenePhase) private var scenePhase
    #endif

    private let modelContainer: ModelContainer
    private let runtimeCoordinator = AppRuntimeCoordinator()
    @State private var mainWindowViewModel: MainWindowViewModel
    @State private var preferencesViewModel: PreferencesViewModel

    init() {
        self.init(environment: .live)
    }

    init(environment: AppEnvironment) {
        let container = Self.makeModelContainer(configuration: environment.persistenceConfiguration)
        modelContainer = container

        let downloadRecordStore = DownloadRecordStore(modelContext: ModelContext(container))
        let mainWindowViewModel = environment.makeMainWindowViewModel(downloadRecordStore: downloadRecordStore)
        let preferencesViewModel = environment.makePreferencesViewModel()
        preferencesViewModel.onPreferencesApplied = { preferences in
            _ = mainWindowViewModel.applyPreferences(preferences)
        }

        _mainWindowViewModel = State(initialValue: mainWindowViewModel)
        _preferencesViewModel = State(initialValue: preferencesViewModel)
    }

    var body: some Scene {
        #if os(macOS)
        Window("QBTSwift", id: "main") {
            MainWindowView(viewModel: mainWindowViewModel)
                .frame(minWidth: 1_100, minHeight: 620)
                .modelContainer(modelContainer)
                .onAppear {
                    runtimeCoordinator.start(
                        mainWindowViewModel: mainWindowViewModel,
                        applicationDelegate: appDelegate
                    )
                }
        }
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unified)
        .commands {
            QBTSwiftCommands()
        }

        Settings {
            SettingsPlaceholderView(viewModel: preferencesViewModel)
                .modelContainer(modelContainer)
        }
        #else
        WindowGroup {
            MainWindowView(
                viewModel: mainWindowViewModel,
                preferencesViewModel: preferencesViewModel
            )
            .modelContainer(modelContainer)
            .onAppear {
                runtimeCoordinator.start(mainWindowViewModel: mainWindowViewModel)
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .background {
                    runtimeCoordinator.applicationDidEnterBackground()
                }
            }
        }
        .commands {
            QBTSwiftCommands()
        }
        #endif
    }

    private static func makeModelContainer(configuration: PersistenceConfiguration) -> ModelContainer {
        do {
            return try PersistenceConfiguration.makeModelContainer(configuration: configuration)
        } catch {
            let primaryError = error
            do {
                return try PersistenceConfiguration.makeModelContainer(configuration: .inMemory)
            } catch {
                fatalError("Failed to create SwiftData model container: \(primaryError); in-memory fallback failed: \(error)")
            }
        }
    }
}
