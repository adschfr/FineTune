// FineTune/Views/Settings/Tabs/ShortcutsTab.swift
import SwiftUI
import KeyboardShortcuts

@MainActor
struct ShortcutsTab: View {
    @Bindable var settings: SettingsManager
    @Bindable var accessibility: AccessibilityPermissionService
    @Bindable var mediaKeyStatus: MediaKeyStatus
    let mediaKeyMonitor: MediaKeyMonitor
    let shortcutsRegistry: ShortcutsRegistry
    let audioEngine: AudioEngine

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                deviceSwitcherSection
                volumeSection
                mediaKeysSection
                hotkeysSection
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
        .onChange(of: settings.appSettings.mediaKeyControlEnabled) { _, _ in
            mediaKeyMonitor.reconcile()
        }
    }

    // MARK: - Device switcher

    /// The switcher lists what FineTune lists, so devices hidden there are not offered here.
    private var deviceSwitcherSection: some View {
        DeviceSwitcherSettingsSection(
            settings: settings,
            outputs: audioEngine.prioritySortedOutputDevices.filter { !settings.isOutputDeviceHidden($0.uid) },
            inputs: audioEngine.prioritySortedInputDevices.filter { !settings.isInputDeviceHidden($0.uid) }
        ) {
            KeyboardShortcuts.Recorder(
                for: shortcutsRegistry.name(for: .switchAudioDevice),
                onChange: shortcutsRegistry.recordCallback(for: .switchAudioDevice)
            )
            .shortcutValidation(shortcutsRegistry.validation(for: .switchAudioDevice))
        }
    }

    // MARK: - Volume

    private var volumeSection: some View {
        SettingsSection("Volume") {
            SettingsRow(
                "Volume Step",
                description: "How much each keypress changes the volume. Applies to media keys, configured hotkeys, and arrow-key nav in the popup."
            ) {
                Picker("", selection: $settings.appSettings.volumeHotkeyStep) {
                    ForEach(VolumeHotkeyStep.allCases) { step in
                        Text(step.description).tag(step)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
            }
        }
    }

    // MARK: - Media Keys

    private var mediaKeysSection: some View {
        SettingsSection("Media Keys") {
            SettingsRow(
                "Media Keys Control",
                description: "Use F11/F12 (or volume keys) to control FineTune"
            ) {
                Toggle("", isOn: $settings.appSettings.mediaKeyControlEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
            }

            if !accessibility.isTrustedCached {
                SettingsRowDivider()
                AccessibilityPromptStrip(accessibility: accessibility)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            }

            if mediaKeyStatus.isOffline {
                SettingsRowDivider()
                MediaKeyOfflineCard {
                    mediaKeyMonitor.reconcile()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }

            if settings.appSettings.mediaKeyControlEnabled {
                SettingsRowDivider()
                SettingsRow(
                    "Volume HUD",
                    description: "Show FineTune's volume indicator for media keys and volume hotkeys"
                ) {
                    Toggle("", isOn: $settings.appSettings.volumeHUDEnabled)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .labelsHidden()
                }

                if settings.appSettings.volumeHUDEnabled {
                    SettingsRowDivider()
                    SettingsRow(
                        "HUD Style",
                        description: "How the volume indicator appears"
                    ) {
                        HUDStyleSegmentedControl(selection: $settings.appSettings.hudStyle)
                    }
                }
            }
        }
    }

    // MARK: - Hotkeys

    private var hotkeysSection: some View {
        SettingsSection("Hotkeys") {
            // The device switcher has its own section at the top.
            let actions = ShortcutAction.allCases.filter { $0 != .switchAudioDevice }
            ForEach(Array(actions.enumerated()), id: \.element) { index, action in
                if index > 0 { SettingsRowDivider() }
                SettingsRow(
                    action.displayName,
                    description: description(for: action)
                ) {
                    KeyboardShortcuts.Recorder(
                        for: shortcutsRegistry.name(for: action),
                        onChange: shortcutsRegistry.recordCallback(for: action)
                    )
                    .shortcutValidation(shortcutsRegistry.validation(for: action))
                }
            }
        }
    }

    private func description(for action: ShortcutAction) -> String {
        switch action {
        case .togglePopup: "Show or hide the menu bar popup"
        case .targetAppVolumeUp: "Raise volume for the app playing audio"
        case .targetAppVolumeDown: "Lower volume for the app playing audio"
        case .targetAppMuteToggle: "Mute or unmute the app playing audio"
        case .switchAudioDevice: "Pick the output and input at the pointer. Hold the modifier keys, press again to move on, let go to switch"
        case .openSettings: "Open this window from anywhere"
        }
    }
}
