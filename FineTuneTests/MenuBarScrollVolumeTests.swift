// FineTuneTests/MenuBarScrollVolumeTests.swift
// Scrolling over the menu bar icon: the step mapping and the controller's decisions,
// with the device and the HUD replaced by closures and a spy.

import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import FineTune

@Suite("MenuBarScrollVolume: finding the status bar windows")
struct MenuBarScrollVolumeWindowScanTests {
    @Test("With no window known, every event looks for them")
    func scansWhileNoneIsKnown() {
        #expect(MenuBarScrollVolumeController.needsWindowScan(known: 0, lastScan: 100, now: 100))
    }

    @Test("Known windows are trusted for a moment, so not every scroll event searches")
    func trustsTheListBriefly() {
        #expect(!MenuBarScrollVolumeController.needsWindowScan(known: 1, lastScan: 100, now: 100.5))
    }

    @Test("After the interval a known list is looked up again")
    func scansAgainAfterTheInterval() {
        let later = 100 + MenuBarScrollVolumeController.windowScanInterval
        #expect(MenuBarScrollVolumeController.needsWindowScan(known: 1, lastScan: 100, now: later))
    }
}

@Suite("MenuBarScrollVolume — step mapping")
struct MenuBarScrollVolumeMappingTests {
    private func next(
        from current: Double,
        deltaY: CGFloat,
        precise: Bool = true,
        gesture: Bool = true,
        inverted: Bool = false,
        momentum: Bool = false,
        wheelStep: Double = 1.0 / 16.0
    ) -> Double? {
        MenuBarScrollVolume.nextSliderFraction(
            current: current,
            deltaY: deltaY,
            hasPreciseDeltas: precise,
            hasGesturePhase: gesture,
            isDirectionInverted: inverted,
            isMomentumTail: momentum,
            wheelStep: wheelStep
        )
    }

    @Test("A trackpad swipe of 200 pt covers the full range")
    func trackpadRange() throws {
        let value = try #require(next(from: 0, deltaY: 200))
        #expect(abs(value - 1.0) < 1e-9)
        let half = try #require(next(from: 0.25, deltaY: 50))
        #expect(abs(half - 0.5) < 1e-9)
    }

    @Test("One mouse wheel detent moves by the volume key step, whatever its acceleration")
    func wheelDetent() throws {
        let up = try #require(next(from: 0.5, deltaY: 1, precise: false))
        #expect(abs(up - 0.5625) < 1e-9)
        let accelerated = try #require(next(from: 0.5, deltaY: -7, precise: false, wheelStep: 1.0 / 32.0))
        #expect(abs(accelerated - 0.46875) < 1e-9)
    }

    @Test("A software-smoothed wheel detent moves by about one volume key step, not by 39 %")
    func smoothedWheel() throws {
        // One detent as measured: 78 points in precise events without a gesture phase.
        var value = 0.5
        for delta in [1, 62, 15] as [CGFloat] {
            value = try #require(next(from: value, deltaY: delta, gesture: false))
        }
        #expect(abs(value - (0.5 + 78.0 / 80.0 / 16.0)) < 1e-9)
        // The same deltas from a trackpad keep the trackpad sensitivity.
        let trackpad = try #require(next(from: 0.5, deltaY: 62))
        #expect(abs(trackpad - 0.81) < 1e-9)
    }

    @Test("An inverted device direction flips the sign")
    func inverted() throws {
        let value = try #require(next(from: 0.5, deltaY: 20, inverted: true))
        #expect(abs(value - 0.4) < 1e-9)
    }

    @Test("Nothing changes for the momentum tail, no movement, or at the end of the range")
    func noChange() {
        #expect(next(from: 0.5, deltaY: 20, momentum: true) == nil)
        #expect(next(from: 0.5, deltaY: 0) == nil)
        #expect(next(from: 1.0, deltaY: 20) == nil)
        #expect(next(from: 0.0, deltaY: -20) == nil)
    }

