// FineTuneTests/AudioEngineTapLifecycleTests.swift
//
// The fork keeps taps of silent apps instead of tearing them down: after 10 s of
// silence the IO proc is suspended, playback resumes it, a changed process set (a new
// browser helper) is pushed into the live tap, and a tap that cannot resume or take the
// new processes is recreated once. These tests drive syncTapsWithProcessState through
// the process monitor's change callback with a test clock and a fake running state.

import Testing
import Foundation
import AppKit
import AudioToolbox
@testable import FineTune

// MARK: - Fixture

@MainActor
private final class TestClock {
    var now = Date(timeIntervalSinceReferenceDate: 0)
    func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
}

@MainActor
private final class RunningProcesses {
    var ids: Set<AudioObjectID> = []
}

/// Which fake outputs count as Bluetooth.
@MainActor
private final class BluetoothOutputs {
    var ids: Set<AudioDeviceID> = []
}

/// Stands in for `OutputClockProbe`: answers from `results` in order, then repeats the last.
@MainActor
private final class ProbeStub {
    var results: [OutputClockResult] = [.unavailable]
    private(set) var probedDevices: [AudioDeviceID] = []
    var onProbe: (() -> Void)?

    func probe(_ deviceID: AudioDeviceID) -> OutputClockResult {
        probedDevices.append(deviceID)
        onProbe?()
        return results.count > 1 ? results.removeFirst() : (results.first ?? .unavailable)
    }
}

@MainActor
private struct Fixture {
    let engine: AudioEngine
    let settings: SettingsManager
    let deviceMonitor: MockAudioDeviceMonitor
    let deviceVolume: MockDeviceVolumeProviding
    let processMonitor: StubProcessMonitor
    let taps: FakeTapFactory
    let clock: TestClock
    let running: RunningProcesses
    let probe: ProbeStub
    let bluetooth: BluetoothOutputs
    let tvUID: String
    let speakersUID: String

    /// Publishes the app list the way AudioProcessMonitor does after a change.
    func publish(_ apps: [AudioApp]) {
        processMonitor.activeApps = apps
        processMonitor.onAppsChanged?(apps)
    }
}

@MainActor
private func makeFixture(
    staleCleanupDebounce: Duration = .milliseconds(350),
    staleTapGracePeriod: Duration = .seconds(30),
    healthCheckInterval: Duration = .seconds(2),
    stallRecheckInterval: Duration = .seconds(30)
) -> Fixture {
    let settings = SettingsManager(directory: FileManager.default.temporaryDirectory
        .appendingPathComponent("FineTuneTests-\(UUID().uuidString)"))

    let deviceMonitor = MockAudioDeviceMonitor()
    let tv = AudioDevice(id: AudioDeviceID(42), uid: "uid-tv", name: "LG TV", icon: nil, supportsAutoEQ: false)
    let speakers = AudioDevice(id: AudioDeviceID(43), uid: "uid-speakers", name: "Speakers", icon: nil, supportsAutoEQ: false)
    deviceMonitor.addOutputDevice(tv)
    deviceMonitor.addOutputDevice(speakers)

    let deviceVolume = MockDeviceVolumeProviding(deviceMonitor: deviceMonitor)
    deviceVolume.autoDetectedTiersByID = [tv.id: .software, speakers.id: .hardware]
    deviceVolume.volumes = [tv.id: 0.25, speakers.id: 0.6]
    deviceVolume.defaultDeviceID = tv.id
    deviceVolume.defaultDeviceUID = tv.uid

    let permission = AudioRecordingPermission()
    permission.status = .authorized

    let processMonitor = StubProcessMonitor()
    let taps = FakeTapFactory()
    let clock = TestClock()
    let running = RunningProcesses()
    let probe = ProbeStub()
    let bluetooth = BluetoothOutputs()

    let engine = AudioEngine(
        permission: permission,
        settingsManager: settings,
        autoEQProfileManager: AutoEQProfileManager.isolated(),
        deviceProvider: deviceMonitor,
        processMonitor: processMonitor,
        deviceVolumeMonitor: deviceVolume,
        tapFactory: { app, uids, _ in try taps.make(app: app, deviceUIDs: uids) },
        isAlive: { _ in true },
        isProcessRunning: { running.ids.contains($0) },
        currentDate: { clock.now },
        staleCleanupDebounce: staleCleanupDebounce,
        staleTapGracePeriod: staleTapGracePeriod,
        healthCheckInterval: healthCheckInterval,
        isBluetoothOutput: { bluetooth.ids.contains($0) },
        probeOutputClock: { probe.probe($0) },
        stallRecheckInterval: stallRecheckInterval,
        startMonitorsAutomatically: false
    )
    return Fixture(engine: engine, settings: settings, deviceMonitor: deviceMonitor, deviceVolume: deviceVolume,
                   processMonitor: processMonitor, taps: taps,
                   clock: clock, running: running, probe: probe, bluetooth: bluetooth, tvUID: tv.uid, speakersUID: speakers.uid)
}

