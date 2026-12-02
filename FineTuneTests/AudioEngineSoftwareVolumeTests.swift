// FineTuneTests/AudioEngineSoftwareVolumeTests.swift
//
// On an output without hardware volume (e.g. a TV over HDMI without DDC) the device
// volume is applied inside each process tap: tap.volume = app volume × boost × the
// device's software gain. These tests pin that composition and the paths that keep it
// current, so a tap never plays a software-volume device at the wrong level.

import Testing
import Foundation
import AppKit
import AudioToolbox
@testable import FineTune

// MARK: - Fixture

@MainActor
private struct Fixture {
    let engine: AudioEngine
    let deviceMonitor: MockAudioDeviceMonitor
    let deviceVolume: MockDeviceVolumeProviding
    let taps: FakeTapFactory
    let playback: PlaybackDevices
    let tv: AudioDevice
    let speakers: AudioDevice
}

@MainActor
private func makeFixture(tvVolume: Float = 0.25, tvMuted: Bool = false, tvTier: VolumeControlTier = .software) -> Fixture {
    let settings = SettingsManager(directory: FileManager.default.temporaryDirectory
        .appendingPathComponent("FineTuneTests-\(UUID().uuidString)"))

    let deviceMonitor = MockAudioDeviceMonitor()
    let tv = AudioDevice(id: AudioDeviceID(42), uid: "uid-tv", name: "LG TV", icon: nil, supportsAutoEQ: false)
    let speakers = AudioDevice(id: AudioDeviceID(43), uid: "uid-speakers", name: "Speakers", icon: nil, supportsAutoEQ: false)
    deviceMonitor.addOutputDevice(tv)
    deviceMonitor.addOutputDevice(speakers)

    let deviceVolume = MockDeviceVolumeProviding(deviceMonitor: deviceMonitor)
    deviceVolume.autoDetectedTiersByID = [tv.id: tvTier, speakers.id: .hardware]
    deviceVolume.volumes = [tv.id: tvVolume, speakers.id: 0.6]
    deviceVolume.muteStates = [tv.id: tvMuted, speakers.id: false]
    deviceVolume.defaultDeviceID = tv.id
    deviceVolume.defaultDeviceUID = tv.uid

    let permission = AudioRecordingPermission()
    permission.status = .authorized

    let taps = FakeTapFactory()
    let playback = PlaybackDevices()
    let engine = AudioEngine(
        permission: permission,
        settingsManager: settings,
        autoEQProfileManager: AutoEQProfileManager.isolated(),
        deviceProvider: deviceMonitor,
        processMonitor: StubProcessMonitor(),
        deviceVolumeMonitor: deviceVolume,
        tapFactory: { app, uids, source in try taps.make(app: app, deviceUIDs: uids, source: source) },
        // Fake device IDs must not reach the HAL's alive check (it would install listeners)
        isAlive: { _ in true },
        processOutputDeviceUIDs: { playback.byPID[$0.id] ?? [] },
        startMonitorsAutomatically: false
    )
    return Fixture(engine: engine, deviceMonitor: deviceMonitor, deviceVolume: deviceVolume,
                   taps: taps, playback: playback, tv: tv, speakers: speakers)
}

/// Which output devices each app's processes currently play to.
@MainActor
private final class PlaybackDevices {
    var byPID: [pid_t: Set<String>] = [:]
}

@MainActor
private func makeApp(pid: pid_t = 4242, bundleID: String = "com.test.softwarevolume", isRunningInput: Bool = false) -> AudioApp {
    AudioApp(id: pid, processObjectIDs: [], name: "Player", icon: NSImage(), bundleID: bundleID, isRunningInput: isRunningInput)
}

private func approx(_ a: Float?, _ b: Float) -> Bool {
    guard let a else { return false }
    return abs(a - b) < 1e-5
}

// MARK: - Suite

@Suite("AudioEngine software-volume output (TV over HDMI)")
@MainActor
struct AudioEngineSoftwareVolumeTests {

    @Test("A new tap on the TV starts with app volume × TV volume, set before activation")
    func newTapSeededWithSoftwareGain() throws {
        let fix = makeFixture(tvVolume: 0.25)
        let app = makeApp()
        fix.engine.setVolume(for: app, to: 0.8)

        fix.engine.setDevice(for: app, deviceUID: fix.tv.uid)

        let tap = try #require(fix.taps.last)
        #expect(approx(tap.volumeAtActivate, 0.2))
        #expect(approx(tap.volume, 0.2))
    }

