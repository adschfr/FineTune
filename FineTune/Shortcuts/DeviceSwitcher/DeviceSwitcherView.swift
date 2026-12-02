// FineTune/Shortcuts/DeviceSwitcher/DeviceSwitcherView.swift
import AppKit
import SwiftUI

/// What the switcher panel shows. The controller owns it and changes the model.
@Observable
@MainActor
final class DeviceSwitcherState {
    var model = DeviceSwitcherModel(outputs: [], inputs: [], currentOutputUID: nil, currentInputUID: nil)
    var icons: [String: NSImage] = [:]
}

struct DeviceSwitcherView: View {
    let state: DeviceSwitcherState
    var onHover: (String, DeviceSwitcherModel.Row) -> Void = { _, _ in }
    var onClick: (String, DeviceSwitcherModel.Row) -> Void = { _, _ in }
    /// False draws the plain material also where glass is available. An image renderer
    /// cannot draw glass.
    var usesGlass = true

    static let tileWidth: CGFloat = 96
    static let iconSize: CGFloat = 40
    static let cornerRadius: CGFloat = 26

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            row(.output, title: "Output", fallbackSymbol: "speaker.wave.2.fill")
            if !state.model.inputs.isEmpty {
                row(.input, title: "Input", fallbackSymbol: "mic.fill")
            }
        }
        .padding(14)
        .background { background }
        .fixedSize()
    }

    @ViewBuilder
    private var background: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        if #available(macOS 26.0, *), usesGlass {
            Color.clear.glassEffect(.regular, in: shape)
        } else {
            shape.fill(.regularMaterial)
                .overlay { shape.strokeBorder(DesignTokens.Colors.hudBorder, lineWidth: 1) }
        }
    }

    private func row(_ row: DeviceSwitcherModel.Row, title: String, fallbackSymbol: String) -> some View {
        let model = state.model
        return VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 8)
            let lines = DeviceSwitcherDevices.lines(model.items(in: row))
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    HStack(alignment: .top, spacing: 4) {
                        ForEach(line) { item in
                            tile(
                                item,
                                row: row,
                                isSelected: model.selectedUID(in: row) == item.uid,
                                isRowActive: model.activeRow == row,
                                isCurrent: (row == .output ? model.currentOutputUID : model.currentInputUID) == item.uid,
                                fallbackSymbol: fallbackSymbol
                            )
                        }
                    }
                }
            }
        }
    }

    private func tile(
        _ item: DeviceSwitcherModel.Item,
        row: DeviceSwitcherModel.Row,
        isSelected: Bool,
        isRowActive: Bool,
        isCurrent: Bool,
        fallbackSymbol: String
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return VStack(spacing: 6) {
            icon(for: item, fallbackSymbol: fallbackSymbol)
                .frame(width: Self.iconSize, height: Self.iconSize)
                .overlay(alignment: .bottomTrailing) {
                    if isCurrent {
                        Image(systemName: "checkmark.circle.fill")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color.accentColor)
                            .font(.system(size: 14))
                            .offset(x: 5, y: 4)
                            .accessibilityHidden(true)
                    }
                }
            Text(item.name)
                .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? .primary : .secondary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 6)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .frame(width: Self.tileWidth, height: 104, alignment: .top)
        .background {
            if isSelected {
                // The row the keys move in shows a filled tile, the other one an outline.
                if isRowActive {
                    shape.fill(.primary.opacity(0.14))
                } else {
                    shape.strokeBorder(.primary.opacity(0.22), lineWidth: 1.5)
                }
            }
        }
        .opacity(item.isEnabled ? 1 : 0.35)
        .contentShape(shape)
        .onHover { inside in
            if inside, item.isEnabled { onHover(item.uid, row) }
        }
        .onTapGesture {
            if item.isEnabled { onClick(item.uid, row) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.name)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder
    private func icon(for item: DeviceSwitcherModel.Item, fallbackSymbol: String) -> some View {
        if let image = state.icons[item.uid] {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .foregroundStyle(.primary)
        } else {
            Image(systemName: fallbackSymbol)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .padding(4)
                .foregroundStyle(.primary)
        }
    }
}
