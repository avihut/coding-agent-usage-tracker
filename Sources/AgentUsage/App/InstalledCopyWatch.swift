import AppKit
import UsageCore

/// The app's own look at the file it runs from (`InstallWatch`): `brew upgrade`
/// swaps the bundle and `brew uninstall`, or the Trash, takes it away, and
/// neither tells a running app. Without this the old version would go on in the
/// menu bar until the next login.
///
/// Watches installed copies only; a checkout's build is relaunched by
/// `mise run app`. The engine beside it looks for itself (usaged).
@MainActor
final class InstalledCopyWatch {
    private var watch = InstallWatch(running: BuildIdentity.running())
    private var timer: Timer?

    init?() {
        guard let binary = InstallWatch.watchedApp(executable: Bundle.main.executableURL)
        else { return nil }
        let interval = InstallWatch.interval(defaults: .standard)
        let timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.look(at: binary) }
        }
        timer.tolerance = interval / 10
        self.timer = timer
    }

    private func look(at binary: URL) {
        // The app's own update swaps the bundle too, and ends in a relaunch.
        guard !AppUpdater.shared.isBusy else { return }
        switch watch.note(InstallWatch.look(at: binary)) {
        case .stay:
            return
        case .restart:
            timer?.invalidate()
            AppUpdater.relaunch(bundleURL: Bundle.main.bundleURL)
        case .retire:
            timer?.invalidate()
            // Moved to another folder, rather than removed: carry on from there.
            if let moved = Self.anotherInstalledCopy() {
                AppUpdater.relaunch(bundleURL: moved)
            } else {
                NSApp.terminate(nil)
            }
        }
    }

    private static func anotherInstalledCopy() -> URL? {
        let own = Bundle.main.bundleURL.standardizedFileURL
        return NSWorkspace.shared
            .urlsForApplications(withBundleIdentifier: AppIdentity.bundleID)
            .first { $0.standardizedFileURL != own && BundleLocation.isInstalled($0) }
    }
}
