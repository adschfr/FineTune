// FineTune/Audio/Engine/CrossfadeOrchestrator.swift
import AudioToolbox
import os

/// Error types for crossfade and tap operations
enum CrossfadeError: LocalizedError {
    case tapCreationFailed(OSStatus)
    case aggregateCreationFailed(OSStatus)
    case deviceNotReady
    case secondaryTapFailed
    case noTapDescription

    var errorDescription: String? {
        switch self {
        case .tapCreationFailed(let status):
            return "Failed to create process tap: \(status)"
        case .aggregateCreationFailed(let status):
            return "Failed to create aggregate device: \(status)"
        case .deviceNotReady:
            return "Device not ready within timeout"
        case .secondaryTapFailed:
            return "Secondary tap invalid after timeout"
        case .noTapDescription:
            return "No tap description available"
        }
    }
}

/// Configuration for crossfade behavior during device switching.
/// The crossfade overlaps audio from old and new devices using equal-power curves
/// to maintain perceived loudness during the transition.
enum CrossfadeConfig {
    /// 50ms is short enough to feel instantaneous but long enough to avoid clicks.
    /// Shorter durations risk audible artifacts; longer durations feel sluggish.
    /// Can be overridden via UserDefaults for testing/debugging.
    static let defaultDuration: TimeInterval = 0.050  // 50ms

    static var duration: TimeInterval {
        let custom = UserDefaults.standard.double(forKey: "FineTuneCrossfadeDuration")
        return custom > 0 ? custom : defaultDuration
    }

    static func totalSamples(at sampleRate: Double) -> Int64 {
        max(1, Int64(sampleRate * duration))
    }
}

/// How a tap moves to another output device.
nonisolated enum DeviceSwitchMode: Equatable {
    /// The tap is suspended: rebuild it on the new device and leave it stopped. Neither the
    /// old nor the new device starts IO until the app plays again.
    case stopped
    /// The old device is gone: tear down and rebuild.
    case destructive
    /// The app is silent: build the new tap and promote it without waiting for a fade.
    case direct
    /// The app may be playing: blend from the old device to the new one.
    case crossfade

    /// Peak level above which a tap counts as playing right now (-60 dBFS).
    static let audibleLevel: Float = 0.001

    /// - Parameters:
    ///   - wasSuspended: the tap's IO proc was stopped when the switch began, which the
    ///     engine does once the app is silent. Restarting it for the switch would run IO on
    ///     the device the tap is leaving. On AirPods that another device has just taken
    ///     over, macOS reads this as the Mac using them and takes them back.
    ///   - isAudible: the tap carries sound right now. A running tap without sound has
    ///     nothing to blend either, and its replacement gets no callbacks to fade with.
    static func mode(sourceDeviceDead: Bool, wasSuspended: Bool, isAudible: Bool) -> DeviceSwitchMode {
        if wasSuspended { return .stopped }
        if sourceDeviceDead { return .destructive }
        return isAudible ? .crossfade : .direct
    }
}