private let playerPID: pid_t = 6001
private let mainProcess: AudioObjectID = 601
private let helperProcess: AudioObjectID = 602

@MainActor
private func makePlayer(processes: [AudioObjectID] = [mainProcess]) -> AudioApp {
    AudioApp(id: playerPID, processObjectIDs: processes, name: "Browser", icon: NSImage(), bundleID: "com.test.lifecycle")
}

private func approx(_ a: Float?, _ b: Float) -> Bool {
    guard let a else { return false }
    return abs(a - b) < 1e-5
}

/// Starts playback of the player and returns its tap.
@MainActor
private func startPlaying(_ fix: Fixture, _ app: AudioApp = makePlayer()) throws -> FakeTapController {
    fix.running.ids.formUnion(app.processObjectIDs)
    fix.publish([app])
    return try #require(fix.taps.last)
}

/// Starts playback of the player and a second app used as a control.
@MainActor
private func startTwoApps(_ fix: Fixture) throws -> (AudioApp, FakeTapController, AudioApp, FakeTapController) {
    let player = makePlayer()
    let other = AudioApp(id: 6002, processObjectIDs: [701], name: "Other", icon: NSImage(), bundleID: "com.test.lifecycle.other")
    fix.running.ids = [mainProcess, 701]
    fix.publish([player, other])
    let playerTap = try #require(fix.taps.created.first { $0.app.id == player.id })
    let otherTap = try #require(fix.taps.created.first { $0.app.id == other.id })
    return (player, playerTap, other, otherTap)
}

/// Stops playback and lets `seconds` pass, publishing at the start and the end like a
/// monitor that saw two unrelated changes.
@MainActor
private func stayIdle(_ fix: Fixture, _ app: AudioApp, for seconds: TimeInterval) {
    fix.running.ids.subtract(app.processObjectIDs)
    fix.publish([app])
    fix.clock.advance(seconds)
    fix.publish([app])
}

// MARK: - Suite

@Suite("AudioEngine tap lifecycle: suspend, resume, process updates, recreate")
@MainActor
struct AudioEngineTapLifecycleTests {

    @Test("A playing app gets one tap on the default output")
    func playingAppIsTapped() throws {
        let fix = makeFixture()

        let tap = try startPlaying(fix)

        #expect(fix.taps.created.count == 1)
        #expect(tap.currentDeviceUIDs == [fix.tvUID])
        #expect(!tap.isSuspended)
    }

    @Test("A tap is not suspended before the app has been silent for 10 s")
    func notSuspendedBeforeDelay() throws {
        let fix = makeFixture()
        let app = makePlayer()
        let tap = try startPlaying(fix, app)

        stayIdle(fix, app, for: 9.9)

        #expect(!tap.isSuspended)
        #expect(!tap.isInvalidated)
    }

    @Test("A tap is suspended, not torn down, once the app has been silent for 10 s")
    func suspendedAfterDelay() throws {
        let fix = makeFixture()
        let app = makePlayer()
        let tap = try startPlaying(fix, app)

        stayIdle(fix, app, for: 10)

        #expect(tap.isSuspended)
        #expect(tap.suspendCount == 1)
        #expect(!tap.isInvalidated)
        #expect(fix.taps.created.count == 1)
    }

    @Test("Playback resumes the suspended tap instead of creating a new one")
    func playbackResumesSuspendedTap() async throws {
        let fix = makeFixture()
        let app = makePlayer()
        let tap = try startPlaying(fix, app)
        stayIdle(fix, app, for: 10)

        fix.running.ids.insert(mainProcess)
        fix.publish([app])
        await settle()

        #expect(!tap.isSuspended)
        #expect(tap.resumeCount == 1)
        #expect(fix.taps.created.count == 1)
        #expect(!tap.isInvalidated)
    }

    @Test("After playback the silence timer starts over")
    func silenceTimerRestartsAfterPlayback() throws {
        let fix = makeFixture()
        let app = makePlayer()
        let tap = try startPlaying(fix, app)
        fix.running.ids = []
        fix.publish([app])
        fix.clock.advance(8)

        // Plays briefly, then is silent again: the earlier 8 s must not count.
        fix.running.ids.insert(mainProcess)
        fix.publish([app])
        stayIdle(fix, app, for: 5)

        #expect(!tap.isSuspended)
    }

    @Test("A new helper process is pushed into the live tap")
    func newHelperProcessUpdatesTapInPlace() async throws {
        let fix = makeFixture()
        let tap = try startPlaying(fix)
        let withHelper = makePlayer(processes: [mainProcess, helperProcess])

        fix.running.ids.insert(helperProcess)
        fix.publish([withHelper])
        await settle()

        #expect(tap.updateProcessesCalls.map(\.processObjectIDs) == [[mainProcess, helperProcess]])
        #expect(tap.app.processObjectIDs == [mainProcess, helperProcess])
        #expect(fix.taps.created.count == 1)
        #expect(!tap.isInvalidated)
    }

