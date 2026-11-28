// FineTuneTests/DeviceSwitchModeTests.swift
// Which way a tap takes to another output device.

import Testing
@testable import FineTune

@Suite("DeviceSwitchMode")
struct DeviceSwitchModeTests {
    @Test("A dead source device means tear down and rebuild for a running tap")
    func deadSource() {
        #expect(DeviceSwitchMode.mode(sourceDeviceDead: true, wasSuspended: false, isAudible: true) == .destructive)
        #expect(DeviceSwitchMode.mode(sourceDeviceDead: true, wasSuspended: false, isAudible: false) == .destructive)
    }

    @Test("A suspended tap is rebuilt stopped, whatever else holds")
    func suspendedApp() {
        // Every other mode runs IO on the device the tap leaves or the one it moves to.
        for sourceDeviceDead in [false, true] {
            for isAudible in [false, true] {
                #expect(DeviceSwitchMode.mode(sourceDeviceDead: sourceDeviceDead, wasSuspended: true, isAudible: isAudible) == .stopped)
            }
        }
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
