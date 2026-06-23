import Foundation
import UserNotifications

#if os(macOS)
import AppKit
#endif

struct DockBadgeState: Equatable, Sendable {
    var title: String?
    var downloadSpeedTitle: String?
    var uploadSpeedTitle: String?
    var speedTitle: String?

    init(
        title: String? = nil,
        downloadSpeedTitle: String? = nil,
        uploadSpeedTitle: String? = nil,
        speedTitle: String? = nil
    ) {
        self.title = title
        self.downloadSpeedTitle = downloadSpeedTitle
        self.uploadSpeedTitle = uploadSpeedTitle
        self.speedTitle = speedTitle
    }
}

struct MenuBarSpeedState: Equatable, Sendable {
    var isVisible: Bool
    var title: String
    var downloadSpeedTitle: String
    var uploadSpeedTitle: String

    init(
        isVisible: Bool,
        title: String,
        downloadSpeedTitle: String = "",
        uploadSpeedTitle: String = ""
    ) {
        self.isVisible = isVisible
        self.title = title
        self.downloadSpeedTitle = downloadSpeedTitle
        self.uploadSpeedTitle = uploadSpeedTitle
    }
}

struct MacOSPlatformNotification: Equatable, Sendable {
    var title: String
    var body: String

    var displayText: String {
        if body.isEmpty {
            return title
        }

        return "\(title): \(body)"
    }
}

enum MacOSPlatformNotificationAuthorizationStatus: Equatable, Sendable {
    case notDetermined
    case denied
    case authorized
}

struct MacOSPlatformNotificationDeliveryFailure: Equatable, Sendable {
    enum Reason: Equatable, Sendable {
        case authorizationDenied
        case authorizationRequestFailed(String)
        case deliveryFailed(String)
    }

    var notification: MacOSPlatformNotification
    var reason: Reason
}

struct MacOSPlatformSleepInhibitionTransfer: Equatable, Sendable {
    var state: TorrentState
    var downloadRateBytesPerSecond: Int64
    var uploadRateBytesPerSecond: Int64

    init(
        state: TorrentState,
        downloadRateBytesPerSecond: Int64 = 0,
        uploadRateBytesPerSecond: Int64 = 0
    ) {
        self.state = state
        self.downloadRateBytesPerSecond = downloadRateBytesPerSecond
        self.uploadRateBytesPerSecond = uploadRateBytesPerSecond
    }

    init(snapshot: TorrentSnapshot) {
        self.init(
            state: snapshot.state,
            downloadRateBytesPerSecond: snapshot.downloadRateBytesPerSecond,
            uploadRateBytesPerSecond: snapshot.uploadRateBytesPerSecond
        )
    }

    var shouldInhibitSleep: Bool {
        state.shouldInhibitMacOSSleep
    }
}

struct MacOSPlatformApplyInput: Equatable, Sendable {
    var summary: SessionSummary
    var sleepInhibitionTransfers: [MacOSPlatformSleepInhibitionTransfer]?

    init(
        summary: SessionSummary,
        sleepInhibitionTransfers: [MacOSPlatformSleepInhibitionTransfer]? = nil
    ) {
        self.summary = summary
        self.sleepInhibitionTransfers = sleepInhibitionTransfers
    }

    init(torrents: [TorrentSnapshot]) {
        self.init(
            summary: SessionSummary(torrents: torrents),
            sleepInhibitionTransfers: torrents.map(MacOSPlatformSleepInhibitionTransfer.init(snapshot:))
        )
    }

    var shouldInhibitSleep: Bool {
        guard let sleepInhibitionTransfers else {
            return summary.activeCount > 0
        }

        return sleepInhibitionTransfers.contains(where: \.shouldInhibitSleep)
    }
}

struct MacOSPlatformRuntimeState: Equatable, Sendable {
    var dockBadge: DockBadgeState
    var menuBarSpeed: MenuBarSpeedState
    var isSleepInhibited: Bool
    var openedURLs: [URL]
    var notifications: [MacOSPlatformNotification]
    var notificationDeliveryFailures: [MacOSPlatformNotificationDeliveryFailure]

    static let empty = MacOSPlatformRuntimeState(
        dockBadge: DockBadgeState(),
        menuBarSpeed: MenuBarSpeedState(isVisible: false, title: ""),
        isSleepInhibited: false,
        openedURLs: [],
        notifications: [],
        notificationDeliveryFailures: []
    )

