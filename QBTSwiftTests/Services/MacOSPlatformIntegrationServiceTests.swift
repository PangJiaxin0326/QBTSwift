import Foundation
import Testing
@testable import QBTSwift

struct MacOSPlatformIntegrationServiceTests {
    @Test func applyDerivesEnabledRuntimeStateAndDelegatesIt() async {
        let runtime = RecordingMacOSPlatformRuntimeAdapter()
        let service = MacOSPlatformIntegrationService(runtime: runtime)
        let summary = SessionSummary(
            torrentCount: 3,
            activeCount: 2,
            downloadRateBytesPerSecond: 1_024,
            uploadRateBytesPerSecond: 512
        )
        var preferences = MacOSIntegrationPreferences.defaults
        preferences.menuBarSpeedItemEnabled = true
        preferences.inhibitSleepWhileActive = true

        await service.apply(summary: summary, preferences: preferences)

        let state = await service.state
        #expect(state.dockBadge.title == "\(TransferFormatters.rate(1_024)) / \(TransferFormatters.rate(512))")
        #expect(state.dockBadge.downloadSpeedTitle == TransferFormatters.rate(1_024))
        #expect(state.dockBadge.uploadSpeedTitle == TransferFormatters.rate(512))
        #expect(state.dockBadge.speedTitle == "Down \(TransferFormatters.rate(1_024)), Up \(TransferFormatters.rate(512))")
        #expect(state.menuBarSpeed.isVisible)
        #expect(state.menuBarSpeed.title == "\(TransferFormatters.rate(1_024)) down, \(TransferFormatters.rate(512)) up")
        #expect(state.menuBarSpeed.downloadSpeedTitle == TransferFormatters.rate(1_024))
        #expect(state.menuBarSpeed.uploadSpeedTitle == TransferFormatters.rate(512))
        #expect(state.isSleepInhibited)
        #expect(await runtime.appliedStates() == [state])
    }

    @Test func disabledPreferencesSuppressDockMenuAndSleepState() async {
        let service = MacOSPlatformIntegrationService()
        let summary = SessionSummary(
            torrentCount: 1,
            activeCount: 1,
            downloadRateBytesPerSecond: 2_048,
            uploadRateBytesPerSecond: 1_024
        )
        var preferences = MacOSIntegrationPreferences.defaults
        preferences.dockBadgeEnabled = false
        preferences.menuBarSpeedItemEnabled = false
        preferences.inhibitSleepWhileActive = false

        await service.apply(summary: summary, preferences: preferences)

        let state = await service.state
        #expect(state.dockBadge == DockBadgeState())
        #expect(state.menuBarSpeed == MenuBarSpeedState(isVisible: false, title: ""))
        #expect(state.isSleepInhibited == false)
    }

    @Test func sleepInhibitionRequiresActiveTransfers() async {
        let service = MacOSPlatformIntegrationService()
        let summary = SessionSummary(
            torrentCount: 2,
            activeCount: 0,
            downloadRateBytesPerSecond: 0,
            uploadRateBytesPerSecond: 0
        )

        await service.apply(summary: summary, preferences: .defaults)

        #expect(await service.isSleepInhibited == false)
    }

    @Test func defaultPreferencesDoNotInhibitSleepUntilEnabled() async {
        let service = MacOSPlatformIntegrationService()
        let summary = SessionSummary(
            torrentCount: 1,
            activeCount: 1,
            downloadRateBytesPerSecond: 1_024,
            uploadRateBytesPerSecond: 0
        )

        await service.apply(summary: summary, preferences: .defaults)

        #expect(await service.isSleepInhibited == false)
    }

    @Test(arguments: [
        TorrentState.forcedDownloading,
        .downloading,
        .forcedDownloadingMetadata,
        .downloadingMetadata,
        .stalledDownloading,
        .queuedDownloading,
        .forcedUploading,
        .uploading,
        .stalledUploading,
        .queuedUploading,
        .checkingResumeData,
        .checkingUploading,
        .checkingDownloading,
        .moving
    ])
    func zeroRateSleepInhibitingTorrentStatesPreventSleep(state: TorrentState) async {
        let service = MacOSPlatformIntegrationService()
        let input = MacOSPlatformApplyInput(
            summary: SessionSummary(
                torrentCount: 1,
                activeCount: 0,
                downloadRateBytesPerSecond: 0,
                uploadRateBytesPerSecond: 0
            ),
            sleepInhibitionTransfers: [
                MacOSPlatformSleepInhibitionTransfer(state: state)
            ]
        )
        var preferences = MacOSIntegrationPreferences.defaults
        preferences.inhibitSleepWhileActive = true

        await service.apply(input: input, preferences: preferences)

        #expect(await service.isSleepInhibited)
    }

