// FineTune/Views/MenuBar/MenuBarScrollVolume.swift
// Scrolling over the menu bar icon changes the volume of the default output,
// without opening the popup. Idea from ronitsingh10/FineTune#492.

import AppKit
import os

nonisolated enum MenuBarScrollVolume {
    /// Same tuning as the sliders in the popup: a 200 pt trackpad swipe covers the full range.
    static let sensitivity: Double = 1.0 / 200.0

    /// Points that mouse software such as BetterMouse or Logi Options spreads over one wheel
    /// detent when it smooths scrolling (measured: 78).
    static let smoothedWheelPointsPerDetent: Double = 80

    /// Slider position after one scroll event, or nil when the event changes nothing
    /// (momentum tail, no vertical movement, already at the end of the range).
    /// One detent of a mouse wheel moves by `wheelStep`, the step of the volume keys.
    ///
    /// - Parameter hasGesturePhase: the event belongs to a touch gesture (trackpad, Magic
    ///   Mouse). Precise deltas without one come from a wheel whose scrolling is smoothed by
    ///   software; at trackpad sensitivity a single detent would move the volume by 39 %.
    static func nextSliderFraction(
        current: Double,
        deltaY: CGFloat,
        hasPreciseDeltas: Bool,
        hasGesturePhase: Bool = true,
        isDirectionInverted: Bool,
        isMomentumTail: Bool,
        wheelStep: Double
    ) -> Double? {
        var value = max(0, min(1, current))
        let start = value
        let smoothedWheel = hasPreciseDeltas && !hasGesturePhase
        let sensitivity = smoothedWheel ? wheelStep / smoothedWheelPointsPerDetent : Self.sensitivity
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
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var statusBarWindows: [WeakWindow] = []
    private var lastLogTime: TimeInterval = 0
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.finetuneapp.FineTune", category: "MenuBarScrollVolume")

    private struct WeakWindow {
        weak var window: NSWindow?
    }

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

    /// Idempotent. A scroll over the icon is not delivered to the app (seen on macOS 27.2: a
    /// local monitor alone gets nothing), so the global monitor does the work; it sees scroll
    /// events that go to other processes and needs no permission. Nothing else uses a scroll
    /// over the menu bar. The local monitor stays for systems that do deliver the event. Both
    /// test the pointer position against the icon, so an event counts once whichever way it arrives.
    func start() {
        guard localMonitor == nil else { return }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, self.handle(event, source: "local") else { return event }
            return nil
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated {
                _ = self?.handle(event, source: "global")
            }
        }
    }

    func stop() {
        for monitor in [localMonitor, globalMonitor] {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
        localMonitor = nil
        globalMonitor = nil
        statusBarWindows = []
    }

    private func handle(_ event: NSEvent, source: String) -> Bool {
        guard settings.appSettings.scrollOnMenuBarIconEnabled,
              Self.contains(NSEvent.mouseLocation, in: statusItemFrames()) else { return false }
        let used = handleScroll(
            deltaY: event.scrollingDeltaY,
            hasPreciseDeltas: event.hasPreciseScrollingDeltas,
            hasGesturePhase: event.phase != [],
            isDirectionInverted: event.isDirectionInvertedFromDevice,
            isMomentumTail: event.momentumPhase != []
        )
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastLogTime > 5 {
            lastLogTime = now
            logger.debug("Scroll over the menu bar icon (\(source, privacy: .public)), used: \(used)")
        }
        return used
    }

    /// Screen frames of the status bar windows that show FineTune's item. FineTune owns a
    /// single status item; with separate Spaces per display macOS adds one window per display.
    private func statusItemFrames() -> [NSRect] {
        statusBarWindows.removeAll { $0.window == nil }
        if statusBarWindows.isEmpty {
            statusBarWindows = NSApp.windows
                .filter { Self.isStatusBarWindow($0) }
                .map { WeakWindow(window: $0) }
        }
        return statusBarWindows.compactMap { $0.window?.frame }
    }

    static func isStatusBarWindow(_ window: NSWindow?) -> Bool {
        window?.className.contains("NSStatusBarWindow") ?? false
    }

    static func contains(_ point: NSPoint, in frames: [NSRect]) -> Bool {
        frames.contains { !$0.isEmpty && $0.contains(point) }
    }

    /// Returns whether the event was used, so the caller can swallow it.
    @discardableResult
    func handleScroll(
        deltaY: CGFloat,
        hasPreciseDeltas: Bool,
        hasGesturePhase: Bool = true,
        isDirectionInverted: Bool,
        isMomentumTail: Bool
    ) -> Bool {
        let appSettings = settings.appSettings
        guard appSettings.scrollOnMenuBarIconEnabled, let reading = read() else { return false }
        guard let next = MenuBarScrollVolume.nextSliderFraction(
            current: reading.sliderFraction,
            deltaY: deltaY,
            hasPreciseDeltas: hasPreciseDeltas,
            hasGesturePhase: hasGesturePhase,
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
