// FineTune/Shortcuts/DeviceSwitcher/DeviceSwitcherController.swift
import AppKit
import SwiftUI
import os

@MainActor
protocol DeviceSwitcherPresenting: AnyObject {
    /// The shortcut was pressed: opens the switcher, or moves the selection on when it is open.
    func shortcutPressed()
}

/// A panel that takes key presses without making FineTune the active app, so the app in
/// front keeps playing and keeps its place.
private final class DeviceSwitcherPanel: NSPanel {
    var onKeyDown: ((NSEvent) -> Bool)?
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        if onKeyDown?(event) != true { super.keyDown(with: event) }
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

/// Opens the device switcher at the pointer and runs it like the app switcher of macOS.
///
/// With a shortcut that has modifier keys: press to open, press again to move on, let go
/// of the modifiers to apply. A press and release at once switches back to the output
/// used before. A shortcut without modifiers opens the switcher until Return or Esc.
/// Arrow keys, Tab, the pointer and a click work in both cases.
@MainActor
final class DeviceSwitcherController: DeviceSwitcherPresenting {
    /// Where the devices come from and how a choice is applied.
    struct Source {
        var outputs: () -> [AudioDevice]
        var inputs: () -> [AudioDevice]
        var currentOutputUID: () -> String?
        var currentInputUID: () -> String?
        var isInputEnabled: (AudioDevice) -> Bool
        var icon: (AudioDevice) -> NSImage?
        var setOutput: (AudioDevice) -> Void
        var setInput: (AudioDevice) -> Void
    }

    /// Key presses the switcher understands, apart from the shortcut itself.
    enum Key: Equatable {
        case left, right, up, down, next, previous, confirm, cancel
    }

    private let source: Source
    /// Modifier keys of the shortcut that opens the switcher, empty when it has none.
    var shortcutModifiers: () -> NSEvent.ModifierFlags = { [] }
    /// Modifier keys held down right now. Overridable for testing.
    var currentModifiers: () -> NSEvent.ModifierFlags = { NSEvent.modifierFlags }
    /// Pointer position in screen coordinates. Overridable for testing.
    var pointerLocation: () -> NSPoint = { NSEvent.mouseLocation }
    /// Where the panel opens.
    var position: () -> DeviceSwitcherPosition = { .pointer }
    /// Tests run the logic without a window.
    var showsPanel = true

    let state = DeviceSwitcherState()
    private(set) var isOpen = false
    private var outputsByUID: [String: AudioDevice] = [:]
    private var inputsByUID: [String: AudioDevice] = [:]
    private var lastKnownOutputUID: String?
    private var previousOutputUID: String?

    private var panel: DeviceSwitcherPanel?
    private var releaseWatch: Task<Void, Never>?
    private var clickMonitors: [Any] = []
    private var pointerAtOpen: NSPoint = .zero
    private var pointerHasMoved = false
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.finetuneapp.FineTune", category: "DeviceSwitcher")

    private static let modifierMask: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
    /// How far the pointer has to move before it takes over the selection. The panel opens
    /// under the pointer, which must not pick a device just by being there.
    private static let pointerSlack: CGFloat = 3

    init(source: Source) {
        self.source = source
    }

    // MARK: - Shortcut

    func shortcutPressed() {
        if isOpen {
            state.model.advance(by: 1)
            return
        }
        open()
    }

    private func open() {
        let outputs = source.outputs()
        let inputs = source.inputs()
        guard !outputs.isEmpty else { return }

        let currentOutput = source.currentOutputUID()
        if let lastKnownOutputUID, lastKnownOutputUID != currentOutput {
            // The output changed some other way since the switcher was last open.
            previousOutputUID = lastKnownOutputUID
        }
        lastKnownOutputUID = currentOutput

        outputsByUID = Dictionary(outputs.map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first })
        inputsByUID = Dictionary(inputs.map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first })
        var model = DeviceSwitcherModel(
            outputs: outputs.map { .init(uid: $0.uid, name: $0.name) },
            inputs: inputs.map { .init(uid: $0.uid, name: $0.name, isEnabled: source.isInputEnabled($0)) },
            currentOutputUID: currentOutput,
            currentInputUID: source.currentInputUID()
        )
        model.selectOutputForFirstPress(previousUID: previousOutputUID)
        state.model = model
        var icons: [String: NSImage] = [:]
        for device in outputs + inputs {
            icons[device.uid] = source.icon(device)
        }
        state.icons = icons

        isOpen = true
        pointerAtOpen = pointerLocation()
        pointerHasMoved = false
        if showsPanel { showPanel() }

