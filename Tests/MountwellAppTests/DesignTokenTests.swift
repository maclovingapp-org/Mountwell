import AppKit
import Testing
@testable import Mountwell

/// Measures the design tokens against WCAG 2.2: text 4.5:1, controls and focus rings 3:1, on every surface
/// they can sit on, in light, dark and increased contrast. docs/design-system.md records the same table.
@Suite("Design tokens")
struct DesignTokenTests {
    typealias P = DS.Palette

    static func luminance(_ hex: UInt32) -> Double {
        func channel(_ v: UInt32) -> Double {
            let c = Double(v) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel((hex >> 16) & 0xFF) + 0.7152 * channel((hex >> 8) & 0xFF) + 0.0722 * channel(hex & 0xFF)
    }

    static func ratio(_ a: UInt32, _ b: UInt32) -> Double {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    static let surfaces: [(String, DS.Tone)] = [("canvas", P.canvas), ("surface", P.surface), ("raised", P.surfaceRaised), ("sunken", P.sunken)]
    static let modes: [(String, Bool, Bool)] = [("light", false, false), ("dark", true, false), ("light HC", false, true), ("dark HC", true, true)]

    @Test("Text reaches 4.5:1 on every surface", arguments: [
        ("ink", P.ink), ("inkSecondary", P.inkSecondary), ("inkTertiary", P.inkTertiary), ("trail", P.trail),
        ("clear", P.clear), ("working", P.working), ("blocked", P.blocked), ("paused", P.paused),
    ])
    func textContrast(name: String, tone: DS.Tone) {
        for (mode, dark, hc) in Self.modes {
            for (surfaceName, surface) in Self.surfaces {
                let r = Self.ratio(tone.hex(dark: dark, highContrast: hc), surface.hex(dark: dark, highContrast: hc))
                #expect(r >= 4.5, "\(name) on \(surfaceName) (\(mode)) is \(String(format: "%.2f", r)):1")
            }
        }
    }

    @Test("Text on tinted washes reaches 4.5:1")
    func washes() {
        for (mode, dark, hc) in Self.modes {
            for wash in [P.blockedWash, P.workingWash] {
                for ink in [P.ink, P.inkSecondary] {
                    let r = Self.ratio(ink.hex(dark: dark, highContrast: hc), wash.hex(dark: dark, highContrast: hc))
                    #expect(r >= 4.5, "ink on wash (\(mode)) is \(r)")
                }
            }
        }
    }

    @Test("Primary button label reaches 4.5:1 on the forest fill")
    func primaryButton() {
        for (mode, dark, hc) in Self.modes {
            let r = Self.ratio(P.onForest.hex(dark: dark, highContrast: hc), P.forest.hex(dark: dark, highContrast: hc))
            #expect(r >= 4.5, "onForest on forest (\(mode)) is \(r)")
        }
    }

    @Test("Control outlines, focus rings and markers reach 3:1", arguments: [
        ("controlStroke", P.controlStroke), ("focus", P.focus), ("forest", P.forest),
    ])
    func nonTextContrast(name: String, tone: DS.Tone) {
        for (mode, dark, hc) in Self.modes {
            for (surfaceName, surface) in Self.surfaces {
                let r = Self.ratio(tone.hex(dark: dark, highContrast: hc), surface.hex(dark: dark, highContrast: hc))
                #expect(r >= 3, "\(name) on \(surfaceName) (\(mode)) is \(String(format: "%.2f", r)):1")
            }
        }
    }

    @Test("Manrope is bundled and loads at every weight")
    func fontLoads() {
        for style in DS.TextStyle.allCases {
            let font = DS.nsFont(style)
            #expect(font.familyName == "Manrope", "\(style) fell back to \(font.familyName ?? "?")")
        }
    }

    @Test("Every glyph draws inside its 16-unit box")
    func glyphsFit() {
        for glyph in Glyph.allCases {
            let box = glyph.path().boundingRect
            #expect(box.minX >= 0 && box.minY >= 0 && box.maxX <= 16 && box.maxY <= 16, "\(glyph) spills out: \(box)")
        }
    }
}
