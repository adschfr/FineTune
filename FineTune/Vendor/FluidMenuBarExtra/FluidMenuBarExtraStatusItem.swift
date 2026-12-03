//
//  FluidMenuBarExtraStatusItem.swift
//  FluidMenuBarExtra
//
//  Created by Lukas Romsicki on 2022-12-17.
//  Copyright © 2022 Lukas Romsicki.
//

import AppKit
import SwiftUI

/// An individual element displayed in the system menu bar that displays a window
/// when triggered.
@MainActor
final class FluidMenuBarExtraStatusItem: NSObject, NSWindowDelegate {
    let window: NSWindow
    var menu: NSMenu?
    @objc private let statusItem: NSStatusItem
    private var statusItemVisibilityObservation: NSKeyValueObservation? = nil

    private var localEventMonitor: EventMonitor?
    private var globalEventMonitor: EventMonitor?

    private static let anchorRetryLimit = 40
    private var anchorRetryPending = false
    private var anchorRetriesLeft = FluidMenuBarExtraStatusItem.anchorRetryLimit
    /// Whether the pop-up has been placed below the status item at least once.
    private var hasBeenAnchored = false

    var alignment: PopUpAlignment
    var screenClippingBehaviour: ScreenClippingBehaviour {
        didSet {
            setWindowFrame(animate: true)
        }
    }

    @Binding private var isInserted: Bool

    enum Image {
        case named(String)
        case systemNamed(String)
        case direct(NSImage)
        case none

        func asNSImage(accessibilityDescription: String) -> NSImage? {
            switch self {
            case .named(let name):
                return NSImage(named: name)
            case .systemNamed(let name):
                return NSImage(systemSymbolName: name,
                               accessibilityDescription: accessibilityDescription)
            case .direct(let image):
                return image
            case .none:
                return nil
            }
        }
    }

    init<Content: View>(title: String,
                        image: Image = .none,
                        isInserted foo: Binding<Bool> = .constant(true),
                        window: FluidMenuBarExtraWindow<Content>,
                        menu: NSMenu? = nil,
                        alignment: PopUpAlignment = .left,
                        screenClippingBehaviour: ScreenClippingBehaviour = .reverseAlignment) {
        self._isInserted = foo
        self.window = window
        self.menu = menu

        StatusItemAutosave.adoptAutomaticEntries(in: .standard)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = StatusItemAutosave.name
        statusItem.behavior = .removalAllowed
        statusItem.isVisible = foo.wrappedValue
        statusItem.button?.setAccessibilityTitle(title)

        if let image = image.asNSImage(accessibilityDescription: title) {
            statusItem.button?.image = image
        } else {
            statusItem.button?.title = title
        }

        self.alignment = alignment
        self.screenClippingBehaviour = screenClippingBehaviour
        
        super.init()

        assert(nil == window.statusItem)
        window.statusItem = self

        statusItemVisibilityObservation = observe(\.statusItem.isVisible, options: .new) {
            [weak self] _, change in
            guard let newValue = change.newValue else { return }
            // The item's visibility changes on the main thread, where AppKit owns it.
            MainActor.assumeIsolated { self?.isInserted = newValue }
        }

        localEventMonitor = LocalEventMonitor(mask: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            if let self,
               let button = self.statusItem.button,
               event.window == button.window
            {
                switch (event.type, self.menu, event.modifierFlags.contains(.control)) {
                case (.leftMouseDown, _, false):
                    fallthrough
                case (_, nil, _):
                    if !event.modifierFlags.contains(.command) {
                        self.didPressStatusBarButton(button)
                        return nil
                    }

                case (_, let menu?, true):
                    fallthrough
                case (.rightMouseDown, let menu?, _):
                    menu.popUp(positioning: nil, at: CGPoint(x: 0, y: button.bounds.maxY + 5), in: button)
                    return nil

                default:
                    break
                }
            }

            return event
        }

        globalEventMonitor = GlobalEventMonitor(mask: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            if let window = self?.window, window.isKeyWindow {
                // Resign key window status if a external non-activating event is triggered,
                // such as other system status bar menus.
                window.resignKey()
            }
        }

        window.delegate = self
        localEventMonitor?.start()
    }

    isolated deinit {
        statusItemVisibilityObservation?.invalidate()
        NSStatusBar.system.removeStatusItem(statusItem)
    }

