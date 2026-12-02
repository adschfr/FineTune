// FineTune/Views/Settings/Components/DeviceSwitcherSettingsSection.swift
import SwiftUI

/// Settings for the device switcher: its shortcut, where it opens and what it lists.
struct DeviceSwitcherSettingsSection<Recorder: View>: View {
    /// One line in the device list.
    struct Entry: Identifiable, Equatable {
        let uid: String
        let name: String
        let isConnected: Bool
        var id: String { uid }
    }

    @Bindable var settings: SettingsManager
    let outputs: [AudioDevice]
    let inputs: [AudioDevice]
    @ViewBuilder let recorder: () -> Recorder

    static var howItWorks: String {
        "Opens a switcher for your outputs and microphones. Hold the modifier keys, press the key again to move on, and let go to switch. One quick press takes you back to the output you used before."
    }

    static func positionNote(_ position: DeviceSwitcherPosition) -> String {
        switch position {
        case .pointer: "Opens where the pointer is, and stays fully on screen even in a corner."
        case .center: "Opens in the middle of the screen you are working on."
        }
    }

    /// Connected devices first, in the order given, then devices that were left out and
    /// are not connected right now, by name. Without the latter a device could only be
    /// brought back while it is plugged in.
    static func entries(connected: [AudioDevice], excluded: [String: String]) -> [Entry] {
        let connectedUIDs = Set(connected.map(\.uid))
        let absent = excluded
            .filter { !connectedUIDs.contains($0.key) }
            .map { Entry(uid: $0.key, name: $0.value, isConnected: false) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return connected.map { Entry(uid: $0.uid, name: $0.name, isConnected: true) } + absent
    }

    var body: some View {
        SettingsSection("Device Switcher") {
            SettingsRow("Switch Audio Device", description: Self.howItWorks) {
                recorder()
            }
            SettingsRowDivider()
            SettingsRow("Appears", description: Self.positionNote(settings.appSettings.deviceSwitcherPosition)) {
                Picker("", selection: $settings.appSettings.deviceSwitcherPosition) {
                    ForEach(DeviceSwitcherPosition.allCases) { position in
                        Text(position.displayName).tag(position)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
            }
            SettingsRowDivider()
            SettingsRow(
                "Show Microphones",
                description: "Adds a second row for the microphone. Press arrow down to move into it. When you let go, the output and the microphone you picked are both applied."
            ) {
                Toggle("", isOn: $settings.appSettings.deviceSwitcherShowsInputs)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
            }
            SettingsRowDivider()
            devices
        }
    }

    private var devices: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Devices in the Switcher")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(DesignTokens.Colors.textPrimary)
                Text("Untick what you never switch to. The device in use is always shown, and devices hidden in FineTune stay hidden here too.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .top, spacing: 24) {
                column(
                    "Outputs",
                    entries: Self.entries(connected: outputs, excluded: settings.appSettings.deviceSwitcherExcludedOutputs),
                    excluded: $settings.appSettings.deviceSwitcherExcludedOutputs
                )
                if settings.appSettings.deviceSwitcherShowsInputs {
                    column(
                        "Microphones",
                        entries: Self.entries(connected: inputs, excluded: settings.appSettings.deviceSwitcherExcludedInputs),
                        excluded: $settings.appSettings.deviceSwitcherExcludedInputs
                    )
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func column(_ title: String, entries: [Entry], excluded: Binding<[String: String]>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            if entries.isEmpty {
                Text("None connected")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
            }
            ForEach(entries) { entry in
                Toggle(isOn: Binding(
                    get: { excluded.wrappedValue[entry.uid] == nil },
                    set: { included in
                        if included {
                            excluded.wrappedValue[entry.uid] = nil
                        } else {
                            excluded.wrappedValue[entry.uid] = entry.name
                        }
                    }
                )) {
                    Text(entry.isConnected ? entry.name : "\(entry.name) (not connected)")
                        .font(.system(size: 12))
                        .foregroundStyle(entry.isConnected ? .primary : .secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .toggleStyle(.checkbox)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