    @Test func sleepInhibitionUsesDetailedTorrentStateInsteadOfSummaryActiveCount() async {
        let service = MacOSPlatformIntegrationService()
        let input = MacOSPlatformApplyInput(
            summary: SessionSummary(
                torrentCount: 1,
                activeCount: 1,
                downloadRateBytesPerSecond: 0,
                uploadRateBytesPerSecond: 0
            ),
            sleepInhibitionTransfers: [
                MacOSPlatformSleepInhibitionTransfer(state: .stoppedUploading)
            ]
        )
        var preferences = MacOSIntegrationPreferences.defaults
        preferences.inhibitSleepWhileActive = true

        await service.apply(input: input, preferences: preferences)

        #expect(await service.isSleepInhibited == false)
    }

    @Test func detailedSleepInhibitionIgnoresStaleRatesForStoppedTransfers() async {
        let service = MacOSPlatformIntegrationService()
        let input = MacOSPlatformApplyInput(
            summary: SessionSummary(
                torrentCount: 1,
                activeCount: 1,
                downloadRateBytesPerSecond: 4_096,
                uploadRateBytesPerSecond: 1_024
            ),
            sleepInhibitionTransfers: [
                MacOSPlatformSleepInhibitionTransfer(
                    state: .stoppedDownloading,
                    downloadRateBytesPerSecond: 4_096,
                    uploadRateBytesPerSecond: 1_024
                )
            ]
        )
        var preferences = MacOSIntegrationPreferences.defaults
        preferences.inhibitSleepWhileActive = true

        await service.apply(input: input, preferences: preferences)

        #expect(await service.isSleepInhibited == false)
    }

    @Test func notificationsAreGatedByPreferencesAndDelegatedWhenEnabled() async {
        let runtime = RecordingMacOSPlatformRuntimeAdapter()
        let service = MacOSPlatformIntegrationService(runtime: runtime)
        var preferences = MacOSIntegrationPreferences.defaults
        preferences.notificationsEnabled = false

        await service.notify(title: "Finished", body: "Ubuntu", preferences: preferences)

        #expect(await service.notifications == [])
        #expect(await service.state.notifications == [])
        #expect(await runtime.deliveredNotifications() == [])

        preferences.notificationsEnabled = true
        let expected = MacOSPlatformNotification(title: "Finished", body: "Fedora")

        await service.notify(title: expected.title, body: expected.body, preferences: preferences)

        #expect(await service.notifications == [expected.displayText])
        #expect(await service.state.notifications == [expected])
        #expect(await service.state.notificationDeliveryFailures == [])
        #expect(await runtime.deliveredNotifications() == [expected])
        #expect(await runtime.notificationAuthorizationRequestCount() == 0)
    }

    @Test func grantedNotificationAuthorizationDeliversWithoutRequestingPermission() async {
        let runtime = RecordingMacOSPlatformRuntimeAdapter(notificationAuthorizationStatus: .authorized)
        let service = MacOSPlatformIntegrationService(runtime: runtime)
        let expected = MacOSPlatformNotification(title: "Finished", body: "Ubuntu")

        await service.notify(title: expected.title, body: expected.body, preferences: .defaults)

        #expect(await service.notifications == [expected.displayText])
        #expect(await service.state.notifications == [expected])
        #expect(await service.state.notificationDeliveryFailures == [])
        #expect(await runtime.deliveredNotifications() == [expected])
        #expect(await runtime.notificationAuthorizationRequestCount() == 0)
    }

    @Test func deniedNotificationAuthorizationRecordsFailureWithoutDelivery() async {
        let runtime = RecordingMacOSPlatformRuntimeAdapter(notificationAuthorizationStatus: .denied)
        let service = MacOSPlatformIntegrationService(runtime: runtime)
        let expected = MacOSPlatformNotification(title: "Finished", body: "Ubuntu")
        let expectedFailure = MacOSPlatformNotificationDeliveryFailure(
            notification: expected,
            reason: .authorizationDenied
        )

        await service.notify(title: expected.title, body: expected.body, preferences: .defaults)

        #expect(await service.notifications == [])
        #expect(await service.state.notifications == [])
        #expect(await service.state.notificationDeliveryFailures == [expectedFailure])
        #expect(await runtime.deliveredNotifications() == [])
        #expect(await runtime.notificationAuthorizationRequestCount() == 0)
    }

    @Test func notDeterminedNotificationAuthorizationRequestsPermissionAndDeliversWhenGranted() async {
        let runtime = RecordingMacOSPlatformRuntimeAdapter(
            notificationAuthorizationStatus: .notDetermined,
            notificationAuthorizationRequestResult: true
        )
        let service = MacOSPlatformIntegrationService(runtime: runtime)
        let expected = MacOSPlatformNotification(title: "Finished", body: "Ubuntu")

        await service.notify(title: expected.title, body: expected.body, preferences: .defaults)

        #expect(await service.notifications == [expected.displayText])
        #expect(await service.state.notifications == [expected])
        #expect(await service.state.notificationDeliveryFailures == [])
        #expect(await runtime.deliveredNotifications() == [expected])
        #expect(await runtime.notificationAuthorizationRequestCount() == 1)
    }

