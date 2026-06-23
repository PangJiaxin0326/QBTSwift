#if os(macOS)
import AppKit

@MainActor
final class MacOSApplicationDelegate: NSObject, NSApplicationDelegate {
    typealias ExternalOpenHandler = @MainActor (URL) -> Void
    typealias TerminationHandler = @MainActor () -> Void

    private var pendingExternalOpenURLs: [URL] = []
    private var externalOpenHandler: ExternalOpenHandler?
    private var terminationHandlers: [TerminationHandler] = []

    var pendingExternalOpenURLCount: Int {
        pendingExternalOpenURLs.count
    }

    func installExternalOpenHandler(_ handler: @escaping ExternalOpenHandler) {
        externalOpenHandler = handler
        flushPendingExternalOpenURLs()
    }

    func clearExternalOpenHandler() {
        externalOpenHandler = nil
    }

    func installTerminationHandler(_ handler: @escaping TerminationHandler) {
        terminationHandlers.append(handler)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        bringApplicationForward(sender)

        let windows = sender.windows.filter { window in
            window.canBecomeKey || window.canBecomeMain
        }
        guard windows.isEmpty == false else {
            return true
        }

        for window in windows {
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.makeKeyAndOrderFront(nil)
        }

        return false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        bringApplicationForward(application)
        enqueueOrDeliverExternalOpenURLs(urls)
    }

    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        bringApplicationForward(sender)
        enqueueOrDeliverExternalOpenURLs([URL(fileURLWithPath: filename)])
        return true
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        bringApplicationForward(sender)
        enqueueOrDeliverExternalOpenURLs(filenames.map { URL(fileURLWithPath: $0) })
        sender.reply(toOpenOrPrint: .success)
    }

    func applicationWillTerminate(_ notification: Notification) {
        terminationHandlers.forEach { $0() }
        terminationHandlers.removeAll()
        pendingExternalOpenURLs.removeAll()
        externalOpenHandler = nil
    }

    private func enqueueOrDeliverExternalOpenURLs(_ urls: [URL]) {
        guard urls.isEmpty == false else {
            return
        }

        guard let externalOpenHandler else {
            pendingExternalOpenURLs.append(contentsOf: urls)
            return
        }

        urls.forEach(externalOpenHandler)
    }

    private func flushPendingExternalOpenURLs() {
        guard let externalOpenHandler, pendingExternalOpenURLs.isEmpty == false else {
            return
        }

        let urls = pendingExternalOpenURLs
        pendingExternalOpenURLs.removeAll()
        urls.forEach(externalOpenHandler)
    }

    private func bringApplicationForward(_ application: NSApplication) {
        application.activate(ignoringOtherApps: true)
        application.unhide(nil)

        for window in application.windows where window.isMiniaturized {
            window.deminiaturize(nil)
        }

        application.windows
            .filter { $0.isVisible && ($0.canBecomeKey || $0.canBecomeMain) }
            .forEach { $0.makeKeyAndOrderFront(nil) }
    }
}
#endif
