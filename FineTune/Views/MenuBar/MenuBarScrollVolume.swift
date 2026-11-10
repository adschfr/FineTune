// FineTune/Views/MenuBar/MenuBarScrollVolume.swift
// Scrolling over the menu bar icon changes the volume of the default output,
// without opening the popup. Idea from ronitsingh10/FineTune#492.

import AppKit

nonisolated enum MenuBarScrollVolume {
    /// Same tuning as the sliders in the popup: a 200 pt trackpad swipe covers the full range.
    static let sensitivity: Double = 1.0 / 200.0

    /// Slider position after one scroll event, or nil when the event changes nothing
    /// (momentum tail, no vertical movement, already at the end of the range).
    /// One detent of a mouse wheel moves by `wheelStep`, the step of the volume keys.
    static func nextSliderFraction(
        current: Double,
        deltaY: CGFloat,
        hasPreciseDeltas: Bool,
        isDirectionInverted: Bool,
        isMomentumTail: Bool,
        wheelStep: Double
    ) -> Double? {
        var value = max(0, min(1, current))
        let start = value
        ScrollWheelStep.apply(
            deltaY: deltaY,
            hasPreciseDeltas: hasPreciseDeltas,
            isDirectionInverted: isDirectionInverted,
            isMomentumTail: isMomentumTail,
            value: &value,
            sensitivity: sensitivity,
            lineUnits: wheelStep / sensitivity,
            in: 0.0...1.0
        )
        return value == start ? nil : value
    }
}

@MainActor
final class MenuBarScrollVolumeController {
    /// What the default output is set to at the moment of a scroll event.
    struct Reading {
        let sliderFraction: Double
        let deviceName: String
    }

    private let settings: SettingsManager
    private let popupVisibility: PopupVisibilityService
    private let hud: any MediaKeyHUDPresenting
    private let read: () -> Reading?
    private let write: (Double) -> Void
    private var monitor: Any?

    /// - Parameters:
    ///   - read: the current slider position and name of the default output, nil without one
    ///   - write: applies a slider position, with the mute rules of the volume HUD slider
    init(
        settings: SettingsManager,
        popupVisibility: PopupVisibilityService,
        hud: any MediaKeyHUDPresenting,
        read: @escaping () -> Reading?,
        write: @escaping (Double) -> Void
    ) {
        self.settings = settings
        self.popupVisibility = popupVisibility
        self.hud = hud
        self.read = read
        self.write = write
    }

    /// Idempotent. Scroll events reach the app's status bar window whether or not the app is active.
    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self,
                  Self.isStatusBarWindow(event.window),
                  self.handleScroll(
                      deltaY: event.scrollingDeltaY,
                      hasPreciseDeltas: event.hasPreciseScrollingDeltas,
                      isDirectionInverted: event.isDirectionInvertedFromDevice,
                      isMomentumTail: event.momentumPhase != []
                  )
            else { return event }
            return nil
        }
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
    }

    /// FineTune owns a single status item. With separate Spaces per display macOS adds a
    /// status bar window per display, and all of them show that item.
    static func isStatusBarWindow(_ window: NSWindow?) -> Bool {
        window?.className.contains("NSStatusBarWindow") ?? false
    }

    /// Returns whether the event was used, so the caller can swallow it.
    @discardableResult
    func handleScroll(
        deltaY: CGFloat,
        hasPreciseDeltas: Bool,
        isDirectionInverted: Bool,
        isMomentumTail: Bool
    ) -> Bool {
        let appSettings = settings.appSettings
        guard appSettings.scrollOnMenuBarIconEnabled, let reading = read() else { return false }
        guard let next = MenuBarScrollVolume.nextSliderFraction(
            current: reading.sliderFraction,
            deltaY: deltaY,
            hasPreciseDeltas: hasPreciseDeltas,
            isDirectionInverted: isDirectionInverted,
            isMomentumTail: isMomentumTail,
            wheelStep: appSettings.volumeHotkeyStep.sliderDelta
        ) else { return true }

        write(next)
        if appSettings.volumeHUDEnabled && !popupVisibility.isVisible {
            hud.show(sliderFraction: next, mute: next <= 0.001, deviceName: reading.deviceName)
        }
        return true
    }
}