    @Test("A tap created while the TV is muted starts silent")
    func newTapOnMutedTVStartsSilent() throws {
        let fix = makeFixture(tvVolume: 0.25, tvMuted: true)
        let app = makeApp()

        fix.engine.setDevice(for: app, deviceUID: fix.tv.uid)

        let tap = try #require(fix.taps.last)
        #expect(approx(tap.volumeAtActivate, 0))
    }

    @Test("A hardware-volume output keeps the app gain only")
    func hardwareOutputKeepsAppGain() throws {
        let fix = makeFixture()
        let app = makeApp()
        fix.engine.setVolume(for: app, to: 0.8)

        fix.engine.setDevice(for: app, deviceUID: fix.speakers.uid)

        let tap = try #require(fix.taps.last)
        #expect(approx(tap.volumeAtActivate, 0.8))
    }

    @Test("App volume and boost changes keep the TV gain in the product")
    func appVolumeAndBoostKeepSoftwareGain() throws {
        let fix = makeFixture(tvVolume: 0.25)
        let app = makeApp()
        fix.engine.setDevice(for: app, deviceUID: fix.tv.uid)
        let tap = try #require(fix.taps.last)

        fix.engine.setVolume(for: app, to: 0.8)
        #expect(approx(tap.volume, 0.2))

        fix.engine.setBoost(for: app, to: .x2)
        #expect(approx(tap.volume, 0.4))
    }

    @Test("A TV volume change reaches the live tap")
    func tvVolumeChangeReachesTap() throws {
        let fix = makeFixture(tvVolume: 0.25)
        let app = makeApp()
        fix.engine.setVolume(for: app, to: 0.8)
        fix.engine.setDevice(for: app, deviceUID: fix.tv.uid)
        let tap = try #require(fix.taps.last)

        fix.deviceVolume.setVolume(for: fix.tv.id, to: 0.5)

        #expect(approx(tap.volume, 0.4))
        #expect(approx(tap.currentDeviceVolume, 0.5))
    }

    @Test("Muting the TV silences the tap, unmuting restores the level")
    func tvMuteDrivesTapGain() throws {
        let fix = makeFixture(tvVolume: 0.25)
        let app = makeApp()
        fix.engine.setVolume(for: app, to: 0.8)
        fix.engine.setDevice(for: app, deviceUID: fix.tv.uid)
        let tap = try #require(fix.taps.last)

        fix.deviceVolume.setMute(for: fix.tv.id, to: true)
        #expect(approx(tap.volume, 0))
        #expect(tap.isDeviceMuted)

        fix.deviceVolume.setMute(for: fix.tv.id, to: false)
        #expect(approx(tap.volume, 0.2))
        #expect(!tap.isDeviceMuted)
    }

    @Test("A suspended tap still follows TV volume changes, so it resumes at the current level")
    func suspendedTapFollowsTVVolume() throws {
        let fix = makeFixture(tvVolume: 0.25)
        let app = makeApp()
        fix.engine.setVolume(for: app, to: 0.8)
        fix.engine.setDevice(for: app, deviceUID: fix.tv.uid)
        let tap = try #require(fix.taps.last)
        tap.suspend()

        fix.deviceVolume.setVolume(for: fix.tv.id, to: 0.1)

        #expect(approx(tap.volume, 0.08))
    }

    @Test("Hardware volume changes do not alter the tap gain")
    func hardwareVolumeChangeLeavesTapGain() throws {
        let fix = makeFixture()
        let app = makeApp()
        fix.engine.setVolume(for: app, to: 0.8)
        fix.engine.setDevice(for: app, deviceUID: fix.speakers.uid)
        let tap = try #require(fix.taps.last)

        fix.deviceVolume.setVolume(for: fix.speakers.id, to: 0.3)

        #expect(approx(tap.volume, 0.8))
        #expect(approx(tap.currentDeviceVolume, 0.3))
    }

    @Test("A TV volume change leaves taps on other outputs alone")
    func tvVolumeChangeIsScopedToTV() throws {
        let fix = makeFixture(tvVolume: 0.25)
        let onTV = makeApp(pid: 5001, bundleID: "com.test.ontv")
        let onSpeakers = makeApp(pid: 5002, bundleID: "com.test.onspeakers")
        fix.engine.setDevice(for: onTV, deviceUID: fix.tv.uid)
        fix.engine.setDevice(for: onSpeakers, deviceUID: fix.speakers.uid)
        let speakersTap = try #require(fix.taps.created.first { $0.app.id == onSpeakers.id })
        let before = speakersTap.volume

        fix.deviceVolume.setVolume(for: fix.tv.id, to: 0.9)

        #expect(approx(speakersTap.volume, before))
        #expect(approx(speakersTap.currentDeviceVolume, 0.6))
        #expect(!speakersTap.isDeviceMuted)
    }