    @Test("A tap that rejects the new process set is recreated with it")
    func rejectedProcessUpdateRecreatesTap() async throws {
        let fix = makeFixture()
        let oldTap = try startPlaying(fix)
        oldTap.updateProcessesResult = false
        let withHelper = makePlayer(processes: [mainProcess, helperProcess])

        fix.running.ids.insert(helperProcess)
        fix.publish([withHelper])

        #expect(await waitUntil { fix.taps.created.count == 2 && oldTap.isInvalidated })
        let newTap = try #require(fix.taps.last)
        #expect(newTap.app.processObjectIDs == [mainProcess, helperProcess])
        #expect(newTap.currentDeviceUIDs == [fix.tvUID])
        // App volume 1.0 × TV 0.25, set before the new tap starts
        #expect(approx(newTap.volumeAtActivate, 0.25))
    }

    @Test("A tap that fails to resume is recreated on the same output")
    func failedResumeRecreatesTap() async throws {
        let fix = makeFixture()
        let app = makePlayer()
        let oldTap = try startPlaying(fix, app)
        stayIdle(fix, app, for: 10)
        oldTap.resumeError = FakeTapError()

        fix.running.ids.insert(mainProcess)
        fix.publish([app])

        #expect(await waitUntil { fix.taps.created.count == 2 && oldTap.isInvalidated })
        let newTap = try #require(fix.taps.last)
        #expect(newTap.currentDeviceUIDs == [fix.tvUID])
        #expect(approx(newTap.volumeAtActivate, 0.25))
    }

    @Test("A recreate silences the old tap, starts the new one, and only then releases the old")
    func recreateIsMakeBeforeBreak() async throws {
        let fix = makeFixture()
        let app = makePlayer()
        let oldTap = try startPlaying(fix, app)
        stayIdle(fix, app, for: 10)
        oldTap.resumeError = FakeTapError()

        fix.running.ids.insert(mainProcess)
        fix.publish([app])
        #expect(await waitUntil { oldTap.isInvalidated })

        let silenced = try #require(fix.taps.position(of: "mute true 0"))
        let started = try #require(fix.taps.position(of: "activate 1"))
        let released = try #require(fix.taps.position(of: "invalidate 0"))
        #expect(silenced < started)
        #expect(started < released)
    }

    @Test("If the replacement cannot be built, the old tap stays and keeps working")
    func failedReplacementKeepsOldTap() async throws {
        let fix = makeFixture()
        let app = makePlayer()
        let oldTap = try startPlaying(fix, app)
        stayIdle(fix, app, for: 10)
        oldTap.resumeError = FakeTapError()
        fix.taps.failCreations = true

        fix.running.ids.insert(mainProcess)
        fix.publish([app])
        await settle()

        #expect(!oldTap.isInvalidated)
        #expect(!oldTap.isMuted)
        // Still registered: TV volume changes reach it
        fix.deviceVolume.setVolume(for: AudioDeviceID(42), to: 0.5)
        #expect(approx(oldTap.volume, 0.5))
    }

    @Test("A recreated tap follows the current routing when the old output is gone")
    func recreateUsesCurrentRouting() async throws {
        let fix = makeFixture()
        let app = makePlayer()
        let oldTap = try startPlaying(fix, app)
        stayIdle(fix, app, for: 10)
        oldTap.resumeError = FakeTapError()

        // The TV disappeared and the speakers became the default before anything rerouted
        fix.deviceMonitor.removeOutputDevice(uid: fix.tvUID)
        fix.deviceVolume.defaultDeviceID = AudioDeviceID(43)
        fix.deviceVolume.defaultDeviceUID = fix.speakersUID
        fix.running.ids.insert(mainProcess)
        fix.publish([app])

        #expect(await waitUntil { fix.taps.created.count == 2 })
        let newTap = try #require(fix.taps.last)
        #expect(newTap.currentDeviceUIDs == [fix.speakersUID])
    }

    @Test("A muted app is still muted when its tap is recreated")
    func recreatedTapKeepsAppMute() async throws {
        let fix = makeFixture()
        let app = makePlayer()
        let oldTap = try startPlaying(fix, app)
        fix.engine.setMute(for: app, to: true)
        stayIdle(fix, app, for: 10)
        oldTap.resumeError = FakeTapError()

        fix.running.ids.insert(mainProcess)
        fix.publish([app])

        #expect(await waitUntil { fix.taps.created.count == 2 })
        let newTap = try #require(fix.taps.last)
        #expect(newTap.isMutedAtActivate == true)
    }

    @Test("A suspended tap takes a new helper process and stays suspended until playback")
    func suspendedTapTakesNewHelper() async throws {
        let fix = makeFixture()
        let app = makePlayer()
        let tap = try startPlaying(fix, app)
        stayIdle(fix, app, for: 10)
        let withHelper = makePlayer(processes: [mainProcess, helperProcess])

        fix.publish([withHelper])
        await settle()

        #expect(tap.app.processObjectIDs == [mainProcess, helperProcess])
        #expect(tap.isSuspended)
        #expect(tap.resumeCount == 0)
        #expect(fix.taps.created.count == 1)

        fix.running.ids.insert(helperProcess)
        fix.publish([withHelper])
        #expect(tap.resumeCount == 1)
    }

