// FineTuneTests/MenuBarIconImageSizeTests.swift
// Size invariance for menu bar icons — the status item is variable-length,
// so icons of differing sizes resize it and shift neighboring items.

import AppKit
import Testing
@testable import FineTune

@Suite("MenuBarIconImage — size invariance")
@MainActor
struct MenuBarIconImageSizeTests {

    /// Every image the coordinator can put on the status bar button.
    private var reachableImages: [MenuBarIconImage] {
        var images: [MenuBarIconImage] = [.levels(output: .muted, input: nil), .levels(output: nil, input: .muted)]
        images += [0, 0.1, 1.0 / 3.0, 0.5, 0.9, 1].flatMap { level -> [MenuBarIconImage] in
            [.levels(output: .level(level), input: nil), .levels(output: nil, input: .level(level))]
        }
        images += MenuBarIconStyle.allCases.map {
            MenuBarIconState.baseline(style: $0, volume: 0.5, muted: false).image
        }
        images += DeviceIconCatalog.categories.flatMap(\.entries).map { .systemSymbol($0.symbol) }
        // Resolver fallbacks not in the catalog (AudioDeviceID.iconSymbol / TransportType.defaultIconSymbol).
        images += [
            "macstudio.fill", "macmini.fill", "macbook", "desktopcomputer", "display",
            "appletv", "homepod", "homepodmini", "airplayaudio", "bolt.horizontal",
            "tv", "speaker.wave.2", "hifispeaker",
        ].map { .systemSymbol($0) }
        return images
    }

    @Test("every reachable icon renders at one shared size")
    func allIconsShareOneSize() throws {
        let canonical = try #require(MenuBarIconImage.levels(output: .level(1), input: nil).nsImage()).size
        for image in reachableImages {
            let rendered = try #require(image.nsImage(), "\(image) produced no NSImage")
            #expect(rendered.size == canonical, "\(image) is \(rendered.size), canonical is \(canonical)")
        }
    }

    @Test("shared size never downscales the widest speaker symbol")
    func sharedSizeCoversNaturalSymbolSize() throws {
        let shared = try #require(MenuBarIconImage.levels(output: .level(1), input: nil).nsImage()).size
        let natural = try #require(NSImage(systemSymbolName: "speaker.wave.3.fill", accessibilityDescription: nil)).size
        #expect(shared.width >= natural.width)
        #expect(shared.height >= natural.height)
    }

    @Test("output and input together share one wider size, whatever their levels")
    func pairSharesOneSize() throws {
        let canonical = MenuBarIconImage.levelsCanvasSize(output: true, input: true)
        #expect(canonical.width > MenuBarIconImage.canvasSize.width)
        #expect(canonical.height == MenuBarIconImage.canvasSize.height)
        let readings: [MenuBarLevel] = [.muted, .level(0), .level(0.4), .level(1)]
        for output in readings {
            for input in readings {
                let rendered = try #require(MenuBarIconImage.levels(output: output, input: input).nsImage())
                #expect(rendered.size == canonical, "\(output) / \(input) is \(rendered.size)")
            }
        }
    }

    @Test("the slots cover the natural size of their widest glyphs")
    func slotsCoverNaturalSizes() throws {
        func size(_ name: String) throws -> NSSize {
            try #require(NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(MenuBarIconImage.symbolConfiguration)).size
        }
        for name in ["speaker.wave.3.fill", "speaker.slash.fill"] {
            let natural = try size(name)
            #expect(natural.width <= MenuBarIconImage.speakerSlotWidth, "\(name)")
            #expect(natural.height <= MenuBarIconImage.canvasSize.height, "\(name)")
        }
        for name in ["mic.and.signal.meter.fill", "mic.slash.fill"] {
            let natural = try size(name)
            #expect(natural.width <= MenuBarIconImage.microphoneSlotWidth, "\(name)")
            #expect(natural.height <= MenuBarIconImage.canvasSize.height, "\(name)")
        }
    }

    @Test("a slot keeps its laid-out size and grows only for a glyph that is larger")
    func slotsGrowWithTheirGlyphs() {
        #expect(MenuBarIconImage.fitted(minimum: 24, natural: [24, 15]) == 24)
        #expect(MenuBarIconImage.fitted(minimum: 24, natural: [20]) == 24)
        #expect(MenuBarIconImage.fitted(minimum: 24, natural: [25, 15]) == 25)
        #expect(MenuBarIconImage.fitted(minimum: 18, natural: [18.5]) == 19)
        // A symbol the system does not have leaves the laid-out size.
        #expect(MenuBarIconImage.fitted(minimum: 19, natural: []) == 19)
    }

    @Test("symbols sit on the menu bar's baseline: the alignment rect is centred, not the image")
    func baselineOrigin() throws {
        let image = try #require(NSImage(systemSymbolName: "speaker.wave.3.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(MenuBarIconImage.symbolConfiguration))
        let originY = MenuBarIconImage.baselineOriginY(for: image, canvasHeight: 18)
        #expect(abs(originY + image.alignmentRect.midY - 9) < 1e-9)
        let scaled = MenuBarIconImage.baselineOriginY(for: image, scale: 0.5, canvasHeight: 18)
        #expect(abs(scaled + image.alignmentRect.midY * 0.5 - 9) < 1e-9)
    }

    @Test("a level lights whole steps and fades the next one in")
    func litLayers() {
        #expect(MenuBarIconImage.litLayers(level: 0, steps: 3) == (0, 0))
        #expect(MenuBarIconImage.litLayers(level: 1, steps: 3) == (3, 0))
        let half = MenuBarIconImage.litLayers(level: 0.5, steps: 3)
        #expect(half.lit == 1)
        #expect(abs(half.next - 0.5) < 1e-9)
        let quarter = MenuBarIconImage.litLayers(level: 0.25, steps: 4)
        #expect(quarter.lit == 1)
        #expect(quarter.next == 0)
        #expect(MenuBarIconImage.litLayers(level: .nan, steps: 3) == (0, 0))
        #expect(MenuBarIconImage.litLayers(level: 7, steps: 3) == (3, 0))
    }

    @Test("the variable value for a step count lies inside that step")
    func variableValues() {
        #expect(MenuBarIconImage.variableValue(lit: 0, of: 3) == 0)
        #expect(abs(MenuBarIconImage.variableValue(lit: 1, of: 3) - 1.0 / 6.0) < 1e-9)
        #expect(abs(MenuBarIconImage.variableValue(lit: 3, of: 3) - 5.0 / 6.0) < 1e-9)
        #expect(abs(MenuBarIconImage.variableValue(lit: 4, of: 4) - 0.875) < 1e-9)
    }

    @Test("template rendering and accessibility description survive")
    func templateAndAccessibilitySurvive() throws {
        for image in [MenuBarIconImage.systemSymbol("speaker.fill"), .asset("MenuBarIcon"), .levels(output: .level(0.5), input: .muted)] {
            let rendered = try #require(image.nsImage())
            #expect(rendered.isTemplate, "\(image) lost template rendering")
            #expect(rendered.accessibilityDescription == "FineTune", "\(image) lost accessibility description")
        }
    }
}