    @Test("A suspended tap follows TV mute and unmute")
    func suspendedTapFollowsTVMute() throws {
        let fix = makeFixture(tvVolume: 0.25)
        let app = makeApp()
        fix.engine.setVolume(for: app, to: 0.8)
        fix.engine.setDevice(for: app, deviceUID: fix.tv.uid)
        let tap = try #require(fix.taps.last)
        tap.suspend()

        fix.deviceVolume.setMute(for: fix.tv.id, to: true)
        #expect(approx(tap.volume, 0))

        fix.deviceVolume.setMute(for: fix.tv.id, to: false)
        #expect(approx(tap.volume, 0.2))
    }

    @Test("When the TV comes back with a new device ID, its taps get the TV volume again (#375)")
    func tvReappearingRestoresGain() throws {
        let fix = makeFixture(tvVolume: 0.25)
        let app = makeApp()
        fix.engine.setVolume(for: app, to: 0.8)
        fix.engine.setDevice(for: app, deviceUID: fix.tv.uid)
        let tap = try #require(fix.taps.last)
        tap.volume = 0.8  // stale gain, as if the TV's state had been lost

        // Power-on: same UID, new AudioDeviceID, state seeded from the saved level
        let tvAgain = AudioDevice(id: AudioDeviceID(900_044), uid: fix.tv.uid, name: "LG TV", icon: nil, supportsAutoEQ: false)
        fix.deviceMonitor.addOutputDevice(tvAgain)
        fix.deviceVolume.autoDetectedTiersByID[tvAgain.id] = .software
        fix.deviceVolume.volumes[tvAgain.id] = 0.25
        fix.deviceMonitor.onDeviceConnected?(fix.tv.uid, "LG TV")

        #expect(approx(tap.volume, 0.2))
    }

    @Test("When the default output changes to the TV, a following app ends at app volume × TV volume")
    func defaultChangeToTVAppliesSoftwareGain() async throws {
        let fix = makeFixture(tvVolume: 0.25)
        fix.deviceVolume.defaultDeviceID = fix.speakers.id
        fix.deviceVolume.defaultDeviceUID = fix.speakers.uid
        let app = makeApp()
        fix.engine.setVolume(for: app, to: 0.8)
        fix.engine.setDevice(for: app, deviceUID: nil)
        let tap = try #require(fix.taps.last)
        #expect(tap.currentDeviceUIDs == [fix.speakers.uid])
        #expect(approx(tap.volume, 0.8))

        fix.deviceVolume.defaultDeviceID = fix.tv.id
        fix.deviceVolume.defaultDeviceUID = fix.tv.uid
        fix.deviceVolume.onDefaultDeviceChanged?(fix.tv.uid)

        #expect(await waitUntil { tap.currentDeviceUIDs == [fix.tv.uid] && approx(tap.volume, 0.2) })
    }

    @Test("Moving a playing app from the speakers to the TV ends at app volume × TV volume")
    func explicitSwitchToTVAppliesSoftwareGain() async throws {
        let fix = makeFixture(tvVolume: 0.25)
        let app = makeApp()
        fix.engine.setVolume(for: app, to: 0.8)
        fix.engine.setDevice(for: app, deviceUID: fix.speakers.uid)
        let tap = try #require(fix.taps.last)

        fix.engine.setDevice(for: app, deviceUID: fix.tv.uid)

        #expect(await waitUntil { tap.currentDeviceUIDs == [fix.tv.uid] && approx(tap.volume, 0.2) })
        #expect(fix.taps.created.count == 1)
    }

    @Test("Moving to the TV hands the tap the TV gain before the switch, not only after it")
    func switchToTVPassesDestinationGain() async throws {
        let fix = makeFixture(tvVolume: 0.25)
        let app = makeApp()
        fix.engine.setVolume(for: app, to: 0.8)
        fix.engine.setDevice(for: app, deviceUID: fix.speakers.uid)
        let tap = try #require(fix.taps.last)
        #expect(approx(tap.volume, 0.8))
        // A switch that takes a while, like a crossfade: the gain must be there from its start
        tap.switchDuration = .milliseconds(50)

        fix.engine.setDevice(for: app, deviceUID: fix.tv.uid)

        #expect(await waitUntil { tap.switchDestinationVolumes.count == 1 })
        #expect(approx(tap.switchDestinationVolumes.first ?? nil, 0.2))
        #expect(await waitUntil { tap.currentDeviceUIDs == [fix.tv.uid] && approx(tap.volume, 0.2) })
    }