    // MARK: Device switches of idle taps (adschfr/FineTune-Neo#1)

    /// macOS moves the default output from the TV to the speakers, the way it does when
    /// AirPods leave for an iPhone.
    private func moveDefaultToSpeakers(_ fix: Fixture) {
        fix.deviceVolume.defaultDeviceID = AudioDeviceID(43)
        fix.deviceVolume.defaultDeviceUID = fix.speakersUID
        fix.deviceVolume.onDefaultDeviceChanged?(fix.speakersUID)
    }

    @Test("A suspended tap follows the default output without being resumed for the switch")
    func suspendedTapFollowsDefaultWhileSuspended() async throws {
        let fix = makeFixture()
        let app = makePlayer()
        let tap = try startPlaying(fix, app)
        stayIdle(fix, app, for: 10)
        #expect(tap.isSuspended)

        moveDefaultToSpeakers(fix)

        #expect(await waitUntil { tap.currentDeviceUIDs == [fix.speakersUID] })
        #expect(tap.suspendedAtSwitch == [true])
        #expect(tap.isSuspended)
        #expect(tap.resumeCount == 0)
        // The gain for the new device travels with the switch, so the first IO cycle after
        // the resume already plays at it.
        #expect(tap.switchDestinationVolumes.count == 1)
        #expect(tap.switchDestinationVolumes.first != nil)

        fix.running.ids.insert(mainProcess)
        fix.publish([app])
        #expect(!tap.isSuspended)
        #expect(tap.resumeCount == 1)
    }

    @Test("A tap whose app just stopped playing is suspended before it follows the default output")
    func recentlyIdleTapIsSuspendedBeforeSwitch() async throws {
        let fix = makeFixture()
        let app = makePlayer()
        let tap = try startPlaying(fix, app)
        // Paused two seconds ago: the 10 s suspend delay has not run out.
        stayIdle(fix, app, for: 2)
        #expect(!tap.isSuspended)

        moveDefaultToSpeakers(fix)

        #expect(await waitUntil { tap.currentDeviceUIDs == [fix.speakersUID] })
        #expect(tap.suspendedAtSwitch == [true])
        #expect(tap.suspendCount == 1)
        #expect(tap.resumeCount == 0)

        fix.running.ids.insert(mainProcess)
        fix.publish([app])
        #expect(!tap.isSuspended)
    }

    @Test("A playing tap is never suspended for a switch")
    func playingTapIsNotSuspendedBeforeSwitch() async throws {
        let fix = makeFixture()
        let app = makePlayer()
        let tap = try startPlaying(fix, app)
        tap.audioLevel = 0.3

        moveDefaultToSpeakers(fix)

        #expect(await waitUntil { tap.currentDeviceUIDs == [fix.speakersUID] })
        #expect(tap.suspendedAtSwitch == [false])
        #expect(tap.suspendCount == 0)
    }

    @Test("\"Not running\" during the output change alone does not suspend a tap")
    func transientNotRunningDoesNotSuspend() async throws {
        let fix = makeFixture()
        let app = makePlayer()
        let tap = try startPlaying(fix, app)
        // The process drops its IO for the change of output. The engine has not seen the
        // app idle before, so this is not a pause.
        fix.running.ids.subtract(app.processObjectIDs)

        moveDefaultToSpeakers(fix)

        #expect(await waitUntil { tap.currentDeviceUIDs == [fix.speakersUID] })
        #expect(tap.suspendedAtSwitch == [false])
        #expect(tap.suspendCount == 0)
    }

    @Test("A tap that still carries sound is not suspended, even when its app looks idle")
    func audibleTapOfIdleLookingAppIsNotSuspended() async throws {
        let fix = makeFixture()
        let app = makePlayer()
        let tap = try startPlaying(fix, app)
        stayIdle(fix, app, for: 2)
        tap.audioLevel = 0.3

        moveDefaultToSpeakers(fix)

        #expect(await waitUntil { tap.currentDeviceUIDs == [fix.speakersUID] })
        #expect(tap.suspendedAtSwitch == [false])
        #expect(tap.suspendCount == 0)
    }

    // MARK: Leaving a Bluetooth output (adschfr/FineTune-Neo#1)

    @Test("A playing tap that leaves a Bluetooth output is stopped at once, moved stopped and restarted")
    func playingTapLeavingBluetoothIsStoppedFirst() async throws {
        let fix = makeFixture()
        fix.bluetooth.ids = [AudioDeviceID(42)]   // the fixture's first output stands in for AirPods
        let app = makePlayer()
        let tap = try startPlaying(fix, app)
        tap.audioLevel = 0.3

        moveDefaultToSpeakers(fix)
        // Stopped in the same turn as the default change, before the routing pass runs.
        #expect(tap.isSuspended)
        #expect(tap.suspendCount == 1)

        #expect(await waitUntil { tap.currentDeviceUIDs == [fix.speakersUID] && !tap.isSuspended })
        #expect(tap.suspendedAtSwitch == [true])
        #expect(tap.resumeCount == 1)
    }