    init(
        dockBadge: DockBadgeState,
        menuBarSpeed: MenuBarSpeedState,
        isSleepInhibited: Bool,
        openedURLs: [URL],
        notifications: [MacOSPlatformNotification],
        notificationDeliveryFailures: [MacOSPlatformNotificationDeliveryFailure] = []
    ) {
        self.dockBadge = dockBadge
        self.menuBarSpeed = menuBarSpeed
        self.isSleepInhibited = isSleepInhibited
        self.openedURLs = openedURLs
        self.notifications = notifications
        self.notificationDeliveryFailures = notificationDeliveryFailures
    }
}

protocol MacOSPlatformIntegrating: Sendable {
    var state: MacOSPlatformRuntimeState { get async }
    var notifications: [String] { get async }
    var dockBadge: DockBadgeState { get async }
    var menuBarSpeed: MenuBarSpeedState { get async }
    var isSleepInhibited: Bool { get async }
    var openedURLs: [URL] { get async }

    func apply(summary: SessionSummary, preferences: MacOSIntegrationPreferences) async
    func apply(input: MacOSPlatformApplyInput, preferences: MacOSIntegrationPreferences) async
    func notify(title: String, body: String, preferences: MacOSIntegrationPreferences) async
    func openExternalURL(_ url: URL) async
}

extension MacOSPlatformIntegrating {
    func apply(input: MacOSPlatformApplyInput, preferences: MacOSIntegrationPreferences) async {
        await apply(summary: input.summary, preferences: preferences)
    }
}

protocol MacOSPlatformRuntimeAdapting: Sendable {
    func apply(state: MacOSPlatformRuntimeState) async
    func notificationAuthorizationStatus() async -> MacOSPlatformNotificationAuthorizationStatus
    func requestNotificationAuthorization() async throws -> Bool
    func deliver(notification: MacOSPlatformNotification) async throws
    func openExternalURL(_ url: URL) async
}

struct StateOnlyMacOSPlatformRuntimeAdapter: MacOSPlatformRuntimeAdapting {
    func apply(state: MacOSPlatformRuntimeState) async {}
    func notificationAuthorizationStatus() async -> MacOSPlatformNotificationAuthorizationStatus {
        .authorized
    }
    func requestNotificationAuthorization() async throws -> Bool {
        true
    }
    func deliver(notification: MacOSPlatformNotification) async throws {}
    func openExternalURL(_ url: URL) async {}
}

/// User-notification delivery is identical on macOS and iOS (both use
/// `UserNotifications`), so the logic lives here and is shared by both platform
/// adapters below.
@MainActor
enum PlatformNotificationCenter {
    static func authorizationStatus() async -> MacOSPlatformNotificationAuthorizationStatus {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return MacOSPlatformNotificationAuthorizationStatus(settings.authorizationStatus)
    }

    static func requestAuthorization() async throws -> Bool {
        try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    static func deliver(_ notification: MacOSPlatformNotification) async throws {
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.body = notification.body

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )

        try await UNUserNotificationCenter.current().add(request)
    }
}

#if os(macOS)
struct LiveMacOSPlatformRuntimeAdapter: MacOSPlatformRuntimeAdapting {
    func apply(state: MacOSPlatformRuntimeState) async {
        await LiveMacOSPlatformRuntime.shared.apply(state: state)
    }

    func notificationAuthorizationStatus() async -> MacOSPlatformNotificationAuthorizationStatus {
        await PlatformNotificationCenter.authorizationStatus()
    }

    func requestNotificationAuthorization() async throws -> Bool {
        try await PlatformNotificationCenter.requestAuthorization()
    }

    func deliver(notification: MacOSPlatformNotification) async throws {
        try await PlatformNotificationCenter.deliver(notification)
    }

    func openExternalURL(_ url: URL) async {
        await LiveMacOSPlatformRuntime.shared.openExternalURL(url)
    }
}
#elseif os(iOS)
import UIKit

struct LiveIOSPlatformRuntimeAdapter: MacOSPlatformRuntimeAdapting {
    func apply(state: MacOSPlatformRuntimeState) async {
        // iOS has no Dock badge text or menu-bar status item. The closest analogue
        // to macOS sleep inhibition is keeping the screen awake while transfers are
        // active — iOS cannot keep the *system* awake while backgrounded.
        let keepScreenAwake = state.isSleepInhibited
        await MainActor.run {
            UIApplication.shared.isIdleTimerDisabled = keepScreenAwake
        }
    }

