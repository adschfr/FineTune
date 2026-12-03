// FineTuneTests/PanelPlacementTests.swift
// Where the menu bar pop-up goes: which status item frames can anchor it, and the frame
// it gets below them.

import CoreGraphics
import Foundation
import Testing
@testable import FineTune

struct PanelPlacementAnchorTests {
    private let main = CGRect(x: 0, y: 0, width: 1680, height: 1050)

    @Test("An icon in the menu bar of the main screen is a usable anchor")
    func inMenuBar() {
        let icon = CGRect(x: 1200, y: 1026, width: 28, height: 24)
        #expect(PanelPlacement.isUsableAnchor(icon, screens: [main]))
    }

    @Test("The frame AppKit reports right after launch is not: parked below the bottom-left corner, or empty")
    func unsettledFrames() {
        // Seen on a 1680×1050 display for several seconds after launch.
        #expect(!PanelPlacement.isUsableAnchor(CGRect(x: 0, y: -24, width: 28, height: 24), screens: [main]))
        #expect(!PanelPlacement.isUsableAnchor(.zero, screens: [main]))
        #expect(!PanelPlacement.isUsableAnchor(CGRect(x: 1200, y: 1026, width: 0, height: 24), screens: [main]))
    }

    @Test("An automatically hidden menu bar keeps the icon just above the screen, still usable")
    func hiddenMenuBar() {
        let icon = CGRect(x: 1200, y: 1050, width: 28, height: 24)
        #expect(PanelPlacement.isUsableAnchor(icon, screens: [main]))
    }

    @Test("A tall menu bar beside a camera housing counts as well")
    func tallMenuBar() {
        let notched = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        #expect(PanelPlacement.isUsableAnchor(CGRect(x: 1400, y: 1080, width: 28, height: 37), screens: [notched]))
    }

    @Test("Screens left of, above and below the main one have their own menu bars")
    func otherScreens() {
        let left = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        let above = CGRect(x: 0, y: 1050, width: 2560, height: 1440)
        let below = CGRect(x: 0, y: -1080, width: 1920, height: 1080)
        let screens = [main, left, above, below]
        #expect(PanelPlacement.isUsableAnchor(CGRect(x: -400, y: 1056, width: 28, height: 24), screens: screens))
        #expect(PanelPlacement.isUsableAnchor(CGRect(x: 2000, y: 2466, width: 28, height: 24), screens: screens))
        #expect(PanelPlacement.isUsableAnchor(CGRect(x: 900, y: -24, width: 28, height: 24), screens: screens))
        // In the middle of a screen, or beside every screen: no menu bar there.
        #expect(!PanelPlacement.isUsableAnchor(CGRect(x: 900, y: 500, width: 28, height: 24), screens: screens))
        #expect(!PanelPlacement.isUsableAnchor(CGRect(x: 5000, y: 1026, width: 28, height: 24), screens: screens))
    }
}

struct PanelPlacementFrameTests {
    private let visible = CGRect(x: 0, y: 0, width: 1680, height: 1026)
    private let size = CGSize(width: 400, height: 600)
    private let border: CGFloat = 2

    private func frame(
        iconX: CGFloat,
        alignment: PopUpAlignment = .left,
        clipping: ScreenClippingBehaviour = .reverseAlignment,
        visibleFrame: CGRect? = CGRect(x: 0, y: 0, width: 1680, height: 1026)
    ) -> CGRect {
        PanelPlacement.frame(
            anchor: CGRect(x: iconX, y: 1026, width: 28, height: 24),
            size: size,
            visibleFrame: visibleFrame,
            alignment: alignment,
            clipping: clipping,
            border: border
        )
    }

    @Test("The pop-up hangs below the icon, its left edge on the icon's")
    func leftAligned() {
        #expect(frame(iconX: 800) == CGRect(x: 798, y: 426, width: 400, height: 600))
    }

    @Test("Centred and right-aligned follow the icon the same way")
    func otherAlignments() {
        #expect(frame(iconX: 800, alignment: .centre).midX == 814)
        #expect(frame(iconX: 800, alignment: .right).maxX == 830)
    }