    @Test("Moving from the TV to a hardware-volume output hands over the app gain alone")
    func switchToSpeakersPassesAppGain() async throws {
        let fix = makeFixture(tvVolume: 0.25)
        let app = makeApp()
        fix.engine.setVolume(for: app, to: 0.8)
        fix.engine.setDevice(for: app, deviceUID: fix.tv.uid)
        let tap = try #require(fix.taps.last)
        #expect(approx(tap.volume, 0.2))

        fix.engine.setDevice(for: app, deviceUID: fix.speakers.uid)

        #expect(await waitUntil { tap.switchDestinationVolumes.count == 1 })
        #expect(approx(tap.switchDestinationVolumes.first ?? nil, 0.8))
    }

    @Test("A muted TV is handed over as zero gain")
    func switchToMutedTVPassesZero() async throws {
        let fix = makeFixture(tvVolume: 0.25, tvMuted: true)
        let app = makeApp()
        fix.engine.setDevice(for: app, deviceUID: fix.speakers.uid)
        let tap = try #require(fix.taps.last)

        fix.engine.setDevice(for: app, deviceUID: fix.tv.uid)

        #expect(await waitUntil { tap.switchDestinationVolumes.count == 1 })
        #expect(approx(tap.switchDestinationVolumes.first ?? nil, 0))
    }

    @Test("When the default output changes to the TV, a following app is handed the TV gain")
    func defaultChangeToTVPassesDestinationGain() async throws {
        let fix = makeFixture(tvVolume: 0.25)
        fix.deviceVolume.defaultDeviceID = fix.speakers.id
        fix.deviceVolume.defaultDeviceUID = fix.speakers.uid
        let app = makeApp()
        fix.engine.setVolume(for: app, to: 0.8)
        fix.engine.setDevice(for: app, deviceUID: nil)
        let tap = try #require(fix.taps.last)
        #expect(tap.currentDeviceUIDs == [fix.speakers.uid])

        fix.deviceVolume.defaultDeviceID = fix.tv.id
        fix.deviceVolume.defaultDeviceUID = fix.tv.uid
        fix.deviceVolume.onDefaultDeviceChanged?(fix.tv.uid)

        #expect(await waitUntil { tap.switchDestinationVolumes.count == 1 })
        #expect(approx(tap.switchDestinationVolumes.first ?? nil, 0.2))
    }

    // Call apps and outputs without their own volume control
    //
    // An untapped app plays to the system default or to the device chosen in its own speaker
    // menu, not to where FineTune would route it. So a call app is only left untapped while
    // no software-volume output is connected at all.

    @Test("A call app routed to the speakers stays tapped while the TV is connected")
    func callStaysTappedWhileTVIsConnected() throws {
        let fix = makeFixture(tvVolume: 0.25)
        let idle = makeApp()
        let processMonitor = try #require(fix.engine.processMonitor as? StubProcessMonitor)
        processMonitor.activeApps = [idle]
        fix.engine.setDevice(for: idle, deviceUID: fix.speakers.uid)
        let tap = try #require(fix.taps.last)

        let onCall = makeApp(isRunningInput: true)
        processMonitor.activeApps = [onCall]
        processMonitor.onAppsChanged?([onCall])

        #expect(!tap.isInvalidated)
    }

    @Test("With hardware-volume outputs only, a call app is left untapped")
    func callIsUntappedWithoutSoftwareOutput() throws {
        let fix = makeFixture(tvTier: .hardware)
        let processMonitor = try #require(fix.engine.processMonitor as? StubProcessMonitor)
        let idle = makeApp()
        processMonitor.activeApps = [idle]
        fix.engine.setDevice(for: idle, deviceUID: fix.speakers.uid)
        let tap = try #require(fix.taps.last)

        let onCall = makeApp(isRunningInput: true)
        processMonitor.activeApps = [onCall]
        processMonitor.onAppsChanged?([onCall])

        #expect(tap.isInvalidated)
    }

    @Test("A TV that connects during a call brings the call app under FineTune's volume, and unplugging it lets go again")
    func tvComingAndGoingDuringCall() throws {
        let fix = makeFixture(tvVolume: 0.25)
        let processMonitor = try #require(fix.engine.processMonitor as? StubProcessMonitor)
        // The call begins with the speakers only.
        fix.deviceMonitor.removeOutputDevice(uid: fix.tv.uid)
        fix.deviceVolume.defaultDeviceID = fix.speakers.id
        fix.deviceVolume.defaultDeviceUID = fix.speakers.uid
        let onCall = makeApp(isRunningInput: true)
        processMonitor.activeApps = [onCall]
        processMonitor.onAppsChanged?([onCall])
        // Asking for a tap changes nothing: the call is left alone.
        fix.engine.setDevice(for: onCall, deviceUID: nil)
        #expect(fix.taps.created.isEmpty)

        fix.deviceMonitor.addOutputDevice(fix.tv)
        fix.deviceMonitor.onDeviceConnected?(fix.tv.uid, fix.tv.name)
        fix.engine.setDevice(for: onCall, deviceUID: nil)
        let tap = try #require(fix.taps.last)
        #expect(!tap.isInvalidated)

        fix.deviceMonitor.removeOutputDevice(uid: fix.tv.uid)
        fix.deviceMonitor.onDeviceDisconnected?(fix.tv.uid, fix.tv.name)
        #expect(tap.isInvalidated)
    }

