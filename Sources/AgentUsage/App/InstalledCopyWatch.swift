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
    private var watch: InstallWatch
    private var timer: Timer?

    init?() {
        guard let binary = InstallWatch.watchedApp(executable: Bundle.main.executableURL)
        else { return nil }
        // The file, not the running image: under Rosetta those are two halves
        // of one universal binary, and never equal.
        watch = InstallWatch(running: BuildIdentity.of(binary: binary))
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
            let copies = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: AppIdentity.bundleID)
            if let moved = watch.movedApp(from: binary, among: copies) {
                AppUpdater.relaunch(bundleURL: moved)
            } else {
                leave(from: binary)
            }
        }
    }

    /// Quits, and takes the launch agent along in case the engine isn't running
    /// to do it. A copy moved where macOS doesn't know it loses the agent here,
    /// and sets it up again when it is opened.
    private func leave(from binary: URL) {
        Task.detached {
            LaunchAgentInstaller.uninstallLeftBehind(byApp: binary)
            await MainActor.run { NSApp.terminate(nil) }
        }
        // launchctl has no time limit of its own, and quitting must not hang on
        // it. The plist is gone before it is asked, and it goes on without us.
        Task {
            try? await Task.sleep(for: .seconds(5))
            NSApp.terminate(nil)
        }
    }
}