    @Test("Every running tap on the Bluetooth output is stopped before the first one moves")
    func allTapsLeaveBluetoothAtOnce() async throws {
        let fix = makeFixture()
        fix.bluetooth.ids = [AudioDeviceID(42)]
        let (_, playerTap, _, otherTap) = try startTwoApps(fix)
        playerTap.audioLevel = 0.3
        otherTap.audioLevel = 0.3
        playerTap.switchDuration = .milliseconds(50)
        otherTap.switchDuration = .milliseconds(50)

        moveDefaultToSpeakers(fix)
        #expect(playerTap.isSuspended && otherTap.isSuspended)

        #expect(await waitUntil { !playerTap.isSuspended && !otherTap.isSuspended })
        #expect(playerTap.suspendedAtSwitch == [true])
        #expect(otherTap.suspendedAtSwitch == [true])
        #expect(playerTap.currentDeviceUIDs == [fix.speakersUID])
        #expect(otherTap.currentDeviceUIDs == [fix.speakersUID])
    }

    @Test("An app that had stopped playing stays suspended after leaving a Bluetooth output")
    func idleTapLeavingBluetoothStaysSuspended() async throws {
        let fix = makeFixture()
        fix.bluetooth.ids = [AudioDeviceID(42)]
        let app = makePlayer()
        let tap = try startPlaying(fix, app)
        stayIdle(fix, app, for: 2)

        moveDefaultToSpeakers(fix)

        #expect(await waitUntil { tap.currentDeviceUIDs == [fix.speakersUID] })
        await settle()
        #expect(tap.isSuspended)
        #expect(tap.resumeCount == 0)
    }

    // MARK: Playback that starts while the default leaves a Bluetooth output (adschfr/FineTune-Neo#1)

    // When the default leaves AirPods, apps that follow it reopen their own output on the
    // new default, and the engine reads that as playback. oenderg saw Chrome do it half a
    // second after a hand-off to the phone: its suspended tap was resumed on the AirPods,
    // ahead of the routing pass, and macOS took the AirPods back for the Mac.

    /// A player whose tap was suspended on the TV, which stands in for AirPods.
    private func suspendedOnBluetooth(_ fix: Fixture) throws -> (AudioApp, FakeTapController) {
        fix.bluetooth.ids = [AudioDeviceID(42)]
        let app = makePlayer()
        let tap = try startPlaying(fix, app)
        stayIdle(fix, app, for: 10)
        #expect(tap.isSuspended)
        return (app, tap)
    }

    /// The app starts its output again, the way a browser does after a change of default.
    private func playAgain(_ fix: Fixture, _ app: AudioApp) {
        fix.running.ids.formUnion(app.processObjectIDs)
        fix.publish([app])
    }

    @Test("Playback that starts before the move starts the tap on the new output only")
    func playbackBeforeMoveStartsOnNewOutput() async throws {
        let fix = makeFixture()
        let (app, tap) = try suspendedOnBluetooth(fix)

        moveDefaultToSpeakers(fix)
        playAgain(fix, app)
        #expect(tap.isSuspended)
        #expect(tap.resumeCount == 0)

        #expect(await waitUntil { !tap.isSuspended })
        #expect(tap.suspendedAtSwitch == [true])
        #expect(tap.resumedOn == [[fix.speakersUID]])
    }

    @Test("Playback that starts while the tap is being moved does not start it on the Bluetooth output")
    func playbackDuringMoveWaitsForIt() async throws {
        let fix = makeFixture()
        let (app, tap) = try suspendedOnBluetooth(fix)
        tap.holdsSwitch = true

        moveDefaultToSpeakers(fix)
        #expect(await waitUntil { tap.switchTargets.count == 1 })
        playAgain(fix, app)
        fix.publish([app])
        #expect(tap.isSuspended)
        #expect(tap.resumeCount == 0)

        tap.holdsSwitch = false
        #expect(await waitUntil { !tap.isSuspended })
        #expect(tap.resumedOn == [[fix.speakersUID]])
        // The pass queued for the waiting tap finds it settled and moves nothing.
        await settle()
        #expect(tap.switchTargets.count == 1)
        #expect(tap.resumeCount == 1)
    }

    @Test("When the default returns before the move, the waiting tap starts on the Bluetooth output")
    func waitingTapStartsInPlaceWhenDefaultReturns() async throws {
        let fix = makeFixture()
        let (app, tap) = try suspendedOnBluetooth(fix)

        moveDefaultToSpeakers(fix)
        playAgain(fix, app)
        fix.deviceVolume.defaultDeviceID = AudioDeviceID(42)
        fix.deviceVolume.defaultDeviceUID = fix.tvUID
        fix.deviceVolume.onDefaultDeviceChanged?(fix.tvUID)

        #expect(await waitUntil { !tap.isSuspended })
        #expect(tap.resumedOn == [[fix.tvUID]])
        #expect(tap.switchTargets.isEmpty)
    }

