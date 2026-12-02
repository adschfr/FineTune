// FineTuneTests/DeviceSwitcherTests.swift
// The device switcher: which device is picked, where the panel goes, and how the
// shortcut, the keys and the pointer drive it. No window is shown.

import AppKit
import AudioToolbox
import SwiftUI
import Testing
@testable import FineTune

private func item(_ uid: String, enabled: Bool = true) -> DeviceSwitcherModel.Item {
    .init(uid: uid, name: uid.uppercased(), isEnabled: enabled)
}

private final class ModelBox {
    var model: DeviceSwitcherModel
    init(_ model: DeviceSwitcherModel) { self.model = model }
}

private func makeModel(
    outputs: [DeviceSwitcherModel.Item] = [item("tv"), item("speakers"), item("airpods")],
    inputs: [DeviceSwitcherModel.Item] = [item("mic"), item("airpods-mic")],
    output: String? = "tv",
    input: String? = "mic"
) -> ModelBox {
    ModelBox(DeviceSwitcherModel(outputs: outputs, inputs: inputs, currentOutputUID: output, currentInputUID: input))
}

struct DeviceSwitcherModelTests {
    @Test("It opens on the devices in use, with nothing to apply")
    func startsOnCurrent() {
        let box = makeModel()
        #expect(box.model.selectedOutputUID == "tv")
        #expect(box.model.selectedInputUID == "mic")
        #expect(box.model.outputToApply == nil)
        #expect(box.model.inputToApply == nil)
        #expect(box.model.activeRow == .output)
    }

    @Test("The first press goes to the output used before")
    func firstPressGoesBack() {
        let box = makeModel()
        box.model.selectOutputForFirstPress(previousUID: "airpods")
        #expect(box.model.outputToApply == "airpods")
    }

    @Test("Without an earlier output, or when it is gone, the first press takes the next one")
    func firstPressFallsBackToNext() {
        for previous in [nil, "tv", "unplugged"] as [String?] {
            let box = makeModel()
            box.model.selectOutputForFirstPress(previousUID: previous)
            #expect(box.model.outputToApply == "speakers")
        }
    }

    @Test("Further presses move on and wrap around")
    func advanceWraps() {
        let box = makeModel()
        box.model.advance(by: 1)
        #expect(box.model.selectedOutputUID == "speakers")
        box.model.advance(by: 1)
        box.model.advance(by: 1)
        #expect(box.model.selectedOutputUID == "tv")
        #expect(box.model.outputToApply == nil)
        box.model.advance(by: -1)
        #expect(box.model.selectedOutputUID == "airpods")
    }

    @Test("Devices that cannot be chosen are skipped")
    func skipsDisabled() {
        let box = makeModel(inputs: [item("mic"), item("guarded", enabled: false), item("usb")])
        box.model.activate(.input)
        box.model.advance(by: 1)
        #expect(box.model.selectedInputUID == "usb")
        box.model.advance(by: 1)
        #expect(box.model.selectedInputUID == "mic")
        box.model.select("guarded", in: .input)
        #expect(box.model.selectedInputUID == "mic")
    }

    @Test("Both rows keep their own selection and apply together")
    func bothRows() {
        let box = makeModel()
        box.model.advance(by: 2)
        box.model.activate(.input)
        box.model.advance(by: 1)
        #expect(box.model.outputToApply == "airpods")
        #expect(box.model.inputToApply == "airpods-mic")
        box.model.activate(.output)
        #expect(box.model.activeRow == .output)
    }

    @Test("A row with nothing to choose cannot become active")
    func emptyRowStaysInactive() {
        let box = makeModel(inputs: [])
        box.model.activate(.input)
        #expect(box.model.activeRow == .output)
    }

    @Test("A current device that is not listed leaves the row without a selection until one is made")
    func currentNotListed() {
        let box = makeModel(output: "elsewhere")
        #expect(box.model.selectedOutputUID == nil)
        box.model.advance(by: 1)
        #expect(box.model.selectedOutputUID == "tv")
        #expect(box.model.outputToApply == "tv")
    }
}

struct DeviceSwitcherPlacementTests {
    private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    private let size = CGSize(width: 400, height: 250)
    private let margin = DeviceSwitcherPlacement.margin

    @Test("In the open it is centred on the pointer")
    func centred() {
        let origin = DeviceSwitcherPlacement.origin(pointer: CGPoint(x: 700, y: 450), size: size, visibleFrame: screen)
        #expect(origin == CGPoint(x: 500, y: 325))
    }