    @Test("The result stays inside 0...1")
    func clamped() {
        #expect(next(from: 0.95, deltaY: 100) == 1.0)
        #expect(next(from: 0.05, deltaY: -100) == 0.0)
    }
}

@Suite("MenuBarScrollVolumeController — decisions")
@MainActor
struct MenuBarScrollVolumeControllerTests {
    private final class Recorder {
        var written: [Double] = []
    }

    private struct Fixture {
        let controller: MenuBarScrollVolumeController
        let settings: SettingsManager
        let popup: PopupVisibilityService
        let hud: SpyMediaKeyHUD
        let recorder: Recorder
    }

    private func makeFixture(reading: MenuBarScrollVolumeController.Reading? = .init(sliderFraction: 0.5, deviceName: "Test Output")) -> Fixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let settings = SettingsManager(directory: directory)
        settings.appSettings.scrollOnMenuBarIconEnabled = true
        let popup = PopupVisibilityService()
        let hud = SpyMediaKeyHUD()
        let recorder = Recorder()
        let controller = MenuBarScrollVolumeController(
            settings: settings,
            popupVisibility: popup,
            hud: hud,
            read: { reading },
            write: { recorder.written.append($0) }
        )
        return Fixture(controller: controller, settings: settings, popup: popup, hud: hud, recorder: recorder)
    }

    private func scroll(_ controller: MenuBarScrollVolumeController, deltaY: CGFloat, momentum: Bool = false) -> Bool {
        controller.handleScroll(
            deltaY: deltaY,
            hasPreciseDeltas: true,
            isDirectionInverted: false,
            isMomentumTail: momentum
        )
    }

    @Test("A scroll writes the new position and shows it in the HUD")
    func writesAndShows() throws {
        let f = makeFixture()
        #expect(scroll(f.controller, deltaY: 20))
        let written = try #require(f.recorder.written.first)
        #expect(abs(written - 0.6) < 1e-9)
        #expect(f.recorder.written.count == 1)
        #expect(f.hud.showCallCount == 1)
        #expect(f.hud.lastSliderFraction == written)
        #expect(f.hud.lastMute == false)
    }

    @Test("Scrolling down to zero shows the HUD as muted")
    func zeroShowsMuted() {
        let f = makeFixture(reading: .init(sliderFraction: 0.05, deviceName: "Test Output"))
        #expect(scroll(f.controller, deltaY: -100))
        #expect(f.recorder.written == [0.0])
        #expect(f.hud.lastMute == true)
    }

    @Test("With the option off the event passes through untouched")
    func disabled() {
        let f = makeFixture()
        var appSettings = f.settings.appSettings
        appSettings.scrollOnMenuBarIconEnabled = false
        f.settings.updateAppSettings(appSettings)
        #expect(!scroll(f.controller, deltaY: 20))
        #expect(f.recorder.written.isEmpty)
        #expect(f.hud.showCallCount == 0)
    }

    @Test("Without a default output the event passes through untouched")
    func noDevice() {
        let f = makeFixture(reading: nil)
        #expect(!scroll(f.controller, deltaY: 20))
        #expect(f.recorder.written.isEmpty)
    }

    @Test("The momentum tail is swallowed without writing")
    func momentumSwallowed() {
        let f = makeFixture()
        #expect(scroll(f.controller, deltaY: 20, momentum: true))
        #expect(f.recorder.written.isEmpty)
        #expect(f.hud.showCallCount == 0)
    }

    @Test("No HUD while the popup is open or the HUD is turned off")
    func hudSuppressed() {
        let open = makeFixture()
        open.popup.isVisible = true
        #expect(scroll(open.controller, deltaY: 20))
        #expect(open.recorder.written.count == 1)
        #expect(open.hud.showCallCount == 0)

        let off = makeFixture()
        var appSettings = off.settings.appSettings
        appSettings.volumeHUDEnabled = false
        off.settings.updateAppSettings(appSettings)
        #expect(scroll(off.controller, deltaY: 20))
        #expect(off.recorder.written.count == 1)
        #expect(off.hud.showCallCount == 0)
    }

    @Test("Only status bar windows count as the menu bar icon")
    func windowFilter() {
        #expect(!MenuBarScrollVolumeController.isStatusBarWindow(nil))
    }

    @Test("The pointer must be inside one of the icon's frames")
    func pointerHitTest() {
        let frames = [NSRect(x: 1200, y: 1056, width: 30, height: 24), NSRect(x: 3100, y: 1416, width: 30, height: 24)]
        #expect(MenuBarScrollVolumeController.contains(NSPoint(x: 1210, y: 1060), in: frames))
        #expect(MenuBarScrollVolumeController.contains(NSPoint(x: 3110, y: 1420), in: frames))
        #expect(!MenuBarScrollVolumeController.contains(NSPoint(x: 1250, y: 1060), in: frames))
        #expect(!MenuBarScrollVolumeController.contains(NSPoint(x: 1210, y: 900), in: frames))
        #expect(!MenuBarScrollVolumeController.contains(NSPoint(x: 5, y: 5), in: []))
        #expect(!MenuBarScrollVolumeController.contains(.zero, in: [.zero]))
    }

    @Test("The option is off by default, also for settings saved without the key")
    func settingDefault() throws {
        #expect(!AppSettings().scrollOnMenuBarIconEnabled)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(!decoded.scrollOnMenuBarIconEnabled)
    }
}