    @Test("Near the right edge a left-aligned pop-up turns to hang from the icon's right edge")
    func reversesAtTheRightEdge() {
        let result = frame(iconX: 1500)
        #expect(result.maxX == 1530)
        #expect(visible.contains(result))
    }

    @Test("With hugging instead of reversing it is nudged inside the edge")
    func hugsTheRightEdge() {
        #expect(frame(iconX: 1500, clipping: .hugEdge).maxX == 1678)
    }

    @Test("A right-aligned pop-up that would leave the left edge is moved back in")
    func leftEdge() {
        #expect(frame(iconX: 100, alignment: .right, clipping: .hugEdge).minX == 2)
        #expect(frame(iconX: 100, alignment: .right).minX == 98)
    }

    @Test("On a screen left of the main one the edges are that screen's")
    func negativeCoordinates() {
        let left = CGRect(x: -1920, y: 0, width: 1920, height: 1056)
        let result = PanelPlacement.frame(
            anchor: CGRect(x: -150, y: 1056, width: 28, height: 24), size: size, visibleFrame: left,
            alignment: .left, clipping: .reverseAlignment, border: border
        )
        #expect(result.maxX == -120)
        #expect(left.contains(result))
    }

    @Test("Without a screen the alignment alone decides")
    func noScreen() {
        #expect(frame(iconX: 1500, visibleFrame: nil).minX == 1498)
    }

    @Test("Without a usable anchor it goes below the menu bar at the trailing edge")
    func withoutAnchor() {
        let result = PanelPlacement.frameWithoutAnchor(size: size, visibleFrame: visible, border: border)
        #expect(result == CGRect(x: 1278, y: 426, width: 400, height: 600))
        // A pop-up wider than the screen starts at the leading edge.
        let wide = PanelPlacement.frameWithoutAnchor(size: CGSize(width: 2000, height: 600), visibleFrame: visible, border: border)
        #expect(wide.minX == 2)
    }

    @Test("Empty and non-finite content sizes are not applied")
    func contentSizes() {
        #expect(PanelPlacement.isUsableContentSize(CGSize(width: 400, height: 600)))
        #expect(!PanelPlacement.isUsableContentSize(.zero))
        #expect(!PanelPlacement.isUsableContentSize(CGSize(width: 400, height: 0)))
        #expect(!PanelPlacement.isUsableContentSize(CGSize(width: CGFloat.infinity, height: 600)))
        #expect(!PanelPlacement.isUsableContentSize(CGSize(width: 400, height: CGFloat.nan)))
    }
}

struct StatusItemAutosaveTests {
    @Test("A position and a removal stored for the automatic name are carried over to the item's own name")
    func adopts() {
        let stored: [String: Any] = [
            "NSStatusItem Preferred Position Item-0": 412.0,
            "NSStatusItem Visible Item-0": false,
            "NSStatusItem Preferred Position Item-1": 99.0,
            "volumeStep": 3
        ]
        let adopted = StatusItemAutosave.entriesToAdopt(from: stored)
        #expect(adopted.count == 2)
        #expect(adopted["NSStatusItem Preferred Position FineTuneMenuBarItem"] as? Double == 412.0)
        #expect(adopted["NSStatusItem Visible FineTuneMenuBarItem"] as? Bool == false)
    }

    @Test("What is already stored under the item's own name wins, also on later launches")
    func keepsOwnEntries() {
        let stored: [String: Any] = [
            "NSStatusItem Preferred Position Item-0": 412.0,
            "NSStatusItem Preferred Position FineTuneMenuBarItem": 120.0
        ]
        #expect(StatusItemAutosave.entriesToAdopt(from: stored).isEmpty)
    }

    @Test("Without stored entries nothing is written")
    func nothingToAdopt() {
        #expect(StatusItemAutosave.entriesToAdopt(from: ["volumeStep": 3]).isEmpty)
        #expect(StatusItemAutosave.entriesToAdopt(from: [:]).isEmpty)
    }
}
