// FineTuneTests/PreviousAppNoticeTests.swift
//
// What FineTune Neo asks at launch when FineTune Fork is still on the Mac. Only the
// decisions are tested; the alerts and the quitting need the real apps.

import Testing
import Foundation
@testable import FineTune

@Suite("FineTune Fork still on the Mac")
struct PreviousAppNoticeTests {

    private let applications = URL(fileURLWithPath: "/Applications")
    private let userApplications = URL(fileURLWithPath: "/Users/someone/Applications")
    private var folders: [URL] { [applications, userApplications] }
    private var installed: URL { applications.appendingPathComponent("FineTune Fork.app") }

    // MARK: What to ask

    @Test("Without FineTune Fork nothing is asked")
    func nothingToAsk() {
        #expect(PreviousAppNotice.steps(isRunning: false, installedCopy: nil, removalOffered: false).isEmpty)
    }

    @Test("A running FineTune Fork is quit first, then its removal is offered")
    func quitsBeforeOfferingRemoval() {
        let steps = PreviousAppNotice.steps(isRunning: true, installedCopy: installed, removalOffered: false)
        #expect(steps == [.askToQuit, .offerRemoval(installed)])
    }

    @Test("The removal is offered once")
    func offersRemovalOnce() {
        #expect(PreviousAppNotice.steps(isRunning: false, installedCopy: installed, removalOffered: false) == [.offerRemoval(installed)])
        #expect(PreviousAppNotice.steps(isRunning: false, installedCopy: installed, removalOffered: true).isEmpty)
    }

    @Test("A FineTune Fork the user kept is still asked to quit every time it runs")
    func keepsAskingToQuit() {
        #expect(PreviousAppNotice.steps(isRunning: true, installedCopy: installed, removalOffered: true) == [.askToQuit])
    }

    @Test("A copy that runs from elsewhere is quit, but not offered for removal")
    func runningFromElsewhere() {
        #expect(PreviousAppNotice.steps(isRunning: true, installedCopy: nil, removalOffered: false) == [.askToQuit])
    }

    // MARK: Which copy counts as installed

    @Test("The copy in an Applications folder is the installed one")
    func findsTheInstalledCopy() {
        let inUserFolder = userApplications.appendingPathComponent("FineTune Fork.app")
        #expect(PreviousAppNotice.installedCopy(among: [installed], applicationFolders: folders) == installed)
        #expect(PreviousAppNotice.installedCopy(among: [inUserFolder], applicationFolders: folders) == inUserFolder)
    }

    @Test("Copies in the Trash, in build folders and on disk images are left alone")
    func ignoresOtherCopies() {
        let others = [
            URL(fileURLWithPath: "/Users/someone/.Trash/FineTune Fork.app"),
            URL(fileURLWithPath: "/Users/someone/Library/Developer/Xcode/DerivedData/FineTune/Build/Products/Release/FineTune Fork.app"),
            URL(fileURLWithPath: "/Volumes/FineTune Fork/FineTune Fork.app"),
            URL(fileURLWithPath: "/Applications/Old/FineTune Fork.app"),
        ]
        #expect(PreviousAppNotice.installedCopy(among: others, applicationFolders: folders) == nil)
        #expect(PreviousAppNotice.installedCopy(among: others + [installed], applicationFolders: folders) == installed)
    }
}