// MARK: - A scroll has to begin on the icon

/// Holds the value types under test, so calls that mutate them can sit inside `#expect`.
private final class GateBox {
    var gate = ScrollSequenceGate()

    func gesture(began: Bool = false, ended: Bool = false, overIcon: Bool, at now: TimeInterval = 0) -> Bool {
        gate.admits(hasGesturePhase: true, began: began, ended: ended, isMomentum: false, overIcon: overIcon, now: now)
    }

    func wheel(overIcon: Bool, at now: TimeInterval) -> Bool {
        gate.admits(hasGesturePhase: false, began: false, ended: false, isMomentum: false, overIcon: overIcon, now: now)
    }

    func momentum(overIcon: Bool, at now: TimeInterval) -> Bool {
        gate.admits(hasGesturePhase: false, began: false, ended: false, isMomentum: true, overIcon: overIcon, now: now)
    }
}

private final class LimiterBox {
    var limiter = VolumeRiseLimiter()

    func limit(from current: Double, to next: Double, step: Double, now: TimeInterval) -> Double {
        limiter.limit(from: current, to: next, step: step, now: now)
    }
}

struct ScrollSequenceGateTests {

    @Test("A trackpad gesture that begins on the icon is admitted")
    func gestureOnIcon() {
        let gate = GateBox()
        #expect(gate.gesture(began: true, overIcon: true))
        #expect(gate.gesture(overIcon: true))
        #expect(gate.gesture(ended: true, overIcon: true))
    }

    @Test("A gesture that begins elsewhere stays out, however long it lasts over the icon")
    func gestureFromElsewhere() {
        let gate = GateBox()
        #expect(!gate.gesture(began: true, overIcon: false, at: 0))
        #expect(!gate.gesture(overIcon: false, at: 0.1))
        // The pointer reaches the icon while the fingers are still scrolling.
        #expect(!gate.gesture(overIcon: true, at: 0.2))
        #expect(!gate.gesture(overIcon: true, at: 5))
        #expect(!gate.gesture(ended: true, overIcon: true, at: 5.1))
        // Fingers lifted and set down again on the icon: a new gesture.
        #expect(gate.gesture(began: true, overIcon: true, at: 5.2))
    }

    @Test("A gesture that began on the icon does not act once the pointer has left it")
    func gestureLeavesIcon() {
        let gate = GateBox()
        #expect(gate.gesture(began: true, overIcon: true))
        #expect(!gate.gesture(overIcon: false))
        #expect(gate.gesture(overIcon: true))
    }

