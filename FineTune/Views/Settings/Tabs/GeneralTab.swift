// FineTune/Views/Settings/Tabs/GeneralTab.swift
import SwiftUI

@MainActor
struct GeneralTab: View {
    @Bindable var settings: SettingsManager
    let onResetAll: () -> Void

    @State private var showResetConfirmation = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                generalSection
                menuBarSection
                dataSection
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
        .confirmationDialog(
            "Reset all settings?",
            isPresented: $showResetConfirmation,
            titleVisibility: .visible
        ) {
            Button("Reset", role: .destructive) { onResetAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This cannot be undone.")
        }
    }

    // MARK: - General

    private var generalSection: some View {
        SettingsSection("General") {
            SettingsRow(
                "Launch at Login",
                description: "Start FineTune when you log in"
            ) {
                Toggle("", isOn: $settings.appSettings.launchAtLogin)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
            }
            SettingsRowDivider()
            SettingsRow(
                "Theme",
                description: "Match macOS, or lock to Light or Dark"
            ) {
                ThemeTilePicker(selection: $settings.appSettings.appearance)
            }
            SettingsRowDivider()
            SettingsRow(
                "Device Disconnect Alerts",
                description: "Show notification when an audio device disconnects"
            ) {
                Toggle("", isOn: $settings.appSettings.showDeviceDisconnectAlerts)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
            }
        }
    }

    // MARK: - Menu Bar

    private var menuBarSection: some View {
        SettingsSection("Menu Bar") {
            SettingsRow(
                "Icon Style",
                description: "How FineTune appears in your menu bar"
            ) {
                IconStyleSegmentedControl(selection: $settings.appSettings.menuBarIconStyle)
            }
            SettingsRowDivider()
            SettingsRow(
                "Level Shown",
                description: "With the speaker icon style: the output volume, the microphone level, or both"
            ) {
                Picker("", selection: $settings.appSettings.menuBarLevelSource) {
                    ForEach(MenuBarLevelSource.allCases) { source in
                        Text(source.description).tag(source)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
                .disabled(settings.appSettings.menuBarIconStyle != .speaker)
            }
            SettingsRowDivider()
            ScrollVolumeSettingsRows(settings: settings)
            SettingsRowDivider()
            SettingsRow(
                "Popup Size",
                description: "Smaller fits more on screen; larger leaves more breathing room."
            ) {
                PopupSizeTilePicker(selection: $settings.appSettings.popupSize)
            }
        }
    }

    // MARK: - Data

    private var dataSection: some View {
        SettingsSection("Data") {
            SettingsRow(
                "Reset All Settings",
                description: "Clear all volumes, EQ, and device routings"
            ) {
                Button(role: .destructive) {
                    showResetConfirmation = true
                } label: {
                    Text("Reset")
                }
                .buttonStyle(.bordered)
                .tint(.red)
                .controlSize(.small)
            }
        }
    }
}

/// "Scroll to Change Volume" and the options that only matter while it is on.
struct ScrollVolumeSettingsRows: View {
    @Bindable var settings: SettingsManager

    static let limitOnNote = "However hard you swipe, the volume rises no faster than with the volume key held down."
    static let limitOffNote = "A fast swipe can now take the volume to full at once. Take care with headphones."

    var body: some View {
        SettingsRow(
            "Scroll to Change Volume",
            description: "Scroll over the menu bar icon to change the volume of the current output. The scroll has to start on the icon."
        ) {
            toggle($settings.appSettings.scrollOnMenuBarIconEnabled)
        }
        if settings.appSettings.scrollOnMenuBarIconEnabled {
            SettingsRowDivider()
            SettingsRow(
                "Limit How Fast Volume Rises",
                description: settings.appSettings.scrollOnMenuBarIconLimitsRise ? Self.limitOnNote : Self.limitOffNote
            ) {
                toggle($settings.appSettings.scrollOnMenuBarIconLimitsRise)
            }
            .padding(.leading, 16)
            SettingsRowDivider()
            SettingsRow(
                "Reverse Scroll Direction",
                description: "Scroll down to turn the volume up, instead of scrolling up."
            ) {
                toggle($settings.appSettings.scrollOnMenuBarIconReversed)
            }
            .padding(.leading, 16)
        }
    }

    private func toggle(_ isOn: Binding<Bool>) -> some View {
        Toggle("", isOn: isOn)
            .toggleStyle(.switch)
            .controlSize(.small)
            .labelsHidden()
    }
}
