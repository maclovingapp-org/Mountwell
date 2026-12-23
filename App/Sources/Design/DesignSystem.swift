import AppKit
import SwiftUI

/// Mountwell's design tokens: colours by role, type, spacing, radii and motion. Views never use literals.
/// The palette comes from the app icon (a trail map: paper, sage contour bands, forest ink, trail rust).
/// docs/design-system.md has the rationale and the measured contrast table.
enum DS {
    // MARK: Colour

    /// A colour with light, dark and increased-contrast values.
    struct Tone: Sendable {
        let light: UInt32
        let dark: UInt32
        let lightHC: UInt32?
        let darkHC: UInt32?

        init(_ light: UInt32, _ dark: UInt32, hc lightHC: UInt32? = nil, _ darkHC: UInt32? = nil) {
            self.light = light
            self.dark = dark
            self.lightHC = lightHC
            self.darkHC = darkHC
        }

        func hex(dark isDark: Bool, highContrast: Bool) -> UInt32 {
            if isDark { return highContrast ? (darkHC ?? dark) : dark }
            return highContrast ? (lightHC ?? light) : light
        }

        var color: Color { Color(nsColor: nsColor) }

        var nsColor: NSColor {
            NSColor(name: nil) { appearance in
                let match = appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua])
                let isDark = match == .darkAqua || match == .accessibilityHighContrastDarkAqua
                let hc = match == .accessibilityHighContrastAqua || match == .accessibilityHighContrastDarkAqua
                return NSColor(hex: hex(dark: isDark, highContrast: hc))
            }
        }
    }

    enum Palette {
        // Surfaces
        static let canvas = Tone(0xEFEBE0, 0x161A17, hc: 0xF4F1E8, 0x0E110F)
        static let surface = Tone(0xF9F7F1, 0x1F2520, hc: 0xFFFFFF, 0x1A1F1B)
        static let surfaceRaised = Tone(0xFFFFFF, 0x262D27, hc: 0xFFFFFF, 0x222923)
        static let sunken = Tone(0xE5E1D5, 0x121613, hc: 0xE0DBCD, 0x0B0D0C)
        static let hairline = Tone(0xD6D1C3, 0x323A33, hc: 0x8A8577, 0x6C786D)
        // Controls and focus: 3:1 against every surface.
        static let controlStroke = Tone(0x857F70, 0x7C8A7D, hc: 0x5C574B, 0xA3B2A4)
        static let focus = Tone(0x2F6B47, 0x8CC79B, hc: 0x1F4F33, 0xB5E3C0)

        // Ink
        static let ink = Tone(0x1D2620, 0xECEFE8, hc: 0x0B110D, 0xFFFFFF)
        static let inkSecondary = Tone(0x4B564D, 0xB3BDB0, hc: 0x2F3831, 0xD6DED3)
        static let inkTertiary = Tone(0x5F665C, 0x95A092, hc: 0x40463E, 0xBCC6B8)

        // Brand
        static let forest = Tone(0x355A40, 0x8DBB92, hc: 0x24432E, 0xAEDBB2)
        static let onForest = Tone(0xF9F7F1, 0x10170F, hc: 0xFFFFFF, 0x000000)
        static let trail = Tone(0x9E4A20, 0xE58A55, hc: 0x7E3714, 0xF4A877)
        static let sage = Tone(0xC6D2BC, 0x384538)
        static let sageDeep = Tone(0x739170, 0x6E8B69)
        static let contour = Tone(0x587658, 0x9DB596)

        // Trail markers (status). Each also has its own shape, so colour is never the only signal.
        static let clear = Tone(0x2D6E43, 0x74C58E, hc: 0x1D4F2E, 0x9BE0AF)
        static let working = Tone(0x8A5A00, 0xE2B451, hc: 0x684300, 0xF2CD7D)
        static let blocked = Tone(0xA8321F, 0xF08A73, hc: 0x7F2214, 0xFFB3A2)
        static let paused = Tone(0x5E625A, 0xA6ABA0, hc: 0x40443D, 0xCDD1C7)

        static let blockedWash = Tone(0xF6E3DC, 0x3A211C)
        static let workingWash = Tone(0xF4EAD2, 0x342A16)
    }

    static func color(_ tone: Tone) -> Color { tone.color }

    // MARK: Type (Manrope, bundled; tabular figures for numbers)

    enum TextStyle: CaseIterable {
        case display, title, headline, body, bodyStrong, callout, caption, label, readout, readoutUnit

        var size: CGFloat {
            switch self {
            case .display: return 24
            case .title: return 17
            case .headline: return 14
            case .body, .bodyStrong: return 13
            case .callout: return 12
            case .caption, .label: return 11
            case .readout: return 22
            case .readoutUnit: return 11
            }
        }

        var weight: CGFloat {
            switch self {
            case .display: return 760
            case .title: return 720
            case .headline: return 680
            case .body: return 500
            case .bodyStrong: return 640
            case .callout: return 520
            case .caption: return 560
            case .label: return 680
            case .readout: return 720
            case .readoutUnit: return 640
            }
        }

        var tracking: CGFloat {
            switch self {
            case .display: return -0.3
            case .readout: return -0.4
            case .label: return 0.4
            default: return 0
            }
        }

        var lineSpacing: CGFloat { self == .body || self == .callout ? 2 : 0 }
        var tabular: Bool { self == .readout || self == .readoutUnit || self == .caption }
    }

    /// The bundled variable font's named instance closest to the style's weight. Named instances render the
    /// same everywhere (SwiftUI, AppKit, snapshots), unlike ad-hoc axis values.
    static func instanceName(for weight: CGFloat) -> String {
        switch weight {
        case ..<350: return "Manrope-Light"
        case ..<450: return "Manrope-Regular"
        case ..<580: return "Manrope-Medium"
        case ..<690: return "Manrope-SemiBold"
        case ..<780: return "Manrope-Bold"
        default: return "Manrope-ExtraBold"
        }
    }

    /// Registers the bundled Manrope once, for this process only.
    private static let fontsRegistered: Bool = {
        guard let url = Bundle.main.url(forResource: "Manrope-Variable", withExtension: "ttf") else { return false }
        var error: Unmanaged<CFError>?
        return CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) || NSFont(name: "Manrope-Regular", size: 12) != nil
    }()

    static func nsFont(_ style: TextStyle, scale: CGFloat = 1) -> NSFont {
        _ = fontsRegistered
        let size = style.size * scale
        guard var font = NSFont(name: instanceName(for: style.weight), size: size) else { return NSFont.systemFont(ofSize: size) }
        if style.tabular {
            let descriptor = font.fontDescriptor.addingAttributes([.featureSettings: [[
                NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector,
            ]]])
            font = NSFont(descriptor: descriptor, size: size) ?? font
        }
        return font
    }

    // MARK: Spacing, radii, sizes

    enum Space {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 20
        static let xxl: CGFloat = 28
        static let xxxl: CGFloat = 40
    }

    enum Radius {
        static let control: CGFloat = 8
        static let card: CGFloat = 14
        static let panel: CGFloat = 18
        static let marker: CGFloat = 3
    }

    enum Size {
        static let controlHeight: CGFloat = 30
        static let smallControlHeight: CGFloat = 24
        static let glyph: CGFloat = 14
        static let marker: CGFloat = 12
        static let hairline: CGFloat = 1
        static let focusRing: CGFloat = 2
        static let listWidth: CGFloat = 330
        static let windowMin = CGSize(width: 760, height: 520)
        static let windowDefault = CGSize(width: 960, height: 640)
        static let panelWidth: CGFloat = 340
    }

    // MARK: Motion (Reduce Motion turns these into no animation)

    enum Motion {
        static let quick = Animation.easeOut(duration: 0.14)
        static let standard = Animation.spring(response: 0.32, dampingFraction: 0.86)
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

// MARK: - Text

/// Applies a Mountwell text style, scaled by the text-size setting.
struct MWText: ViewModifier {
    let style: DS.TextStyle
    @Environment(\.mwTextScale) private var scale

    func body(content: Content) -> some View {
        content
            .font(Font(DS.nsFont(style, scale: scale)))
            .tracking(style.tracking)
            .lineSpacing(style.lineSpacing)
    }
}

extension View {
    func mwText(_ style: DS.TextStyle, _ tone: DS.Tone = DS.Palette.ink) -> some View {
        modifier(MWText(style: style)).foregroundStyle(tone.color)
    }

    /// Animates only when Reduce Motion is off.
    func mwAnimation<V: Equatable>(_ animation: Animation, value: V) -> some View {
        modifier(ReducedMotionAnimation(animation: animation, value: value))
    }
}

private struct ReducedMotionAnimation<V: Equatable>: ViewModifier {
    let animation: Animation
    let value: V
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : animation, value: value)
    }
}

private struct TextScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1
}

extension EnvironmentValues {
    var mwTextScale: CGFloat {
        get { self[TextScaleKey.self] }
        set { self[TextScaleKey.self] = newValue }
    }
}

enum TextSize: Int, CaseIterable, Identifiable {
    case standard = 0, large = 1, larger = 2
    var id: Int { rawValue }
    var scale: CGFloat { [1.0, 1.15, 1.3][rawValue] }
    var title: String { ["Standard", "Large", "Larger"][rawValue] }
}
