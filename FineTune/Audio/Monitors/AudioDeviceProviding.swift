import AudioToolbox

@MainActor
protocol AudioDeviceProviding: AnyObject {
    var outputDevices: [AudioDevice] { get }
    var inputDevices: [AudioDevice] { get }

    var onDeviceDisconnected: ((_ uid: String, _ name: String) -> Void)? { get set }
    var onDeviceConnected: ((_ uid: String, _ name: String) -> Void)? { get set }
    var onInputDeviceDisconnected: ((_ uid: String, _ name: String) -> Void)? { get set }
    var onInputDeviceConnected: ((_ uid: String, _ name: String) -> Void)? { get set }

    func device(for uid: String) -> AudioDevice?
    func device(for id: AudioDeviceID) -> AudioDevice?
    func inputDevice(for uid: String) -> AudioDevice?

    /// True for a display output that is in Core Audio but left out of `outputDevices`
    /// because macOS no longer lists its screen.
    func isOutputOfAbsentDisplay(_ uid: String) -> Bool

    /// Outputs that are in Core Audio but left out of `outputDevices` because they accept
    /// IO and deliver none (see `OutputClockProbe`). They count as disconnected.
    var stalledOutputUIDs: Set<String> { get }
    /// Marks or clears a stalled output. The device leaves or rejoins `outputDevices`
    /// through the normal disconnect and connect callbacks.
    func setOutputStalled(_ uid: String, _ stalled: Bool)
    /// Core Audio ID and name of a stalled output, for probing it again.
    func stalledOutput(for uid: String) -> AudioDevice?

    func start()
    func stop()
}

extension AudioDeviceProviding {
    // Default for providers that do not hide display outputs
    func isOutputOfAbsentDisplay(_ uid: String) -> Bool { false }
    // Defaults for providers that do not hide stalled outputs
    var stalledOutputUIDs: Set<String> { [] }
    func setOutputStalled(_ uid: String, _ stalled: Bool) {}
    func stalledOutput(for uid: String) -> AudioDevice? { nil }
}
