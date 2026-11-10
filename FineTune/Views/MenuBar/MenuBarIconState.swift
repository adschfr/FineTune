// FineTune/Views/MenuBar/MenuBarIconState.swift
// Value types for the menu bar icon. VolumeBucket thresholds mirror
// TahoeStyleHUD.waveIconName / ClassicStyleHUD.waveIconName; the menu bar
// itself shows levels without steps (MenuBarLevel).
// The AppKit NSImage bridge lives in MenuBarIconImage+NSImage.swift.

import Foundation

nonisolated enum MenuBarIconImage: Equatable {
    case systemSymbol(String)
    case asset(String)
    /// Speaker and microphone glyphs with their levels, side by side when both are set.
    case levels(output: MenuBarLevel?, input: MenuBarLevel?)
}

/// The level one glyph of the Speaker style shows.
nonisolated enum MenuBarLevel: Equatable {
    case muted
    /// 0...1 in slider terms. Quantized so that changes too small to see produce no new image.
    case level(Double)

    static let quantizationSteps: Double = 48

    static func reading(volume: Float, muted: Bool) -> MenuBarLevel {
        if muted { return .muted }
        // A corrupted HAL read must not light up the glyph.
        guard volume.isFinite else { return .level(0) }
        let clamped = Double(min(1, max(0, volume)))
        return .level((clamped * quantizationSteps).rounded() / quantizationSteps)
    }
}

nonisolated enum VolumeBucket: Equatable {
    case zero
    case low
    case mid
    case high

    static func bucket(for volume: Float) -> VolumeBucket {
        // NaN falls through to default in a `..<` switch. Force it to .zero so a
        // corrupted HAL read doesn't light up the icon at full volume.
        guard volume.isFinite else { return .zero }
        switch volume {
        case ..<0.01: return .zero
        case ..<0.34: return .low
        case ..<0.67: return .mid
        default:      return .high
        }
    }

    var symbolName: String {
        switch self {
        case .zero: return "speaker.fill"
        case .low:  return "speaker.wave.1.fill"
        case .mid:  return "speaker.wave.2.fill"
        case .high: return "speaker.wave.3.fill"
        }
    }
}

nonisolated enum MenuBarIconState: Equatable {
    case levels(output: MenuBarLevel?, input: MenuBarLevel?)
    case device(symbol: String)
    case staticBaseline(MenuBarIconImage)
    case deviceFlash(symbol: String)

    /// True for the Speaker style, whose image changes with every level change.
    var showsLevels: Bool {
        if case .levels = self { return true }
        return false
    }

    var image: MenuBarIconImage {
        switch self {
        case .levels(let output, let input): return .levels(output: output, input: input)
        case .device(let symbol):        return .systemSymbol(symbol)
        case .staticBaseline(let image): return image
        case .deviceFlash(let symbol):   return .systemSymbol(symbol)
        }
    }
}

// MARK: - Style → baseline mapping

extension MenuBarIconState {
    static func baseline(
        style: MenuBarIconStyle,
        volume: Float,
        muted: Bool,
        deviceSymbol: String = MenuBarIconStyle.device.iconName,
        levelSource: MenuBarLevelSource = .output,
        input: MenuBarLevel = .muted
    ) -> MenuBarIconState {
        switch style {
        case .speaker:
            let output = MenuBarLevel.reading(volume: volume, muted: muted)
            switch levelSource {
            case .output:         return .levels(output: output, input: nil)
            case .outputAndInput: return .levels(output: output, input: input)
            case .input:          return .levels(output: nil, input: input)
            }
        case .device:
            return .device(symbol: deviceSymbol)
        case .default:
            return .staticBaseline(.asset("MenuBarIcon"))
        case .waveform:
            return .staticBaseline(.systemSymbol("waveform"))
        case .equalizer:
            return .staticBaseline(.systemSymbol("slider.vertical.3"))
        }
    }
}