    func notificationAuthorizationStatus() async -> MacOSPlatformNotificationAuthorizationStatus {
        await PlatformNotificationCenter.authorizationStatus()
    }

    func requestNotificationAuthorization() async throws -> Bool {
        try await PlatformNotificationCenter.requestAuthorization()
    }

    func deliver(notification: MacOSPlatformNotification) async throws {
        try await PlatformNotificationCenter.deliver(notification)
    }

    func openExternalURL(_ url: URL) async {
        await MainActor.run {
            UIApplication.shared.open(url)
        }
    }
}
#endif

actor MacOSPlatformIntegrationService: MacOSPlatformIntegrating {
    private let runtime: any MacOSPlatformRuntimeAdapting

    private(set) var notifications: [String] = []
    private(set) var dockBadge = DockBadgeState(title: nil)
    private(set) var menuBarSpeed = MenuBarSpeedState(isVisible: false, title: "")
    private(set) var isSleepInhibited = false
    private(set) var openedURLs: [URL] = []
    private(set) var deliveredNotifications: [MacOSPlatformNotification] = []
    private(set) var notificationDeliveryFailures: [MacOSPlatformNotificationDeliveryFailure] = []

    var state: MacOSPlatformRuntimeState {
        MacOSPlatformRuntimeState(
            dockBadge: dockBadge,
            menuBarSpeed: menuBarSpeed,
            isSleepInhibited: isSleepInhibited,
            openedURLs: openedURLs,
            notifications: deliveredNotifications,
            notificationDeliveryFailures: notificationDeliveryFailures
        )
    }

    init(runtime: any MacOSPlatformRuntimeAdapting = StateOnlyMacOSPlatformRuntimeAdapter()) {
        self.runtime = runtime
    }

    func apply(summary: SessionSummary, preferences: MacOSIntegrationPreferences) async {
        await apply(input: MacOSPlatformApplyInput(summary: summary), preferences: preferences)
    }

    func apply(input: MacOSPlatformApplyInput, preferences: MacOSIntegrationPreferences) async {
        let summary = input.summary
        let nextDockBadge = DockBadgeState(summary: summary, isEnabled: preferences.dockBadgeEnabled)
        let nextMenuBarSpeed = MenuBarSpeedState(summary: summary, isVisible: preferences.menuBarSpeedItemEnabled)
        let nextIsSleepInhibited = preferences.inhibitSleepWhileActive && input.shouldInhibitSleep
        let nextState = MacOSPlatformRuntimeState(
            dockBadge: nextDockBadge,
            menuBarSpeed: nextMenuBarSpeed,
            isSleepInhibited: nextIsSleepInhibited,
            openedURLs: openedURLs,
            notifications: deliveredNotifications,
            notificationDeliveryFailures: notificationDeliveryFailures
        )

        dockBadge = nextDockBadge
        menuBarSpeed = nextMenuBarSpeed
        isSleepInhibited = nextIsSleepInhibited

        await runtime.apply(state: nextState)
    }

    func notify(title: String, body: String, preferences: MacOSIntegrationPreferences) async {
        guard preferences.notificationsEnabled else {
            return
        }

        let notification = MacOSPlatformNotification(title: title, body: body)

        switch await runtime.notificationAuthorizationStatus() {
        case .authorized:
            await deliverAuthorizedNotification(notification)
        case .notDetermined:
            await requestAuthorizationAndDeliver(notification)
        case .denied:
            recordNotificationDeliveryFailure(notification, reason: .authorizationDenied)
        }
    }

    func openExternalURL(_ url: URL) async {
        openedURLs.append(url)
        await runtime.openExternalURL(url)
    }

    private func requestAuthorizationAndDeliver(_ notification: MacOSPlatformNotification) async {
        do {
            let isAuthorized = try await runtime.requestNotificationAuthorization()
            guard isAuthorized else {
                recordNotificationDeliveryFailure(notification, reason: .authorizationDenied)
                return
            }

            await deliverAuthorizedNotification(notification)
        } catch {
            recordNotificationDeliveryFailure(
                notification,
                reason: .authorizationRequestFailed(Self.message(for: error))
            )
        }
    }

    private func deliverAuthorizedNotification(_ notification: MacOSPlatformNotification) async {
        do {
            try await runtime.deliver(notification: notification)
            notifications.append(notification.displayText)
            deliveredNotifications.append(notification)
        } catch {
            recordNotificationDeliveryFailure(
                notification,
                reason: .deliveryFailed(Self.message(for: error))
            )
        }
    }

    private func recordNotificationDeliveryFailure(
        _ notification: MacOSPlatformNotification,
        reason: MacOSPlatformNotificationDeliveryFailure.Reason
    ) {
        notificationDeliveryFailures.append(
            MacOSPlatformNotificationDeliveryFailure(notification: notification, reason: reason)
        )
    }

    private static func message(for error: any Error) -> String {
        String(describing: error)
    }
}

