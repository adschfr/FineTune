// FineTuneTests/FakeTapController.swift
//
// A ProcessTapControlling fake that models the fork's tap lifecycle: suspend/resume,
// process-set updates and the gain the tap was started with. Engine tests use it to
// assert what a real tap would play with, without touching Core Audio.

import Foundation
@testable import FineTune

struct FakeTapError: Error {}

@MainActor
final class FakeTapController: ProcessTapControlling {
    private(set) var app: AudioApp

    var volume: Float = 1.0
    var isMuted = false {
        didSet { onEvent?("mute \(isMuted)") }
    }
    var currentDeviceVolume: Float = 1.0
    var isDeviceMuted = false
    var audioLevel: Float = 0.0
    private(set) var currentDeviceUIDs: [String]
    var currentDeviceUID: String? { currentDeviceUIDs.first }
    var tapSourceDeviceUID: String?

    /// `volume` at the moment `activate` ran: the gain of the first IO cycle.
    private(set) var volumeAtActivate: Float?
    private(set) var isMutedAtActivate: Bool?
    private(set) var isInvalidated = false

    /// Reports lifecycle events ("activate", "mute true", "invalidate") to the factory's log.
    var onEvent: ((String) -> Void)?

    private(set) var isSuspended = false
    private(set) var suspendCount = 0
    private(set) var resumeCount = 0
    /// The outputs the tap was on at each resume, i.e. where IO started.
    private(set) var resumedOn: [[String]] = []
    /// When set, `resume()` throws instead of restarting IO.
    var resumeError: Error?

    /// What `updateProcesses(for:)` reports back; false means Core Audio rejected it.
    var updateProcessesResult = true
    private(set) var updateProcessesCalls: [AudioApp] = []

    init(app: AudioApp, deviceUIDs: [String]) {
        self.app = app
        self.currentDeviceUIDs = deviceUIDs
    }

    func activate(initial: TapInitialState) throws {
        volumeAtActivate = volume
        isMutedAtActivate = isMuted
        onEvent?("activate")
    }

    func invalidate() {
        isInvalidated = true
        onEvent?("invalidate")
    }

    func suspend() {
        guard !isSuspended else { return }
        isSuspended = true
        suspendCount += 1
    }

    func resume() throws {
        guard isSuspended else { return }
        if let resumeError { throw resumeError }
        isSuspended = false
        resumeCount += 1
        resumedOn.append(currentDeviceUIDs)
    }

    func updateProcesses(for newApp: AudioApp) -> Bool {
        updateProcessesCalls.append(newApp)
        if updateProcessesResult { app = newApp }
        return updateProcessesResult
    }

    func updateEQSettings(_ settings: EQSettings) {}
    func updateAutoEQProfile(_ profile: AutoEQProfile?) {}
    func setAutoEQPreampEnabled(_ enabled: Bool) {}
    func updateLoudnessCompensation(listeningVolume: Float, digitalGain: Float, enabled: Bool) {}
    func updateLoudnessEqualization(_ settings: LoudnessEqualizerSettings) {}

    /// How long a device switch takes; lets tests overlap switches like a real crossfade.
    var switchDuration: Duration?
    private(set) var switchTargets: [[String]] = []
    /// The gain the engine handed over for the destination of each switch.
    private(set) var switchDestinationVolumes: [Float?] = []
    /// Whether the tap was suspended when each switch began. A real tap that is suspended
    /// moves without starting IO on either device.
    private(set) var suspendedAtSwitch: [Bool] = []

    /// When set, a device switch fails like a Core Audio error and the tap stays where it is.
    var switchError: Error?

    /// While true, a device switch that has begun waits before it completes.
    var holdsSwitch = false

    func switchDevice(to newDeviceUID: String, preferredTapSourceDeviceUID: String?, sourceDeviceDead: Bool, destinationVolume: Float?, autoEQProfile: AutoEQProfile?) async throws {
        switchTargets.append([newDeviceUID])
        switchDestinationVolumes.append(destinationVolume)
        suspendedAtSwitch.append(isSuspended)
        if let switchDuration { try await Task.sleep(for: switchDuration) }
        while holdsSwitch { try await Task.sleep(for: .milliseconds(5)) }
        if let switchError { throw switchError }
        currentDeviceUIDs = [newDeviceUID]
        tapSourceDeviceUID = preferredTapSourceDeviceUID
    }

    func updateDevices(to newDeviceUIDs: [String], preferredTapSourceDeviceUID: String?, sourceDeviceDead: Bool, destinationVolume: Float?, autoEQProfile: AutoEQProfile?) async throws {
        switchTargets.append(newDeviceUIDs)
        switchDestinationVolumes.append(destinationVolume)
        suspendedAtSwitch.append(isSuspended)
        if let switchDuration { try await Task.sleep(for: switchDuration) }
        currentDeviceUIDs = newDeviceUIDs
        tapSourceDeviceUID = preferredTapSourceDeviceUID
    }

    /// What the health monitor sees: a healthy tap renders; checks start once it is eligible.
    var hasRecentCallback = true
    var healthCheckEligible = false

    func hasRecentAudioCallback(within seconds: Double) -> Bool { hasRecentCallback }
    func isHealthCheckEligible(minActiveSeconds: Double) -> Bool { healthCheckEligible }
}

/// Collects every tap a test engine's factory hands out, with an ordered event log
/// such as ["create 0", "activate 0", "mute true 0", "create 1", ..., "invalidate 0"].
@MainActor
final class FakeTapFactory {
    private(set) var created: [FakeTapController] = []
    private(set) var log: [String] = []
    var last: FakeTapController? { created.last }
    /// When true, creating a tap fails like a Core Audio error would.
    var failCreations = false

    /// `source` is the device whose stream the tap captures, nil for the process-wide mixdown.
    func make(app: AudioApp, deviceUIDs: [String], source: String? = nil) throws -> FakeTapController {
        if failCreations { throw FakeTapError() }
        let index = created.count
        let tap = FakeTapController(app: app, deviceUIDs: deviceUIDs)
        tap.tapSourceDeviceUID = source
        log.append("create \(index)")
        tap.onEvent = { [weak self] event in self?.log.append("\(event) \(index)") }
        created.append(tap)
        return tap
    }

    /// Position of `event` in the log, for ordering assertions.
    func position(of event: String) -> Int? {
        log.firstIndex(of: event)
    }
}

/// Gives tasks the engine scheduled on the main actor time to run, so a test can assert
/// that something did not happen afterwards (e.g. no tap recreation).
@MainActor
func settle() async {
    try? await Task.sleep(for: .milliseconds(50))
}

/// Polls `condition` on the main actor until it holds or `timeout` passes. For
/// engine paths that hop through an unstructured Task (e.g. tap recreation).
///
/// The default bound is generous on purpose: suites running in parallel block the main
/// actor for seconds at a time (about 3.5 s on a fast Mac, over 10 s on a GitHub runner).
/// A condition that holds returns at once, so only a failing test waits the full bound.
@MainActor
func waitUntil(timeout: Duration = .seconds(60), _ condition: () -> Bool) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while !condition() {
        if clock.now >= deadline { return false }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return true
}