    @Test("A waiting tap whose move fails is rebuilt on its route, never started on the Bluetooth output")
    func waitingTapWhoseMoveFailsIsRebuilt() async throws {
        let fix = makeFixture()
        let (app, tap) = try suspendedOnBluetooth(fix)
        tap.switchError = FakeTapError()

        moveDefaultToSpeakers(fix)
        playAgain(fix, app)

        #expect(await waitUntil { fix.taps.created.count == 2 })
        let rebuilt = try #require(fix.taps.last)
        #expect(rebuilt.currentDeviceUIDs == [fix.speakersUID])
        #expect(tap.resumeCount == 0)
        #expect(await waitUntil { tap.isInvalidated })
    }

    @Test("A tap left behind by a failed move is rebuilt when its app plays later, with no pass queued")
    func tapLeftBehindIsRebuiltOnLaterPlayback() async throws {
        let fix = makeFixture()
        let (app, tap) = try suspendedOnBluetooth(fix)
        tap.switchError = FakeTapError()

        moveDefaultToSpeakers(fix)
        #expect(await waitUntil { tap.switchTargets.count == 1 })
        await settle()
        #expect(tap.currentDeviceUIDs == [fix.tvUID])

        playAgain(fix, app)

        #expect(await waitUntil { fix.taps.created.count == 2 })
        #expect(fix.taps.last?.currentDeviceUIDs == [fix.speakersUID])
        #expect(tap.resumeCount == 0)
    }

    @Test("A waiting tap whose app stopped again stays suspended after the move")
    func waitingTapOfAppThatStoppedStaysSuspended() async throws {
        let fix = makeFixture()
        let (app, tap) = try suspendedOnBluetooth(fix)
        tap.holdsSwitch = true

        moveDefaultToSpeakers(fix)
        #expect(await waitUntil { tap.switchTargets.count == 1 })
        playAgain(fix, app)
        fix.running.ids.subtract(app.processObjectIDs)
        fix.publish([app])
        tap.holdsSwitch = false

        #expect(await waitUntil { tap.currentDeviceUIDs == [fix.speakersUID] })
        await settle()
        #expect(tap.isSuspended)
        #expect(tap.resumeCount == 0)
    }

    @Test("A suspended tap on a wired output still resumes at once when its app plays during a change")
    func wiredOutputResumesAtOnce() throws {
        let fix = makeFixture()
        let app = makePlayer()
        let tap = try startPlaying(fix, app)
        stayIdle(fix, app, for: 10)

        moveDefaultToSpeakers(fix)
        playAgain(fix, app)

        #expect(tap.resumeCount == 1)
        #expect(tap.resumedOn == [[fix.tvUID]])
    }

    @Test("An app routed to the Bluetooth output by choice resumes there whatever the default does")
    func pinnedAppResumesOnItsBluetoothOutput() async throws {
        let fix = makeFixture()
        let (app, tap) = try suspendedOnBluetooth(fix)
        fix.engine.setDevice(for: app, deviceUID: fix.tvUID)

        moveDefaultToSpeakers(fix)
        playAgain(fix, app)

        #expect(tap.resumedOn == [[fix.tvUID]])
        await settle()
        #expect(tap.switchTargets.isEmpty)
    }

    @Test("Taps stopped on the Bluetooth output move before idle ones")
    func stoppedTapsMoveBeforeIdleOnes() async throws {
        let fix = makeFixture()
        fix.bluetooth.ids = [AudioDeviceID(42)]
        let (player, playerTap, other, otherTap) = try startTwoApps(fix)
        // The other app has been silent long enough to be suspended; the player plays.
        fix.running.ids = [mainProcess]
        fix.publish([player, other])
        fix.clock.advance(10)
        fix.publish([player, other])
        #expect(otherTap.isSuspended && !playerTap.isSuspended)
        playerTap.audioLevel = 0.3
        playerTap.holdsSwitch = true
        otherTap.holdsSwitch = true

        moveDefaultToSpeakers(fix)

        #expect(await waitUntil { playerTap.switchTargets.count + otherTap.switchTargets.count == 1 })
        #expect(playerTap.switchTargets.count == 1)
        playerTap.holdsSwitch = false
        otherTap.holdsSwitch = false
        #expect(await waitUntil { otherTap.currentDeviceUIDs == [fix.speakersUID] && !playerTap.isSuspended })
    }

    @Test("A saved app volume and the TV volume both apply when playback starts")
    func startupAppliesSavedVolumeAndTVGain() throws {
        let fix = makeFixture()
        let app = makePlayer()
        fix.settings.setVolume(for: app.persistenceIdentifier, to: 0.8)

        let tap = try startPlaying(fix, app)

        #expect(approx(tap.volumeAtActivate, 0.2))
        #expect(approx(tap.volume, 0.2))
    }

    @Test("Repeated changes while a recreate is pending recreate the tap only once")
    func recreateIsDeduplicated() async throws {
        let fix = makeFixture()
        let oldTap = try startPlaying(fix)
        oldTap.updateProcessesResult = false
        let withHelper = makePlayer(processes: [mainProcess, helperProcess])
        fix.running.ids.insert(helperProcess)

        fix.publish([withHelper])
        fix.publish([withHelper])
        fix.publish([withHelper])

        #expect(await waitUntil { fix.taps.created.count == 2 })
        try await Task.sleep(for: .milliseconds(100))
        #expect(fix.taps.created.count == 2)
    }

