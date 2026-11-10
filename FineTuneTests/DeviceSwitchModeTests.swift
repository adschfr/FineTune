// FineTuneTests/DeviceSwitchModeTests.swift
// Which way a tap takes to another output device.

import Testing
@testable import FineTune

@Suite("DeviceSwitchMode")
struct DeviceSwitchModeTests {
    @Test("A dead source device always means tear down and rebuild")
    func deadSource() {
        #expect(DeviceSwitchMode.mode(sourceDeviceDead: true, wasSuspended: false) == .destructive)
        #expect(DeviceSwitchMode.mode(sourceDeviceDead: true, wasSuspended: true) == .destructive)
    }

    @Test("A suspended tap moves without waiting for a fade")
    func silentApp() {
        #expect(DeviceSwitchMode.mode(sourceDeviceDead: false, wasSuspended: true) == .direct)
    }

    @Test("A running tap is crossfaded")
    func playingApp() {
        #expect(DeviceSwitchMode.mode(sourceDeviceDead: false, wasSuspended: false) == .crossfade)
    }
}
