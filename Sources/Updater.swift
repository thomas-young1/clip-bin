import Sparkle
import SwiftUI

/// Updates the app itself from GitHub Releases. (The downloader inside it updates separately; see Tools.)
@MainActor
final class Updater: NSObject, ObservableObject, SPUUpdaterDelegate {
    private var controller: SPUStandardUpdaterController?
    weak var downloader: Downloader?
    var onWaiting: (() -> Void)?

    /// Local builds have version 0.0.0 and never update themselves.
    var available: Bool { Log.App.version != "0.0.0" && Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil }

    func start(_ downloader: Downloader) {
        self.downloader = downloader
        guard available, controller == nil else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
    }

    func check() { controller?.checkForUpdates(nil) }

    /// Don't cut a download short: the relaunch waits until the queue is empty.
    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        guard let downloader, !downloader.isIdle else { return false }
        Log.write("Update \(item.displayVersionString) is waiting for downloads")
        downloader.whenIdle(installHandler)
        onWaiting?()
        return true
    }

    func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        Log.write("Installing update \(item.displayVersionString)")
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        // 1001 just means there's nothing newer.
        if (error as NSError).code != 1001 { Log.write("App update: \(error.localizedDescription)") }
    }
}
