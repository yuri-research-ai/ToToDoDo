import AppKit
import Core
import Foundation
import Sparkle

/// Wraps Sparkle. Checks at launch and every few hours, downloads and verifies
/// silently, installs on quit. When an update is waiting, `readyVersion` is set so
/// the UI can offer a restart; the restart is refused while the agent is busy.
@MainActor
final class UpdateController: NSObject, ObservableObject {
    static let changelogURL = URL(string: "https://github.com/yuri-research-ai/ToToDoDo/blob/main/CHANGELOG.md")!

    @Published private(set) var readyVersion: String?
    @Published private(set) var lastCheck: Date?
    @Published private(set) var lastError: String?
    @Published var justUpdatedTo: String?

    private var controller: SPUStandardUpdaterController!
    private var installNow: (() -> Void)?
    /// Returns true while an agent run is active or waiting for a permission answer.
    var isAgentBusy: () -> Bool = { false }

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    /// Sparkle only works from a real bundle with a feed and key; `swift run` has neither.
    var isAvailable: Bool {
        Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") != nil
    }

    var automaticallyUpdates: Bool {
        get { controller?.updater.automaticallyDownloadsUpdates ?? false }
        set {
            controller?.updater.automaticallyChecksForUpdates = newValue
            controller?.updater.automaticallyDownloadsUpdates = newValue
            Log.shared.info(.update, "auto-update toggled", ["enabled": .bool(newValue)])
            objectWillChange.send()
        }
    }

    override init() {
        super.init()
        noteVersionChange()
        guard isAvailable else {
            Log.shared.info(.update, "updater disabled: not running from a bundle with SUPublicEDKey")
            return
        }
        controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        let updater = controller.updater
        // Defaults on; the user can switch off in Settings (Sparkle persists it).
        if UserDefaults.standard.object(forKey: "SUAutomaticallyUpdate") == nil {
            updater.automaticallyChecksForUpdates = true
            updater.automaticallyDownloadsUpdates = true
        }
        updater.updateCheckInterval = 4 * 3600
        do {
            try updater.start()
            Log.shared.info(.update, "updater started", [
                "version": .string(currentVersion),
                "feed": .of(updater.feedURL?.absoluteString),
                "auto": .bool(updater.automaticallyDownloadsUpdates),
            ])
            if updater.automaticallyChecksForUpdates {
                updater.checkForUpdatesInBackground()
            }
        } catch {
            lastError = error.localizedDescription
            Log.shared.error(.update, "updater failed to start", ["error": .string(error.localizedDescription)])
        }
    }

    func checkNow() {
        guard let controller else { return }
        Log.shared.info(.update, "manual check")
        controller.checkForUpdates(nil)
    }

    /// Restart into the downloaded update. No-op while the agent is working.
    @discardableResult
    func restartToUpdate() -> Bool {
        guard let installNow else { return false }
        if isAgentBusy() {
            Log.shared.info(.update, "restart deferred: agent busy")
            return false
        }
        Log.shared.info(.update, "restarting to install update", ["version": .of(readyVersion)])
        installNow()
        return true
    }

    private func noteVersionChange() {
        let key = "lastRunVersion"
        let prev = UserDefaults.standard.string(forKey: key)
        if let prev, prev != currentVersion {
            justUpdatedTo = currentVersion
            Log.shared.info(.update, "updated", ["from": .string(prev), "to": .string(currentVersion)])
        }
        UserDefaults.standard.set(currentVersion, forKey: key)
    }
}

extension UpdateController: SPUUpdaterDelegate {
    /// Test hook: `defaults write com.yuri-research-ai.totododo TotododoFeedURL <url>`.
    /// Otherwise the bundled feed with a per-minute query, so raw.githubusercontent's
    /// 5-minute CDN cache does not hide a fresh release.
    nonisolated func feedURLString(for updater: SPUUpdater) -> String? {
        if let o = UserDefaults.standard.string(forKey: "TotododoFeedURL") { return o }
        guard let base = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String else { return nil }
        return "\(base)?t=\(Int(Date().timeIntervalSince1970 / 60))"
    }

    nonisolated func updater(_ updater: SPUUpdater, didFinishLoading appcast: SUAppcast) {
        Task { @MainActor in self.lastCheck = Date() }
        Log.shared.debug(.update, "appcast loaded", ["items": .int(appcast.items.count)])
    }

    nonisolated func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        Log.shared.info(.update, "update found", ["version": .string(item.displayVersionString)])
    }

    nonisolated func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        Log.shared.debug(.update, "no update")
    }

    nonisolated func updater(_ updater: SPUUpdater, didDownloadUpdate item: SUAppcastItem) {
        Log.shared.info(.update, "update downloaded", ["version": .string(item.displayVersionString)])
    }

    nonisolated func updater(_ updater: SPUUpdater, failedToDownloadUpdate item: SUAppcastItem, error: any Error) {
        Log.shared.error(.update, "download failed", ["version": .string(item.displayVersionString), "error": .string(error.localizedDescription)])
    }

    nonisolated func updater(_ updater: SPUUpdater, didExtractUpdate item: SUAppcastItem) {
        Log.shared.info(.update, "update extracted, validating signature", ["version": .string(item.displayVersionString)])
    }

    nonisolated func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        let ns = error as NSError
        // "No update" is reported as an abort with this code; not an error.
        if ns.domain == SUSparkleErrorDomain, ns.code == Int(SUError.noUpdateError.rawValue) { return }
        Task { @MainActor in self.lastError = error.localizedDescription }
        Log.shared.error(.update, "update aborted", ["error": .string(error.localizedDescription), "code": .int(ns.code)])
    }

    /// Take over the "ready to install" moment: no Sparkle alert, just our quiet banner.
    nonisolated func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock: @escaping () -> Void) -> Bool {
        let version = item.displayVersionString
        nonisolated(unsafe) let block = immediateInstallationBlock
        Task { @MainActor in
            self.readyVersion = version
            self.installNow = block
        }
        Log.shared.info(.update, "update ready, installs on quit", ["version": .string(version)])
        return true
    }

    nonisolated func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        Log.shared.info(.update, "installing update", ["version": .string(item.displayVersionString)])
    }
}
