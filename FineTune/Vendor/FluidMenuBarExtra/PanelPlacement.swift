//
//  PanelPlacement.swift
//  FluidMenuBarExtra (kept in the FineTune tree, see NOTES-FluidMenuBarExtra.md next to this file)
//
//  Where the pop-up window goes, as plain geometry, so it can be tested without a status
//  item or a window server.
//

import CoreGraphics
import Foundation

nonisolated enum PanelPlacement {
    /// How far the status item's window may sit from the top edge of a screen and still
    /// count as being in that screen's menu bar. Covers a tall menu bar next to a camera
    /// housing and a menu bar that is hidden just above the screen.
    static let menuBarTolerance: CGFloat = 48

    /// Whether the frame of the status item's window can anchor the pop-up.
    ///
    /// Right after the item is created, AppKit reports a frame that is not where the icon
    /// is: empty, or parked below the bottom-left corner of the main screen (seen: origin
    /// (0, -24) on a 1680×1050 display, for several seconds after launch). Anchoring to it
    /// put the pop-up at the bottom left or off screen
    /// (ronitsingh10/FineTune#387, wadetregaskis/FluidMenuBarExtra#3).
    ///
    /// A usable frame lies at the top edge of some screen, side to side within it. That
    /// includes an automatically hidden menu bar, whose items wait just above the screen,
    /// and screens left of, above or below the main one, where coordinates are negative.
    static func isUsableAnchor(_ frame: CGRect, screens: [CGRect]) -> Bool {
        guard frame.width > 0, frame.height > 0 else { return false }
        return screens.contains { screen in
            frame.midX >= screen.minX && frame.midX <= screen.maxX
                && abs(frame.minY - screen.maxY) <= menuBarTolerance
        }
    }

    /// The frame of a pop-up of `size` hanging below the status item at `anchor`.
    /// - Parameter visibleFrame: the visible frame of the anchor's screen; nil leaves the
    ///   pop-up where the alignment puts it.
    static func frame(
        anchor: CGRect,
        size: CGSize,
        visibleFrame: CGRect?,
        alignment: PopUpAlignment,
        clipping: ScreenClippingBehaviour,
        border: CGFloat
    ) -> CGRect {
        var frame = CGRect(origin: anchor.origin, size: size)
        frame.origin.y -= frame.height

        switch alignment {
        case .left:
            // Offset by the window border to line up with the highlighted button.
            frame.origin.x -= border
        case .centre:
            frame.origin.x += (anchor.width / 2) - (frame.width / 2)
        case .right:
            frame.origin.x += anchor.width - frame.width + border
        }

        guard let visibleFrame else { return frame }

        if frame.maxX > visibleFrame.maxX {
            if alignment == .left, clipping == .reverseAlignment {
                frame.origin.x = anchor.maxX - frame.width + border
            } else {
                frame.origin.x = visibleFrame.maxX - frame.width - border
            }
        }

        if frame.minX < visibleFrame.minX {
            if alignment == .right, clipping == .reverseAlignment {
                frame.origin.x = anchor.minX - border
                if frame.maxX > visibleFrame.maxX {
                    frame.origin.x = visibleFrame.minX + border
                }
            } else {
                frame.origin.x = visibleFrame.minX + border
            }
        }

        return frame
    }

    /// Where the pop-up goes while there is no usable anchor: below the menu bar at the
    /// trailing edge, where status items live, instead of the middle of the screen.
    static func frameWithoutAnchor(size: CGSize, visibleFrame: CGRect, border: CGFloat) -> CGRect {
        CGRect(
            x: max(visibleFrame.minX + border, visibleFrame.maxX - size.width - border),
            y: visibleFrame.maxY - size.height,
            width: size.width,
            height: size.height
        )
    }

    /// Whether a content size reported by SwiftUI is one to resize the window to. During
    /// transitions the content can report an empty or non-finite size for a moment.
    static func isUsableContentSize(_ size: CGSize) -> Bool {
        size.width.isFinite && size.height.isFinite && size.width >= 1 && size.height >= 1
    }
}

/// The name under which the system remembers where the user put the status item.
///
/// Without a name of its own an item is known as "Item-0", the first item the app
/// creates. Menu bar managers that hide or reorder items by name cannot keep hold of it
/// (ronitsingh10/FineTune#490), and the name would change with the order of creation.
///
/// Where the position is kept depends on the system. Up to macOS 15 AppKit writes it to
/// the app's own defaults ("NSStatusItem Preferred Position <name>"), and
/// `entriesToAdopt` carries it over to the new name. On macOS 26 and later the menu bar
/// agent of the system keeps it under "status:<bundle id>::<name>", out of the app's
/// reach: there the item counts as new once and appears at the leading end of the items.
nonisolated enum StatusItemAutosave {
    static let name = "FineTuneMenuBarItem"
    static let automaticName = "Item-0"
    private static let prefix = "NSStatusItem "

    /// What to write so that the entries of the automatically named item also exist under
    /// `name`. Values already stored under `name` are left alone.
    static func entriesToAdopt(from stored: [String: Any], as name: String = StatusItemAutosave.name) -> [String: Any] {
        let suffix = " " + automaticName
        var result: [String: Any] = [:]
        for (key, value) in stored where key.hasPrefix(prefix) && key.hasSuffix(suffix) {
            let newKey = String(key.dropLast(suffix.count)) + " " + name
            if stored[newKey] == nil { result[newKey] = value }
        }
        return result
    }

    /// Call before the status item is created.
    static func adoptAutomaticEntries(in defaults: UserDefaults) {
        for (key, value) in entriesToAdopt(from: defaults.dictionaryRepresentation()) {
            defaults.set(value, forKey: key)
        }
    }
}

/// How the pop-up looks.
nonisolated enum PanelAppearance {
    /// On macOS 26 and later the pop-up is a sheet of glass, like the system's own menus
    /// and panels. `defaults write <bundle id> FineTunePopupGlass -bool NO` brings the
    /// popover material of earlier versions back at the next launch, for comparing the two.
    static let usesGlass = UserDefaults.standard.object(forKey: "FineTunePopupGlass") as? Bool ?? true
    static let glassCornerRadius: CGFloat = 16

    static var isGlass: Bool {
        if #available(macOS 26.0, *) { return usesGlass }
        return false
    }
}
