// FineTuneTests/MenuBarScrollVolumeTests.swift
// Scrolling over the menu bar icon: the step mapping and the controller's decisions,
// with the device and the HUD replaced by closures and a spy.

import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import FineTune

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

    @Test("The option is on by default and survives a round trip without the key")
    func settingDefault() throws {
        #expect(AppSettings().scrollOnMenuBarIconEnabled)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(decoded.scrollOnMenuBarIconEnabled)
    }
}