    @Test("In every corner the whole panel stays on screen", arguments: [
        CGPoint(x: 0, y: 0), CGPoint(x: 1440, y: 0), CGPoint(x: 0, y: 900), CGPoint(x: 1440, y: 900), CGPoint(x: 720, y: 899)
    ])
    func corners(pointer: CGPoint) {
        let origin = DeviceSwitcherPlacement.origin(pointer: pointer, size: size, visibleFrame: screen)
        let frame = CGRect(origin: origin, size: size)
        #expect(screen.insetBy(dx: margin, dy: margin).contains(frame))
    }

    @Test("On a second screen it uses that screen's frame")
    func secondScreen() {
        let second = CGRect(x: 1440, y: -200, width: 1920, height: 1080)
        let origin = DeviceSwitcherPlacement.origin(pointer: CGPoint(x: 1441, y: -199), size: size, visibleFrame: second)
        #expect(origin == CGPoint(x: 1440 + margin, y: -200 + margin))
    }

    @Test("A panel larger than the screen starts at the lower left")
    func tooLarge() {
        let small = CGRect(x: 0, y: 0, width: 300, height: 200)
        let origin = DeviceSwitcherPlacement.origin(pointer: CGPoint(x: 150, y: 100), size: size, visibleFrame: small)
        #expect(origin == CGPoint(x: margin, y: margin))
    }
}

@MainActor
struct DeviceSwitcherControllerTests {
    private final class World {
        var output = "tv"
        var input = "mic"
        var modifiers: NSEvent.ModifierFlags = []
        var pointer = NSPoint(x: 500, y: 500)
        var guardedInputs: Set<String> = []
        var setOutputs: [String] = []
        var setInputs: [String] = []
    }

    private func device(_ uid: String, id: AudioDeviceID) -> AudioDevice {
        AudioDevice(id: id, uid: uid, name: uid.uppercased(), icon: nil, supportsAutoEQ: false)
    }

    private func makeController(shortcut: NSEvent.ModifierFlags = [.option]) -> (DeviceSwitcherController, World) {
        let world = World()
        let outputs = [device("tv", id: 1), device("speakers", id: 2), device("airpods", id: 3)]
        let inputs = [device("mic", id: 4), device("airpods-mic", id: 5)]
        let controller = DeviceSwitcherController(source: .init(
            outputs: { outputs },
            inputs: { inputs },
            currentOutputUID: { world.output },
            currentInputUID: { world.input },
            isInputEnabled: { !world.guardedInputs.contains($0.uid) },
            icon: { _ in nil },
            setOutput: { world.setOutputs.append($0.uid); world.output = $0.uid },
            setInput: { world.setInputs.append($0.uid); world.input = $0.uid }
        ))
        controller.showsPanel = false
        controller.shortcutModifiers = { shortcut }
        controller.currentModifiers = { world.modifiers }
        controller.pointerLocation = { world.pointer }
        return (controller, world)
    }

    @Test("Press and release switches to the next output; the same again switches back")
    func tapTogglesBetweenTwoOutputs() async {
        let (controller, world) = makeController()
        world.modifiers = [.option]
        controller.shortcutPressed()
        #expect(controller.isOpen)
        world.modifiers = []
        #expect(await waitUntil { !controller.isOpen })
        #expect(world.setOutputs == ["speakers"])

        world.modifiers = [.option]
        controller.shortcutPressed()
        world.modifiers = []
        #expect(await waitUntil { !controller.isOpen })
        #expect(world.setOutputs == ["speakers", "tv"])
    }

    @Test("While the modifier is held each press moves on, and nothing changes until it is let go")
    func holdAndCycle() async {
        let (controller, world) = makeController()
        world.modifiers = [.option]
        controller.shortcutPressed()
        controller.shortcutPressed()
        await settle()
        #expect(controller.isOpen)
        #expect(world.setOutputs.isEmpty)
        #expect(controller.state.model.selectedOutputUID == "airpods")

        world.modifiers = []
        #expect(await waitUntil { !controller.isOpen })
        #expect(world.setOutputs == ["airpods"])
    }

    @Test("Another modifier that stays down does not keep the switcher open")
    func otherModifierDoesNotCount() async {
        let (controller, world) = makeController(shortcut: [.option])
        world.modifiers = [.option, .shift]
        controller.shortcutPressed()
        world.modifiers = [.shift]
        #expect(await waitUntil { !controller.isOpen })
    }

    @Test("Arrow keys pick the input row; letting go applies output and input together")
    func keysAndBothRows() async {
        let (controller, world) = makeController()
        world.modifiers = [.option]
        controller.shortcutPressed()
        #expect(controller.handle(.down))
        #expect(controller.handle(.right))
        world.modifiers = []
        #expect(await waitUntil { !controller.isOpen })
        #expect(world.setOutputs == ["speakers"])
        #expect(world.setInputs == ["airpods-mic"])
    }

