// FineTuneTests/ForkDataAdoptionTests.swift
//
// FineTune Neo takes over, once, what FineTune Fork left on the Mac: the settings folder
// it shared with the original FineTune and the values stored under its bundle identifier.
// These tests work on temporary folders and a defaults suite of their own.

import Testing
import Foundation
@testable import FineTune

@Suite("Taking over the data of FineTune Fork")
struct ForkDataAdoptionTests {

    /// A stand-in for `~/Library/Application Support` and a defaults suite, removed afterwards.
    private nonisolated final class Sandbox {
        let root: URL
        let suiteName = "FineTuneTests-\(UUID().uuidString)"
        let defaults: UserDefaults
        let fileManager = FileManager.default

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("FineTuneTests-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defaults = try #require(UserDefaults(suiteName: suiteName))
        }

        deinit {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
        }

        var forkFolder: URL { root.appendingPathComponent(ForkDataAdoption.forkDirectoryName) }
        var neoFolder: URL { root.appendingPathComponent(AppDataDirectory.name) }

        func write(_ text: String, to relativePath: String, in folder: URL) throws {
            let url = folder.appendingPathComponent(relativePath)
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }

        func read(_ relativePath: String, in folder: URL) -> String? {
            try? String(contentsOf: folder.appendingPathComponent(relativePath), encoding: .utf8)
        }

        func run(forkDefaults: [String: Any]? = nil) {
            ForkDataAdoption.run(defaults: defaults, forkDefaults: forkDefaults, applicationSupport: root, fileManager: fileManager)
        }
    }

    // MARK: Stored values

    @Test("Values the new app does not have yet are taken over")
    func takesOverMissingValues() {
        let adopted = ForkDataAdoption.defaultsToAdopt(
            from: ["KeyboardShortcuts_toggle-popup": "{}", "displayOutputsSeenOnline": ["uid-tv"]],
            existing: [:]
        )
        #expect(adopted.count == 2)
        #expect(adopted["KeyboardShortcuts_toggle-popup"] as? String == "{}")
    }

    @Test("A value the new app already has is left alone")
    func keepsExistingValues() {
        let adopted = ForkDataAdoption.defaultsToAdopt(
            from: ["KeyboardShortcuts_toggle-popup": "old"],
            existing: ["KeyboardShortcuts_toggle-popup": "new"]
        )
        #expect(adopted.isEmpty)
    }

    @Test("Sparkle's bookkeeping for the old update feed stays behind")
    func leavesSparkleStateBehind() {
        let adopted = ForkDataAdoption.defaultsToAdopt(
            from: ["SULastCheckTime": Date(), "SUUpdateGroupIdentifier": 7, "FineTunePopupGlass": false],
            existing: [:]
        )
        #expect(Array(adopted.keys) == ["FineTunePopupGlass"])
    }

    // MARK: Settings folder

    @Test("The folder is copied with everything in it, and the original stays")
    func copiesTheFolder() throws {
        let box = try Sandbox()
        try box.write("{\"version\":1}", to: "settings.json", in: box.forkFolder)
        try box.write("profile", to: "AutoEQ/imported.txt", in: box.forkFolder)

        #expect(try ForkDataAdoption.adoptDirectory(from: box.forkFolder, to: box.neoFolder))

        #expect(box.read("settings.json", in: box.neoFolder) == "{\"version\":1}")
        #expect(box.read("AutoEQ/imported.txt", in: box.neoFolder) == "profile")
        #expect(box.read("settings.json", in: box.forkFolder) == "{\"version\":1}")
    }

    @Test("A folder the new app already has is never overwritten")
    func keepsAnExistingFolder() throws {
        let box = try Sandbox()
        try box.write("old", to: "settings.json", in: box.forkFolder)
        try box.write("new", to: "settings.json", in: box.neoFolder)

        #expect(try !ForkDataAdoption.adoptDirectory(from: box.forkFolder, to: box.neoFolder))

        #expect(box.read("settings.json", in: box.neoFolder) == "new")
    }

    @Test("Without a folder of FineTune Fork nothing is created")
    func nothingToCopy() throws {
        let box = try Sandbox()

        #expect(try !ForkDataAdoption.adoptDirectory(from: box.forkFolder, to: box.neoFolder))

        #expect(!box.fileManager.fileExists(atPath: box.neoFolder.path))
    }

    @Test("What an interrupted copy left behind does not get in the way")
    func recoversFromAnInterruptedCopy() throws {
        let box = try Sandbox()
        try box.write("complete", to: "settings.json", in: box.forkFolder)
        let staging = box.root.appendingPathComponent(AppDataDirectory.name + ".adopting")
        try box.write("half", to: "settings.json", in: staging)

        #expect(try ForkDataAdoption.adoptDirectory(from: box.forkFolder, to: box.neoFolder))

        #expect(box.read("settings.json", in: box.neoFolder) == "complete")
        #expect(!box.fileManager.fileExists(atPath: staging.path))
    }

    // MARK: The whole adoption

    @Test("The first launch takes over folder and values, later launches change nothing")
    func runsOnce() throws {
        let box = try Sandbox()
        try box.write("settings", to: "settings.json", in: box.forkFolder)

        box.run(forkDefaults: ["KeyboardShortcuts_toggle-popup": "first"])

        #expect(box.read("settings.json", in: box.neoFolder) == "settings")
        #expect(box.defaults.string(forKey: "KeyboardShortcuts_toggle-popup") == "first")
        #expect(box.defaults.bool(forKey: ForkDataAdoption.doneKey))

        // The user clears the shortcut in FineTune Neo; the fork's copy must not return.
        box.defaults.removeObject(forKey: "KeyboardShortcuts_toggle-popup")
        box.run(forkDefaults: ["KeyboardShortcuts_toggle-popup": "first"])

        #expect(box.defaults.string(forKey: "KeyboardShortcuts_toggle-popup") == nil)
    }

    @Test("A Mac that never had FineTune Fork is marked done without creating anything")
    func freshInstall() throws {
        let box = try Sandbox()

        box.run()

        #expect(box.defaults.bool(forKey: ForkDataAdoption.doneKey))
        #expect(!box.fileManager.fileExists(atPath: box.neoFolder.path))
    }
}
