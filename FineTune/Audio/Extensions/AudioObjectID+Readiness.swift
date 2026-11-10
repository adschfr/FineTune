// FineTune/Audio/Extensions/AudioObjectID+Readiness.swift
import AudioToolbox
import CoreFoundation
import Foundation
import os

private let readinessLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "com.finetuneapp.FineTune",
    category: "DeviceReadiness"
)

// MARK: - Device Readiness

extension AudioObjectID {
    /// Check if an audio device is currently alive and operational.
    /// Uses kAudioDevicePropertyDeviceIsAlive to verify device state.
    /// - Returns: `true` if device is alive, `false` if dead or query fails.
    func isDeviceAlive() -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var isAlive: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(self, &address, 0, nil, &size, &isAlive)
        return status == noErr && isAlive != 0
    }

    /// Waits from this length on are written to the log.
    static var slowReadinessMs: Double { 50 }

    /// Wait for an audio device to become ready, processing HAL events via CFRunLoop.
    /// - Parameters:
    ///   - timeout: Maximum time to wait in seconds (default: 1.0)
    ///   - pollInterval: Time between readiness checks in seconds (default: 0.01)
    /// - Returns: `true` if device became ready within timeout, `false` otherwise.
    /// - Warning: This method blocks the calling thread via CFRunLoopRunInMode. Do not call from the main thread without careful consideration.
    /// - Note: Uses CFRunLoopRunInMode to allow Core Audio HAL events to be processed
    ///         during the wait. This is critical for aggregate device initialization.
    func waitUntilReady(timeout: TimeInterval = 1.0, pollInterval: TimeInterval = 0.01) -> Bool {
        let start = CFAbsoluteTimeGetCurrent()
        let deadline = start + timeout

        while CFAbsoluteTimeGetCurrent() < deadline {
            if isDeviceAlive() {
                // The callers wait on the main thread. Kept in the log from 50 ms on, to see
                // whether these waits are long enough in daily use to be felt.
                let waitedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000
                if waitedMs >= Self.slowReadinessMs {
                    readinessLogger.notice("Device #\(self) ready after \(waitedMs, format: .fixed(precision: 0)) ms")
                }
                return true
            }
            // Process HAL events while waiting - critical for aggregate device stabilization
            CFRunLoopRunInMode(.defaultMode, pollInterval, false)
        }

        readinessLogger.warning("Device #\(self) not ready after \(timeout * 1000, format: .fixed(precision: 0)) ms")
        return false
    }
}
