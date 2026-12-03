// FineTune/Settings/AppDataDirectory.swift
import Foundation
import os

/// Where FineTune Neo keeps its files: settings, the AutoEQ catalog, imported profiles.
///
/// Until 2026.11.1 the app was called FineTune Fork and used
/// `~/Library/Application Support/FineTune`, the folder of the original FineTune. With
/// both apps installed, each read and overwrote the other's settings.
nonisolated enum AppDataDirectory {
    static let name = "FineTune Neo"

    static var url: URL {
        applicationSupport.appendingPathComponent(name)
    }

    static var applicationSupport: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
    }
}

/// Takes over, once, what FineTune Fork left on this Mac: its settings folder and the
/// values stored under its bundle identifier. Both are copied, never moved, so the
/// original FineTune and an older FineTune Fork keep working with what they had.
nonisolated enum ForkDataAdoption {
    static let forkBundleID = "com.adschfr.FineTuneFork"
    static let forkDirectoryName = "FineTune"
    /// Set once the adoption has run, so a shortcut the user clears later stays cleared.
    static let doneKey = "FineTuneForkDataAdopted"

    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.finetuneapp.FineTune", category: "ForkDataAdoption")

    /// Call before anything reads settings or defaults.
    static func run(
        defaults: UserDefaults = .standard,
        forkDefaults: [String: Any]? = UserDefaults.standard.persistentDomain(forName: forkBundleID),
        applicationSupport: URL = AppDataDirectory.applicationSupport,
        fileManager: FileManager = .default
    ) {
        guard !defaults.bool(forKey: doneKey) else { return }

        do {
            let adopted = try adoptDirectory(
                from: applicationSupport.appendingPathComponent(forkDirectoryName),
                to: applicationSupport.appendingPathComponent(AppDataDirectory.name),
                fileManager: fileManager
            )
            if adopted { logger.notice("Took over the settings folder of FineTune Fork") }
        } catch {
            // Tried again at the next launch; until then the app starts with defaults.
            logger.error("Could not take over the settings folder of FineTune Fork: \(error.localizedDescription, privacy: .public)")
            return
        }

        let values = defaultsToAdopt(from: forkDefaults ?? [:], existing: defaults.dictionaryRepresentation())
        for (key, value) in values {
            defaults.set(value, forKey: key)
        }
        if !values.isEmpty { logger.notice("Took over \(values.count) stored value(s) of FineTune Fork") }
        defaults.set(true, forKey: doneKey)
    }

    /// Copies `source` to `destination` unless the destination exists or there is nothing
    /// to copy. Returns whether it copied. The copy is made next to the destination and
    /// renamed into place, so an interrupted copy never passes for a complete folder.
    @discardableResult
    static func adoptDirectory(from source: URL, to destination: URL, fileManager: FileManager = .default) throws -> Bool {
        guard !fileManager.fileExists(atPath: destination.path),
              fileManager.fileExists(atPath: source.path) else { return false }
        let staging = destination.deletingLastPathComponent()
            .appendingPathComponent(destination.lastPathComponent + ".adopting")
        try? fileManager.removeItem(at: staging)
        try fileManager.copyItem(at: source, to: staging)
        try fileManager.moveItem(at: staging, to: destination)
        return true
    }

    /// The fork's stored values that FineTune Neo takes over: everything it does not have
    /// yet, except Sparkle's bookkeeping, which belonged to another update feed.
    static func defaultsToAdopt(from fork: [String: Any], existing: [String: Any]) -> [String: Any] {
        fork.filter { key, _ in existing[key] == nil && !key.hasPrefix("SU") }
    }
}