private extension DockBadgeState {
    init(summary: SessionSummary, isEnabled: Bool) {
        guard isEnabled, summary.activeCount > 0 else {
            self.init()
            return
        }

        let downloadSpeedTitle = TransferFormatters.rate(summary.downloadRateBytesPerSecond)
        let uploadSpeedTitle = TransferFormatters.rate(summary.uploadRateBytesPerSecond)
        self.init(
            title: "\(downloadSpeedTitle) / \(uploadSpeedTitle)",
            downloadSpeedTitle: downloadSpeedTitle,
            uploadSpeedTitle: uploadSpeedTitle,
            speedTitle: "Down \(downloadSpeedTitle), Up \(uploadSpeedTitle)"
        )
    }
}

private extension MenuBarSpeedState {
    init(summary: SessionSummary, isVisible: Bool) {
        guard isVisible else {
            self.init(isVisible: false, title: "")
            return
        }

        let downloadSpeedTitle = TransferFormatters.rate(summary.downloadRateBytesPerSecond)
        let uploadSpeedTitle = TransferFormatters.rate(summary.uploadRateBytesPerSecond)
        self.init(
            isVisible: true,
            title: "\(downloadSpeedTitle) down, \(uploadSpeedTitle) up",
            downloadSpeedTitle: downloadSpeedTitle,
            uploadSpeedTitle: uploadSpeedTitle
        )
    }
}

private extension TorrentState {
    var shouldInhibitMacOSSleep: Bool {
        switch self {
        case .forcedDownloading, .downloading, .forcedDownloadingMetadata, .downloadingMetadata,
                .stalledDownloading, .queuedDownloading, .forcedUploading, .uploading,
                .stalledUploading, .queuedUploading, .checkingResumeData, .checkingUploading,
                .checkingDownloading, .moving:
            true
        case .unknown, .stoppedDownloading, .stoppedUploading, .missingFiles, .error:
            false
        }
    }
}

private extension MacOSPlatformNotificationAuthorizationStatus {
    init(_ status: UNAuthorizationStatus) {
        switch status {
        case .notDetermined:
            self = .notDetermined
        case .denied:
            self = .denied
        case .authorized, .provisional:
            self = .authorized
        #if os(iOS)
        case .ephemeral:
            // App Clip ephemeral authorization can still deliver notifications.
            self = .authorized
        #endif
        @unknown default:
            self = .denied
        }
    }
}

#if os(macOS)
@MainActor
private final class LiveMacOSPlatformRuntime {
    static let shared = LiveMacOSPlatformRuntime()

    private var statusItem: NSStatusItem?
    private var sleepActivity: NSObjectProtocol?

    func apply(state: MacOSPlatformRuntimeState) {
        NSApplication.shared.dockTile.badgeLabel = state.dockBadge.title
        updateMenuBarSpeed(state.menuBarSpeed)
        updateSleepInhibition(isEnabled: state.isSleepInhibited)
    }

    func openExternalURL(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    private func updateMenuBarSpeed(_ state: MenuBarSpeedState) {
        guard state.isVisible else {
            if let statusItem {
                NSStatusBar.system.removeStatusItem(statusItem)
                self.statusItem = nil
            }

            return
        }

        let item = statusItem ?? NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.title = state.title
        item.button?.toolTip = "Download \(state.downloadSpeedTitle), upload \(state.uploadSpeedTitle)"
        statusItem = item
    }

    private func updateSleepInhibition(isEnabled: Bool) {
        if isEnabled {
            guard sleepActivity == nil else {
                return
            }

            sleepActivity = ProcessInfo.processInfo.beginActivity(
                options: [.idleSystemSleepDisabled, .userInitiated],
                reason: "Active torrent transfers"
            )
            return
        }

        if let sleepActivity {
            ProcessInfo.processInfo.endActivity(sleepActivity)
            self.sleepActivity = nil
        }
    }
}
#endif