    @Test("The kinetic tail is never admitted")
    func momentum() {
        let gate = GateBox()
        #expect(gate.gesture(began: true, overIcon: true))
        #expect(!gate.momentum(overIcon: true, at: 0.1))
    }

    @Test("A wheel that is still turning when the pointer reaches the icon stays out until it pauses")
    func wheelFromElsewhere() {
        let gate = GateBox()
        #expect(!gate.wheel(overIcon: false, at: 10.0))
        #expect(!gate.wheel(overIcon: false, at: 10.2))
        #expect(!gate.wheel(overIcon: true, at: 10.4))
        #expect(!gate.wheel(overIcon: true, at: 10.8))
        // Half a second without a scroll event, then a new turn of the wheel on the icon.
        #expect(gate.wheel(overIcon: true, at: 10.8 + ScrollSequenceGate.wheelGap + 0.01))
        #expect(gate.wheel(overIcon: true, at: 11.4))
    }

    @Test("A wheel turned on the icon after a pause is admitted from the first detent")
    func wheelOnIcon() {
        let gate = GateBox()
        #expect(gate.wheel(overIcon: true, at: 100))
    }
}

// MARK: - Scrolling raises the volume no faster than the volume keys

struct VolumeRiseLimiterTests {
    private let step = 1.0 / 16.0

    @Test("A violent swipe from silence gets the burst, not the full range")
    func swipeIsLimited() {
        let limiter = LimiterBox()
        let result = limiter.limit(from: 0, to: 1, step: step, now: 0)
        #expect(abs(result - VolumeRiseLimiter.burst) < 1e-9)
    }

    @Test("Scrolling on as fast as possible reaches full volume no sooner than the limit says")
    func fullRangeTakesTime() {
        let limiter = LimiterBox()
        var volume = 0.0
        var time = 0.0
        // An event every 10 ms, each asking for full volume.
        while volume < 0.999 {
            volume = limiter.limit(from: volume, to: 1, step: step, now: time)
            time += 0.01
        }
        let expected = (1 - VolumeRiseLimiter.burst) * VolumeRiseLimiter.fullRangeSeconds
        #expect(time > expected - 0.05)
        #expect(time < expected + 0.1)
    }

    @Test("A small deliberate rise passes unchanged")
    func nudgePasses() {
        let limiter = LimiterBox()
        #expect(limiter.limit(from: 0.30, to: 0.36, step: step, now: 0) == 0.36)
    }

    @Test("Lowering is never limited and does not use up the allowance")
    func loweringIsFree() {
        let limiter = LimiterBox()
        #expect(limiter.limit(from: 1, to: 0, step: step, now: 0) == 0)
        #expect(abs(limiter.limit(from: 0, to: 1, step: step, now: 0) - VolumeRiseLimiter.burst) < 1e-9)
    }

    @Test("The volume stops when the scroll stops, and the allowance returns after a pause")
    func allowanceRefills() {
        let limiter = LimiterBox()
        _ = limiter.limit(from: 0, to: 1, step: step, now: 0)
        // Right away there is nothing left to give.
        #expect(abs(limiter.limit(from: 0.1, to: 1, step: step, now: 0.001) - 0.1) < 0.001)
        // A second later the full burst is back, and no more than that.
        let later = limiter.limit(from: 0.1, to: 1, step: step, now: 1.0)
        #expect(abs(later - (0.1 + VolumeRiseLimiter.burst)) < 1e-9)
    }

    @Test("One wheel detent always fits, also with the coarsest step")
    func coarseDetentFits() {
        let limiter = LimiterBox()
        let coarse = 1.0 / 8.0
        #expect(limiter.limit(from: 0.5, to: 0.5 + coarse, step: coarse, now: 0) == 0.5 + coarse)
    }
}