    // Stream tap vs. process-wide tap for apps that follow the default output

    @Test("With hardware-volume outputs only, a following app that plays to the default gets a stream tap on it")
    func followingAppOnDefaultGetsStreamTap() throws {
        let fix = makeFixture(tvTier: .hardware)
        let app = makeApp()
        fix.playback.byPID[app.id] = [fix.tv.uid]

        fix.engine.setDevice(for: app, deviceUID: nil)

        let tap = try #require(fix.taps.last)
        #expect(tap.tapSourceDeviceUID == fix.tv.uid)
    }

    @Test("While a software-volume output is connected, a following app is captured process-wide")
    func softwareVolumeOutputMeansMixdownTap() throws {
        // A stream tap mutes the app on one device only. When the default changes, the app
        // reaches the TV before its tap does and plays there unmuted at full scale.
        let fix = makeFixture()
        let app = makeApp()
        fix.deviceVolume.defaultDeviceID = fix.speakers.id
        fix.deviceVolume.defaultDeviceUID = fix.speakers.uid
        fix.playback.byPID[app.id] = [fix.speakers.uid]

        fix.engine.setDevice(for: app, deviceUID: nil)

        let tap = try #require(fix.taps.last)
        #expect(tap.currentDeviceUIDs == [fix.speakers.uid])
        #expect(tap.tapSourceDeviceUID == nil)
    }

    @Test("A software-volume output known from earlier use means process-wide taps even while it is away")
    func storedSoftwareVolumeOutputMeansMixdownTap() throws {
        let fix = makeFixture(tvTier: .hardware)
        fix.engine.settingsManager.setSoftwareDeviceVolume(for: "uid-some-tv", to: 0.3)
        let app = makeApp()
        fix.playback.byPID[app.id] = [fix.tv.uid]

        fix.engine.setDevice(for: app, deviceUID: nil)

        let tap = try #require(fix.taps.last)
        #expect(tap.tapSourceDeviceUID == nil)
    }

    @Test("An app that stays on the TV when the default changes is captured process-wide")
    func appStayingOnOldOutputGetsMixdownTap() async throws {
        // CrossOver/Wine games keep playing to the device they started with. A stream tap on
        // the new default would miss that audio, which then plays unprocessed on the TV.
        let fix = makeFixture(tvVolume: 0.25)
        let game = makeApp()
        fix.playback.byPID[game.id] = [fix.tv.uid]
        fix.engine.setDevice(for: game, deviceUID: nil)
        let tap = try #require(fix.taps.last)

        // AirPods (here: the speakers) become the default; the game still plays to the TV
        fix.deviceVolume.defaultDeviceID = fix.speakers.id
        fix.deviceVolume.defaultDeviceUID = fix.speakers.uid
        fix.deviceVolume.onDefaultDeviceChanged?(fix.speakers.uid)

        #expect(await waitUntil { tap.currentDeviceUIDs == [fix.speakers.uid] })
        #expect(tap.tapSourceDeviceUID == nil)
    }

    @Test("With hardware-volume outputs only, an app that already plays to the new default gets a stream tap on it")
    func appFollowingDefaultGetsStreamTapOnNewDefault() async throws {
        let fix = makeFixture(tvTier: .hardware)
        let app = makeApp()
        fix.playback.byPID[app.id] = [fix.tv.uid]
        fix.engine.setDevice(for: app, deviceUID: nil)
        let tap = try #require(fix.taps.last)

        fix.playback.byPID[app.id] = [fix.speakers.uid]
        fix.deviceVolume.defaultDeviceID = fix.speakers.id
        fix.deviceVolume.defaultDeviceUID = fix.speakers.uid
        fix.deviceVolume.onDefaultDeviceChanged?(fix.speakers.uid)

        #expect(await waitUntil { tap.currentDeviceUIDs == [fix.speakers.uid] })
        #expect(tap.tapSourceDeviceUID == fix.speakers.uid)
    }
}