    // Stale cleanup: upstream drops taps of apps that are not playing; the fork keeps
    // them (suspended) for as long as the app has a Core Audio process object. A second
    // app that vanishes at the same time is the control: once its tap is gone, the
    // cleanup has run and its grace period has passed, however slow the machine is.

    @Test("A silent app that is still present keeps its tap past the stale-cleanup grace period")
    func silentPresentAppKeepsTap() async throws {
        let fix = makeFixture(staleCleanupDebounce: .milliseconds(5), staleTapGracePeriod: .milliseconds(20))
        let (silent, silentTap, _, controlTap) = try startTwoApps(fix)

        fix.running.ids = []
        fix.publish([silent])

        #expect(await waitUntil { controlTap.isInvalidated })
        #expect(!silentTap.isInvalidated)
    }

    @Test("A tap is removed once its app has no Core Audio process object left")
    func vanishedAppLosesTap() async throws {
        let fix = makeFixture(staleCleanupDebounce: .milliseconds(5), staleTapGracePeriod: .milliseconds(20))
        let tap = try startPlaying(fix)

        fix.running.ids = []
        fix.publish([])

        #expect(await waitUntil { tap.isInvalidated })
    }

    @Test("An app that comes back within the grace period keeps its tap")
    func returningAppKeepsTap() async throws {
        let fix = makeFixture(staleCleanupDebounce: .milliseconds(5), staleTapGracePeriod: .seconds(1))
        let (returning, returningTap, _, controlTap) = try startTwoApps(fix)

        fix.publish([])
        try await Task.sleep(for: .milliseconds(100))
        fix.publish([returning])

        #expect(await waitUntil { controlTap.isInvalidated })
        #expect(!returningTap.isInvalidated)
    }

    // Health monitor: runs only while a tap is active, drives the 10 s suspension and
    // recreates taps whose IO stopped.

    @Test("Health monitoring does not run while there is no active tap")
    func healthMonitorIdleWithoutActiveTaps() throws {
        let fix = makeFixture(healthCheckInterval: .milliseconds(10))

        fix.engine.startHealthMonitoring()
        #expect(!fix.engine.isHealthMonitorRunning)

        _ = try startPlaying(fix)
        #expect(fix.engine.isHealthMonitorRunning)
    }

    @Test("Health monitoring suspends a silent tap without another app-list change")
    func healthMonitorSuspendsSilentTap() async throws {
        let fix = makeFixture(healthCheckInterval: .milliseconds(10))
        let app = makePlayer()
        let tap = try startPlaying(fix, app)
        fix.engine.startHealthMonitoring()

        fix.running.ids = []
        fix.publish([app])  // the only app-list change
        fix.clock.advance(10)

        #expect(await waitUntil { tap.isSuspended })
    }

    @Test("Health monitoring stops once every tap is suspended and restarts on playback")
    func healthMonitorStopsWhenIdleAndRestarts() async throws {
        let fix = makeFixture(healthCheckInterval: .milliseconds(10))
        let app = makePlayer()
        let tap = try startPlaying(fix, app)
        fix.engine.startHealthMonitoring()
        stayIdle(fix, app, for: 10)
        #expect(tap.isSuspended)

        #expect(await waitUntil { !fix.engine.isHealthMonitorRunning })

        fix.running.ids.insert(mainProcess)
        fix.publish([app])
        #expect(!tap.isSuspended)
        #expect(fix.engine.isHealthMonitorRunning)
    }

    @Test("A playing tap without callbacks is recreated on the TV with the TV gain")
    func healthMonitorRecreatesDeadTap() async throws {
        let fix = makeFixture(healthCheckInterval: .milliseconds(10))
        let tap = try startPlaying(fix)
        tap.healthCheckEligible = true
        tap.hasRecentCallback = false

        fix.engine.startHealthMonitoring()

        #expect(await waitUntil { fix.taps.created.count == 2 && tap.isInvalidated })
        let newTap = try #require(fix.taps.last)
        #expect(newTap.currentDeviceUIDs == [fix.tvUID])
        #expect(approx(newTap.volumeAtActivate, 0.25))
    }

    // MARK: Outputs that accept IO and deliver none

    /// A playing tap on the TV that gets no callbacks, with the health monitor running.
    private func startDeadTap(_ fix: Fixture) throws -> FakeTapController {
        let tap = try startPlaying(fix)
        tap.healthCheckEligible = true
        tap.hasRecentCallback = false
        // Once the tap has left the TV it renders, so the monitor has nothing more to do.
        fix.probe.onProbe = { [weak tap] in tap?.hasRecentCallback = true }
        fix.engine.startHealthMonitoring()
        return tap
    }

