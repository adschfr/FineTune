// FineTuneTests/DeviceSwitchModeTests.swift
// Which way a tap takes to another output device.

import Testing
@testable import FineTune

@Suite("DeviceSwitchMode")
struct DeviceSwitchModeTests {
    @Test("A dead source device always means tear down and rebuild")
    func deadSource() {
        #expect(DeviceSwitchMode.mode(sourceDeviceDead: true, wasSuspended: false, isAudible: true) == .destructive)
        #expect(DeviceSwitchMode.mode(sourceDeviceDead: true, wasSuspended: true, isAudible: false) == .destructive)
    }

    @Test("A suspended tap moves without waiting for a fade")
    func suspendedApp() {
        #expect(DeviceSwitchMode.mode(sourceDeviceDead: false, wasSuspended: true, isAudible: false) == .direct)
        #expect(DeviceSwitchMode.mode(sourceDeviceDead: false, wasSuspended: true, isAudible: true) == .direct)
    }

    @Test("A running tap without sound moves without waiting for a fade, too")
    func silentRunningApp() {
        #expect(DeviceSwitchMode.mode(sourceDeviceDead: false, wasSuspended: false, isAudible: false) == .direct)
    }

    @Test("A tap that carries sound is crossfaded")
    func playingApp() {
        #expect(DeviceSwitchMode.mode(sourceDeviceDead: false, wasSuspended: false, isAudible: true) == .crossfade)
    }
}
