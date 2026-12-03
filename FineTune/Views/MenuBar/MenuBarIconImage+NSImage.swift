// FineTune/Views/MenuBar/MenuBarIconImage+NSImage.swift
// AppKit bridge for MenuBarIconImage — kept separate so the value types
// file (MenuBarIconState.swift) stays AppKit-free and the Equatable
// conformances remain nonisolated under Swift 6 strict concurrency.

import AppKit

@MainActor
extension MenuBarIconImage {
    /// The status item is variable-length: icons of differing sizes resize it and shift every neighboring menu bar item.
    /// 24 x 18 on macOS 27. It grows with the Speaker style's glyphs where a system draws them larger.
    static let canvasSize = NSSize(
        width: speakerSlotWidth,
        height: fitted(minimum: 18, natural: (speakerGlyphSizes + microphoneGlyphSizes).map(\.height))
    )

    /// Size and weight of the system's own menu bar symbols (Wi-Fi, Focus, Control Center),
    /// measured against them on macOS 27. The default configuration is a size smaller and lighter.
    static let symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)

    /// A slot or canvas dimension: the size laid out for macOS 27, or the largest glyph that
    /// has to fit if that is larger. The glyphs are drawn unscaled, so a slot smaller than
    /// its glyph would cut it off. macOS 26 draws at least one of them larger than macOS 27.
    nonisolated static func fitted(minimum: CGFloat, natural: [CGFloat]) -> CGFloat {
        max(minimum, (natural.max() ?? 0).rounded(.up))
    }

    private static func naturalSizes(of symbols: [String]) -> [NSSize] {
        symbols.compactMap {
            NSImage(systemSymbolName: $0, accessibilityDescription: nil)?
                .withSymbolConfiguration(symbolConfiguration)?.size
        }
    }

    private static let speakerGlyphSizes = naturalSizes(of: ["speaker.wave.3.fill", "speaker.slash.fill"])
    private static let microphoneGlyphSizes = naturalSizes(of: ["mic.and.signal.meter.fill", "mic.slash.fill"])

    /// Vertical origin that puts a symbol where the menu bar puts its own: the alignment rect
    /// (the cap-height box) is centred, the glyph may reach above and below it.
    static func baselineOriginY(for image: NSImage, scale: CGFloat = 1, canvasHeight: CGFloat) -> CGFloat {
        let alignment = image.alignmentRect
        return canvasHeight / 2 - (alignment.midY * scale)
    }

    func nsImage(accessibilityDescription: String = "FineTune") -> NSImage? {
        let source: NSImage?
        switch self {
        case .systemSymbol(let name):
            source = NSImage(systemSymbolName: name, accessibilityDescription: accessibilityDescription)?
                .withSymbolConfiguration(Self.symbolConfiguration)
        case .asset(let name):
            source = NSImage(named: name)
        case .levels(let output, let input):
            return Self.levelsImage(output: output, input: input, accessibilityDescription: accessibilityDescription)
        }
        guard let source else { return nil }

        let canvas = Self.canvasSize
        let scale = min(1, canvas.width / source.size.width, canvas.height / source.size.height)
        let isSymbol: Bool
        if case .systemSymbol = self { isSymbol = true } else { isSymbol = false }
        let drawRect = NSRect(
            x: (canvas.width - source.size.width * scale) / 2,
            y: isSymbol
                ? Self.baselineOriginY(for: source, scale: scale, canvasHeight: canvas.height)
                : (canvas.height - source.size.height * scale) / 2,
            width: source.size.width * scale,
            height: source.size.height * scale
        )
        let image = NSImage(size: canvas, flipped: false) { _ in
            source.draw(in: drawRect)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = accessibilityDescription
        return image
    }
}

// MARK: - Levels

/// The Speaker style draws the system symbols macOS uses for volume and microphone level.
/// Their variable value lights the waves and dots in whole steps, so two neighbouring steps
/// are blended to show the level without steps.
@MainActor
extension MenuBarIconImage {
    /// Width of `speaker.wave.3.fill`, the widest speaker glyph: 24 on macOS 27. The speaker
    /// body sits at the left of that glyph, so narrower speaker glyphs are left-aligned and
    /// the body never moves.
    static let speakerSlotWidth = fitted(minimum: 24, natural: speakerGlyphSizes.map(\.width))
    /// Width of `mic.and.signal.meter.fill`: 19 on macOS 27. The microphone sits at its right.
    static let microphoneSlotWidth = fitted(minimum: 19, natural: microphoneGlyphSizes.map(\.width))
    static let slotGap: CGFloat = 4

