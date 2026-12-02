// FineTune/Views/Components/StalledOutputNotice.swift
import SwiftUI

/// Shown in the output list for a device FineTune moved away from because it accepts sound
/// and plays none. Without it the device would just be missing from the list.
struct StalledOutputNotice: View {
    let deviceNames: [String]

    static func title(for names: [String]) -> String {
        let list = names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            .formatted(.list(type: .and))
        return names.count == 1 ? "\(list) Is Not Playing Sound" : "\(list) Are Not Playing Sound"
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Spacing.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
                .symbolRenderingMode(.multicolor)
                .font(.callout)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(Self.title(for: deviceNames))
                    .font(.callout)
                    .foregroundStyle(DesignTokens.Colors.textPrimary)
                Text("macOS starts the output, but no sound arrives. FineTune uses the next output and returns as soon as it works. Reconnecting the display or restarting the Mac can help.")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(DesignTokens.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DesignTokens.Spacing.sm)
        .padding(.vertical, DesignTokens.Spacing.sm)
        .accessibilityElement(children: .combine)
    }
}
