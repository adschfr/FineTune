//
//  PanelPlacement.swift
//  FluidMenuBarExtra (kept in the FineTune tree, see NOTES-FluidMenuBarExtra.md next to this file)
//
//  Where the pop-up window goes, as plain geometry, so it can be tested without a status
//  item or a window server.
//

import CoreGraphics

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