    @Test func notDeterminedNotificationAuthorizationDenialRecordsFailureWithoutDelivery() async {
        let runtime = RecordingMacOSPlatformRuntimeAdapter(
            notificationAuthorizationStatus: .notDetermined,
            notificationAuthorizationRequestResult: false
        )
        let service = MacOSPlatformIntegrationService(runtime: runtime)
        let expected = MacOSPlatformNotification(title: "Finished", body: "Ubuntu")
        let expectedFailure = MacOSPlatformNotificationDeliveryFailure(
            notification: expected,
            reason: .authorizationDenied
        )

        await service.notify(title: expected.title, body: expected.body, preferences: .defaults)

        #expect(await service.notifications == [])
        #expect(await service.state.notifications == [])
        #expect(await service.state.notificationDeliveryFailures == [expectedFailure])
        #expect(await runtime.deliveredNotifications() == [])
        #expect(await runtime.notificationAuthorizationRequestCount() == 1)
    }

    @Test func notificationDeliveryErrorsAreRecorded() async {
        let runtime = RecordingMacOSPlatformRuntimeAdapter(
            notificationAuthorizationStatus: .authorized,
            deliveryError: .deliveryFailed
        )
        let service = MacOSPlatformIntegrationService(runtime: runtime)
        let expected = MacOSPlatformNotification(title: "Finished", body: "Ubuntu")
        let expectedFailure = MacOSPlatformNotificationDeliveryFailure(
            notification: expected,
            reason: .deliveryFailed("deliveryFailed")
        )

        await service.notify(title: expected.title, body: expected.body, preferences: .defaults)

        #expect(await service.notifications == [])
        #expect(await service.state.notifications == [])
        #expect(await service.state.notificationDeliveryFailures == [expectedFailure])
        #expect(await runtime.deliveredNotifications() == [])
    }

    @Test func openingExternalURLRecordsStateAndDelegatesToRuntime() async {
        let runtime = RecordingMacOSPlatformRuntimeAdapter()
        let service = MacOSPlatformIntegrationService(runtime: runtime)
        let url = URL(fileURLWithPath: "/tmp/ubuntu.torrent")

        await service.openExternalURL(url)

        #expect(await service.openedURLs == [url])
        #expect(await service.state.openedURLs == [url])
        #expect(await runtime.openedURLs() == [url])
    }
}

private actor RecordingMacOSPlatformRuntimeAdapter: MacOSPlatformRuntimeAdapting {
    private var applied: [MacOSPlatformRuntimeState] = []
    private var delivered: [MacOSPlatformNotification] = []
    private var opened: [URL] = []
    private var notificationAuthorizationStatusValue: MacOSPlatformNotificationAuthorizationStatus
    private let notificationAuthorizationRequestResult: Bool
    private var notificationAuthorizationRequests = 0
    private let deliveryError: RecordingNotificationRuntimeError?

    init(
        notificationAuthorizationStatus: MacOSPlatformNotificationAuthorizationStatus = .authorized,
        notificationAuthorizationRequestResult: Bool = true,
        deliveryError: RecordingNotificationRuntimeError? = nil
    ) {
        notificationAuthorizationStatusValue = notificationAuthorizationStatus
        self.notificationAuthorizationRequestResult = notificationAuthorizationRequestResult
        self.deliveryError = deliveryError
    }

    func apply(state: MacOSPlatformRuntimeState) async {
        applied.append(state)
    }

    func notificationAuthorizationStatus() async -> MacOSPlatformNotificationAuthorizationStatus {
        notificationAuthorizationStatusValue
    }

    func requestNotificationAuthorization() async throws -> Bool {
        notificationAuthorizationRequests += 1
        notificationAuthorizationStatusValue = notificationAuthorizationRequestResult ? .authorized : .denied
        return notificationAuthorizationRequestResult
    }

    func deliver(notification: MacOSPlatformNotification) async throws {
        if let deliveryError {
            throw deliveryError
        }

        delivered.append(notification)
    }

    func openExternalURL(_ url: URL) async {
        opened.append(url)
    }

    func appliedStates() -> [MacOSPlatformRuntimeState] {
        applied
    }

    func deliveredNotifications() -> [MacOSPlatformNotification] {
        delivered
    }

    func notificationAuthorizationRequestCount() -> Int {
        notificationAuthorizationRequests
    }

    func openedURLs() -> [URL] {
        opened
    }
}

private enum RecordingNotificationRuntimeError: Error, Sendable {
    case deliveryFailed
}