    static func levelsCanvasSize(output: Bool, input: Bool) -> NSSize {
        guard output, input else { return canvasSize }
        return NSSize(width: speakerSlotWidth + slotGap + microphoneSlotWidth, height: canvasSize.height)
    }

    /// One image of a glyph and the weight it is drawn with. The weights of a glyph add up to 1.
    struct LevelLayer {
        let image: NSImage
        let weight: CGFloat
    }

    /// Variable value that lights exactly `lit` of a symbol's `steps` layers.
    static func variableValue(lit: Int, of steps: Int) -> Double {
        lit <= 0 ? 0 : (Double(min(lit, steps)) - 0.5) / Double(steps)
    }

    /// How many layers are fully lit at `level`, and how far the next one has faded in.
    static func litLayers(level: Double, steps: Int) -> (lit: Int, next: Double) {
        let position = max(0, min(1, level.isFinite ? level : 0)) * Double(steps)
        let lit = min(steps, Int(position.rounded(.down)))
        let next = position - Double(lit)
        return (lit, next < 0.001 ? 0 : next)
    }

    private static func layers(symbol: String, steps: Int, level: Double) -> [LevelLayer] {
        let (lit, next) = litLayers(level: level, steps: steps)
        func image(_ count: Int) -> NSImage? {
            NSImage(
                systemSymbolName: symbol,
                variableValue: variableValue(lit: count, of: steps),
                accessibilityDescription: nil
            )?.withSymbolConfiguration(symbolConfiguration)
        }
        guard let base = image(lit) else { return [] }
        guard next > 0, let upper = image(lit + 1) else { return [LevelLayer(image: base, weight: 1)] }
        return [LevelLayer(image: base, weight: 1 - next), LevelLayer(image: upper, weight: next)]
    }

    private static func plain(_ symbol: String) -> [LevelLayer] {
        NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(symbolConfiguration)
            .map { [LevelLayer(image: $0, weight: 1)] } ?? []
    }

    private static func speakerLayers(_ level: MenuBarLevel) -> [LevelLayer] {
        switch level {
        case .muted:            return plain("speaker.slash.fill")
        case .level(let value): return layers(symbol: "speaker.wave.3.fill", steps: 3, level: value)
        }
    }

    private static func microphoneLayers(_ level: MenuBarLevel) -> [LevelLayer] {
        switch level {
        case .muted:            return plain("mic.slash.fill")
        case .level(let value): return layers(symbol: "mic.and.signal.meter.fill", steps: 4, level: value)
        }
    }

    private static func levelsImage(output: MenuBarLevel?, input: MenuBarLevel?, accessibilityDescription: String) -> NSImage? {
        let canvas = levelsCanvasSize(output: output != nil, input: input != nil)
        var placed: [(layers: [LevelLayer], origin: NSPoint)] = []

        func place(_ layers: [LevelLayer], slotX: CGFloat, slotWidth: CGFloat, alignRight: Bool, nudge: CGFloat = 0) -> Bool {
            guard let size = layers.first?.image.size else { return false }
            let x = (alignRight ? slotX + slotWidth - size.width : slotX) + nudge
            guard let image = layers.first?.image else { return false }
            placed.append((layers, NSPoint(x: x, y: baselineOriginY(for: image, canvasHeight: canvas.height))))
            return true
        }

        if let output {
            guard place(speakerLayers(output), slotX: 0, slotWidth: speakerSlotWidth, alignRight: false) else { return nil }
        }
        if let input {
            // Alone, the microphone slot is centred in the shared canvas.
            let slotX = output != nil
                ? speakerSlotWidth + slotGap
                : ((canvas.width - microphoneSlotWidth) / 2).rounded(.down)
            // The crossed-out microphone sits half a point further left in its glyph than the
            // one next to the meter; the nudge keeps it in place when mute toggles.
            let nudge: CGFloat = input == .muted ? 0.5 : 0
            guard place(microphoneLayers(input), slotX: slotX, slotWidth: microphoneSlotWidth, alignRight: true, nudge: nudge) else { return nil }
        }
        guard !placed.isEmpty else { return nil }

        let image = NSImage(size: canvas, flipped: false) { _ in
            for glyph in placed {
                for (index, layer) in glyph.layers.enumerated() {
                    // Adding the weighted layers keeps the glyph's own edges at their alpha;
                    // drawing one over the other would thicken them while a step fades in.
                    layer.image.draw(
                        in: NSRect(origin: glyph.origin, size: layer.image.size),
                        from: .zero,
                        operation: index == 0 ? .sourceOver : .plusLighter,
                        fraction: layer.weight
                    )
                }
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = accessibilityDescription
        return image
    }
}
