// FineTune/Audio/Engine/OutputClockProbe.swift
import AudioToolbox
import Foundation
import Synchronization
import os

/// What a short IO run on an output device showed.
nonisolated enum OutputClockResult: Equatable, Sendable {
    /// The device called the IO proc: it runs.
    case running
    /// IO was accepted, but no cycle arrived. Seen on an HDMI output whose driver reported a
    /// successful start and then never delivered a timestamp: every app that played to it
    /// waited 10 s in Core Audio and got nothing.
    case silent
    /// IO could not be started for another reason, such as a device that just went away.
    /// No judgement about the device.
    case unavailable
}

/// Asks an output device for a few IO cycles of silence, independent of any tap, to tell a
/// device that does not run from a tap that does not render.
nonisolated enum OutputClockProbe {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.finetuneapp.FineTune", category: "OutputClockProbe")
    private static let queue = DispatchQueue(label: "OutputClockProbe", qos: .utility)

    /// Core Audio's "the device is not running", which a start on such an output ends with
    /// once its wait for a timeline has run out.
    static let notRunningError: OSStatus = 0x73746F70  // 'stop'

    /// - Parameter timeout: how long to wait for the first cycle after IO was accepted. A
    ///   healthy device answers within milliseconds, Bluetooth within about a second.
    static func run(on deviceID: AudioDeviceID, timeout: TimeInterval = 3.0) async -> OutputClockResult {
        await withCheckedContinuation { continuation in
            // Off the main thread: on a device that does not run, the start itself can
            // block until Core Audio gives up.
            queue.async {
                continuation.resume(returning: runBlocking(on: deviceID, timeout: timeout))
            }
        }
    }

    /// How a failed start counts. Only "not running" says the device accepted IO and then
    /// delivered nothing; any other error leaves the device unjudged.
    static func result(forStartError status: OSStatus) -> OutputClockResult {
        status == notRunningError ? .silent : .unavailable
    }

    private static func runBlocking(on deviceID: AudioDeviceID, timeout: TimeInterval) -> OutputClockResult {
        // The IO thread sets the flag, this thread reads it. Raw memory instead of an object,
        // so the callback touches no reference count.
        let cycles = UnsafeMutablePointer<Atomic<Int32>>.allocate(capacity: 1)
        cycles.initialize(to: Atomic(0))
        func release() {
            cycles.deinitialize(count: 1)
            cycles.deallocate()
        }

        var procID: AudioDeviceIOProcID?
        // RT-safe: zeroes the output and sets a lock-free flag, nothing else.
        var err = AudioDeviceCreateIOProcIDWithBlock(&procID, deviceID, nil) { _, _, _, outOutputData, _ in
            let outputs = UnsafeMutableAudioBufferListPointer(outOutputData)
            for buffer in outputs {
                if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
            }
            cycles.pointee.store(1, ordering: .relaxed)
        }
        guard err == noErr, let procID else {
            release()
            return .unavailable
        }
        defer {
            // Returns once no callback is running or can start, so the flag can go.
            AudioDeviceDestroyIOProcID(deviceID, procID)
            release()
        }

        err = AudioDeviceStart(deviceID, procID)
        guard err == noErr else {
            logger.notice("Probe of device \(deviceID): start failed with \(err)")
            return result(forStartError: err)
        }
        defer { AudioDeviceStop(deviceID, procID) }

        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if cycles.pointee.load(ordering: .relaxed) > 0 { return .running }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return cycles.pointee.load(ordering: .relaxed) > 0 ? .running : .silent
    }
}
