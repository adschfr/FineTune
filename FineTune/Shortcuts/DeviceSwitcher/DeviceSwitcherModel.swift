// FineTune/Shortcuts/DeviceSwitcher/DeviceSwitcherModel.swift
// What the device switcher shows and which device is picked, without any UI.

import CoreGraphics
import Foundation

/// The switcher works like the app switcher of macOS: it opens on a shortcut, each further
/// press moves the selection on, and letting go of the shortcut's modifier keys applies it.
/// One row lists the outputs and one the inputs; both selections apply together.
nonisolated struct DeviceSwitcherModel: Equatable {
    struct Item: Identifiable, Equatable {
        let uid: String
        let name: String
        /// False for a device that cannot be chosen right now, e.g. an input the Bluetooth
        /// input guard holds back.
        var isEnabled: Bool = true
        var id: String { uid }
    }

    enum Row: Equatable {
        case output
        case input
    }

    let outputs: [Item]
    let inputs: [Item]
    let currentOutputUID: String?
    let currentInputUID: String?
    private(set) var selectedOutputUID: String?
    private(set) var selectedInputUID: String?
    private(set) var activeRow: Row = .output

    init(outputs: [Item], inputs: [Item], currentOutputUID: String?, currentInputUID: String?) {
        self.outputs = outputs
        self.inputs = inputs
        self.currentOutputUID = currentOutputUID
        self.currentInputUID = currentInputUID
        selectedOutputUID = outputs.contains { $0.uid == currentOutputUID } ? currentOutputUID : nil
        selectedInputUID = inputs.contains { $0.uid == currentInputUID } ? currentInputUID : nil
    }

    func items(in row: Row) -> [Item] {
        row == .output ? outputs : inputs
    }

    func selectedUID(in row: Row) -> String? {
        row == .output ? selectedOutputUID : selectedInputUID
    }

    /// Moves the selection in the active row by `step` devices, wrapping around and
    /// skipping devices that cannot be chosen.
    mutating func advance(by step: Int) {
        let items = items(in: activeRow)
        guard step != 0, items.contains(where: \.isEnabled) else { return }
        let direction = step > 0 ? 1 : -1
        var index = items.firstIndex { $0.uid == selectedUID(in: activeRow) }
        for _ in 0..<abs(step) {
            var next = index.map { $0 + direction } ?? (direction > 0 ? 0 : items.count - 1)
            for _ in 0..<items.count {
                next = (next % items.count + items.count) % items.count
                if items[next].isEnabled { break }
                next += direction
            }
            index = (next % items.count + items.count) % items.count
        }
        if let index { setSelection(items[index].uid, in: activeRow) }
    }

    /// Makes `row` the one the shortcut and the arrow keys move in. A row without a
    /// device to choose stays inactive.
    mutating func activate(_ row: Row) {
        guard items(in: row).contains(where: \.isEnabled) else { return }
        activeRow = row
    }

    /// Picks a device directly, as a pointer does.
    mutating func select(_ uid: String, in row: Row) {
        guard items(in: row).contains(where: { $0.uid == uid && $0.isEnabled }) else { return }
        activeRow = row
        setSelection(uid, in: row)
    }

    /// The selection right after the shortcut opened the switcher: the output used before
    /// the current one, so one press and release goes back and forth between two outputs.
    /// Without such an output it is the next one in the list.
    mutating func selectOutputForFirstPress(previousUID: String?) {
        activeRow = .output
        if let previousUID, previousUID != currentOutputUID,
           outputs.contains(where: { $0.uid == previousUID && $0.isEnabled }) {
            selectedOutputUID = previousUID
        } else {
            advance(by: 1)
        }
    }

    /// The output to switch to, nil when the selection is the current one.
    var outputToApply: String? {
        selectedOutputUID == currentOutputUID ? nil : selectedOutputUID
    }

    /// The input to switch to, nil when the selection is the current one.
    var inputToApply: String? {
        selectedInputUID == currentInputUID ? nil : selectedInputUID
    }

    private mutating func setSelection(_ uid: String, in row: Row) {
        if row == .output {
            selectedOutputUID = uid
        } else {
            selectedInputUID = uid
        }
    }
}

nonisolated enum DeviceSwitcherDevices {
    /// Most tiles in one line. More devices wrap onto further lines.
    static let tilesPerLine = 5

    /// The devices the switcher lists, in the order given: those that are neither hidden in
    /// FineTune nor left out of the switcher. The device in use is always listed, so the
    /// switcher shows where the sound is. If that leaves nothing, everything is listed.
    static func listed<Device>(
        _ all: [Device],
        uid: (Device) -> String,
        currentUID: String?,
        isHidden: (String) -> Bool,
        excluded: Set<String>
    ) -> [Device] {
        let listed = all.filter { device in
            let id = uid(device)
            return id == currentUID || !(isHidden(id) || excluded.contains(id))
        }
        return listed.isEmpty ? all : listed
    }

    /// Splits a row of tiles into lines of at most `tilesPerLine`, as even as possible:
    /// six devices become three and three, not five and one.
    static func lines<Element>(_ items: [Element]) -> [[Element]] {
        guard items.count > tilesPerLine else { return items.isEmpty ? [] : [items] }
        let lineCount = Int((Double(items.count) / Double(tilesPerLine)).rounded(.up))
        let perLine = Int((Double(items.count) / Double(lineCount)).rounded(.up))
        return stride(from: 0, to: items.count, by: perLine).map { Array(items[$0..<min($0 + perLine, items.count)]) }
    }
}

nonisolated enum DeviceSwitcherPlacement {
    /// Distance the panel keeps from the edges of the screen.
    static let margin: CGFloat = 12

    /// Bottom-left corner of a panel of `size` centred on the pointer and moved as far as
    /// needed to lie inside `visibleFrame`. In a corner of the screen the panel is still
    /// shown completely.
    static func origin(pointer: CGPoint, size: CGSize, visibleFrame: CGRect) -> CGPoint {
        let area = visibleFrame.insetBy(dx: margin, dy: margin)
        func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
            // A panel larger than the screen starts at the low edge.
            high < low ? low : min(max(value, low), high)
        }
        return CGPoint(
            x: clamp(pointer.x - size.width / 2, area.minX, area.maxX - size.width),
            y: clamp(pointer.y - size.height / 2, area.minY, area.maxY - size.height)
        )
    }

    /// Bottom-left corner of a panel of `size` in the middle of `visibleFrame`.
    static func centered(size: CGSize, visibleFrame: CGRect) -> CGPoint {
        origin(pointer: CGPoint(x: visibleFrame.midX, y: visibleFrame.midY), size: size, visibleFrame: visibleFrame)
    }
}
