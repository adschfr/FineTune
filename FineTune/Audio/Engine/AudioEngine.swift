// FineTune/Audio/Engine/AudioEngine.swift
import AppKit
import AudioToolbox
import Foundation
import os
import UserNotifications

@Observable
@MainActor
final class AudioEngine {
    let processMonitor: any AudioProcessMonitoring
    let deviceMonitor: any AudioDeviceProviding
    let bluetoothDeviceMonitor: BluetoothDeviceMonitor
    let deviceVolumeMonitor: any DeviceVolumeProviding
    let volumeState: VolumeState
    let settingsManager: SettingsManager
    let autoEQProfileManager: AutoEQProfileManager
    let permission: AudioRecordingPermission
    let appListCoordinator: AppListCoordinator

    #if !APP_STORE
    let ddcController: DDCController
    #endif

    private var taps: [pid_t: any ProcessTapControlling] = [:]

    /// Factory for creating tap controllers. Overridable for testing.
    private let tapFactory: @MainActor (AudioApp, [String], String?) throws -> any ProcessTapControlling

    /// Closure to check if a device is alive. Overridable for testing.
    private let isAliveCheck: (AudioDeviceID) -> Bool

    /// Whether a Core Audio process object is currently playing. Overridable for testing.
    private let isProcessRunning: (AudioObjectID) -> Bool

    /// Clock for tap suspension and recovery timing. Overridable for testing.
    private let currentDate: () -> Date

    /// UIDs of the output devices an app's processes currently play to. Overridable for testing.
    private let processOutputDeviceUIDs: (AudioApp) -> Set<String>

    /// False for engines built with `startMonitorsAutomatically: false` (unit tests).
    private let startsSystemMonitors: Bool

    /// Interval of the tap health check. Overridable for testing.
    private let healthCheckInterval: Duration

    /// Whether an output is a Bluetooth device. Overridable for testing.
    private let isBluetoothOutput: (AudioDeviceID) -> Bool
    /// Taps whose IO was stopped because the default left their Bluetooth output while they
    /// ran. The routing pass restarts them on the new output.
    private var tapsToResumeAfterRoute: Set<pid_t> = []

    /// Runs a few IO cycles of silence on an output to see whether the device itself runs.
    private let probeOutputClock: (AudioDeviceID) async -> OutputClockResult
    /// How often a stalled output is probed again. Overridable for testing.
    private let stallRecheckInterval: Duration
    private var stallRecoveryTask: Task<Void, Never>?
    /// Outputs FineTune moved away from because they accept sound and play none, by UID
    /// with their name. Shown in the popup.
    private(set) var stalledOutputNames: [String: String] = [:]

    /// Coalesces app-list changes before stale taps are looked for. Overridable for testing.
    private let staleCleanupDebounce: Duration
    /// How long a tap whose process vanished is kept in case it comes back. Overridable for testing.
    private let staleTapGracePeriod: Duration

    /// One-shot HAL listeners for devices that were present but not alive during priority resolution.
    /// Keyed by AudioDeviceID. Each entry holds the device UID, listener block, and a timeout task.
    private var aliveWatchers: [AudioDeviceID: (uid: String, block: AudioObjectPropertyListenerBlock, timeout: Task<Void, Never>)] = [:]

    /// Number of pending alive watchers (exposed for testing).
    var pendingAliveWatcherCount: Int { aliveWatchers.count }