    @Test("An output that delivers no IO cycles is left for the next device instead of rebuilding the tap")
    func stalledOutputIsLeft() async throws {
        let fix = makeFixture(healthCheckInterval: .milliseconds(10))
        fix.probe.results = [.silent]
        let tap = try startDeadTap(fix)

        #expect(await waitUntil { tap.currentDeviceUIDs == [fix.speakersUID] })
        #expect(fix.probe.probedDevices.first == AudioDeviceID(42))
        #expect(fix.engine.stalledOutputNames == [fix.tvUID: "LG TV"])
        #expect(fix.deviceMonitor.device(for: fix.tvUID) == nil)
        #expect(fix.engine.outputDevices.map(\.uid) == [fix.speakersUID])
        // The tap moved; it was not thrown away and rebuilt on the dead output.
        #expect(fix.taps.created.count == 1)
        #expect(!tap.isInvalidated)
    }

    @Test("A tap without callbacks on an output that runs is rebuilt as before", arguments: [OutputClockResult.running, .unavailable])
    func healthyOutputKeepsRecreating(result: OutputClockResult) async throws {
        let fix = makeFixture(healthCheckInterval: .milliseconds(10))
        fix.probe.results = [result]
        let tap = try startDeadTap(fix)

        #expect(await waitUntil { fix.taps.created.count == 2 && tap.isInvalidated })
        #expect(fix.engine.stalledOutputNames.isEmpty)
        #expect(fix.deviceMonitor.device(for: fix.tvUID) != nil)
        #expect(try #require(fix.taps.last).currentDeviceUIDs == [fix.tvUID])
    }

    @Test("Another tap that renders on the output proves the device runs, without a probe")
    func renderingNeighbourSkipsProbe() async throws {
        let fix = makeFixture(healthCheckInterval: .milliseconds(10))
        fix.probe.results = [.silent]
        let (_, playerTap, _, otherTap) = try startTwoApps(fix)
        otherTap.healthCheckEligible = true
        otherTap.hasRecentCallback = true
        playerTap.healthCheckEligible = true
        playerTap.hasRecentCallback = false
        fix.engine.startHealthMonitoring()

        #expect(await waitUntil { playerTap.isInvalidated })
        #expect(fix.probe.probedDevices.isEmpty)
        #expect(fix.engine.stalledOutputNames.isEmpty)
    }

    @Test("The only output is never given up")
    func onlyOutputIsKept() async throws {
        let fix = makeFixture(healthCheckInterval: .milliseconds(10))
        fix.probe.results = [.silent]
        fix.deviceMonitor.removeOutputDevice(uid: fix.speakersUID)
        let tap = try startDeadTap(fix)

        #expect(await waitUntil { tap.isInvalidated })
        #expect(fix.probe.probedDevices.isEmpty)
        #expect(fix.engine.stalledOutputNames.isEmpty)
        #expect(fix.deviceMonitor.device(for: fix.tvUID) != nil)
    }

    @Test("A stalled output returns to the device list once it runs again")
    func stalledOutputReturns() async throws {
        let fix = makeFixture(healthCheckInterval: .milliseconds(10), stallRecheckInterval: .milliseconds(20))
        // Dead when the tap fails and at the first recheck, running at the second.
        fix.probe.results = [.silent, .silent, .running]
        let tap = try startDeadTap(fix)
        #expect(await waitUntil { tap.currentDeviceUIDs == [fix.speakersUID] })
        #expect(fix.engine.stalledOutputNames.count == 1)

        #expect(await waitUntil { fix.deviceMonitor.device(for: fix.tvUID) != nil })
        #expect(await waitUntil { fix.engine.stalledOutputNames.isEmpty })
        #expect(fix.probe.probedDevices.count == 3)
        #expect(fix.deviceMonitor.stalledOutputUIDs.isEmpty)
    }

    @Test("Only \"not running\" from a start counts as a silent output")
    func probeStartErrors() {
        #expect(OutputClockProbe.result(forStartError: 0x73746F70) == .silent)        // 'stop'
        #expect(OutputClockProbe.result(forStartError: 0x21646576) == .unavailable)   // '!dev'
        #expect(OutputClockProbe.result(forStartError: -1) == .unavailable)
    }

    @Test("The notice names the outputs")
    func stalledNoticeTitle() {
        #expect(StalledOutputNotice.title(for: ["LG TV"]) == "LG TV Is Not Playing Sound")
        #expect(StalledOutputNotice.title(for: ["Studio Display", "LG TV"]).hasSuffix("Are Not Playing Sound"))
    }

    @Test("A muted app's tap is not recreated for missing callbacks")
    func healthMonitorSkipsMutedTap() async throws {
        let fix = makeFixture(healthCheckInterval: .milliseconds(10))
        let (player, playerTap, _, controlTap) = try startTwoApps(fix)
        fix.engine.setMute(for: player, to: true)
        for tap in [playerTap, controlTap] {
            tap.healthCheckEligible = true
            tap.hasRecentCallback = false
        }

        fix.engine.startHealthMonitoring()

        #expect(await waitUntil { controlTap.isInvalidated })
        #expect(!playerTap.isInvalidated)
    }
}