    private func didPressStatusBarButton(_ sender: NSStatusBarButton) {
        if window.isVisible {
            dismissWindow()
            return
        }

        setWindowFrame()

        // Tells the system to persist the menu bar in full screen mode.
        DistributedNotificationCenter.default().post(name: .beginMenuTracking, object: nil)
        window.makeKeyAndOrderFront(nil)
    }

    var isVisible: Bool {
        get {
            statusItem.isVisible
        }
        set {
            statusItem.isVisible = newValue
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        globalEventMonitor?.start()
        setButtonHighlighted(to: true)
    }

    func windowDidResignKey(_ notification: Notification) {
        globalEventMonitor?.stop()
        dismissWindow()
    }
    
    func showWindow() {
        guard !window.isVisible,
              let button = statusItem.button
        else { return }
        
        didPressStatusBarButton(button)
    }
    
    func dismissWindow() {
        // Tells the system to cancel persisting the menu bar in full screen mode.
        DistributedNotificationCenter.default().post(name: .endMenuTracking, object: nil)

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.3
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)

            window.animator().alphaValue = 0

        } completionHandler: { [weak self] in
            // AppKit runs the completion handler of an animation group on the main thread.
            MainActor.assumeIsolated {
                self?.window.orderOut(nil)
                self?.window.alphaValue = 1
                self?.setButtonHighlighted(to: false)
            }
        }
    }

    private func setButtonHighlighted(to highlight: Bool) {
        statusItem.button?.highlight(highlight)
    }

    /// Moves and sizes the pop-up so it hangs below the status item.
    ///
    /// While the status item's frame is not usable (see `PanelPlacement.isUsableAnchor`) the
    /// pop-up is not anchored to it. It keeps its place if it had one, goes below the menu
    /// bar at the trailing edge if it had none, and the placement is tried again shortly,
    /// until the frame has settled.
    func setWindowFrame(size: CGSize? = nil,
                        animate: Bool = false) {
        let newSize = size ?? window.frame.size
        let anchorWindow = statusItem.button?.window
        let screens = NSScreen.screens.map(\.frame)

        guard let anchorWindow, PanelPlacement.isUsableAnchor(anchorWindow.frame, screens: screens) else {
            placeWithoutAnchor(size: newSize)
            scheduleAnchorRetry()
            return
        }

        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(retryAnchoring), object: nil)
        anchorRetryPending = false
        anchorRetriesLeft = Self.anchorRetryLimit
        hasBeenAnchored = true

        // A hidden menu bar keeps its items above the screen, where they belong to no screen.
        let screen = anchorWindow.screen ?? NSScreen.screens.first { screen in
            anchorWindow.frame.midX >= screen.frame.minX && anchorWindow.frame.midX <= screen.frame.maxX
        }
        let newFrame = PanelPlacement.frame(
            anchor: anchorWindow.frame,
            size: newSize,
            visibleFrame: screen?.visibleFrame,
            alignment: alignment,
            clipping: screenClippingBehaviour,
            border: Metrics.windowBorderSize
        )

        guard newFrame != window.frame else {
            return
        }

        window.setFrame(newFrame, display: true, animate: animate)
    }

    private func placeWithoutAnchor(size: CGSize) {
        if hasBeenAnchored {
            // Keep the top-left corner where the last good placement put it.
            let frame = CGRect(x: window.frame.minX, y: window.frame.maxY - size.height, width: size.width, height: size.height)
            if frame != window.frame { window.setFrame(frame, display: true, animate: false) }
            return
        }
        guard let visibleFrame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else {
            window.setContentSize(size)
            window.center()
            return
        }
        let frame = PanelPlacement.frameWithoutAnchor(size: size, visibleFrame: visibleFrame, border: Metrics.windowBorderSize)
        if frame != window.frame { window.setFrame(frame, display: true, animate: false) }
    }

    /// Tries the placement again every 50 ms, for two seconds at most per unsettled spell.
    private func scheduleAnchorRetry() {
        guard !anchorRetryPending, anchorRetriesLeft > 0 else { return }
        anchorRetriesLeft -= 1
        anchorRetryPending = true
        perform(#selector(retryAnchoring), with: nil, afterDelay: 0.05)
    }

    @objc private func retryAnchoring() {
        anchorRetryPending = false
        setWindowFrame()
    }
}

private extension Notification.Name {
    static let beginMenuTracking = Notification.Name("com.apple.HIToolbox.beginMenuTrackingNotification")
    static let endMenuTracking = Notification.Name("com.apple.HIToolbox.endMenuTrackingNotification")
}

private enum Metrics {
    static let windowBorderSize: CGFloat = 2
}