    private var appliedPIDs: Set<pid_t> = []
    private var appDeviceRouting: [pid_t: String] = [:]  // pid → deviceUID (always explicit)
    private var followsDefault: Set<pid_t> = []  // Apps that follow system default
    /// The last output default confirmed by FineTune (user change or programmatic switch).
    /// Used to restore after macOS auto-switches to a lower-priority device.
    private var lastConfirmedDefaultUID: String?
    /// Timestamp of the last auto-switch override. Used to distinguish rapid BT auto-switches
    /// (< 1s apart) from deliberate user changes (> 1s after last override).
    private var lastAutoSwitchOverrideTime: Date?
    private var pendingCleanup: [pid_t: Task<Void, Never>] = [:]  // Grace period for stale tap cleanup
    private var staleCleanupTask: Task<Void, Never>?  // Debounced cleanup scheduling
    private var healthMonitorTask: Task<Void, Never>?  // Periodic tap health monitor
    /// Set once the engine monitors taps (audio capture authorized); the loop itself only
    /// runs while a tap is not suspended.
    @ObservationIgnored private var healthMonitoringEnabled = false
    /// True while the health monitor loop runs (exposed for testing).
    var isHealthMonitorRunning: Bool { healthMonitorTask != nil }
    private var tapRecoveryCooldownUntil: [pid_t: Date] = [:]  // Prevents tap recreation thrashing
    private var tapSilentSince: [pid_t: Date] = [:]  // When a tapped app stopped streaming
    private var tapsBeingRecreated: Set<pid_t> = []  // Dedupes recreates scheduled by syncTapsWithProcessState
    @ObservationIgnored private var routingPassTail: Task<Void, Never>?  // Last queued device-switch pass
    /// Completes once every device-switch pass queued so far has run (for tests).
    func waitForRoutingPasses() async {
        while let tail = routingPassTail {
            await tail.value
            if routingPassTail == tail { return }
        }
    }
    /// How long a tapped app must stay silent before its IO proc is suspended. Long enough
    /// to ride out gaps between tracks or videos without stop/start churn.
    private let tapSuspendDelay: TimeInterval = 10
    /// UIDs currently undergoing format-change recreation; suppresses false-alarm un-silence and health-monitor re-entry.
    private var outputFormatChangeInFlight: Set<String> = []
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "FineTune", category: "AudioEngine")

    // MARK: - Priority State Machine

    /// Tracks whether we're waiting for macOS to potentially auto-switch after a device connect.
    private enum PriorityState {
        case stable
        case pendingAutoSwitch(connectedDeviceUID: String, timeoutTask: Task<Void, Never>)
    }

    private var outputPriorityState: PriorityState = .stable
    private var inputPriorityState: PriorityState = .stable

    /// Grace period for auto-switch detection (wired devices)
    private let autoSwitchGracePeriod: TimeInterval = 2.0

    /// Extended grace period for Bluetooth devices (firmware handshake takes longer)
    private let btAutoSwitchGracePeriod: TimeInterval = 5.0

    // MARK: - Echo Suppression

    private let outputEchoTracker = EchoTracker(label: "Output")
    private let inputEchoTracker = EchoTracker(label: "Input")

    var outputDevices: [AudioDevice] {
        deviceMonitor.outputDevices
    }

    func outputVolumeBackend(for deviceID: AudioDeviceID) -> VolumeControlTier {
        deviceVolumeMonitor.outputVolumeBackend(for: deviceID)
    }

    var inputDevices: [AudioDevice] {
        deviceMonitor.inputDevices
    }

    /// Output devices sorted by user-defined priority order.
    /// Devices in the priority list appear in that order; new/unknown devices are appended alphabetically.
    var prioritySortedOutputDevices: [AudioDevice] {
        let devices = outputDevices
        let priorityOrder = settingsManager.devicePriorityOrder
        let devicesByUID = Dictionary(devices.map { ($0.uid, $0) }, uniquingKeysWith: { _, latest in latest })

        // Collect devices in priority order (skip stale UIDs)
        var sorted: [AudioDevice] = []
        var seen = Set<String>()
        for uid in priorityOrder {
            if let device = devicesByUID[uid] {
                sorted.append(device)
                seen.insert(uid)
            }
        }

        // Append new devices alphabetically
        let remaining = devices
            .filter { !seen.contains($0.uid) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        sorted.append(contentsOf: remaining)

        return sorted
    }

    /// Input devices sorted by user-defined priority order.
    var prioritySortedInputDevices: [AudioDevice] {
        let devices = inputDevices
        let priorityOrder = settingsManager.inputDevicePriorityOrder
        let devicesByUID = Dictionary(devices.map { ($0.uid, $0) }, uniquingKeysWith: { _, latest in latest })

        var sorted: [AudioDevice] = []
        var seen = Set<String>()
        for uid in priorityOrder {
            if let device = devicesByUID[uid] {
                sorted.append(device)
                seen.insert(uid)
            }
        }

        let remaining = devices
            .filter { !seen.contains($0.uid) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        sorted.append(contentsOf: remaining)

        return sorted
    }

    /// Registers any output devices not yet in the priority list.
    /// Call this when devices change (not from computed properties).
    func registerNewDevicesInPriority() {
        for device in outputDevices {
            settingsManager.ensureDeviceInPriority(device.uid)
        }
        for device in inputDevices {
            settingsManager.ensureInputDeviceInPriority(device.uid)
        }
    }

    /// Returns the highest-priority device that is both connected and alive.
    /// `isDeviceAlive()` is checked internally — callers never need to check separately.
    static func resolveHighestPriority(
        priorityOrder: [String],
        connectedDevices: [AudioDevice],
        excluding: String? = nil,
        isAlive: ((AudioDeviceID) -> Bool)? = nil
    ) -> AudioDevice? {
        let aliveCheck = isAlive ?? { $0.isDeviceAlive() }
        let connected = Dictionary(
            connectedDevices.map { ($0.uid, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        for uid in priorityOrder {
            guard uid != excluding,
                  let device = connected[uid],
                  aliveCheck(device.id) else { continue }
            return device
        }
        // Fallback: any alive connected device not excluded
        return connectedDevices.first {
            $0.uid != excluding && aliveCheck($0.id)
        }
    }

    /// What an output device's connection should do to the system default and to
    /// follows-default app routing. Pure decision so it can be tested in isolation.
    enum ConnectedOutputDefaultAction: Equatable {
        /// Connected device is the highest-priority *connected* device — ensure it is the
        /// system default and re-route follows-default app taps to it. Covers both "not yet
        /// default" and "macOS already auto-switched here", since reEvaluateOutputDefault sets
        /// the default only when it differs and always re-points the taps.
        case ensureHighestPriorityDefault
        /// A lower-priority device that macOS auto-switched to — restore the device the user was on.
        case restorePrevious
        /// Lower-priority device that isn't the current default — leave routing as-is.
        case none
    }

    static func connectedOutputDefaultAction(
        connectedDeviceUID: String,
        highestPriorityConnectedUID: String?,
        currentDefaultUID: String?
    ) -> ConnectedOutputDefaultAction {
        if connectedDeviceUID == highestPriorityConnectedUID {
            return .ensureHighestPriorityDefault
        }
        if connectedDeviceUID == currentDefaultUID {
            return .restorePrevious
        }
        return .none
    }


    init(
        permission: AudioRecordingPermission,
        settingsManager: SettingsManager,
        autoEQProfileManager: AutoEQProfileManager,
        deviceProvider: (any AudioDeviceProviding)? = nil,
        processMonitor: (any AudioProcessMonitoring)? = nil,
        deviceVolumeMonitor: (any DeviceVolumeProviding)? = nil,
        tapFactory: (@MainActor (AudioApp, [String], String?) throws -> any ProcessTapControlling)? = nil,
        isAlive: ((AudioDeviceID) -> Bool)? = nil,
        isProcessRunning: ((AudioObjectID) -> Bool)? = nil,
        currentDate: (() -> Date)? = nil,
        processOutputDeviceUIDs: ((AudioApp) -> Set<String>)? = nil,
        staleCleanupDebounce: Duration = .milliseconds(350),
        staleTapGracePeriod: Duration = .seconds(30),
        healthCheckInterval: Duration = .seconds(2),
        isBluetoothOutput: ((AudioDeviceID) -> Bool)? = nil,
        probeOutputClock: ((AudioDeviceID) async -> OutputClockResult)? = nil,
        stallRecheckInterval: Duration = .seconds(30),
        startMonitorsAutomatically: Bool = true
    ) {
        self.permission = permission
        let manager = settingsManager
        self.settingsManager = manager
        self.appListCoordinator = AppListCoordinator(settingsManager: manager)
        self.autoEQProfileManager = autoEQProfileManager
        self.volumeState = VolumeState(settingsManager: manager)
        self.isAliveCheck = isAlive ?? { $0.isDeviceAlive() }
        self.isProcessRunning = isProcessRunning ?? { $0.readProcessIsRunning() }
        self.currentDate = currentDate ?? { Date() }
        self.processOutputDeviceUIDs = processOutputDeviceUIDs ?? { app in
            Set(app.processObjectIDs
                .flatMap { $0.readProcessOutputDevices() }
                .compactMap { try? $0.readDeviceUID() })
        }
        self.staleCleanupDebounce = staleCleanupDebounce
        self.staleTapGracePeriod = staleTapGracePeriod
        self.startsSystemMonitors = startMonitorsAutomatically
        self.healthCheckInterval = healthCheckInterval
        self.isBluetoothOutput = isBluetoothOutput ?? { [.bluetooth, .bluetoothLE].contains($0.readTransportType()) }
        // An engine without system monitors (unit tests) never runs IO on a real device.
        self.probeOutputClock = probeOutputClock ?? (startMonitorsAutomatically
            ? { await OutputClockProbe.run(on: $0) }
            : { _ in .unavailable })
        self.stallRecheckInterval = stallRecheckInterval

        // If a custom deviceProvider is given, use it directly.
        // Otherwise create a real AudioDeviceMonitor (needed by DeviceVolumeMonitor and default tap factory).
        let realDeviceMonitor: AudioDeviceMonitor?
        if let provider = deviceProvider {
            realDeviceMonitor = provider as? AudioDeviceMonitor
            self.deviceMonitor = provider
        } else {
            let monitor = AudioDeviceMonitor()
            realDeviceMonitor = monitor
            self.deviceMonitor = monitor
        }
        self.processMonitor = processMonitor ?? AudioProcessMonitor()
        self.bluetoothDeviceMonitor = BluetoothDeviceMonitor()

        #if !APP_STORE
        let ddc = DDCController(settingsManager: manager)
        self.ddcController = ddc
        if let dvMonitor = deviceVolumeMonitor {
            self.deviceVolumeMonitor = dvMonitor
        } else {
            guard let realDeviceMonitor else {
                preconditionFailure("AudioEngine: must provide deviceVolumeMonitor when deviceProvider is not AudioDeviceMonitor")
            }
            self.deviceVolumeMonitor = DeviceVolumeMonitor(deviceMonitor: realDeviceMonitor, settingsManager: manager, ddcController: ddc)
        }
        #else
        if let dvMonitor = deviceVolumeMonitor {
            self.deviceVolumeMonitor = dvMonitor
        } else {
            guard let realDeviceMonitor else {
                preconditionFailure("AudioEngine: must provide deviceVolumeMonitor when deviceProvider is not AudioDeviceMonitor")
            }
            self.deviceVolumeMonitor = DeviceVolumeMonitor(deviceMonitor: realDeviceMonitor, settingsManager: manager)
        }
        #endif

        // Tap factory: use provided factory or default to ProcessTapController
        if let factory = tapFactory {
            self.tapFactory = factory
        } else {
            self.tapFactory = { app, deviceUIDs, preferredSource in
                if deviceUIDs.count == 1 {
                    return ProcessTapController(
                        app: app,
                        targetDeviceUID: deviceUIDs[0],
                        deviceMonitor: realDeviceMonitor,
                        preferredTapSourceDeviceUID: preferredSource
                    )
                } else {
                    return ProcessTapController(
                        app: app,
                        targetDeviceUIDs: deviceUIDs,
                        deviceMonitor: realDeviceMonitor,
                        preferredTapSourceDeviceUID: preferredSource
                    )
                }
            }
        }

        outputEchoTracker.onTimeout = { [weak self] _ in
            self?.restoreConfirmedDefault()
        }
        inputEchoTracker.onTimeout = { [weak self] _ in
            guard let self, self.settingsManager.appSettings.lockInputDevice else { return }
            self.restoreLockedInputDevice()
        }

        if startMonitorsAutomatically { installBluetoothWakeObserver() }

        // Wire callbacks — needed for both test and production mode
        wireCallbacks()

        if startMonitorsAutomatically {
            Task { @MainActor [self] in
                if self.permission.status == .authorized {
                    self.processMonitor.start()
                    self.startHealthMonitoring()
                }
                self.deviceMonitor.start()
                self.bluetoothDeviceMonitor.start()

                #if !APP_STORE
                ddc.onProbeCompleted = { [weak self] in
                    self?.deviceVolumeMonitor.refreshAfterDDCProbe()
                    self?.refreshAllTapOutputStates()
                }
                // DDC probing writes to displays over I2C. Some USB-C→HDMI / DP
                // adapters mishandle this and drop the video link. Gate behind a
                // user setting (default on) so affected users can disable it.
                if manager.appSettings.ddcVolumeControlEnabled {
                    ddc.start()
                }
                #endif

                // Start device volume monitor AFTER deviceMonitor.start() populates devices
                self.deviceVolumeMonitor.start()

                self.applyPersistedSettings()
                self.registerNewDevicesInPriority()
                // Seed the confirmed default from whatever macOS has at startup
                self.lastConfirmedDefaultUID = self.deviceVolumeMonitor.defaultDeviceUID
                if manager.appSettings.lockInputDevice || manager.appSettings.bluetoothInputProtection {
                    self.restoreLockedInputDevice()
                }
            }
        }

        // Start process monitor when permission is granted
        if startMonitorsAutomatically && permission.status != .authorized {
            observePermissionGranted()
        }
    }

    private func observePermissionGranted() {
        withObservationTracking {
            _ = self.permission.status
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.permission.status == .authorized {
                    self.processMonitor.start()
                    self.applyPersistedSettings()
                    self.startHealthMonitoring()
                    self.logger.info("Audio capture authorized — process monitor started")
                } else {
                    self.observePermissionGranted()
                }
            }
        }
    }

    /// Wire all event callbacks from monitors to AudioEngine handlers.
    private func wireCallbacks() {
        // Sync device volume changes to taps for VU meter accuracy
        deviceVolumeMonitor.onVolumeChanged = { [weak self] deviceID, newVolume in
            guard let self else { return }
            guard let deviceUID = self.deviceMonitor.outputDevices.first(where: { $0.id == deviceID })?.uid else { return }
            let loudnessEnabled = self.settingsManager.appSettings.loudnessCompensationEnabled
            for (_, tap) in self.taps {
                if tap.currentDeviceUID == deviceUID {
                    tap.currentDeviceVolume = newVolume
                    if tap.currentDeviceUIDs.count == 1,
                       self.outputVolumeBackend(for: deviceID) == .software {
                        tap.volume = self.effectiveVolume(for: tap.app.id, deviceUIDs: tap.currentDeviceUIDs)
                    }
                    self.syncLoudnessCompensation(for: tap, enabled: loudnessEnabled)
                }
            }
        }

        deviceVolumeMonitor.onMuteChanged = { [weak self] deviceID, isMuted in
            guard let self else { return }
            guard let deviceUID = self.deviceMonitor.outputDevices.first(where: { $0.id == deviceID })?.uid else { return }
            for (_, tap) in self.taps {
                if tap.currentDeviceUID == deviceUID {
                    tap.isDeviceMuted = isMuted
                    if tap.currentDeviceUIDs.count == 1,
                       self.outputVolumeBackend(for: deviceID) == .software {
                        tap.volume = self.effectiveVolume(for: tap.app.id, deviceUIDs: tap.currentDeviceUIDs)
                    }
                }
            }
        }

        processMonitor.onAppsChanged = { [weak self] apps in
            // First, so a suspended tap resumes before anything slower runs
            self?.syncTapsWithProcessState()
            self?.releaseCallPassthroughTaps()
            self?.applyPersistedSettings()
            self?.scheduleStaleCleanup()
        }

        // Priority order closures — only for concrete AudioDeviceMonitor
        if let realMonitor = deviceMonitor as? AudioDeviceMonitor {
            realMonitor.outputPriorityOrder = { [weak self] in
                self?.settingsManager.devicePriorityOrder ?? []
            }
            realMonitor.inputPriorityOrder = { [weak self] in
                self?.settingsManager.inputDevicePriorityOrder ?? []
            }
            realMonitor.hidesOutputsOfAbsentDisplays = { [weak self] in
                self?.settingsManager.appSettings.disconnectOutputsOfAbsentDisplays ?? false
            }
            realMonitor.onOutputDeviceFormatChanging = { [weak self] uid in
                self?.prepareTapsForOutputFormatChange(uid: uid)
            }
            realMonitor.onOutputDeviceFormatUnchanged = { [weak self] uid in
                self?.cancelTapsOutputFormatChangePreparation(uid: uid)
            }
            realMonitor.onOutputDeviceFormatChanged = { [weak self] uid in
                Task { @MainActor [weak self] in
                    await self?.handleOutputDeviceFormatChanged(uid: uid)
                }
            }
        }

        // IOBluetooth triggers the Bluetooth permission prompt, so engines that do not start
        // the system monitors (unit tests) never touch the Bluetooth monitor.
        deviceMonitor.onDeviceDisconnected = { [weak self] deviceUID, deviceName in
            guard let self else { return }
            self.handleDeviceDisconnected(deviceUID, name: deviceName)
            // The last software-volume output may have left: a call can go untapped again.
            self.reconcileCallPassthrough()
            if self.startsSystemMonitors { self.bluetoothDeviceMonitor.refresh() }
        }

        deviceMonitor.onDeviceConnected = { [weak self] deviceUID, deviceName in
            guard let self else { return }
            self.handleDeviceConnected(deviceUID, name: deviceName)
            // A software-volume output may have arrived: a call in progress needs its tap back.
            self.reconcileCallPassthrough()
            if self.startsSystemMonitors { self.bluetoothDeviceMonitor.notifyDeviceAppearedInCoreAudio() }
        }

        deviceMonitor.onInputDeviceDisconnected = { [weak self] deviceUID, deviceName in
            self?.logger.info("Input device disconnected: \(deviceName) (\(deviceUID))")
            self?.handleInputDeviceDisconnected(deviceUID)
        }

        deviceMonitor.onInputDeviceConnected = { [weak self] deviceUID, deviceName in
            self?.logger.info("Input device connected: \(deviceName) (\(deviceUID))")
            self?.settingsManager.ensureInputDeviceInPriority(deviceUID)
            self?.handleInputDeviceConnected(deviceUID, name: deviceName)
        }

        deviceVolumeMonitor.onDefaultDeviceChanged = { [weak self] newDefaultUID in
            self?.handleDefaultDeviceChanged(newDefaultUID)
        }

        deviceVolumeMonitor.onDefaultInputDeviceChanged = { [weak self] newDefaultInputUID in
            Task { @MainActor [weak self] in
                self?.handleDefaultInputDeviceChanged(newDefaultInputUID)
            }
        }
    }

    /// Active audio apps that are actively streaming (isRunning=true).
    /// Non-streaming apps are excluded to avoid creating unnecessary taps
    /// that waste CPU on silent identity-processed audio (#245).
    var apps: [AudioApp] {
        processMonitor.activeApps
            .filter { $0.processObjectIDs.contains(where: isProcessRunning) }
    }

    // MARK: - Displayable Apps (Active + Pinned Inactive)

    /// Combined list of active apps and pinned inactive apps for UI display.
    /// Pinned apps appear first (sorted alphabetically), then unpinned active apps (sorted alphabetically).
    var displayableApps: [DisplayableApp] {
        let activeApps = apps
            .filter { !appListCoordinator.isIgnored(identifier: $0.persistenceIdentifier) }
        let activeIdentifiers = Set(activeApps.map { $0.persistenceIdentifier })

        // Get pinned apps that are not currently active
        let pinnedInactiveInfos = appListCoordinator.pinnedAppInfo()
            .filter { !activeIdentifiers.contains($0.persistenceIdentifier) }

        // Pinned active apps (sorted alphabetically)
        let pinnedActive = activeApps
            .filter { appListCoordinator.isPinned(identifier: $0.persistenceIdentifier) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .map { DisplayableApp.active($0) }

        // Pinned inactive apps (sorted alphabetically)
        let pinnedInactive = pinnedInactiveInfos
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
            .map { DisplayableApp.pinnedInactive($0) }

        // Unpinned active apps (sorted alphabetically)
        let unpinnedActive = activeApps
            .filter { !appListCoordinator.isPinned(identifier: $0.persistenceIdentifier) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .map { DisplayableApp.active($0) }

        return pinnedActive + pinnedInactive + unpinnedActive
    }

    // MARK: - Pinning

    /// Pin an active app so it remains visible when inactive.
    func pinApp(_ app: AudioApp) {
        appListCoordinator.pinApp(app)
    }

    /// Unpin an app by its persistence identifier.
    func unpinApp(_ identifier: String) {
        appListCoordinator.unpinApp(identifier)
    }

    /// Check if an app is pinned.
    func isPinned(_ app: AudioApp) -> Bool {
        appListCoordinator.isPinned(app)
    }

    /// Check if an identifier is pinned (for inactive apps).
    func isPinned(identifier: String) -> Bool {
        appListCoordinator.isPinned(identifier: identifier)
    }

    // MARK: - Ignored Apps

    /// Hide an active app so FineTune ignores it entirely. Persists the ignore,
    /// then tears down the live tap so audio returns to natural volume.
    func ignoreApp(_ app: AudioApp) {
        appListCoordinator.recordIgnore(app)

        if let tap = taps.removeValue(forKey: app.id) {
            tap.invalidate()
        }
        appDeviceRouting.removeValue(forKey: app.id)
        followsDefault.remove(app.id)
        appliedPIDs.remove(app.id)
    }

    // MARK: - Call Passthrough

    /// True when this app should be left untapped because it is actively
    /// capturing audio input (i.e. on a call) and call passthrough is enabled.
    ///
    /// Tapping a call app re-renders its output through the aggregate device
    /// with added latency, so what reaches the speaker no longer matches the
    /// reference signal macOS's acoustic echo canceller was handed. The AEC
    /// can't subtract what it can't predict: the far end hears themselves and
    /// the OS ducks the call output to contain feedback (#113, #404). Unlike
    /// a bundle-ID exclusion list, `isRunningInput` detects any current or
    /// future call app with no list to maintain.
    ///
    /// Not applied while a software-volume output (e.g. HDMI/DisplayPort without DDC) is
    /// connected: there FineTune's tap *is* the device volume, and an untapped call would
    /// play at full scale regardless of the volume setting.
    private func isCallPassthrough(_ app: AudioApp) -> Bool {
        settingsManager.appSettings.callPassthroughEnabled && app.isRunningInput
            && !softwareVolumeOutputIsConnected
    }

    /// Whether an untapped app could play to an output without its own volume control.
    ///
    /// This asks about every connected output, not about the one FineTune would route the
    /// app to. An untapped app is out of FineTune's hands: it plays to the system default
    /// or to the device chosen in its own speaker menu, as call apps offer, and it can change
    /// that at any moment. Looking at FineTune's routing let a call play on a TV at full
    /// scale, with the volume keys doing nothing, whenever the routing named a device with
    /// hardware volume: the app set to the TV with the Mac's default on the speakers, or the
    /// default moved to the TV after the call began.
    private var softwareVolumeOutputIsConnected: Bool {
        deviceMonitor.outputDevices.contains { outputVolumeBackend(for: $0.id) == .software }
    }

    /// Releases live taps for apps that started capturing input, mirroring the
    /// teardown in `ignoreApp()` minus persistence. Routing state is kept so
    /// the app re-taps onto the same device after the call; clearing
    /// `appliedPIDs` lets `applyPersistedSettings()` re-provision it.
    private func releaseCallPassthroughTaps() {
        guard settingsManager.appSettings.callPassthroughEnabled else { return }
        // All present apps, not just streaming ones: a call app can capture input while
        // its output is silent, and its (possibly suspended) tap must still be released.
        for app in processMonitor.activeApps where isCallPassthrough(app) {
            guard let tap = taps.removeValue(forKey: app.id) else { continue }
            tap.invalidate()
            appliedPIDs.remove(app.id)
            logger.info("Call passthrough: released tap for \(app.name) while it captures input")
        }
    }

    /// Re-evaluates call passthrough after the user toggles the setting:
    /// releases taps for in-call apps when enabling, or re-provisions them
    /// when disabling.
    func reconcileCallPassthrough() {
        releaseCallPassthroughTaps()
        applyPersistedSettings()
    }

    /// Unhide an app by its persistence identifier.
    /// Immediately creates a tap if the app is currently running.
    func unignoreApp(_ identifier: String) {
        appListCoordinator.clearIgnore(identifier)
        applyPersistedSettings()
    }

    /// Check if an identifier is hidden.
    func isIgnored(identifier: String) -> Bool {
        appListCoordinator.isIgnored(identifier: identifier)
    }

    // MARK: - Inactive App Settings (by persistence identifier)

    func getVolumeForInactive(identifier: String) -> Float {
        appListCoordinator.getVolumeForInactive(identifier: identifier)
    }

    func setVolumeForInactive(identifier: String, to volume: Float) {
        appListCoordinator.setVolumeForInactive(identifier: identifier, to: volume)
    }

    func getBoostForInactive(identifier: String) -> BoostLevel {
        appListCoordinator.getBoostForInactive(identifier: identifier)
    }

    func setBoostForInactive(identifier: String, to boost: BoostLevel) {
        appListCoordinator.setBoostForInactive(identifier: identifier, to: boost)
    }

    func getMuteForInactive(identifier: String) -> Bool {
        appListCoordinator.getMuteForInactive(identifier: identifier)
    }

    func setMuteForInactive(identifier: String, to muted: Bool) {
        appListCoordinator.setMuteForInactive(identifier: identifier, to: muted)
    }

    func getEQSettingsForInactive(identifier: String) -> EQSettings {
        appListCoordinator.getEQSettingsForInactive(identifier: identifier)
    }

    func setEQSettingsForInactive(_ settings: EQSettings, identifier: String) {
        appListCoordinator.setEQSettingsForInactive(settings, identifier: identifier)
    }

    func getDeviceRoutingForInactive(identifier: String) -> String? {
        appListCoordinator.getDeviceRoutingForInactive(identifier: identifier)
    }

    func setDeviceRoutingForInactive(identifier: String, deviceUID: String?) {
        appListCoordinator.setDeviceRoutingForInactive(identifier: identifier, deviceUID: deviceUID)
    }

    func isFollowingDefaultForInactive(identifier: String) -> Bool {
        appListCoordinator.isFollowingDefaultForInactive(identifier: identifier)
    }

    func getDeviceSelectionModeForInactive(identifier: String) -> DeviceSelectionMode {
        appListCoordinator.getDeviceSelectionModeForInactive(identifier: identifier)
    }

    func setDeviceSelectionModeForInactive(identifier: String, to mode: DeviceSelectionMode) {
        appListCoordinator.setDeviceSelectionModeForInactive(identifier: identifier, to: mode)
    }

    func getSelectedDeviceUIDsForInactive(identifier: String) -> Set<String> {
        appListCoordinator.getSelectedDeviceUIDsForInactive(identifier: identifier)
    }

    func setSelectedDeviceUIDsForInactive(identifier: String, to uids: Set<String>) {
        appListCoordinator.setSelectedDeviceUIDsForInactive(identifier: identifier, to: uids)
    }

    /// Audio levels for all active apps (for VU meter visualization)
    /// Returns a dictionary mapping PID to peak audio level (0-1)
    var audioLevels: [pid_t: Float] {
        var levels: [pid_t: Float] = [:]
        for (pid, tap) in taps {
            levels[pid] = tap.audioLevel
        }
        return levels
    }

    /// Get audio level for a specific app
    func getAudioLevel(for app: AudioApp) -> Float {
        taps[app.id]?.audioLevel ?? 0.0
    }

    func start() {
        installBluetoothWakeObserver()
        // Monitors have internal guards against double-starting
        if permission.status == .authorized {
            processMonitor.start()
        }
        deviceMonitor.start()
        applyPersistedSettings()
        if permission.status == .authorized {
            startHealthMonitoring()
        }

        // Restore locked input device if feature is enabled
        if settingsManager.appSettings.lockInputDevice || settingsManager.appSettings.bluetoothInputProtection {
            restoreLockedInputDevice()
        }

        logger.info("AudioEngine started")
    }

    func stop() {
        bluetoothGuardRetry?.cancel()
        bluetoothGuardRetry = nil
        if let observer = bluetoothWakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            bluetoothWakeObserver = nil
        }
        healthMonitoringEnabled = false
        stopHealthMonitor()
        processMonitor.stop()
        deviceMonitor.stop()
        for tap in taps.values {
            tap.invalidate()
        }
        taps.removeAll()
        logger.info("AudioEngine stopped")
    }

    /// Explicit shutdown for app termination. Ensures all listeners are cleaned up.
    /// Call from applicationWillTerminate or equivalent lifecycle hook.
    /// Note: For menu bar apps, process exit cleans up resources anyway, so this is optional.
    func shutdown() {
        stop()
        deviceVolumeMonitor.stop()
        logger.info("AudioEngine shutdown complete")
    }

    // MARK: - Settings Reset

    /// Resets all persisted settings and synchronizes in-memory engine state.
    /// Active taps are kept alive but reverted to defaults (unity volume, unmuted, flat EQ).
    func handleSettingsReset() {
        // 1. Clear persisted state
        settingsManager.resetAllSettings()

        // 2. Clear in-memory routing and tracking state
        appliedPIDs.removeAll()
        appDeviceRouting.removeAll()
        followsDefault.removeAll()

        // 3. Clear cached per-app audio state
        volumeState.resetAll()

        // 4. Refresh output state caches so software-backed devices reset to defaults.
        deviceVolumeMonitor.refreshOutputDeviceStates()

        // 5. Push defaults to all active taps
        for tap in taps.values {
            applyTapOutputState(to: tap, for: tap.app.id, deviceUIDs: tap.currentDeviceUIDs)
            tap.updateEQSettings(.flat)
            tap.updateAutoEQProfile(nil)
            syncLoudnessCompensation(for: tap, enabled: false)
        }

        // 6. Re-apply from clean settings (re-establishes routing to system default)
        applyPersistedSettings()

        logger.info("Settings reset: engine state synchronized")
    }

    func setVolume(for app: AudioApp, to volume: Float) {
        volumeState.setVolume(for: app.id, to: volume, identifier: app.persistenceIdentifier)
        if let deviceUID = appDeviceRouting[app.id] {
            ensureTapExists(for: app, deviceUID: deviceUID)
        }
        if let tap = taps[app.id] {
            tap.volume = effectiveVolume(for: app.id, deviceUIDs: tap.currentDeviceUIDs)
            if settingsManager.appSettings.loudnessCompensationEnabled {
                syncLoudnessCompensation(for: tap, enabled: true)
            }
        }
    }

    func getVolume(for app: AudioApp) -> Float {
        volumeState.getVolume(for: app.id)
    }

    // MARK: - Boost

    func setBoost(for app: AudioApp, to boost: BoostLevel) {
        volumeState.setBoost(for: app.id, to: boost, identifier: app.persistenceIdentifier)
        if let tap = taps[app.id] {
            tap.volume = effectiveVolume(for: app.id, deviceUIDs: tap.currentDeviceUIDs)
            // Boost changes the digital gain (headroom) but not the listening level.
            if settingsManager.appSettings.loudnessCompensationEnabled {
                syncLoudnessCompensation(for: tap, enabled: true)
            }
        }
    }

    func getBoost(for app: AudioApp) -> BoostLevel {
        volumeState.getBoost(for: app.id)
    }

    /// Effective gain for ProcessTapController: app volume × boost, plus optional
    /// single-device software output gain for software-backed devices.
    /// Single-device-routed apps on `.software`-backed devices always receive the
    /// device's software gain; multi-destination routing keeps `appGain` alone
    /// because per-device software gain has no unambiguous meaning across fan-out.
    private func effectiveVolume(for pid: pid_t, deviceUIDs: [String]? = nil) -> Float {
        let appGain = volumeState.getVolume(for: pid) * volumeState.getBoost(for: pid).rawValue

        guard let resolvedUIDs = deviceUIDs, resolvedUIDs.count == 1,
              let primaryUID = resolvedUIDs.first,
              let device = deviceMonitor.device(for: primaryUID),
              outputVolumeBackend(for: device.id) == .software else {
            return appGain
        }

        return appGain * deviceVolumeMonitor.outputProcessingGain(for: device.id)
    }

    /// Estimated listening level for loudness compensation: device volume × per-app slider.
    /// Does not include boost (intentional amplification beyond reference).
    /// The compensator's phon estimation clamps to [0,1] so values > 1 are treated as reference.
    private func effectiveLoudnessVolume(for tap: any ProcessTapControlling) -> Float {
        tap.currentDeviceVolume * volumeState.getVolume(for: tap.app.id)
    }

    /// Linear gain already applied inside the tap before the loudness compensator —
    /// the digital headroom its boost may consume. This is `tap.volume`, i.e. the
    /// `effectiveVolume(for:deviceUIDs:)` result (app volume × boost × software device
    /// gain). Hardware/DDC device volume acts after the DSP and is deliberately absent.
    private func loudnessDigitalGain(for tap: any ProcessTapControlling) -> Float {
        tap.volume
    }

    /// Push both loudness inputs (listening level and digital headroom) to a tap.
    private func syncLoudnessCompensation(for tap: any ProcessTapControlling, enabled: Bool) {
        tap.updateLoudnessCompensation(
            listeningVolume: effectiveLoudnessVolume(for: tap),
            digitalGain: loudnessDigitalGain(for: tap),
            enabled: enabled
        )
    }

    private func applyTapOutputState(to tap: any ProcessTapControlling, for pid: pid_t, deviceUIDs: [String]? = nil) {
        let resolvedUIDs = deviceUIDs ?? tap.currentDeviceUIDs
        tap.volume = effectiveVolume(for: pid, deviceUIDs: resolvedUIDs)
        tap.isMuted = volumeState.getMute(for: pid)

        if let primaryUID = resolvedUIDs.first,
           let device = deviceMonitor.device(for: primaryUID) {
            tap.currentDeviceVolume = deviceVolumeMonitor.volumes[device.id] ?? 1.0
            tap.isDeviceMuted = deviceVolumeMonitor.muteStates[device.id] ?? false
        } else {
            tap.currentDeviceVolume = 1.0
            tap.isDeviceMuted = false
        }

        // Device/routing changes alter both the listening level (device volume) and the
        // digital gain (software device gain), so refresh loudness compensation. Only for
        // registered (activated) taps: during creation this runs before activate(initial:),
        // and TapInitialState carries the values instead.
        if taps[pid] != nil, settingsManager.appSettings.loudnessCompensationEnabled {
            syncLoudnessCompensation(for: tap, enabled: true)
        }

        // A device switch may have resumed a suspended tap
        if taps[pid] != nil { ensureHealthMonitorRunning() }
    }

    private func refreshAllTapOutputStates() {
        for tap in taps.values {
            applyTapOutputState(to: tap, for: tap.app.id, deviceUIDs: tap.currentDeviceUIDs)
        }
    }

    func toggleMute(for app: AudioApp) {
        let current = volumeState.getMute(for: app.id)
        setMute(for: app, to: !current)
    }

    func currentVolume(for app: AudioApp) -> Float {
        volumeState.getVolume(for: app.id)
    }

    func isMuted(for app: AudioApp) -> Bool {
        volumeState.getMute(for: app.id)
    }

    func isAudibleNow(bundleID: String) -> Bool {
        guard let app = apps.first(where: { $0.bundleID == bundleID }) else {
            return false
        }
        return app.processObjectIDs.contains(where: isProcessRunning)
    }

    func setMute(for app: AudioApp, to muted: Bool) {
        volumeState.setMute(for: app.id, to: muted, identifier: app.persistenceIdentifier)
        taps[app.id]?.isMuted = muted
    }

    func getMute(for app: AudioApp) -> Bool {
        volumeState.getMute(for: app.id)
    }

    /// Update EQ settings for an app
    func setEQSettings(_ settings: EQSettings, for app: AudioApp) {
        guard let tap = taps[app.id] else { return }
        tap.updateEQSettings(settings)
        settingsManager.setEQSettings(settings, for: app.persistenceIdentifier)
    }

    /// Get EQ settings for an app
    func getEQSettings(for app: AudioApp) -> EQSettings {
        return settingsManager.getEQSettings(for: app.persistenceIdentifier)
    }

    // MARK: - Per-Device AutoEQ

    func getAutoEQProfile(for deviceUID: String) -> AutoEQProfile? {
        guard let selection = settingsManager.getAutoEQSelection(for: deviceUID) else { return nil }
        return autoEQProfileManager.profile(for: selection.profileID)
    }

    func setAutoEQProfile(for deviceUID: String, profileID: String?) {
        if let profileID {
            settingsManager.setAutoEQSelection(for: deviceUID, to: AutoEQSelection(profileID: profileID, isEnabled: true))
        } else {
            settingsManager.setAutoEQSelection(for: deviceUID, to: nil)
        }
        applyAutoEQToTaps(for: deviceUID)
    }

    func setAutoEQEnabled(for deviceUID: String, enabled: Bool) {
        guard var selection = settingsManager.getAutoEQSelection(for: deviceUID) else { return }
        selection.isEnabled = enabled
        settingsManager.setAutoEQSelection(for: deviceUID, to: selection)
        applyAutoEQToTaps(for: deviceUID)
    }

    func getAutoEQSelection(for deviceUID: String) -> AutoEQSelection? {
        settingsManager.getAutoEQSelection(for: deviceUID)
    }

    var autoEQPreampEnabled: Bool {
        settingsManager.autoEQPreampEnabled
    }

    func setAutoEQPreampEnabled(_ enabled: Bool) {
        settingsManager.autoEQPreampEnabled = enabled
        for tap in taps.values {
            tap.setAutoEQPreampEnabled(enabled)
        }
    }

    func setLoudnessCompensationEnabled(_ enabled: Bool) {
        for tap in taps.values {
            syncLoudnessCompensation(for: tap, enabled: enabled)
        }
    }

    func setLoudnessEqualizationEnabled(_ enabled: Bool) {
        var settings = LoudnessEqualizerSettings()
        settings.enabled = enabled
        for tap in taps.values {
            tap.updateLoudnessEqualization(settings)
        }
    }

    #if !APP_STORE
    /// Starts or stops DDC/CI monitor-volume probing at runtime when the user
    /// toggles the setting. Stopping halts all I2C writes to displays — the fix
    /// for adapters that blank the screen when probed. Starting requires a relaunch
    /// to take full effect for displays that were skipped at launch.
    func setDDCVolumeControlEnabled(_ enabled: Bool) {
        if enabled {
            ddcController.start()
        } else {
            ddcController.stop()
        }
    }
    #endif

    /// Applies a change of "Disconnect Outputs of Switched-Off Displays": the monitor re-reads
    /// the device list, so affected outputs leave or return through the usual callbacks.
    func displayOutputSettingChanged() {
        (deviceMonitor as? AudioDeviceMonitor)?.displayOutputSettingChanged()
    }

    /// Apply AutoEQ profile to all taps currently routed to the given device.
    private func applyAutoEQToTaps(for deviceUID: String) {
        for tap in taps.values {
            guard tap.currentDeviceUID == deviceUID else { continue }
            applyAutoEQToTap(tap)
        }
    }

    /// Synchronous in-memory AutoEQ profile lookup. nil = not yet cached.
    private func autoEQProfileForActivation(deviceUID: String) -> AutoEQProfile? {
        guard let device = deviceMonitor.device(for: deviceUID), device.supportsAutoEQ else { return nil }
        guard let selection = settingsManager.getAutoEQSelection(for: deviceUID), selection.isEnabled else { return nil }
        return autoEQProfileManager.profile(for: selection.profileID)
    }

    private func tapInitialState(forApp app: AudioApp, primaryDeviceUID: String, deviceVolume: Float, digitalGain: Float) -> TapInitialState {
        var loudnessEqSettings = LoudnessEqualizerSettings()
        loudnessEqSettings.enabled = settingsManager.appSettings.loudnessEqualizationEnabled
        return TapInitialState(
            eqSettings: settingsManager.getEQSettings(for: app.persistenceIdentifier),
            autoEQProfile: autoEQProfileForActivation(deviceUID: primaryDeviceUID),
            autoEQPreampEnabled: settingsManager.autoEQPreampEnabled,
            loudnessVolume: deviceVolume * volumeState.getVolume(for: app.id),
            loudnessDigitalGain: digitalGain,
            loudnessCompensationEnabled: settingsManager.appSettings.loudnessCompensationEnabled,
            loudnessEqualizerSettings: loudnessEqSettings
        )
    }

    /// Skips AutoEQ entirely for devices that don't support it (speakers, HDMI, etc.).
    /// If the profile isn't loaded yet, triggers an async fetch and applies when ready.
    private func applyAutoEQToTap(_ tap: any ProcessTapControlling) {
        guard let deviceUID = tap.currentDeviceUID else { return }

        // Skip AutoEQ for non-headphone devices (or if device not found in monitor)
        guard let device = deviceMonitor.device(for: deviceUID) else {
            logger.debug("AutoEQ skip for \(tap.app.name): device \(deviceUID) not found in monitor")
            return
        }
        guard device.supportsAutoEQ else {
            tap.updateAutoEQProfile(nil)
            logger.debug("AutoEQ skip for \(tap.app.name): \(device.name) doesn't support AutoEQ")
            return
        }

        guard let selection = settingsManager.getAutoEQSelection(for: deviceUID),
              selection.isEnabled else {
            tap.updateAutoEQProfile(nil)
            logger.debug("AutoEQ skip for \(tap.app.name): no selection or disabled for \(device.name)")
            return
        }

        // Try in-memory first (instant)
        if let profile = autoEQProfileManager.profile(for: selection.profileID) {
            tap.updateAutoEQProfile(profile)
            return
        }

        // Profile not loaded yet — fetch asynchronously
        tap.updateAutoEQProfile(nil)
        Task { @MainActor in
            guard let profile = await autoEQProfileManager.resolveProfile(for: selection.profileID) else { return }
            // Verify tap still exists and is still routed to the same device
            guard tap.currentDeviceUID == deviceUID else { return }
            guard let latestSelection = settingsManager.getAutoEQSelection(for: deviceUID),
                  latestSelection.profileID == selection.profileID,
                  latestSelection.isEnabled else { return }
            tap.updateAutoEQProfile(profile)
        }
    }

    /// Sets the system default output device, routes followsDefault apps, and registers
    /// an echo so the resulting CoreAudio callback is consumed rather than treated as
    /// an external change.
    /// UI code should call this instead of `deviceVolumeMonitor.setDefaultDevice` directly.
    @discardableResult
    func setDefaultOutputDevice(_ deviceID: AudioDeviceID) -> Bool {
        guard deviceVolumeMonitor.setDefaultDevice(deviceID) else { return false }
        if let uid = deviceMonitor.outputDevices.first(where: { $0.id == deviceID })?.uid {
            outputEchoTracker.increment(uid)
            lastConfirmedDefaultUID = uid
            routeFollowsDefaultApps(to: uid)
        }
        return true
    }

    /// Sets the output device for an app.
    /// - Parameters:
    ///   - app: The app to route
    ///   - deviceUID: The device UID to route to, or nil to follow system default
    func setDevice(for app: AudioApp, deviceUID: String?) {
        if let deviceUID = deviceUID {
            // Explicit device selection - stop following default
            followsDefault.remove(app.id)
            // Defensive: re-persist routing even if in-memory state matches,
            // to guard against settings file corruption or incomplete prior writes
            settingsManager.setDeviceRouting(for: app.persistenceIdentifier, deviceUID: deviceUID)

            // If transitioning from follows-default to explicit and tap has a stream-specific
            // source, refresh to mixdown so it won't go stale when the default changes later.
            if let tap = taps[app.id], tap.tapSourceDeviceUID != nil {
                Task {
                    do {
                        try await tap.refreshTapSource(nil)
                        self.applyTapOutputState(to: tap, for: app.id)
                    } catch {
                        self.logger.error("Failed to refresh tap source for \(app.name): \(error)")
                    }
                }
            }

            guard appDeviceRouting[app.id] != deviceUID else { return }
            appDeviceRouting[app.id] = deviceUID
        } else {
            // "System Audio" selected - follow default
            followsDefault.insert(app.id)
            settingsManager.setFollowDefault(for: app.persistenceIdentifier)

            // Route to current default (if available)
            guard let defaultUID = deviceVolumeMonitor.defaultDeviceUID else {
                // No default available yet - routing will happen when default becomes available
                // via handleDefaultDeviceChanged callback
                logger.warning("No default device available for \(app.name), will route when available")
                return
            }
            guard appDeviceRouting[app.id] != defaultUID else { return }
            appDeviceRouting[app.id] = defaultUID
        }

        // Switch tap if needed
        guard let targetUID = appDeviceRouting[app.id] else { return }
        let preferredTapSourceUID = preferredTapSourceDeviceUID(for: app, outputUIDs: [targetUID], isFollowsDefault: followsDefault.contains(app.id))
        if let tap = taps[app.id] {
            Task { [weak self] in
                guard let self else { return }
                do {
                    let profile = self.autoEQProfileForActivation(deviceUID: targetUID)
                    try await tap.switchDevice(to: targetUID, preferredTapSourceDeviceUID: preferredTapSourceUID, destinationVolume: self.effectiveVolume(for: app.id, deviceUIDs: [targetUID]), autoEQProfile: profile)
                    self.applyTapOutputState(to: tap, for: app.id, deviceUIDs: [targetUID])
                    if profile == nil { self.applyAutoEQToTap(tap) }
                    self.logger.debug("Switched \(app.name) to device: \(targetUID)")
                } catch {
                    self.logger.error("Failed to switch device for \(app.name): \(error.localizedDescription)")
                }
            }
        } else {
            ensureTapExists(for: app, deviceUID: targetUID)
        }
    }

    func getDeviceUID(for app: AudioApp) -> String? {
        appDeviceRouting[app.id]
    }

    /// Returns true if the app follows system default device
    func isFollowingDefault(for app: AudioApp) -> Bool {
        followsDefault.contains(app.id)
    }

    // MARK: - Multi-Device Selection

    /// Gets the device selection mode for an app
    func getDeviceSelectionMode(for app: AudioApp) -> DeviceSelectionMode {
        volumeState.getDeviceSelectionMode(for: app.id)
    }

    /// Sets the device selection mode for an app.
    /// Triggers tap reconfiguration when mode changes.
    func setDeviceSelectionMode(for app: AudioApp, to mode: DeviceSelectionMode) {
        let previousMode = volumeState.getDeviceSelectionMode(for: app.id)
        volumeState.setDeviceSelectionMode(for: app.id, to: mode, identifier: app.persistenceIdentifier)

        guard previousMode != mode else { return }

        Task {
            await updateTapForCurrentMode(for: app)
        }
    }

    /// Gets the selected device UIDs for multi-mode
    func getSelectedDeviceUIDs(for app: AudioApp) -> Set<String> {
        volumeState.getSelectedDeviceUIDs(for: app.id)
    }

    /// Sets the selected device UIDs for multi-mode.
    /// Triggers tap reconfiguration when in multi mode.
    func setSelectedDeviceUIDs(for app: AudioApp, to uids: Set<String>) {
        let previousUIDs = volumeState.getSelectedDeviceUIDs(for: app.id)
        volumeState.setSelectedDeviceUIDs(for: app.id, to: uids, identifier: app.persistenceIdentifier)

        guard previousUIDs != uids,
              getDeviceSelectionMode(for: app) == .multi else { return }

        Task {
            await updateTapForCurrentMode(for: app)
        }
    }

    /// Updates tap configuration based on current mode and selected devices
    private func updateTapForCurrentMode(for app: AudioApp) async {
        let mode = getDeviceSelectionMode(for: app)

        let deviceUIDs: [String]
        switch mode {
        case .single:
            if isFollowingDefault(for: app), let defaultUID = deviceVolumeMonitor.defaultDeviceUID {
                deviceUIDs = [defaultUID]
            } else if let deviceUID = appDeviceRouting[app.id] {
                deviceUIDs = [deviceUID]
            } else if let defaultUID = deviceVolumeMonitor.defaultDeviceUID {
                deviceUIDs = [defaultUID]
            } else {
                logger.warning("No device available for \(app.name) in single mode")
                return
            }

        case .multi:
            let selectedUIDs = getSelectedDeviceUIDs(for: app).sorted()
            if selectedUIDs.isEmpty {
                return
            }
            deviceUIDs = selectedUIDs
        }

        // Update or create tap with the device set
        if let tap = taps[app.id] {
            // Tap exists - update devices
            if tap.currentDeviceUIDs != deviceUIDs {
                do {
                    let preferredTapSourceUID = preferredTapSourceDeviceUID(for: app, outputUIDs: deviceUIDs, isFollowsDefault: followsDefault.contains(app.id))
                    let profile = autoEQProfileForActivation(deviceUID: deviceUIDs.first ?? "")
                    try await tap.updateDevices(to: deviceUIDs, preferredTapSourceDeviceUID: preferredTapSourceUID, destinationVolume: self.effectiveVolume(for: app.id, deviceUIDs: deviceUIDs), autoEQProfile: profile)
                    applyTapOutputState(to: tap, for: app.id, deviceUIDs: deviceUIDs)
                    if profile == nil { applyAutoEQToTap(tap) }
                    logger.debug("Updated \(app.name) to \(deviceUIDs.count) device(s)")
                } catch {
                    logger.error("Failed to update devices for \(app.name): \(error.localizedDescription)")
                }
            }
        } else {
            // No tap exists - create one
            ensureTapWithDevices(for: app, deviceUIDs: deviceUIDs)
        }
    }

    /// Creates a tap with the specified device UIDs
    private func ensureTapWithDevices(for app: AudioApp, deviceUIDs: [String]) {
        guard !deviceUIDs.isEmpty else { return }
        guard taps[app.id] == nil else { return }
        guard permission.status == .authorized else { return }
        guard !isCallPassthrough(app) else { return }

        let preferredTapSourceUID = preferredTapSourceDeviceUID(for: app, outputUIDs: deviceUIDs, isFollowsDefault: followsDefault.contains(app.id))
        do {
            let tap = try tapFactory(app, deviceUIDs, preferredTapSourceUID)
            applyTapOutputState(to: tap, for: app.id, deviceUIDs: deviceUIDs)

            let initial = tapInitialState(
                forApp: app,
                primaryDeviceUID: deviceUIDs[0],
                deviceVolume: tap.currentDeviceVolume,
                digitalGain: tap.volume
            )
            try tap.activate(initial: initial)
            taps[app.id] = tap
            ensureHealthMonitorRunning()

            // Catalog AutoEQ may not have been cached yet — kick off async resolve.
            if initial.autoEQProfile == nil {
                applyAutoEQToTap(tap)
            }

            logger.debug("Created tap for \(app.name) on \(deviceUIDs.count) device(s)")
        } catch {
            logger.error("Failed to create tap for \(app.name): \(error.localizedDescription)")
        }
    }

    func applyPersistedSettings() {
        guard permission.status == .authorized else { return }

        // Warm the AutoEQ cache for every (app, device) selection so that subsequent
        // tap activations can apply correction synchronously inside activate(initial:)
        // instead of falling back to the async resolve path. Imported profiles are
        // already loaded by AutoEQProfileManager.init.
        let selectedProfileIDs: Set<String> = Set(apps.compactMap { app -> String? in
            let deviceUID = appDeviceRouting[app.id] ?? deviceVolumeMonitor.defaultDeviceUID
            guard let deviceUID, let selection = settingsManager.getAutoEQSelection(for: deviceUID) else { return nil }
            return selection.isEnabled ? selection.profileID : nil
        })
        let manager = autoEQProfileManager
        Task { @MainActor in
            for id in selectedProfileIDs where manager.profile(for: id) == nil {
                _ = await manager.resolveProfile(for: id)
            }
        }

        for app in apps {
            guard !appliedPIDs.contains(app.id) else { continue }
            guard !settingsManager.isIgnored(app.persistenceIdentifier) else { continue }
            // Call passthrough: leave apps capturing input untapped for the
            // duration of the call. releaseCallPassthroughTaps() cleared
            // appliedPIDs, so the tap is re-provisioned here once input stops.
            guard !isCallPassthrough(app) else { continue }

            // Load saved device selection mode (single vs multi)
            let savedMode = volumeState.loadSavedDeviceSelectionMode(for: app.id, identifier: app.persistenceIdentifier)
            let mode = savedMode ?? .single

            // Load saved volume, mute, and boost state
            let savedVolume = volumeState.loadSavedVolume(for: app.id, identifier: app.persistenceIdentifier)
            let savedMute = volumeState.loadSavedMute(for: app.id, identifier: app.persistenceIdentifier)
            _ = volumeState.loadSavedBoost(for: app.id, identifier: app.persistenceIdentifier)

            // Handle multi-device mode
            if mode == .multi {
                if let savedUIDs = volumeState.loadSavedSelectedDeviceUIDs(for: app.id, identifier: app.persistenceIdentifier),
                   !savedUIDs.isEmpty {
                    // Filter to currently available devices, maintaining deterministic order
                    let availableUIDs = savedUIDs.filter { deviceMonitor.device(for: $0) != nil }
                        .sorted()  // Deterministic ordering
                    if !availableUIDs.isEmpty {
                        logger.debug("Restoring multi-device mode for \(app.name) with \(availableUIDs.count) device(s)")
                        ensureTapWithDevices(for: app, deviceUIDs: availableUIDs)

                        // Mark as applied if tap created successfully
                        guard taps[app.id] != nil else { continue }
                        // Set primary device routing so the UI row renders
                        appDeviceRouting[app.id] = availableUIDs[0]
                        appliedPIDs.insert(app.id)

                        // Apply volume (with boost) and mute
                        if savedVolume != nil {
                            if let tap = taps[app.id] {
                                applyTapOutputState(to: tap, for: app.id, deviceUIDs: availableUIDs)
                            }
                        }
                        if let muted = savedMute, muted {
                            taps[app.id]?.isMuted = true
                        }
                        continue  // Skip single-device path
                    }
                    // All saved devices unavailable - fall through to single-device mode
                    logger.debug("All multi-mode devices unavailable for \(app.name), falling back to single mode")
                }
            }

            // Single-device mode (or multi-mode fallback)
            let deviceUID: String
            if settingsManager.isFollowingDefault(for: app.persistenceIdentifier) {
                // App follows system default (new app or explicitly set to follow)
                followsDefault.insert(app.id)
                guard let defaultUID = deviceVolumeMonitor.defaultDeviceUID else {
                    logger.warning("No default device available for \(app.name), deferring setup")
                    continue
                }
                deviceUID = defaultUID
                logger.debug("App \(app.name) follows system default: \(deviceUID)")
            } else if let savedDeviceUID = settingsManager.getDeviceRouting(for: app.persistenceIdentifier),
                      deviceMonitor.device(for: savedDeviceUID) != nil {
                // Explicit device routing exists and device is available
                deviceUID = savedDeviceUID
                logger.debug("Applying saved device routing to \(app.name): \(deviceUID)")
            } else {
                // Saved device temporarily unavailable: fall back to system default for now
                // Don't persist - keep original device preference for when it reconnects
                followsDefault.insert(app.id)
                guard let defaultUID = deviceVolumeMonitor.defaultDeviceUID else {
                    logger.warning("No default device for \(app.name), deferring setup")
                    continue
                }
                deviceUID = defaultUID
                logger.debug("App \(app.name) device temporarily unavailable, using default: \(deviceUID)")
            }
            appDeviceRouting[app.id] = deviceUID

            // If a tap already exists but is on the wrong device (e.g., app reappeared
            // after the default changed while it was absent), switch it.
            if let existingTap = taps[app.id], existingTap.currentDeviceUIDs != [deviceUID] {
                let preferredSource = preferredTapSourceDeviceUID(for: app, outputUIDs: [deviceUID], isFollowsDefault: followsDefault.contains(app.id))
                Task { [weak self] in
                    guard let self else { return }
                    do {
                        let profile = self.autoEQProfileForActivation(deviceUID: deviceUID)
                        try await existingTap.switchDevice(to: deviceUID, preferredTapSourceDeviceUID: preferredSource, destinationVolume: effectiveVolume(for: app.id, deviceUIDs: [deviceUID]), autoEQProfile: profile)
                        self.applyTapOutputState(to: existingTap, for: app.id, deviceUIDs: [deviceUID])
                        if profile == nil { self.applyAutoEQToTap(existingTap) }
                    } catch {
                        self.logger.error("Failed to re-route \(app.name) to \(deviceUID): \(error.localizedDescription)")
                    }
                }
                appliedPIDs.insert(app.id)
                continue
            }

            // Always create tap for audio apps (always-on strategy)
            ensureTapExists(for: app, deviceUID: deviceUID)

            // Only mark as applied if tap was successfully created
            // This allows retry on next applyPersistedSettings() call if tap failed
            guard taps[app.id] != nil else { continue }
            appliedPIDs.insert(app.id)

            if savedVolume != nil {
                let effective = effectiveVolume(for: app.id, deviceUIDs: [deviceUID])
                let displayPercent = Int(effective * 100)
                logger.debug("Applying saved volume \(displayPercent)% (with boost) to \(app.name)")
                taps[app.id]?.volume = effective
            }

            if let muted = savedMute, muted {
                logger.debug("Applying saved mute state to \(app.name)")
                taps[app.id]?.isMuted = true
            }
        }
    }

    private func ensureTapExists(for app: AudioApp, deviceUID: String) {
        guard taps[app.id] == nil else { return }
        guard permission.status == .authorized else { return }
        guard !isCallPassthrough(app) else { return }

        let preferredTapSourceUID = preferredTapSourceDeviceUID(for: app, outputUIDs: [deviceUID], isFollowsDefault: followsDefault.contains(app.id))
        do {
            let tap = try tapFactory(app, [deviceUID], preferredTapSourceUID)
            applyTapOutputState(to: tap, for: app.id, deviceUIDs: [deviceUID])

            let initial = tapInitialState(
                forApp: app,
                primaryDeviceUID: deviceUID,
                deviceVolume: tap.currentDeviceVolume,
                digitalGain: tap.volume
            )
            try tap.activate(initial: initial)
            taps[app.id] = tap
            ensureHealthMonitorRunning()

            // Catalog AutoEQ may not have been cached yet — kick off async resolve.
            // Imported profiles always hit the synchronous path above.
            if initial.autoEQProfile == nil {
                applyAutoEQToTap(tap)
            }

            logger.debug("Created tap for \(app.name)")
        } catch {
            logger.error("Failed to create tap for \(app.name): \(error.localizedDescription)")
        }
    }

    /// Restores the default to `lastConfirmedDefaultUID` (what the user/FineTune intended).
    /// Falls back to highest-priority device if the confirmed device is gone.
    private func restoreConfirmedDefault() {
        if let restoreUID = lastConfirmedDefaultUID,
           let device = deviceMonitor.device(for: restoreUID),
           isAliveCheck(device.id) {
            if deviceVolumeMonitor.defaultDeviceUID != restoreUID {
                if deviceVolumeMonitor.setDefaultDevice(device.id) {
                    outputEchoTracker.increment(restoreUID)
                    logger.notice("Restored default → \(device.name)")
                }
            }
            routeFollowsDefaultApps(to: restoreUID)
        } else {
            reEvaluateOutputDefault()
        }
    }

    /// Ensures system default matches highest-priority alive connected device.
    /// Routes followsDefault apps and switches their taps if default changes.
    /// Returns the resolved target UID.
    @discardableResult
    private func reEvaluateOutputDefault(excluding: String? = nil) -> String? {
        guard let target = Self.resolveHighestPriority(
            priorityOrder: settingsManager.devicePriorityOrder,
            connectedDevices: outputDevices,
            excluding: excluding,
            isAlive: isAliveCheck
        ) else { return nil }

        let currentDefault = deviceVolumeMonitor.defaultDeviceUID
        if target.uid != currentDefault {
            if deviceVolumeMonitor.setDefaultDevice(target.id) {
                outputEchoTracker.increment(target.uid)
                logger.notice("System default → \(target.name)")
            }
        }

        lastConfirmedDefaultUID = target.uid
        routeFollowsDefaultApps(to: target.uid)
        return target.uid
    }

    /// Ensures system default input matches highest-priority alive connected input device.
    /// Returns the resolved target UID.
    @discardableResult
    private func reEvaluateInputDefault(excluding: String? = nil) -> String? {
        if enforceBluetoothInputProtection() { return deviceVolumeMonitor.defaultInputDeviceUID }
        guard let target = Self.resolveHighestPriority(
            priorityOrder: settingsManager.inputDevicePriorityOrder,
            connectedDevices: inputDevices,
            excluding: excluding,
            isAlive: isAliveCheck
        ) else { return nil }

        if target.uid != deviceVolumeMonitor.defaultInputDeviceUID {
            if deviceVolumeMonitor.setDefaultInputDevice(target.id) {
                inputEchoTracker.increment(target.uid)
                logger.info("Default input → \(target.name)")
            }
        }
        return target.uid
    }

    /// Runs device-switch passes one at a time, in the order they were requested. A pass
    /// decides per tap when it reaches it, from the routing at that moment. Without this, a
    /// quick disconnect and reconnect (a TV dropping off HDMI for two seconds) ran two passes
    /// at once: the reconnect pass skipped taps the disconnect pass had not moved yet, which
    /// the disconnect pass then moved to the fallback. They played there while the routing
    /// showed the reconnected device.
    private func enqueueRoutingPass(_ pass: @escaping @MainActor () async -> Void) {
        let previous = routingPassTail
        routingPassTail = Task { @MainActor in
            await previous?.value
            await pass()
        }
    }

    /// Routes all followsDefault apps to the given device UID and switches their taps.
    private func routeFollowsDefaultApps(to targetUID: String) {
        for pid in followsDefault {
            appDeviceRouting[pid] = targetUID
        }
        releaseBluetoothOutputs(leavingFor: targetUID)
        enqueueRoutingPass { [weak self] in
            await self?.switchFollowsDefaultTapsToCurrentRoute()
        }
    }

    /// Moves every follows-default tap that is not on its app's current route. Skips taps
    /// already there, including retained taps absent from the app list: CoreAudio can
    /// temporarily remove an app from the process list during an output change, and its
    /// tap still needs routing. Compares the actual tap destination, not the routing map.
    private func switchFollowsDefaultTapsToCurrentRoute() async {
        // Taps stopped for this move carry no level and would count as idle. Their apps
        // are silent until they have moved, so they go first.
        let pids = playingFirst(Array(taps.keys), tap: { self.taps[$0] })
        let waiting = pids.filter(tapsToResumeAfterRoute.contains)
        for pid in waiting + pids.filter({ !waiting.contains($0) }) {
            guard followsDefault.contains(pid), let tap = taps[pid],
                  let targetUID = appDeviceRouting[pid],
                  tap.currentDeviceUIDs != [targetUID] else { continue }
            let app = tap.app
            suspendBeforeSwitchIfIdle(tap, pid: pid)
            do {
                let profile = autoEQProfileForActivation(deviceUID: targetUID)
                let preferredTapSourceUID = preferredTapSourceDeviceUID(for: app, outputUIDs: [targetUID], isFollowsDefault: true)
                try await tap.switchDevice(to: targetUID, preferredTapSourceDeviceUID: preferredTapSourceUID, destinationVolume: effectiveVolume(for: app.id, deviceUIDs: [targetUID]), autoEQProfile: profile)
                applyTapOutputState(to: tap, for: app.id, deviceUIDs: [targetUID])
                if profile == nil { applyAutoEQToTap(tap) }
            } catch {
                logger.error("Failed to switch \(app.name) to \(targetUID): \(error.localizedDescription, privacy: .public)")
            }
            resumeAfterRoute(pid)
        }
        // Taps that were stopped but did not move after all, e.g. the default came back.
        for pid in tapsToResumeAfterRoute { resumeAfterRoute(pid) }
    }

    /// Stops the IO of every running follows-default tap on a Bluetooth output the default
    /// is leaving, at once and before the routing pass. The pass then moves them stopped
    /// (`DeviceSwitchMode.stopped`) and restarts them on the new output.
    ///
    /// A crossfade keeps the old output running for the length of the fade. With AirPods,
    /// macOS Smart Routing saw IO on headphones it had just marked as not routed, took them
    /// back for the Mac 65 ms after the change and set the default output to them again:
    /// choosing another output while sound played sprang back. The moves run one after
    /// another, so every tap is stopped here, not when the pass reaches it. Idea and the
    /// log evidence for it: oenderg in adschfr/FineTune-Neo#1.
    private func releaseBluetoothOutputs(leavingFor targetUID: String) {
        for pid in followsDefault {
            guard let tap = taps[pid], !tap.isSuspended, tap.currentDeviceUIDs.count == 1,
                  let uid = tap.currentDeviceUID, uid != targetUID,
                  let device = deviceMonitor.device(for: uid), isBluetoothOutput(device.id) else { continue }
            tap.suspend()
            if tap.isSuspended { tapsToResumeAfterRoute.insert(pid) }
        }
    }

    /// Restarts a tap that was kept stopped until it had left a Bluetooth output: by
    /// `releaseBluetoothOutputs`, or by `syncTapsWithProcessState` when its app started
    /// playing before the move. An app that had already stopped playing keeps its tap
    /// suspended, like after the usual delay.
    private func resumeAfterRoute(_ pid: pid_t) {
        guard tapsToResumeAfterRoute.remove(pid) != nil, let tap = taps[pid], tap.isSuspended else { return }
        let appIsIdle = tapSilentSince[pid] != nil && !tap.app.processObjectIDs.contains(where: isProcessRunning)
        guard !appIsIdle else { return }
        guard !sitsOnBluetoothOutputItsAppLeft(tap, pid: pid) else {
            // The move failed. Starting here would claim the headphones again, so the tap
            // is built anew on its route; the old one keeps the app muted until then. An
            // app that is missing from the process list right now would lose its tap in a
            // recreate, so it waits: `syncTapsWithProcessState` comes back to it.
            if processMonitor.activeApps.contains(where: { $0.id == pid }) {
                logger.notice("\(tap.app.name) did not leave its Bluetooth output, rebuilding its tap on the current route")
                scheduleTapRecreation(for: pid)
            }
            return
        }
        do {
            try tap.resume()
        } catch {
            logger.error("Failed to resume \(tap.app.name) after leaving a Bluetooth output: \(error.localizedDescription, privacy: .public), recreating")
            scheduleTapRecreation(for: pid)
        }
    }

    /// True for a follows-default tap that still sits on a Bluetooth output its app is no
    /// longer routed to: the default has left that output and the routing pass has not
    /// moved the tap yet. The routing is the one thing that says where an app plays, and it
    /// changes in the same turn in which the engine accepts a new default, so no timer is
    /// needed to tell this state from a settled one.
    private func sitsOnBluetoothOutputItsAppLeft(_ tap: any ProcessTapControlling, pid: pid_t) -> Bool {
        guard followsDefault.contains(pid), tap.currentDeviceUIDs.count == 1,
              let uid = tap.currentDeviceUID, let routedUID = appDeviceRouting[pid], routedUID != uid,
              let device = deviceMonitor.device(for: uid) else { return false }
        return isBluetoothOutput(device.id)
    }

    /// Suspends a tap ahead of a device switch when its app already stopped playing but the
    /// `tapSuspendDelay` has not run out yet. A suspended tap moves without IO on either
    /// device. A running one keeps the device it leaves busy for the length of the switch,
    /// and when that device is a pair of AirPods another device has just taken over, macOS
    /// takes them back for the Mac (adschfr/FineTune-Neo#1).
    ///
    /// Three conditions, so a playing app is never cut off: the engine saw the app idle
    /// before this pass (`tapSilentSince`), none of its processes runs IO now, and the tap
    /// carries no sound. During an output change a playing app can report "not running" for
    /// a moment, which alone must not suspend it.
    private func suspendBeforeSwitchIfIdle(_ tap: any ProcessTapControlling, pid: pid_t) {
        guard !tap.isSuspended, tapSilentSince[pid] != nil,
              tap.audioLevel <= Self.audibleLevel,
              !tap.app.processObjectIDs.contains(where: isProcessRunning) else { return }
        tap.suspend()
    }

    /// Called when device disappears - updates routing and switches taps immediately
    private func handleDeviceDisconnected(_ deviceUID: String, name deviceName: String) {
        // Clean up alive watcher — use UID lookup since device is already removed from monitor
        removeAliveWatcher(forUID: deviceUID)

        // If we were waiting for macOS to auto-switch to this device, cancel — it's gone
        if case .pendingAutoSwitch(let uid, let task) = outputPriorityState, uid == deviceUID {
            task.cancel()
            outputPriorityState = .stable
        }

        // Snapshot before async callbacks can update it
        let wasDefaultOutput = deviceUID == deviceVolumeMonitor.defaultDeviceUID

        // Use priority-based fallback (resolve checks isDeviceAlive internally)
        let fallbackDevice = Self.resolveHighestPriority(
            priorityOrder: settingsManager.devicePriorityOrder,
            connectedDevices: outputDevices,
            excluding: deviceUID,
            isAlive: isAliveCheck
        )

        var affectedApps: [AudioApp] = []
        var singleModeTapsToSwitch: [(tap: any ProcessTapControlling, fallbackUID: String)] = []
        var multiModeTapsToUpdate: [(tap: any ProcessTapControlling, remainingUIDs: [String])] = []

        // Iterate over taps instead of apps - apps list may be empty if disconnected device
        // was the system default (CoreAudio removes app from process list when output disappears)
        for tap in taps.values {
            let app = tap.app
            let mode = getDeviceSelectionMode(for: app)

            // Check if this tap uses the disconnected device
            guard tap.currentDeviceUIDs.contains(deviceUID) else { continue }

            affectedApps.append(app)

            if mode == .multi && tap.currentDeviceUIDs.count > 1 {
                // Multi-device mode: remove disconnected device, keep others
                let remainingUIDs = tap.currentDeviceUIDs.filter { $0 != deviceUID }.sorted()
                if !remainingUIDs.isEmpty {
                    multiModeTapsToUpdate.append((tap: tap, remainingUIDs: remainingUIDs))
                    // Update in-memory selection to remove disconnected device (don't persist)
                    var currentSelection = volumeState.getSelectedDeviceUIDs(for: app.id)
                    currentSelection.remove(deviceUID)
                    volumeState.setSelectedDeviceUIDs(for: app.id, to: currentSelection, identifier: nil)
                    continue
                }
                // All devices gone in multi-mode, fall through to single-device fallback
            }

            // Single-device mode (or multi-mode with no remaining devices): switch to fallback
            if let fallback = fallbackDevice {
                appDeviceRouting[app.id] = fallback.uid
                // Set to follow default in-memory (UI shows "System Audio")
                // Don't persist - original device preference stays in settings for reconnection
                followsDefault.insert(app.id)
                singleModeTapsToSwitch.append((tap: tap, fallbackUID: fallback.uid))
            } else {
                logger.error("No fallback device available for \(app.name)")
            }
        }

        // Execute device switches
        if !singleModeTapsToSwitch.isEmpty || !multiModeTapsToUpdate.isEmpty {
            enqueueRoutingPass { [weak self] in
                guard let self else { return }
                // Handle single-mode switches — source device is dead, skip crossfade.
                // The route is read when the pass reaches the tap: the device may be back.
                for (tap, fallbackUID) in self.playingFirst(singleModeTapsToSwitch, tap: { $0.tap }) {
                    guard self.taps[tap.app.id] === tap else { continue }  // Replaced meanwhile
                    let targetUID = self.appDeviceRouting[tap.app.id] ?? fallbackUID
                    if tap.currentDeviceUIDs == [targetUID] {
                        // Routed back to the device before this tap left it. The tap was built
                        // on the instance that vanished, so rebuild it in place: the app may be
                        // missing from the process list right now, and a tap recreated from
                        // that list would be dropped and let its first sound through unprocessed.
                        let pid = tap.app.id
                        if targetUID == deviceUID, self.tapsBeingRecreated.insert(pid).inserted {
                            do {
                                try await tap.recreateForOutputRateChange()
                            } catch {
                                self.logger.warning("Rebuild of \(tap.app.name) on the reconnected device failed: \(error.localizedDescription), recreating")
                                await self.recreateTap(for: pid)
                            }
                            self.tapsBeingRecreated.remove(pid)
                        }
                        continue
                    }
                    do {
                        let preferredTapSourceUID = self.preferredTapSourceDeviceUID(for: tap.app, outputUIDs: [targetUID], isFollowsDefault: self.followsDefault.contains(tap.app.id))
                        let profile = self.autoEQProfileForActivation(deviceUID: targetUID)
                        // Dead only while the tap is still on the vanished device; an earlier
                        // pass may have moved it to a live one already
                        let sourceDead = tap.currentDeviceUIDs.contains(deviceUID)
                        try await tap.switchDevice(to: targetUID, preferredTapSourceDeviceUID: preferredTapSourceUID, sourceDeviceDead: sourceDead, destinationVolume: self.effectiveVolume(for: tap.app.id, deviceUIDs: [targetUID]), autoEQProfile: profile)
                        self.applyTapOutputState(to: tap, for: tap.app.id, deviceUIDs: [targetUID])
                        if profile == nil { self.applyAutoEQToTap(tap) }
                    } catch {
                        self.logger.error("Failed to switch \(tap.app.name) to fallback: \(error.localizedDescription)")
                    }
                }

                // Handle multi-mode updates (remove disconnected device from aggregate)
                // Source device is dead, skip crossfade
                for (tap, remainingUIDs) in multiModeTapsToUpdate {
                    guard self.taps[tap.app.id] === tap else { continue }
                    do {
                        let preferredTapSourceUID = self.preferredTapSourceDeviceUID(for: tap.app, outputUIDs: remainingUIDs, isFollowsDefault: self.followsDefault.contains(tap.app.id))
                        let profile = self.autoEQProfileForActivation(deviceUID: remainingUIDs.first ?? "")
                        try await tap.updateDevices(to: remainingUIDs, preferredTapSourceDeviceUID: preferredTapSourceUID, sourceDeviceDead: true, destinationVolume: self.effectiveVolume(for: tap.app.id, deviceUIDs: remainingUIDs), autoEQProfile: profile)
                        self.applyTapOutputState(to: tap, for: tap.app.id, deviceUIDs: remainingUIDs)
                        if profile == nil { self.applyAutoEQToTap(tap) }
                        self.logger.debug("Removed \(deviceName) from \(tap.app.name) multi-device output")
                    } catch {
                    }
                }
            }
        }

        if !affectedApps.isEmpty {
            let fallbackName = fallbackDevice?.name ?? "none"
            logger.notice("\(deviceName) disconnected, \(affectedApps.count) app(s) affected")
            if settingsManager.appSettings.showDeviceDisconnectAlerts {
                showDisconnectNotification(deviceName: deviceName, fallbackName: fallbackName, affectedApps: affectedApps)
            }
        }

        // If the disconnected device was the system default, override to priority fallback
        if wasDefaultOutput {
            reEvaluateOutputDefault(excluding: deviceUID)
        }
    }

    /// Called when a device appears - switches pinned apps back to their preferred device
    private func handleDeviceConnected(_ deviceUID: String, name deviceName: String) {
        // A power-cycled display gets a new AudioDeviceID for the same UID. Re-read device
        // volume state and push it into every tap so a software-volume device never renders
        // at unity gain until restart (#375). Re-entered by the alive-watcher, so a device
        // that was not alive yet is healed once it is.
        deviceVolumeMonitor.refreshOutputDeviceStates()
        refreshAllTapOutputStates()

        // Register newly connected device in priority list
        settingsManager.ensureDeviceInPriority(deviceUID)

        var affectedApps: [AudioApp] = []
        var tapsToSwitch: [any ProcessTapControlling] = []

        // Iterate over taps for consistency with handleDeviceDisconnected
        for tap in taps.values {
            let app = tap.app

            // Skip apps that are PERSISTED as following default - they don't have explicit device preferences
            // Note: in-memory followsDefault may include temporarily displaced apps, so check persisted state
            guard !settingsManager.isFollowingDefault(for: app.persistenceIdentifier) else { continue }

            // Check if this app was pinned to the reconnected device (from persisted settings)
            let persistedUID = settingsManager.getDeviceRouting(for: app.persistenceIdentifier)
            guard persistedUID == deviceUID else { continue }

            // App was pinned to this device - switch it back
            guard appDeviceRouting[app.id] != deviceUID else { continue }

            affectedApps.append(app)
            appDeviceRouting[app.id] = deviceUID
            // Remove from followsDefault since we're restoring explicit routing
            followsDefault.remove(app.id)
            tapsToSwitch.append(tap)
        }

        if !tapsToSwitch.isEmpty {
            enqueueRoutingPass { [weak self] in
                guard let self else { return }
                let profile = self.autoEQProfileForActivation(deviceUID: deviceUID)
                for tap in self.playingFirst(tapsToSwitch, tap: { $0 }) {
                    // A newer routing decision or an earlier pass may have settled this tap
                    guard self.taps[tap.app.id] === tap, self.appDeviceRouting[tap.app.id] == deviceUID,
                          tap.currentDeviceUIDs != [deviceUID] else { continue }
                    do {
                        let preferredTapSourceUID = self.preferredTapSourceDeviceUID(for: tap.app, outputUIDs: [deviceUID], isFollowsDefault: false)
                        try await tap.switchDevice(to: deviceUID, preferredTapSourceDeviceUID: preferredTapSourceUID, destinationVolume: self.effectiveVolume(for: tap.app.id, deviceUIDs: [deviceUID]), autoEQProfile: profile)
                        self.applyTapOutputState(to: tap, for: tap.app.id, deviceUIDs: [deviceUID])
                        if profile == nil { self.applyAutoEQToTap(tap) }
                    } catch {
                        self.logger.error("Failed to switch \(tap.app.name) back to \(deviceName): \(error.localizedDescription)")
                    }
                }
            }
        }

        // Second pass: restore multi-device apps that had this device in their selection
        var multiModeTapsToUpdate: [any ProcessTapControlling] = []
        for tap in taps.values {
            let app = tap.app
            guard settingsManager.getDeviceSelectionMode(for: app.persistenceIdentifier) == .multi else { continue }
            guard let persistedUIDs = settingsManager.getSelectedDeviceUIDs(for: app.persistenceIdentifier),
                  persistedUIDs.contains(deviceUID) else { continue }
            let currentUIDs = volumeState.getSelectedDeviceUIDs(for: app.id)
            guard !currentUIDs.contains(deviceUID) else { continue }

            // Add the reconnected device back to in-memory selection
            var updatedUIDs = currentUIDs
            updatedUIDs.insert(deviceUID)
            volumeState.setSelectedDeviceUIDs(for: app.id, to: updatedUIDs, identifier: app.persistenceIdentifier)
            multiModeTapsToUpdate.append(tap)
        }

        if !multiModeTapsToUpdate.isEmpty {
            enqueueRoutingPass { [weak self] in
                for tap in multiModeTapsToUpdate {
                    // Skip apps whose tap was removed meanwhile (e.g. ignored); a replacement
                    // tap still gets the restored selection
                    guard self?.taps[tap.app.id] != nil else { continue }
                    await self?.updateTapForCurrentMode(for: tap.app)
                }
            }
            logger.info("\(deviceName) reconnected, restored to \(multiModeTapsToUpdate.count) multi-device app(s)")
        }

        if !affectedApps.isEmpty {
            logger.notice("\(deviceName) reconnected, switched \(affectedApps.count) app(s) back")
            if settingsManager.appSettings.showDeviceDisconnectAlerts {
                showReconnectNotification(deviceName: deviceName, affectedApps: affectedApps)
            }
        }

        // AirPlay can appear in HAL as a consequence of selecting it in Control Center.
        // Treat that connection as an explicit selection, not a hardware auto-switch:
        // restoring the old default here tears down the AirPlay connection itself.
        // Also avoid arming pendingAutoSwitch when the device-list event arrives first.
        if deviceMonitor.device(for: deviceUID)?.id.readTransportType() == .airPlay {
            if case .pendingAutoSwitch(_, let task) = outputPriorityState {
                task.cancel()
            }
            outputPriorityState = .stable
            lastAutoSwitchOverrideTime = nil
            if deviceVolumeMonitor.defaultDeviceUID == deviceUID {
                lastConfirmedDefaultUID = deviceUID
                routeFollowsDefaultApps(to: deviceUID)
            }
            logger.debug("AirPlay connected; preserving system output selection")
            return
        }

        // Only override the default if the newly connected device IS the highest-priority
        // device (i.e., a higher-priority device just came back). If a lower-priority device
        // connects while the user is on a higher-priority device, respect the current default —
        // the user chose it. We still enter PENDING_AUTOSWITCH to guard against macOS
        // auto-switching to the new device.
        let currentDefault = deviceVolumeMonitor.defaultDeviceUID
        let highestPriorityUID = Self.resolveHighestPriority(
            priorityOrder: settingsManager.devicePriorityOrder,
            connectedDevices: outputDevices,
            isAlive: isAliveCheck
        )?.uid

        // If this device is present but not alive, watch for it to become alive
        if let device = deviceMonitor.device(for: deviceUID),
           !isAliveCheck(device.id) {
            installAliveWatcher(deviceID: device.id, uid: deviceUID, name: deviceName)
        }

        switch Self.connectedOutputDefaultAction(
            connectedDeviceUID: deviceUID,
            highestPriorityConnectedUID: highestPriorityUID,
            currentDefaultUID: currentDefault
        ) {
        case .ensureHighestPriorityDefault:
            // Highest-priority connected device (re)connected. Ensure it is the system default
            // and route follows-default apps to it. reEvaluateOutputDefault sets the default
            // only if it differs (a no-op when macOS already auto-switched here) and always
            // re-points follows-default taps — fixing the BT-reconnect desync where the system
            // default moved to the new device but app audio stayed stranded on the previous one.
            reEvaluateOutputDefault()
        case .restorePrevious:
            // macOS already auto-switched to a lower-priority device — restore
            // what the user was on (not highest priority — they may have chosen a mid-priority device)
            restoreConfirmedDefault()
        case .none:
            break
        }

        // Cancel any existing PENDING_AUTOSWITCH before entering a new one.
        if case .pendingAutoSwitch(_, let oldTask) = outputPriorityState {
            oldTask.cancel()
            outputPriorityState = .stable
        }

        // Always enter PENDING_AUTOSWITCH for the newly connected device.
        // macOS may auto-switch to it multiple times during BT firmware handshake.
        // Without this grace period, auto-switches would be treated as "genuine user change".
        let transport = deviceMonitor.device(for: deviceUID)?.id.readTransportType()
        let timeout = (transport == .bluetooth || transport == .bluetoothLE)
            ? btAutoSwitchGracePeriod
            : autoSwitchGracePeriod

        let timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard let self, !Task.isCancelled else { return }
            self.outputPriorityState = .stable
            self.logger.debug("Auto-switch grace period expired, no macOS switch detected")
        }

        lastAutoSwitchOverrideTime = nil
        outputPriorityState = .pendingAutoSwitch(
            connectedDeviceUID: deviceUID,
            timeoutTask: timeoutTask
        )
        logger.debug("Entered PENDING_AUTOSWITCH for \(deviceName) (\(timeout)s grace)")
    }

    // MARK: - Alive Watchers

    /// Installs a one-shot HAL listener for kAudioDevicePropertyDeviceIsAlive on a device
    /// that is present but not yet alive. When the device becomes alive, re-runs
    /// handleDeviceConnected so priority is re-evaluated. Self-removes after firing or timeout.
    private func installAliveWatcher(deviceID: AudioDeviceID, uid: String, name: String) {
        guard aliveWatchers[deviceID] == nil else { return }

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.isAliveCheck(deviceID) else { return }
                self.logger.info("Device became alive: \(name) (\(uid)), re-evaluating priority")
                self.removeAliveWatcher(deviceID)
                self.handleDeviceConnected(uid, name: name)
            }
        }

        let status = AudioObjectAddPropertyListenerBlock(deviceID, &address, .main, block)
        guard status == noErr else {
            logger.warning("Failed to install alive watcher for \(name) (\(deviceID)): \(status)")
            return
        }

        let timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard let self, !Task.isCancelled else { return }
            self.logger.debug("Alive watcher timed out for \(name) (\(uid))")
            self.removeAliveWatcher(deviceID)
        }

        aliveWatchers[deviceID] = (uid: uid, block: block, timeout: timeoutTask)
        logger.debug("Installed alive watcher for \(name) (\(uid))")
    }

    /// Removes a one-shot alive watcher by device ID, cleaning up the HAL listener and timeout.
    private func removeAliveWatcher(_ deviceID: AudioDeviceID) {
        guard let watcher = aliveWatchers.removeValue(forKey: deviceID) else { return }
        watcher.timeout.cancel()

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectRemovePropertyListenerBlock(deviceID, &address, .main, watcher.block)
        if status != noErr && status != OSStatus(kAudioHardwareBadObjectError) {
            logger.warning("Failed to remove alive watcher for device \(deviceID): \(status)")
        }
    }

    /// Removes a one-shot alive watcher by device UID. Used during disconnect when the
    /// device is already removed from the monitor's list and device(for:) returns nil.
    private func removeAliveWatcher(forUID uid: String) {
        guard let (deviceID, _) = aliveWatchers.first(where: { $0.value.uid == uid }) else { return }
        removeAliveWatcher(deviceID)
    }

    private func showReconnectNotification(deviceName: String, affectedApps: [AudioApp]) {
        let content = UNMutableNotificationContent()
        content.title = "Audio Device Reconnected"
        content.body = "\"\(deviceName)\" is back. \(affectedApps.count) app(s) switched back."
        content.sound = nil

        let request = UNNotificationRequest(
            identifier: "device-reconnect-\(deviceName)",
            content: content,
            trigger: nil
        )

        UNUserNotificationCenter.current().add(request) { [weak self] error in
            if let error {
                self?.logger.error("Failed to show notification: \(error.localizedDescription)")
            }
        }
    }

    private func showDisconnectNotification(deviceName: String, fallbackName: String, affectedApps: [AudioApp]) {
        let content = UNMutableNotificationContent()
        content.title = "Audio Device Disconnected"
        content.body = "\"\(deviceName)\" disconnected. \(affectedApps.count) app(s) switched to \(fallbackName)"
        content.sound = nil

        let request = UNNotificationRequest(
            identifier: "device-disconnect-\(deviceName)",
            content: content,
            trigger: nil
        )

        UNUserNotificationCenter.current().add(request) { [weak self] error in
            if let error {
                self?.logger.error("Failed to show notification: \(error.localizedDescription)")
            }
        }
    }

    /// Called when system default output device changes - switches apps that follow default
    private func handleDefaultDeviceChanged(_ newDefaultUID: String) {
        // State machine: if we're waiting for macOS to auto-switch after a device connect,
        // check whether this change is the expected auto-switch or user intent.
        if case .pendingAutoSwitch(let pendingUID, let timeoutTask) = outputPriorityState {
            // Check echoes FIRST — FineTune's own changes (UI, restoreConfirmedDefault)
            // create echoes. Consuming before Case 1 ensures FineTune UI changes aren't
            // mistaken for macOS auto-switches.
            if outputEchoTracker.consume(newDefaultUID) {
                return
            }

            if newDefaultUID == pendingUID {
                // Settling heuristic: if >1s since last override, BT auto-switches have
                // settled. This is likely the user changing via System Settings — accept it.
                // BT auto-switches happen within ms; user actions take >1s.
                if let lastOverride = lastAutoSwitchOverrideTime,
                   Date().timeIntervalSince(lastOverride) > 1.0 {
                    timeoutTask.cancel()
                    outputPriorityState = .stable
                    lastConfirmedDefaultUID = newDefaultUID
                    lastAutoSwitchOverrideTime = nil
                    routeFollowsDefaultApps(to: newDefaultUID)
                    let deviceName = deviceMonitor.device(for: newDefaultUID)?.name ?? newDefaultUID
                    logger.notice("Accepted user change to \(deviceName) (settled >1s)")
                    return
                }

                // Case 1: macOS auto-switched to the newly connected device — restore what
                // the user was on. Re-enter PENDING_AUTOSWITCH for further auto-switches.
                timeoutTask.cancel()
                restoreConfirmedDefault()
                lastAutoSwitchOverrideTime = Date()
                let transport = deviceMonitor.device(for: pendingUID)?.id.readTransportType()
                let timeout = (transport == .bluetooth || transport == .bluetoothLE)
                    ? btAutoSwitchGracePeriod
                    : autoSwitchGracePeriod
                let newTimeoutTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(timeout))
                    guard let self, !Task.isCancelled else { return }
                    self.outputPriorityState = .stable
                    self.lastAutoSwitchOverrideTime = nil
                    self.logger.debug("Auto-switch grace period expired after override")
                }
                outputPriorityState = .pendingAutoSwitch(
                    connectedDeviceUID: pendingUID,
                    timeoutTask: newTimeoutTask
                )
                return
            }

            // Case 3: Genuine user intent (different device, not our echo) — respect it.
            timeoutTask.cancel()
            outputPriorityState = .stable
            lastAutoSwitchOverrideTime = nil
        }

        // Suppress echo from our own priority-based override (when not in pendingAutoSwitch)
        if outputEchoTracker.consume(newDefaultUID) {
            return
        }

        // If any echo counter is pending, another override is in flight — skip interim routing
        if outputEchoTracker.hasPending {
            logger.debug("Skipping followsDefault routing — echo pending")
            return
        }

        // Check if the new default device is known and alive.
        guard let newDevice = deviceMonitor.device(for: newDefaultUID) else {
            if deviceMonitor.stalledOutputUIDs.contains(newDefaultUID) {
                // macOS chose an output that does not run, e.g. after its display woke.
                logger.notice("Default changed to an output that does not run, restoring the priority choice")
                reEvaluateOutputDefault()
                return
            }
            if deviceMonitor.isOutputOfAbsentDisplay(newDefaultUID) {
                // The output of a switched-off display became the default, e.g. macOS picked
                // it when its cable was plugged in. It counts as disconnected, so go back to
                // the priority choice instead of leaving the default on a device FineTune
                // does not route to.
                logger.notice("Default changed to the output of a switched-off display, restoring the priority choice")
                reEvaluateOutputDefault()
                return
            }
            // Device not yet in monitor's list (e.g., BT device default-changed before device-list
            // notification). Defer — the upcoming handleDeviceConnected will enforce priority.
            logger.debug("Default changed to unknown device \(newDefaultUID), deferring to device list refresh")
            return
        }

        let newDeviceIsAlive = isAliveCheck(newDevice.id)

        if !newDeviceIsAlive {
            // Dead device became default (race with disconnect) — override to priority fallback
            reEvaluateOutputDefault()
        } else {
            // Genuine change to a live device — route followsDefault apps
            lastConfirmedDefaultUID = newDefaultUID
            routeFollowsDefaultApps(to: newDefaultUID)

            let affectedApps = apps.filter { followsDefault.contains($0.id) }
            if !affectedApps.isEmpty {
                let deviceName = deviceMonitor.device(for: newDefaultUID)?.name ?? "Default Output"
                logger.notice("Default changed to \(deviceName), \(affectedApps.count) app(s) following")
                if settingsManager.appSettings.showDeviceDisconnectAlerts {
                    showDefaultChangedNotification(newDeviceName: deviceName, affectedApps: affectedApps)
                }
            }
        }
    }

    private func showDefaultChangedNotification(newDeviceName: String, affectedApps: [AudioApp]) {
        let content = UNMutableNotificationContent()
        content.title = "Default Audio Device Changed"
        content.body = "\(affectedApps.count) app(s) switched to \"\(newDeviceName)\""
        content.sound = nil

        let request = UNNotificationRequest(
            identifier: "default-device-changed",
            content: content,
            trigger: nil
        )

        UNUserNotificationCenter.current().add(request) { [weak self] error in
            if let error {
                self?.logger.error("Failed to show notification: \(error.localizedDescription)")
            }
        }
    }

    /// Returns the preferred tap source device UID for stream-specific capture.
    /// Only follows-default apps use stream-specific taps (multichannel preserved, tap always
    /// valid because the app switches device when default changes). Explicitly-routed apps
    /// always use stereo mixdown (nil) — their tap never goes stale when the default changes.
    /// Device whose output stream a follows-default app's tap should capture, or nil for the
    /// process-wide mixdown tap.
    ///
    /// A stream tap only captures what the app sends to that device. Apps that keep playing
    /// to the previous device after the default changes (CrossOver/Wine games bind the device
    /// they started with) would escape it and play unprocessed there: at full scale on a
    /// software-volume output such as a TV. So the stream tap is used only when the app
    /// already plays to the default device; otherwise the mixdown tap catches its audio on
    /// any device and FineTune plays it to the chosen output.
    ///
    /// A stream tap also mutes the app only on that one device. When the default output
    /// changes, the app moves there by itself, ahead of its tap, and plays unmuted until the
    /// tap follows (measured: 302 ms at full scale on a TV). On outputs with their own volume
    /// control that is a short moment at the hardware level. On one without, it is a burst at
    /// full scale. So while such an output is connected or known from earlier use, every app
    /// gets the process-wide tap, which mutes it on all devices; that costs multichannel
    /// capture and nothing else.
    private func preferredTapSourceDeviceUID(for app: AudioApp, outputUIDs: [String], isFollowsDefault: Bool) -> String? {
        guard isFollowsDefault, !mayPlayToSoftwareVolumeOutput else { return nil }
        guard let defaultUID = deviceVolumeMonitor.defaultDeviceUID, outputUIDs.contains(defaultUID) else { return nil }
        return processOutputDeviceUIDs(app).contains(defaultUID) ? defaultUID : nil
    }

    private var mayPlayToSoftwareVolumeOutput: Bool {
        settingsManager.hasStoredSoftwareVolumeDevice
            || deviceMonitor.outputDevices.contains { outputVolumeBackend(for: $0.id) == .software }
    }

    /// Level above which a tap counts as playing right now (-60 dBFS peak).
    private static let audibleLevel: Float = 0.001

    /// Taps in the order a routing pass should move them: apps that are audible right now
    /// first. The moves run one after another, and a silent app must not hold up one that plays.
    private func playingFirst<T>(_ items: [T], tap: (T) -> (any ProcessTapControlling)?) -> [T] {
        func isPlaying(_ item: T) -> Bool {
            guard let tap = tap(item) else { return false }
            return !tap.isSuspended && tap.audioLevel > Self.audibleLevel
        }
        return items.filter(isPlaying) + items.filter { !isPlaying($0) }
    }

    private func cleanupStaleTaps() {
        // A tap is stale once its process has no Core Audio process object left. Apps that
        // are merely silent keep their (suspended) tap, so resuming playback does not have
        // to build a new one while unprocessed audio plays (#268, #455).
        let presentApps = processMonitor.activeApps
        let activePIDs = Set(presentApps.map { $0.id })
        let stalePIDs = Set(taps.keys).subtracting(activePIDs)

        // Cancel cleanup for PIDs that reappeared — but only if bundleID matches.
        // PID reuse by a different app should not rescue the old tap.

        for pid in activePIDs {
            guard let task = pendingCleanup[pid] else { continue }

            let reappearedApp = presentApps.first { $0.id == pid }
            let existingTap = taps[pid]

            if let reappearedApp, let existingTap,
               reappearedApp.bundleID != existingTap.app.bundleID {
                // PID was reused by a different app — let the old tap be destroyed
                logger.debug("PID \(pid) reused by different app (\(reappearedApp.bundleID ?? "nil") vs \(existingTap.app.bundleID ?? "nil")), not cancelling cleanup")
                continue
            }

            pendingCleanup.removeValue(forKey: pid)
            task.cancel()
            // Don't remove from appliedPIDs — the tap is still alive and the aggregate
            // device is still running. The process just transiently stopped audio I/O
            // during a device change (kAudioProcessPropertyIsRunning flicker).
            // Device routing is already handled by routeFollowsDefaultApps (follows-default)
            // or stays put (explicit routing). Re-processing would cause an unnecessary
            // crossfade that interrupts audio.
            logger.debug("Cancelled pending cleanup for PID \(pid) - app reappeared")
        }

        // Schedule cleanup for newly stale PIDs (with grace period)
        for pid in stalePIDs {
            guard pendingCleanup[pid] == nil else { continue }  // Already pending

            pendingCleanup[pid] = Task { @MainActor in
                try? await Task.sleep(for: self.staleTapGracePeriod)
                guard !Task.isCancelled else { return }

                // Double-check still stale
                let currentPIDs = Set(self.processMonitor.activeApps.map { $0.id })
                guard !currentPIDs.contains(pid) else {
                    self.pendingCleanup.removeValue(forKey: pid)
                    return
                }

                // Now safe to cleanup
                if let tap = self.taps.removeValue(forKey: pid) {
                    tap.invalidate()
                    self.logger.debug("Cleaned up stale tap for PID \(pid)")
                }
                self.appDeviceRouting.removeValue(forKey: pid)
                self.followsDefault.remove(pid)
                self.appliedPIDs.remove(pid)  // Allow re-initialization if app resumes
                self.tapSilentSince.removeValue(forKey: pid)
                self.pendingCleanup.removeValue(forKey: pid)
            }
        }

        // Include pending PIDs in cleanup exclusion to avoid premature state cleanup
        let pidsToKeep = activePIDs.union(Set(pendingCleanup.keys))
        appliedPIDs = appliedPIDs.intersection(pidsToKeep)
        followsDefault = followsDefault.intersection(pidsToKeep)
        volumeState.cleanup(keeping: pidsToKeep)
    }

    /// Keeps live taps in step with their app's Core Audio processes:
    /// - a changed set of process objects (e.g. a browser started a new audio helper) is
    ///   pushed into the tap, falling back to a full recreate;
    /// - a streaming app's suspended tap is resumed;
    /// - a tap whose app has been silent for `tapSuspendDelay` is suspended.
    /// Called on every app-list change and from the health monitor loop.
    private func syncTapsWithProcessState() {
        let now = currentDate()
        let presentApps = Dictionary(processMonitor.activeApps.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        for (pid, tap) in taps {
            guard let current = presentApps[pid] else { continue }  // Stale — cleanupStaleTaps handles it
            guard !tapsBeingRecreated.contains(pid) else { continue }

            if current.processObjectIDs != tap.app.processObjectIDs, !tap.updateProcesses(for: current) {
                scheduleTapRecreation(for: pid)
                continue
            }

            if current.processObjectIDs.contains(where: isProcessRunning) {
                tapSilentSince.removeValue(forKey: pid)
                guard tap.isSuspended else { continue }
                // When the default leaves AirPods, apps that follow it reopen their own
                // output on the new default, and that reads as playback here (Chrome with
                // a muted stream, half a second after the change). The app's tap may still
                // sit on the AirPods then, waiting for its turn in the routing pass.
                // Resuming it there starts IO on headphones another device has just taken
                // over, and macOS takes them back for the Mac. The tap stays stopped, moves
                // and starts on its route. Found by oenderg in adschfr/FineTune-Neo#1.
                if sitsOnBluetoothOutputItsAppLeft(tap, pid: pid) {
                    if tapsToResumeAfterRoute.insert(pid).inserted {
                        logger.notice("\(current.name) plays again before its tap has left the Bluetooth output, starting it after the move")
                        // A pass of its own, behind those already queued: it also covers a
                        // tap whose earlier move failed and that no queued pass would touch.
                        enqueueRoutingPass { [weak self] in
                            await self?.switchFollowsDefaultTapsToCurrentRoute()
                        }
                    }
                    continue
                }
                do {
                    try tap.resume()
                } catch {
                    logger.error("Failed to resume tap for \(current.name): \(error.localizedDescription), recreating")
                    scheduleTapRecreation(for: pid)
                }
            } else if let since = tapSilentSince[pid] {
                if !tap.isSuspended, now.timeIntervalSince(since) >= tapSuspendDelay {
                    tap.suspend()
                }
            } else {
                tapSilentSince[pid] = now
            }
        }

        tapSilentSince = tapSilentSince.filter { taps[$0.key] != nil }
        ensureHealthMonitorRunning()
    }

    private func scheduleTapRecreation(for pid: pid_t) {
        guard tapsBeingRecreated.insert(pid).inserted else { return }
        Task { @MainActor [weak self] in
            await self?.recreateTap(for: pid)
            self?.tapsBeingRecreated.remove(pid)
        }
    }

    /// Debounced stale tap cleanup — coalesces rapid app-list changes into a single cleanup pass.
    private func scheduleStaleCleanup() {
        staleCleanupTask?.cancel()
        staleCleanupTask = Task { @MainActor in
            try? await Task.sleep(for: self.staleCleanupDebounce)
            guard !Task.isCancelled else { return }
            self.cleanupStaleTaps()
        }
    }

    // MARK: - Tap Health Monitor

    /// Starts a periodic health check that recreates unresponsive taps.
    /// Checks every 2 seconds; after 3 consecutive misses (~6s), the tap is presumed dead.
    /// Turns on tap health monitoring. The loop runs only while a tap is active and is
    /// restarted by `ensureHealthMonitorRunning()` when one becomes active again.
    func startHealthMonitoring() {
        healthMonitoringEnabled = true
        ensureHealthMonitorRunning()
    }

    /// Starts the health monitor loop if monitoring is on and some tap is not suspended.
    /// Called wherever a tap may have started running: creation, resume, device switch.
    private func ensureHealthMonitorRunning() {
        guard healthMonitoringEnabled, healthMonitorTask == nil,
              taps.values.contains(where: { !$0.isSuspended }) else { return }
        startHealthMonitor()
    }

    /// Periodic health check while taps are active: drives the 10 s suspension of silent
    /// taps and recreates taps whose IO stopped (with CATapMuted a dead tap is a silent app).
    /// Ends once every tap is suspended, so an idle Mac gets no wakeups from it (#176, #465).
    private func startHealthMonitor() {
        guard healthMonitorTask == nil else { return }
        healthMonitorTask = Task { @MainActor [weak self] in
            var consecutiveMisses: [pid_t: Int] = [:]
            var consecutiveRateMismatches: [pid_t: Int] = [:]
            while !Task.isCancelled {
                try? await Task.sleep(for: self?.healthCheckInterval ?? .seconds(2))
                guard !Task.isCancelled, let self else { return }

                // Safety net for missed isRunning notifications, and drives suspension timing
                self.syncTapsWithProcessState()

                let now = self.currentDate()

                for (pid, tap) in self.taps {
                    // Suspended taps have no IO proc running — no callbacks is expected
                    guard !tap.isSuspended else {
                        consecutiveMisses[pid] = 0
                        continue
                    }

                    // Skip muted apps — no callbacks while muted isn't a health signal
                    guard !tap.isMuted else { continue }

                    // Skip PIDs in recovery cooldown to prevent recreation thrashing
                    if let cooldownEnd = self.tapRecoveryCooldownUntil[pid], now < cooldownEnd {
                        continue
                    }

                    guard tap.isHealthCheckEligible(minActiveSeconds: 5.0) else { continue }

                    // Only health-check apps that are actively streaming (isRunning=true).
                    // Paused apps can still be present in activeApps for proactive tap setup,
                    // but no callbacks while paused is normal — not a health signal.
                    let isActivelyStreaming = self.apps.first { $0.id == pid }?
                        .processObjectIDs.contains(where: self.isProcessRunning) ?? false
                    guard isActivelyStreaming else {
                        consecutiveMisses[pid] = 0
                        consecutiveRateMismatches[pid] = 0
                        continue
                    }

                    // Skip rate-mismatch recovery while a format change is already in flight for this device.
                    if let uid = tap.currentDeviceUID, self.outputFormatChangeInFlight.contains(uid) {
                        consecutiveRateMismatches[pid] = 0
                    } else if tap.hasOutputSampleRateMismatch() {
                        let mismatches = (consecutiveRateMismatches[pid] ?? 0) + 1
                        consecutiveRateMismatches[pid] = mismatches
                        if mismatches >= 2, let uid = tap.currentDeviceUID {
                            self.logger.warning("Tap for PID \(pid) output rate mismatch (\(mismatches) checks), recreating aggregate")
                            consecutiveRateMismatches[pid] = 0
                            await self.handleOutputDeviceFormatChanged(uid: uid)
                        }
                    } else {
                        consecutiveRateMismatches[pid] = 0
                    }

                    if tap.hasRecentAudioCallback(within: 3.0) {
                        consecutiveMisses[pid] = 0
                    } else {
                        let misses = (consecutiveMisses[pid] ?? 0) + 1
                        consecutiveMisses[pid] = misses

                        if misses >= 3 {
                            consecutiveMisses[pid] = 0
                            // A new tap on an output that does not run would be as silent
                            // as this one. Leave the output instead.
                            if await self.leaveOutputIfStalled(tapOf: pid) { continue }
                            self.logger.warning("Tap for PID \(pid) unresponsive (\(misses) misses), recreating")
                            await self.recreateTap(for: pid)
                        }
                    }
                }

                // Prune entries for PIDs no longer tracked
                consecutiveMisses = consecutiveMisses.filter { self.taps[$0.key] != nil }
                consecutiveRateMismatches = consecutiveRateMismatches.filter { self.taps[$0.key] != nil }
                self.tapRecoveryCooldownUntil = self.tapRecoveryCooldownUntil.filter { self.taps[$0.key] != nil }

                // Nothing left to watch: every tap is suspended (or none exist)
                if !self.taps.values.contains(where: { !$0.isSuspended }) {
                    self.healthMonitorTask = nil
                    return
                }
            }
        }
    }

    private func stopHealthMonitor() {
        healthMonitorTask?.cancel()
        healthMonitorTask = nil
    }

    /// Replaces the tap for a given PID, preserving routing and settings.
    ///
    /// Make before break: the old tap is silenced, the replacement is built, and only then
    /// is the old tap destroyed (awaited, so IO procs never pile up, #176). Both taps mute
    /// the process (CATapMuted), so it never plays unprocessed in between; on a
    /// software-volume output that would be full scale. If the replacement cannot be
    /// built, the old tap stays: the app is silent rather than unprocessed, and a later
    /// recreate can try again.
    // MARK: - Outputs that do not run

    /// Called for a tap that got no IO callbacks. When its output delivers no IO cycles to
    /// an independent client either, the device is the fault: it is marked as stalled, which
    /// takes it out of the device list, and the normal disconnect path moves the default and
    /// every tap to the next device in the priority list. Returns true in that case.
    ///
    /// Seen on a TV over HDMI: macOS reported each start as successful and never delivered
    /// a cycle. Taps were rebuilt every 25 s for hours, apps stayed muted, and every app
    /// that started sound waited 10 s in Core Audio.
    private func leaveOutputIfStalled(tapOf pid: pid_t) async -> Bool {
        guard let tap = taps[pid], tap.currentDeviceUIDs.count == 1,
              let uid = tap.currentDeviceUID,
              let device = deviceMonitor.device(for: uid) else { return false }

        // Another tap that renders on this output proves the device runs.
        let anotherTapRenders = taps.contains { otherPID, other in
            otherPID != pid && !other.isSuspended && other.currentDeviceUID == uid
                && other.hasRecentAudioCallback(within: 3.0)
        }
        guard !anotherTapRenders else { return false }

        // Without another output there is nowhere to go.
        guard outputDevices.contains(where: { $0.uid != uid }) else { return false }

        guard await probeOutputClock(device.id) == .silent else { return false }
        // The probe took a moment: the device may have gone or been judged meanwhile.
        guard deviceMonitor.device(for: uid) != nil else { return true }

        logger.error("Output \(device.name) (\(uid, privacy: .public)) accepts IO but delivers no audio cycles, treating it as disconnected")
        stalledOutputNames[uid] = device.name
        deviceMonitor.setOutputStalled(uid, true)
        startStallRecovery()
        return true
    }

    /// Probes stalled outputs every `stallRecheckInterval` and brings one back as soon as it
    /// runs: it rejoins the device list and the priority order decides, as after a reconnect.
    /// Ends when no stalled output is left, also when the device has left Core Audio.
    private func startStallRecovery() {
        guard stallRecoveryTask == nil else { return }
        stallRecoveryTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: self?.stallRecheckInterval ?? .seconds(30))
                guard !Task.isCancelled, let self else { return }

                for uid in self.deviceMonitor.stalledOutputUIDs {
                    guard let device = self.deviceMonitor.stalledOutput(for: uid) else { continue }
                    if await self.probeOutputClock(device.id) == .running {
                        self.logger.notice("Output \(device.name) (\(uid, privacy: .public)) delivers audio again")
                        self.deviceMonitor.setOutputStalled(uid, false)
                    }
                }

                let stillStalled = self.deviceMonitor.stalledOutputUIDs
                self.stalledOutputNames = self.stalledOutputNames.filter { stillStalled.contains($0.key) }
                if stillStalled.isEmpty {
                    self.stallRecoveryTask = nil
                    return
                }
            }
        }
    }

    private func recreateTap(for pid: pid_t) async {
        guard let oldTap = taps[pid] else { return }

        // Set cooldown to prevent thrashing
        tapRecoveryCooldownUntil[pid] = currentDate().addingTimeInterval(20)

        // Find the current AudioApp entry for this PID (may be silent; its new tap is
        // suspended again by syncTapsWithProcessState)
        guard let app = processMonitor.activeApps.first(where: { $0.id == pid }) else {
            logger.debug("No active app for PID \(pid), releasing its tap without replacement")
            taps.removeValue(forKey: pid)
            appliedPIDs.remove(pid)
            await oldTap.invalidateAsync()
            return
        }

        let deviceUIDs = recreateTargetUIDs(for: app, oldTap: oldTap)

        // The old tap keeps the process muted but must not play alongside the new one
        oldTap.isMuted = true
        taps.removeValue(forKey: pid)
        appliedPIDs.remove(pid)

        if deviceUIDs.count > 1 {
            ensureTapWithDevices(for: app, deviceUIDs: deviceUIDs)
            if taps[pid] != nil {
                appDeviceRouting[pid] = deviceUIDs[0]
            }
        } else if let deviceUID = deviceUIDs.first {
            ensureTapExists(for: app, deviceUID: deviceUID)
        }

        guard taps[pid] != nil else {
            logger.error("Could not recreate tap for \(app.name); keeping the old tap so the app stays muted")
            oldTap.isMuted = volumeState.getMute(for: pid)
            taps[pid] = oldTap
            return
        }

        // Mark as applied to avoid redundant re-processing in applyPersistedSettings
        appliedPIDs.insert(pid)

        // Restore mute state
        if let muted = volumeState.loadSavedMute(for: pid, identifier: app.persistenceIdentifier), muted {
            taps[pid]?.isMuted = true
        }

        await oldTap.invalidateAsync()
    }

    /// Devices a recreated tap plays to: the app's current routing rather than the old
    /// tap's devices, which may be gone (possibly why the tap stopped working).
    private func recreateTargetUIDs(for app: AudioApp, oldTap: any ProcessTapControlling) -> [String] {
        let isAvailable: (String) -> Bool = { self.deviceMonitor.device(for: $0) != nil }
        if oldTap.currentDeviceUIDs.count > 1 {
            let available = oldTap.currentDeviceUIDs.filter(isAvailable)
            if !available.isEmpty { return available }
        }
        if let routed = appDeviceRouting[app.id], isAvailable(routed) { return [routed] }
        if let defaultUID = deviceVolumeMonitor.defaultDeviceUID, isAvailable(defaultUID) { return [defaultUID] }
        return oldTap.currentDeviceUIDs
    }

    /// Silence every tap routed to `uid` while the HAL settles (called before debounce confirms the change).
    private func prepareTapsForOutputFormatChange(uid: String) {
        for tap in taps.values where tap.currentDeviceUIDs.contains(uid) {
            tap.prepareForOutputFormatChange()
        }
    }

    private func cancelTapsOutputFormatChangePreparation(uid: String) {
        guard !outputFormatChangeInFlight.contains(uid) else { return }
        for tap in taps.values where tap.currentDeviceUIDs.contains(uid) {
            tap.cancelOutputFormatChangePreparation()
        }
    }

    /// Recreates the aggregate at the device's new rate/format for every affected tap so each IOProc
    /// re-rates to match. Falls back to a full tap recreate if in-controller recreation throws.
    private func handleOutputDeviceFormatChanged(uid: String) async {
        guard !outputFormatChangeInFlight.contains(uid) else { return }
        outputFormatChangeInFlight.insert(uid)
        defer { outputFormatChangeInFlight.remove(uid) }

        if settingsManager.appSettings.bluetoothInputProtection,
           let deviceID = deviceMonitor.device(for: uid)?.id,
           [.bluetooth, .bluetoothLE].contains(deviceID.readTransportType()),
           let newRate = try? deviceID.readNominalSampleRate() {
            bluetoothCallModeWarning = BluetoothInputGuardPolicy.suggestsCallMode(sampleRate: newRate)
                ? "Bluetooth output dropped to \(Int(newRate)) Hz — likely call mode. Select the built-in mic in your call app."
                : nil
            enforceBluetoothInputProtection()
        }

        logger.info("[RATE] Output device \(uid, privacy: .public) format changed — recreating affected taps (clean dip)")
        let affected = taps.filter { $0.value.currentDeviceUIDs.contains(uid) }
        for (pid, tap) in affected {
            do {
                try await tap.recreateForOutputRateChange()
                tapRecoveryCooldownUntil[pid] = currentDate().addingTimeInterval(20)
            } catch {
                logger.error("[RATE] Recreate failed for PID \(pid): \(error.localizedDescription) — falling back to full recreate")
                await recreateTap(for: pid)
            }
        }
        ensureHealthMonitorRunning()
    }

    // MARK: - Bluetooth input protection

    private(set) var bluetoothProtectionStatus = "Waiting for audio devices"
    private(set) var bluetoothCallModeWarning: String?
    @ObservationIgnored private var bluetoothGuardLastWrite = Date.distantPast
    @ObservationIgnored private var bluetoothWakeObserver: NSObjectProtocol?
    @ObservationIgnored private var bluetoothGuardAttempts = 0
    @ObservationIgnored private var bluetoothGuardWindow = Date.distantPast
    @ObservationIgnored private var bluetoothGuardRetry: Task<Void, Never>?

    private func installBluetoothWakeObserver() {
        guard bluetoothWakeObserver == nil else { return }
        bluetoothWakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.enforceBluetoothInputProtection() }
        }
    }

    func isInputAllowedByBluetoothGuard(_ device: AudioDevice) -> Bool {
        BluetoothInputGuardPolicy.allowsInput(.init(uid: device.uid,
            builtIn: device.id.readTransportType() == .builtIn,
            bluetooth: device.id.isBluetoothDevice()),
            enabled: settingsManager.appSettings.bluetoothInputProtection)
    }

    func setBluetoothInputProtection(_ enabled: Bool) {
        bluetoothGuardAttempts = 0
        settingsManager.appSettings.bluetoothInputProtection = enabled
        bluetoothGuardRetry?.cancel()
        bluetoothGuardRetry = nil
        bluetoothCallModeWarning = nil
        if enabled { enforceBluetoothInputProtection() }
        else { bluetoothProtectionStatus = "Off — normal input selection restored" }
    }

    /// Uses existing hardware notifications. One delayed retry prevents a feedback loop.
    @discardableResult
    private func enforceBluetoothInputProtection() -> Bool {
        guard settingsManager.appSettings.bluetoothInputProtection else { return false }
        let lowRateOutput = deviceMonitor.outputDevices.first {
            $0.id.isBluetoothDevice()
                && BluetoothInputGuardPolicy.suggestsCallMode(sampleRate: (try? $0.id.readNominalSampleRate()) ?? 0)
        }
        bluetoothCallModeWarning = lowRateOutput.map {
            "\($0.name) appears to be in call mode. Select the built-in mic in your call app."
        }
        let candidates = deviceMonitor.inputDevices.map {
            BluetoothInputGuardPolicy.Candidate(uid: $0.uid,
                builtIn: $0.id.readTransportType() == .builtIn,
                bluetooth: $0.id.isBluetoothDevice())
        }
        guard let uid = BluetoothInputGuardPolicy.target(in: candidates),
              let target = deviceMonitor.inputDevice(for: uid) else {
            bluetoothProtectionStatus = "Protection unavailable: no built-in microphone"
            return true
        }
        guard deviceVolumeMonitor.defaultInputDeviceUID != uid else {
            bluetoothProtectionStatus = "Default input: \(target.name) (pinned)"
            return true
        }
        guard Date().timeIntervalSince(bluetoothGuardLastWrite) >= 1 else {
            bluetoothProtectionStatus = "Input contention detected — waiting for devices to settle"
            if bluetoothGuardRetry == nil {
                bluetoothGuardRetry = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled, let self else { return }
                    self.bluetoothGuardRetry = nil
                    self.enforceBluetoothInputProtection()
                }
            }
            return true
        }
        if Date().timeIntervalSince(bluetoothGuardWindow) > 10 {
            bluetoothGuardWindow = Date()
            bluetoothGuardAttempts = 0
        }
        guard bluetoothGuardAttempts < 4 else {
            bluetoothProtectionStatus = "Another app keeps claiming the input. Select the built-in mic in that app."
            return true
        }
        bluetoothGuardAttempts += 1
        bluetoothGuardLastWrite = Date()
        if deviceVolumeMonitor.setDefaultInputDevice(target.id) {
            inputEchoTracker.increment(uid)
            bluetoothProtectionStatus = "Requested switch to \(target.name); waiting for confirmation"
        } else {
            bluetoothProtectionStatus = "Could not switch to the built-in mic; check Sound settings"
        }
        return true
    }

    // MARK: - Input Device Lock

    /// Handles changes to the default input device.
    /// Uses state machine to distinguish auto-switch (from device connection) vs user action.
    private func handleDefaultInputDeviceChanged(_ newDefaultInputUID: String) {
        if enforceBluetoothInputProtection() { return }
        // State machine: if we're waiting for macOS to auto-switch after input device connect,
        // check whether this change is the expected auto-switch or user intent.
        if case .pendingAutoSwitch(let pendingUID, let timeoutTask) = inputPriorityState {
            if newDefaultInputUID == pendingUID, settingsManager.appSettings.lockInputDevice {
                // Case 1: macOS auto-switched to the newly connected device — restore locked device.
                // Re-enter PENDING_AUTOSWITCH because macOS may auto-switch multiple times.
                timeoutTask.cancel()
                restoreLockedInputDevice()
                let transport = deviceMonitor.inputDevice(for: pendingUID)?.id.readTransportType()
                let timeout = (transport == .bluetooth || transport == .bluetoothLE)
                    ? btAutoSwitchGracePeriod
                    : autoSwitchGracePeriod
                let newTimeoutTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(timeout))
                    guard let self, !Task.isCancelled else { return }
                    self.inputPriorityState = .stable
                    self.logger.debug("Input auto-switch grace period expired after override")
                }
                inputPriorityState = .pendingAutoSwitch(
                    connectedDeviceUID: pendingUID,
                    timeoutTask: newTimeoutTask
                )
                return
            }
            // Case 2: Our own echo from the override. Consume without disrupting state machine.
            if inputEchoTracker.consume(newDefaultInputUID) {
                return
            }
            // Case 3: Genuine user intent — respect it.
            timeoutTask.cancel()
            inputPriorityState = .stable
        }

        // Suppress echo from our own input device override (when not in pendingAutoSwitch)
        if inputEchoTracker.consume(newDefaultInputUID) {
            return
        }

        // If any input echo counter is pending, skip routing
        if inputEchoTracker.hasPending {
            logger.debug("Skipping input routing — echo pending")
            return
        }

        // If lock is disabled, let system control input freely
        guard settingsManager.appSettings.lockInputDevice else { return }

        // Restore the locked device — any change outside FineTune's UI is either
        // macOS auto-switch or System Settings, and the lock should hold either way.
        // Users change the lock via FineTune's UI (setLockedInputDevice).
        guard let lockedUID = settingsManager.lockedInputDeviceUID else { return }
        if newDefaultInputUID != lockedUID {
            restoreLockedInputDevice()
        }
    }

    /// Restores the locked input device, or falls back to built-in mic if unavailable.
    private func restoreLockedInputDevice() {
        if enforceBluetoothInputProtection() { return }
        guard let lockedUID = settingsManager.lockedInputDeviceUID,
              let lockedDevice = deviceMonitor.inputDevice(for: lockedUID) else {
            // No locked device or it's unavailable - fall back to built-in
            lockToBuiltInMicrophone()
            return
        }

        // Don't restore if already on the locked device
        guard deviceVolumeMonitor.defaultInputDeviceUID != lockedUID else { return }

        logger.info("Restoring locked input device: \(lockedDevice.name)")
        if deviceVolumeMonitor.setDefaultInputDevice(lockedDevice.id) {
            inputEchoTracker.increment(lockedDevice.uid)
        }
    }

    /// Locks the input device to the built-in microphone.
    /// This is a fallback — does NOT update preferredInputDeviceUID.
    private func lockToBuiltInMicrophone() {
        guard let builtInMic = deviceMonitor.inputDevices.first(where: {
            $0.id.readTransportType() == .builtIn
        }) else {
            logger.warning("No built-in microphone found")
            return
        }

        applyInputDeviceLock(builtInMic)
    }

    /// Applies input device lock without changing the user's preferred device.
    /// Used for fallback scenarios (disconnect, built-in mic recovery).
    private func applyInputDeviceLock(_ device: AudioDevice) {
        logger.info("Locking input device to: \(device.name)")
        settingsManager.setLockedInputDeviceUID(device.uid)
        if deviceVolumeMonitor.setDefaultInputDevice(device.id) {
            inputEchoTracker.increment(device.uid)
        }
    }

    /// Called when the user toggles lockInputDevice ON in settings.
    /// Captures the current default input device as the locked and preferred device.
    func handleInputLockEnabled() {
        if enforceBluetoothInputProtection() { return }
        guard let currentUID = deviceVolumeMonitor.defaultInputDeviceUID,
              let device = deviceMonitor.inputDevice(for: currentUID) else {
            return
        }
        logger.info("Input lock enabled, locking to current default: \(device.name)")
        settingsManager.setLockedInputDeviceUID(device.uid)
        settingsManager.setPreferredInputDeviceUID(device.uid)
    }

    /// Called when user explicitly selects an input device (via FineTune UI).
    /// Persists the choice and applies the change.
    func setLockedInputDevice(_ device: AudioDevice) {
        if enforceBluetoothInputProtection() { return }
        logger.info("User locked input device to: \(device.name)")

        // Persist the choice — both current lock and preferred (user intent)
        settingsManager.setLockedInputDeviceUID(device.uid)
        settingsManager.setPreferredInputDeviceUID(device.uid)

        // Apply the change
        if deviceVolumeMonitor.setDefaultInputDevice(device.id) {
            inputEchoTracker.increment(device.uid)
        }
    }

    /// Called when an input device connects — restores locked/preferred device and guards against auto-switch.
    private func handleInputDeviceConnected(_ deviceUID: String, name deviceName: String) {
        if enforceBluetoothInputProtection() { return }
        guard settingsManager.appSettings.lockInputDevice else { return }

        // If the reconnected device is the user's preferred device, restore the lock to it
        if let preferredUID = settingsManager.preferredInputDeviceUID,
           deviceUID == preferredUID,
           settingsManager.lockedInputDeviceUID != preferredUID,
           let device = deviceMonitor.inputDevice(for: deviceUID) {
            logger.info("Preferred input device reconnected: \(deviceName), restoring lock")
            settingsManager.setLockedInputDeviceUID(device.uid)
        }

        // Restore the user's locked device (not priority-based — lock overrides priority)
        restoreLockedInputDevice()

        // Cancel any existing PENDING_AUTOSWITCH before entering a new one
        if case .pendingAutoSwitch(_, let oldTask) = inputPriorityState {
            oldTask.cancel()
        }

        // Always enter PENDING_AUTOSWITCH — macOS may auto-switch to the newly connected
        // device multiple times during BT handshake, even if we just restored the lock.
        let transport = deviceMonitor.inputDevice(for: deviceUID)?.id.readTransportType()
        let timeout = (transport == .bluetooth || transport == .bluetoothLE)
            ? btAutoSwitchGracePeriod
            : autoSwitchGracePeriod

        let timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard let self, !Task.isCancelled else { return }
            self.inputPriorityState = .stable
            self.logger.debug("Input auto-switch grace period expired, no macOS switch detected")
        }

        inputPriorityState = .pendingAutoSwitch(
            connectedDeviceUID: deviceUID,
            timeoutTask: timeoutTask
        )
    }

    /// Handles input device disconnect — uses priority fallback, then built-in mic.
    private func handleInputDeviceDisconnected(_ deviceUID: String) {
        if enforceBluetoothInputProtection() { return }
        // If we were waiting for macOS to auto-switch to this device, cancel — it's gone
        if case .pendingAutoSwitch(let uid, let task) = inputPriorityState, uid == deviceUID {
            task.cancel()
            inputPriorityState = .stable
        }

        // Snapshot before async callbacks can update it
        let wasDefaultInput = deviceUID == deviceVolumeMonitor.defaultInputDeviceUID

        let priorityFallback = Self.resolveHighestPriority(
            priorityOrder: settingsManager.inputDevicePriorityOrder,
            connectedDevices: inputDevices,
            excluding: deviceUID,
            isAlive: isAliveCheck
        )

        // If the disconnected device was the default input, override to priority fallback
        if wasDefaultInput {
            reEvaluateInputDefault(excluding: deviceUID)
        }

        // If the locked device disconnected, update the lock to the fallback (or built-in mic)
        guard settingsManager.appSettings.lockInputDevice,
              settingsManager.lockedInputDeviceUID == deviceUID else { return }

        if let fallbackDevice = priorityFallback {
            logger.info("Locked input device disconnected, falling back to priority: \(fallbackDevice.name)")
            if wasDefaultInput {
                // Default already switched above, just update the lock setting
                settingsManager.setLockedInputDeviceUID(fallbackDevice.uid)
            } else {
                applyInputDeviceLock(fallbackDevice)
            }
        } else {
            logger.info("Locked input device disconnected, falling back to built-in mic")
            lockToBuiltInMicrophone()
        }
    }
}

// MARK: - URLHandlerEngine Conformance

extension AudioEngine: URLHandlerEngine {}
