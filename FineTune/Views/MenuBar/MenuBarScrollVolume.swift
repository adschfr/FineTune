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

/// Lets a scroll through only when it began on the menu bar icon.
///
/// Without this, a scroll that was still going when the pointer reached the icon changed
/// the volume: scrolling a page and moving up to a hidden menu bar was enough. A trackpad
/// or Magic Mouse says where a gesture begins. A wheel does not, so for a wheel a scroll
/// begins after `wheelGap` without any scroll event.
nonisolated struct ScrollSequenceGate {
    /// Pause after which wheel events count as a new scroll. Software that smooths a wheel
    /// keeps sending events for about 0.3 s after the last detent.
    static let wheelGap: TimeInterval = 0.5

    private var gestureActive = false
    private var beganOnIcon = false
    private var lastWheelEvent: TimeInterval = -.infinity

    /// Call for every scroll event the monitors see, wherever the pointer is.
    /// - Parameters:
    ///   - hasGesturePhase: the event belongs to a touch gesture (`NSEvent.phase` is set)
    ///   - began: the gesture begins or may begin with this event
    ///   - ended: the gesture ends or is cancelled with this event
    ///   - isMomentum: the event is part of the kinetic tail after the fingers lifted
    mutating func admits(
        hasGesturePhase: Bool,
        began: Bool,
        ended: Bool,
        isMomentum: Bool,
        overIcon: Bool,
        now: TimeInterval
    ) -> Bool {
        // The tail belongs to the gesture before it and never changes the volume.
        guard !isMomentum else { return false }

        if hasGesturePhase {
            if began || !gestureActive {
                gestureActive = true
                beganOnIcon = overIcon
            }
            if ended { gestureActive = false }
            return beganOnIcon && overIcon
        }

        if now - lastWheelEvent > Self.wheelGap {
            beganOnIcon = overIcon
        }
        lastWheelEvent = now
        return beganOnIcon && overIcon
    }
}

/// Limits how fast scrolling can raise the volume. Lowering is never limited.
///
/// A trackpad swipe covers the full range in a fraction of a second, with no chance to
/// hear what is coming. The volume keys cannot do that: held down, they take well over a
/// second, and the sound rises while you listen. Scrolling gets the same ceiling. What a
/// scroll asks for beyond it is dropped, so the volume stops the moment the scroll stops.
nonisolated struct VolumeRiseLimiter {
    /// The fastest way from silence to full volume by scrolling.
    static let fullRangeSeconds: Double = 1.75
    /// What a scroll may add at once after a pause: enough for a deliberate nudge.
    static let burst: Double = 0.10

    private var allowance: Double = VolumeRiseLimiter.burst
    private var lastTime: TimeInterval?

    /// The position to apply instead of `next`.
    /// - Parameter step: one detent of a mouse wheel. A single detent always fits.
    mutating func limit(from current: Double, to next: Double, step: Double, now: TimeInterval) -> Double {
        let capacity = max(Self.burst, step)
        if let lastTime {
            allowance = min(capacity, allowance + max(0, now - lastTime) / Self.fullRangeSeconds)
        } else {
            allowance = capacity
        }
        lastTime = now

        guard next > current else { return next }
        let rise = min(next - current, allowance)
        allowance -= rise
        return current + rise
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
    private var lastWindowScan: TimeInterval = 0
    private var sequenceGate = ScrollSequenceGate()
    private var riseLimiter = VolumeRiseLimiter()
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
        guard settings.appSettings.scrollOnMenuBarIconEnabled else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        let overIcon = Self.contains(NSEvent.mouseLocation, in: statusItemFrames(now: now))
        // Every event feeds the gate, also those elsewhere: it has to know where a scroll began.
        let admitted = sequenceGate.admits(
            hasGesturePhase: event.phase != [],
            began: !event.phase.intersection([.began, .mayBegin]).isEmpty,
            ended: !event.phase.intersection([.ended, .cancelled]).isEmpty,
            isMomentum: event.momentumPhase != [],
            overIcon: overIcon,
            now: now
        )
        guard overIcon else { return false }
        // A scroll that came from elsewhere is swallowed over the icon, not passed on.
        guard admitted || event.momentumPhase != [] else { return true }
        let used = handleScroll(
            deltaY: event.scrollingDeltaY,
            hasPreciseDeltas: event.hasPreciseScrollingDeltas,
            hasGesturePhase: event.phase != [],
            isDirectionInverted: event.isDirectionInvertedFromDevice,
            isMomentumTail: event.momentumPhase != [],
            now: now
        )
        if now - lastLogTime > 5 {
            lastLogTime = now
            logger.debug("Scroll over the menu bar icon (\(source, privacy: .public)), used: \(used)")
        }
        return used
    }

    /// Screen frames of the status bar windows that show FineTune's item. FineTune owns a
    /// single status item; with separate Spaces per display macOS adds one window per display.
    private func statusItemFrames(now: TimeInterval) -> [NSRect] {
        statusBarWindows.removeAll { $0.window == nil }
        if Self.needsWindowScan(known: statusBarWindows.count, lastScan: lastWindowScan, now: now) {
            lastWindowScan = now
            statusBarWindows = NSApp.windows
                .filter { Self.isStatusBarWindow($0) }
                .map { WeakWindow(window: $0) }
        }
        return statusBarWindows.compactMap { $0.window?.frame }
    }

    /// How long a list of status bar windows is trusted. A display that is connected while
    /// the app runs brings a status bar window of its own, and nothing announces it.
    nonisolated static let windowScanInterval: TimeInterval = 2

    /// Whether to look for the status bar windows again: when none is known, and every
    /// couple of seconds while scrolling, so a new display's menu bar is found without a
    /// relaunch. Every scroll event on the Mac passes here, hence not on each one.
    nonisolated static func needsWindowScan(known: Int, lastScan: TimeInterval, now: TimeInterval) -> Bool {
        known == 0 || now - lastScan >= windowScanInterval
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
        isMomentumTail: Bool,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        let appSettings = settings.appSettings
        guard appSettings.scrollOnMenuBarIconEnabled, let reading = read() else { return false }
        guard let asked = MenuBarScrollVolume.nextSliderFraction(
            current: reading.sliderFraction,
            deltaY: deltaY,
            hasPreciseDeltas: hasPreciseDeltas,
            hasGesturePhase: hasGesturePhase,
            // Reversing flips the same flag the device direction uses.
            isDirectionInverted: isDirectionInverted != appSettings.scrollOnMenuBarIconReversed,
            isMomentumTail: isMomentumTail,
            wheelStep: appSettings.volumeHotkeyStep.sliderDelta
        ) else { return true }

        let current = max(0, min(1, reading.sliderFraction))
        // The limiter is fed either way, so switching the limit on mid-scroll starts from a known state.
        let limited = riseLimiter.limit(from: current, to: asked, step: appSettings.volumeHotkeyStep.sliderDelta, now: now)
        let next = appSettings.scrollOnMenuBarIconLimitsRise ? limited : asked
        // The scroll asked for more than the limit allows right now.
        guard next != current else { return true }

        write(next)
        if appSettings.volumeHUDEnabled && !popupVisibility.isVisible {
            hud.show(sliderFraction: next, mute: next <= 0.001, deviceName: reading.deviceName)
        }
        return true
    }
}