        // With modifier keys in the shortcut, letting go of them applies the selection.
        let held = shortcutModifiers().intersection(Self.modifierMask)
        if !held.isEmpty { watchForRelease(of: held) }
    }

    /// Applies the selection once none of the shortcut's modifier keys is held any more.
    /// Polled while the switcher is open: reading the modifier state needs no permission,
    /// unlike watching key events of other apps.
    private func watchForRelease(of modifiers: NSEvent.ModifierFlags) {
        releaseWatch?.cancel()
        releaseWatch = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.isOpen else { return }
                if self.modifiersReleased(modifiers) {
                    self.commit()
                    return
                }
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
    }

    func modifiersReleased(_ modifiers: NSEvent.ModifierFlags) -> Bool {
        currentModifiers().intersection(modifiers).isEmpty
    }

    // MARK: - Keys and pointer

    /// Returns whether the key was used.
    @discardableResult
    func handle(_ key: Key) -> Bool {
        guard isOpen else { return false }
        switch key {
        case .left, .previous: state.model.advance(by: -1)
        case .right, .next: state.model.advance(by: 1)
        case .up: state.model.activate(.output)
        case .down: state.model.activate(.input)
        case .confirm: commit()
        case .cancel: cancel()
        }
        return true
    }

    static func key(for event: NSEvent) -> Key? {
        switch event.keyCode {
        case 123: return .left
        case 124: return .right
        case 126: return .up
        case 125: return .down
        case 48: return event.modifierFlags.contains(.shift) ? .previous : .next
        case 36, 76, 49: return .confirm
        case 53: return .cancel
        default: return nil
        }
    }

    func pointerEntered(_ uid: String, row: DeviceSwitcherModel.Row) {
        if !pointerHasMoved {
            let now = pointerLocation()
            pointerHasMoved = abs(now.x - pointerAtOpen.x) > Self.pointerSlack || abs(now.y - pointerAtOpen.y) > Self.pointerSlack
        }
        guard pointerHasMoved else { return }
        state.model.select(uid, in: row)
    }

    func clicked(_ uid: String, row: DeviceSwitcherModel.Row) {
        guard isOpen else { return }
        state.model.select(uid, in: row)
        commit()
    }

    // MARK: - Result

    func commit() {
        guard isOpen else { return }
        let model = state.model
        close()
        if let uid = model.outputToApply, let device = outputsByUID[uid] {
            previousOutputUID = model.currentOutputUID
            lastKnownOutputUID = uid
            source.setOutput(device)
        }
        if let uid = model.inputToApply, let device = inputsByUID[uid] {
            source.setInput(device)
        }
    }

    func cancel() {
        guard isOpen else { return }
        close()
    }

    private func close() {
        isOpen = false
        releaseWatch?.cancel()
        releaseWatch = nil
        for monitor in clickMonitors { NSEvent.removeMonitor(monitor) }
        clickMonitors = []
        guard let panel else { return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.10
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                // A new open may have reused the panel in the meantime.
                if self?.isOpen == false { panel.orderOut(nil) }
            }
        })
    }

    // MARK: - Panel

    private func showPanel() {
        let panel = panel ?? makePanel()
        self.panel = panel

        let content = DeviceSwitcherView(
            state: state,
            onHover: { [weak self] uid, row in self?.pointerEntered(uid, row: row) },
            onClick: { [weak self] uid, row in self?.clicked(uid, row: row) }
        )
        let hosting = NSHostingView(rootView: content)
        let size = hosting.fittingSize
        panel.contentView = hosting

        let pointer = pointerAtOpen
        let pointerScreen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) }
        let origin: NSPoint
        switch position() {
        case .pointer:
            let visible = (pointerScreen ?? NSScreen.main)?.visibleFrame ?? NSRect(origin: .zero, size: size)
            origin = DeviceSwitcherPlacement.origin(pointer: pointer, size: size, visibleFrame: visible)
        case .center:
            // The screen with the window in use, as the app switcher of macOS does.
            let visible = (NSScreen.main ?? pointerScreen)?.visibleFrame ?? NSRect(origin: .zero, size: size)
            origin = DeviceSwitcherPlacement.centered(size: size, visibleFrame: visible)
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)

        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        panel.invalidateShadow()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 1
        }

        // A click anywhere else closes the switcher without a change.
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.cancel() }
        }) {
            clickMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            if let self, event.window !== self.panel { self.cancel() }
            return event
        }) {
            clickMonitors.append(local)
        }
    }

    private func makePanel() -> DeviceSwitcherPanel {
        let panel = DeviceSwitcherPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        // Above full-screen apps and on every Space, like the volume HUD.
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.onKeyDown = { [weak self] event in
            guard let self, let key = Self.key(for: event) else { return false }
            return self.handle(key)
        }
        panel.onCancel = { [weak self] in self?.cancel() }
        return panel
    }
}