    @Test("Esc closes without a change")
    func escapeCancels() async {
        let (controller, world) = makeController()
        world.modifiers = [.option]
        controller.shortcutPressed()
        #expect(controller.handle(.cancel))
        world.modifiers = []
        await settle()
        #expect(!controller.isOpen)
        #expect(world.setOutputs.isEmpty)
        #expect(world.setInputs.isEmpty)
    }

    @Test("A shortcut without modifier keys stays open until Return")
    func stickyWithoutModifiers() async {
        let (controller, world) = makeController(shortcut: [])
        controller.shortcutPressed()
        await settle()
        #expect(controller.isOpen)
        controller.shortcutPressed()
        #expect(controller.state.model.selectedOutputUID == "airpods")
        #expect(controller.handle(.confirm))
        #expect(!controller.isOpen)
        #expect(world.setOutputs == ["airpods"])
    }

    @Test("The pointer picks a device only after it has moved, a click applies at once")
    func pointer() {
        let (controller, world) = makeController(shortcut: [])
        controller.shortcutPressed()
        // The panel opened under the resting pointer.
        controller.pointerEntered("airpods", row: .output)
        #expect(controller.state.model.selectedOutputUID == "speakers")
        world.pointer = NSPoint(x: 520, y: 500)
        controller.pointerEntered("airpods", row: .output)
        #expect(controller.state.model.selectedOutputUID == "airpods")

        controller.clicked("tv", row: .output)
        #expect(!controller.isOpen)
        // The TV was already in use: nothing to switch.
        #expect(world.setOutputs.isEmpty)
    }

    @Test("An output changed elsewhere becomes the one a press goes back to")
    func tracksOutsideChanges() async {
        let (controller, world) = makeController(shortcut: [])
        controller.shortcutPressed()
        controller.handle(.cancel)
        world.output = "airpods"   // chosen in the popup, say

        controller.shortcutPressed()
        #expect(controller.state.model.selectedOutputUID == "tv")
        controller.handle(.confirm)
        #expect(world.setOutputs == ["tv"])
    }

    @Test("An input held back by the Bluetooth guard is shown but cannot be picked")
    func guardedInput() {
        let (controller, world) = makeController(shortcut: [])
        world.guardedInputs = ["airpods-mic"]
        controller.shortcutPressed()
        controller.handle(.down)
        controller.handle(.right)
        #expect(controller.state.model.selectedInputUID == "mic")
        controller.handle(.cancel)
    }

    @Test("Keys map to what the switcher understands")
    func keyMapping() throws {
        func event(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                          context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
        }
        #expect(DeviceSwitcherController.key(for: try event(124)) == .right)
        #expect(DeviceSwitcherController.key(for: try event(123)) == .left)
        #expect(DeviceSwitcherController.key(for: try event(125)) == .down)
        #expect(DeviceSwitcherController.key(for: try event(126)) == .up)
        #expect(DeviceSwitcherController.key(for: try event(48)) == .next)
        #expect(DeviceSwitcherController.key(for: try event(48, [.shift])) == .previous)
        #expect(DeviceSwitcherController.key(for: try event(36)) == .confirm)
        #expect(DeviceSwitcherController.key(for: try event(53)) == .cancel)
        #expect(DeviceSwitcherController.key(for: try event(0)) == nil)
    }
}

// MARK: - What the switcher lists and where it opens

struct DeviceSwitcherOptionsTests {
    private func listed(_ all: [String], current: String?, hidden: Set<String> = [], excluded: Set<String> = []) -> [String] {
        DeviceSwitcherDevices.listed(all, uid: { $0 }, currentUID: current, isHidden: { hidden.contains($0) }, excluded: excluded)
    }

    @Test("Devices left out of the switcher or hidden in FineTune are not listed")
    func leftOut() {
        #expect(listed(["tv", "teams", "blackhole", "airpods"], current: "tv", hidden: ["blackhole"], excluded: ["teams"]) == ["tv", "airpods"])
    }

    @Test("The device in use is listed even when it was left out")
    func currentAlwaysListed() {
        #expect(listed(["tv", "teams"], current: "teams", excluded: ["teams"]) == ["tv", "teams"])
    }

    @Test("If everything was left out, everything is listed")
    func neverEmpty() {
        #expect(listed(["tv", "speakers"], current: nil, excluded: ["tv", "speakers"]) == ["tv", "speakers"])
    }