@MainActor
struct MenuBarScrollRiseLimitTests {
    @Test("A fast swipe up over the icon raises the volume by the burst only")
    func controllerLimitsRise() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let settings = SettingsManager(directory: directory)
        settings.appSettings.scrollOnMenuBarIconEnabled = true
        var written: [Double] = []
        let controller = MenuBarScrollVolumeController(
            settings: settings,
            popupVisibility: PopupVisibilityService(),
            hud: SpyMediaKeyHUD(),
            read: { .init(sliderFraction: written.last ?? 0.2, deviceName: "Test Output") },
            write: { written.append($0) }
        )
        // Three events within 20 ms, 300 pt upward in total: one and a half times the range.
        for (index, now) in [0.0, 0.01, 0.02].enumerated() {
            let used = controller.handleScroll(deltaY: 100, hasPreciseDeltas: true, isDirectionInverted: false, isMomentumTail: false, now: now)
            #expect(used, "event \(index) is swallowed even when it changes nothing")
        }
        let final = try #require(written.last)
        #expect(final > 0.2)
        #expect(final < 0.2 + VolumeRiseLimiter.burst + 0.02)
    }
}

// MARK: - Options under "Scroll to Change Volume"

@MainActor
struct MenuBarScrollOptionsTests {
    private final class Recorder {
        var written: [Double] = []
    }

    private func makeController(start: Double, configure: (SettingsManager) -> Void) -> (MenuBarScrollVolumeController, Recorder) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let settings = SettingsManager(directory: directory)
        settings.appSettings.scrollOnMenuBarIconEnabled = true
        configure(settings)
        let recorder = Recorder()
        let controller = MenuBarScrollVolumeController(
            settings: settings,
            popupVisibility: PopupVisibilityService(),
            hud: SpyMediaKeyHUD(),
            read: { .init(sliderFraction: recorder.written.last ?? start, deviceName: "Test Output") },
            write: { recorder.written.append($0) }
        )
        return (controller, recorder)
    }

    @Test("The limit is on and the direction is not reversed by default, also without the keys")
    func defaults() throws {
        #expect(AppSettings().scrollOnMenuBarIconLimitsRise)
        #expect(!AppSettings().scrollOnMenuBarIconReversed)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(decoded.scrollOnMenuBarIconLimitsRise)
        #expect(!decoded.scrollOnMenuBarIconReversed)
    }

    @Test("With the limit off a fast swipe goes all the way")
    func limitOff() throws {
        let (controller, recorder) = makeController(start: 0.2) { $0.appSettings.scrollOnMenuBarIconLimitsRise = false }
        controller.handleScroll(deltaY: 300, hasPreciseDeltas: true, isDirectionInverted: false, isMomentumTail: false, now: 0)
        #expect(recorder.written.last == 1.0)
    }

    @Test("Reversed, the same scroll lowers the volume instead of raising it")
    func reversed() throws {
        let (normal, normalRecorder) = makeController(start: 0.5) { _ in }
        normal.handleScroll(deltaY: 10, hasPreciseDeltas: true, isDirectionInverted: false, isMomentumTail: false, now: 0)
        let (reversed, reversedRecorder) = makeController(start: 0.5) { $0.appSettings.scrollOnMenuBarIconReversed = true }
        reversed.handleScroll(deltaY: 10, hasPreciseDeltas: true, isDirectionInverted: false, isMomentumTail: false, now: 0)

        let up = try #require(normalRecorder.written.last)
        let down = try #require(reversedRecorder.written.last)
        #expect(up > 0.5)
        #expect(down < 0.5)
        #expect(abs((up - 0.5) - (0.5 - down)) < 1e-9)
    }

    @Test("Reversing a device that already reports an inverted direction gives the plain direction again")
    func reversedOnInvertedDevice() throws {
        let (controller, recorder) = makeController(start: 0.5) { $0.appSettings.scrollOnMenuBarIconReversed = true }
        controller.handleScroll(deltaY: 10, hasPreciseDeltas: true, isDirectionInverted: true, isMomentumTail: false, now: 0)
        #expect(try #require(recorder.written.last) > 0.5)
    }
}
