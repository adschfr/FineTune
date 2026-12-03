// FineTune/Utilities/PreviousAppNotice.swift
import AppKit
import os

/// Deals with a FineTune Fork that is still on the Mac when FineTune Neo starts.
///
/// The two are the same app under different bundle identifiers, so macOS lets both run.
/// Each would then tap the same apps and process their sound a second time. At launch
/// FineTune Neo asks to quit a running FineTune Fork and offers, once, to move an
/// installed copy to the Trash, so it cannot come back at the next login.
@MainActor
enum PreviousAppNotice {
    nonisolated static let removalOfferedKey = "FineTuneForkRemovalOffered"

    enum Step: Equatable, Sendable {
        case askToQuit
        case offerRemoval(URL)
    }

    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.finetuneapp.FineTune", category: "PreviousAppNotice")

    // MARK: Decisions

    /// What to ask at launch, in order. Quitting comes first, because nothing may be
    /// tapped twice; the offer to remove the old app is made once and never repeated.
    nonisolated static func steps(isRunning: Bool, installedCopy: URL?, removalOffered: Bool) -> [Step] {
        var steps: [Step] = []
        if isRunning { steps.append(.askToQuit) }
        if let installedCopy, !removalOffered { steps.append(.offerRemoval(installedCopy)) }
        return steps
    }

    /// The copy the user installed: the first one directly inside an Applications folder.
    /// Launch Services also knows copies in the Trash, in build folders and on disk
    /// images, and none of those is ours to remove.
    nonisolated static func installedCopy(among candidates: [URL], applicationFolders: [URL]) -> URL? {
        let folders = Set(applicationFolders.map { $0.standardizedFileURL.path })
        return candidates.first { folders.contains($0.standardizedFileURL.deletingLastPathComponent().path) }
    }

    // MARK: Launch

    /// Call before the audio engine exists. Returns once nothing of FineTune Fork is
    /// running any more; if the user prefers to keep it running, FineTune Neo quits.
    static func run(defaults: UserDefaults = .standard) {
        let bundleID = ForkDataAdoption.forkBundleID
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        let installed = installedCopy(
            among: NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleID),
            applicationFolders: FileManager.default.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
        )
        let steps = steps(
            isRunning: !running.isEmpty,
            installedCopy: installed,
            removalOffered: defaults.bool(forKey: removalOfferedKey)
        )
        guard !steps.isEmpty else { return }

        // An agent app is not in front at launch; without this the alert opens unfocused.
        NSApplication.shared.activate(ignoringOtherApps: true)

        for step in steps {
            switch step {
            case .askToQuit:
                guard askToQuit() else {
                    logger.notice("FineTune Fork stays open, quitting")
                    exit(0)
                }
                quit(running)
            case .offerRemoval(let url):
                defaults.set(true, forKey: removalOfferedKey)
                if offerRemoval() { moveToTrash(url) }
            }
        }
    }

    // MARK: Alerts

    private static func askToQuit() -> Bool {
        let alert = NSAlert()
        alert.messageText = "FineTune Fork is still open"
        alert.informativeText = "FineTune Neo is the same app under its new name. With both open, every app's sound would be processed twice."
        alert.addButton(withTitle: "Quit FineTune Fork")
        alert.addButton(withTitle: "Quit FineTune Neo")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private static func offerRemoval() -> Bool {
        let alert = NSAlert()
        alert.messageText = "Move FineTune Fork to the Trash?"
        alert.informativeText = "FineTune Neo replaces it and has taken over your settings. If you keep FineTune Fork, make sure the two never run at the same time."
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Keep")
        return alert.runModal() == .alertFirstButtonReturn
    }

    // MARK: Actions

    /// Waits until the old app is gone, so its taps are released before ours are made
    /// and its last settings are on disk before they are taken over.
    private static func quit(_ apps: [NSRunningApplication]) {
        for app in apps { app.terminate() }
        if !waitForExit(of: apps, seconds: 5) {
            logger.notice("FineTune Fork did not quit in time, forcing it")
            for app in apps where !app.isTerminated { app.forceTerminate() }
            _ = waitForExit(of: apps, seconds: 2)
        }
    }

    private static func waitForExit(of apps: [NSRunningApplication], seconds: TimeInterval) -> Bool {
        let deadline = Date(timeIntervalSinceNow: seconds)
        // `isTerminated` is updated through the run loop, so sleeping would never see it.
        while apps.contains(where: { !$0.isTerminated }), Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
        }
        return apps.allSatisfy(\.isTerminated)
    }

    private static func moveToTrash(_ url: URL) {
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            logger.notice("Moved FineTune Fork to the Trash")
        } catch {
            // Not ours to force, for example without the rights for /Applications:
            // show the app in the Finder so the user can remove it there.
            logger.error("Could not move FineTune Fork to the Trash: \(error.localizedDescription, privacy: .public)")
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }
}