    @Test("The order stays the one given")
    func keepsOrder() {
        #expect(listed(["c", "a", "b"], current: "a") == ["c", "a", "b"])
    }

    @Test("Up to five tiles share a line, more are split evenly")
    func lines() {
        #expect(DeviceSwitcherDevices.lines([Int]()).isEmpty)
        #expect(DeviceSwitcherDevices.lines(Array(1...5)) == [[1, 2, 3, 4, 5]])
        #expect(DeviceSwitcherDevices.lines(Array(1...6)) == [[1, 2, 3], [4, 5, 6]])
        #expect(DeviceSwitcherDevices.lines(Array(1...7)) == [[1, 2, 3, 4], [5, 6, 7]])
        #expect(DeviceSwitcherDevices.lines(Array(1...11)).map(\.count) == [4, 4, 3])
    }

    @Test("Centred, the panel sits in the middle of the screen in use")
    func centred() {
        let screen = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        let origin = DeviceSwitcherPlacement.centered(size: CGSize(width: 400, height: 200), visibleFrame: screen)
        #expect(origin == CGPoint(x: 1440 + 760, y: 440))
    }

    @Test("The switcher opens at the pointer and shows microphones unless set otherwise")
    func defaults() throws {
        let fresh = AppSettings()
        #expect(fresh.deviceSwitcherPosition == .pointer)
        #expect(fresh.deviceSwitcherShowsInputs)
        #expect(fresh.deviceSwitcherExcludedOutputs.isEmpty)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(decoded.deviceSwitcherPosition == .pointer)
        #expect(decoded.deviceSwitcherShowsInputs)
        #expect(decoded.deviceSwitcherExcludedInputs.isEmpty)
    }

    @Test("The choices survive saving and loading")
    func roundTrip() throws {
        var settings = AppSettings()
        settings.deviceSwitcherPosition = .center
        settings.deviceSwitcherShowsInputs = false
        settings.deviceSwitcherExcludedOutputs = ["uid-teams": "Teams Audio"]
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded.deviceSwitcherPosition == .center)
        #expect(!decoded.deviceSwitcherShowsInputs)
        #expect(decoded.deviceSwitcherExcludedOutputs == ["uid-teams": "Teams Audio"])
    }

    @Test("The settings list shows connected devices first, then left-out ones that are not connected")
    @MainActor
    func settingsEntries() {
        typealias Section = DeviceSwitcherSettingsSection<EmptyView>
        let connected = [
            AudioDevice(id: 1, uid: "tv", name: "TV", icon: nil, supportsAutoEQ: false),
            AudioDevice(id: 2, uid: "teams", name: "Teams Audio", icon: nil, supportsAutoEQ: false)
        ]
        let entries = Section.entries(connected: connected, excluded: ["teams": "Teams Audio", "old": "Old Speaker", "abc": "A Headset"])
        #expect(entries.map(\.uid) == ["tv", "teams", "abc", "old"])
        #expect(entries.map(\.isConnected) == [true, true, false, false])
    }
}

// MARK: - Shortcuts that collide

struct ShortcutConflictTests {
    private let chord = ShortcutCodable(keyCode: 42, modifiers: 256)
    private let other = ShortcutCodable(keyCode: 42, modifiers: 2048)

    @Test("A chord another action already has is reported with that action")
    func conflict() {
        let assigned = [ShortcutAction.togglePopup.rawValue: chord]
        #expect(ShortcutsRegistry.conflict(of: chord, for: .switchAudioDevice, in: assigned) == .togglePopup)
    }

    @Test("Recording the same chord again for the same action is no conflict")
    func sameAction() {
        let assigned = [ShortcutAction.togglePopup.rawValue: chord]
        #expect(ShortcutsRegistry.conflict(of: chord, for: .togglePopup, in: assigned) == nil)
    }

    @Test("The same key with other modifier keys is a different chord")
    func differentModifiers() {
        let assigned = [ShortcutAction.togglePopup.rawValue: chord]
        #expect(ShortcutsRegistry.conflict(of: other, for: .openSettings, in: assigned) == nil)
        #expect(ShortcutsRegistry.conflict(of: chord, for: .openSettings, in: [:]) == nil)
    }

    @Test("Every action has a name and an identifier of its own")
    func actionsAreDistinct() {
        #expect(Set(ShortcutAction.allCases.map(\.rawValue)).count == ShortcutAction.allCases.count)
        #expect(Set(ShortcutAction.allCases.map(\.displayName)).count == ShortcutAction.allCases.count)
        #expect(ShortcutAction.allCases.contains(.openSettings))
    }
}
