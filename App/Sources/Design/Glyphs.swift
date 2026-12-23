import AppKit
import SwiftUI

/// Mountwell's own glyph set: drawn on a 16-unit grid with one 1.5-unit stroke, round caps and joins.
/// Used instead of SF Symbols in the app's windows.
enum Glyph: String, CaseIterable {
    case plus, gear, pause, play, retry, finder, trash, pin, pinOff, pencil, close, chevronRight, chevronDown
    case warning, check, bucket, key, globe, arrowUp, arrowDown, peak, dots, info, list

    /// The glyph's path in a 16 × 16 box.
    func path() -> Path {
        var p = Path()
        switch self {
        case .plus:
            p.move(to: .init(x: 8, y: 3)); p.addLine(to: .init(x: 8, y: 13))
            p.move(to: .init(x: 3, y: 8)); p.addLine(to: .init(x: 13, y: 8))
        case .gear:
            p.addEllipse(in: CGRect(x: 5.5, y: 5.5, width: 5, height: 5))
            for i in 0..<8 {
                let a = Double(i) * .pi / 4
                p.move(to: .init(x: 8 + cos(a) * 4.6, y: 8 + sin(a) * 4.6))
                p.addLine(to: .init(x: 8 + cos(a) * 6.6, y: 8 + sin(a) * 6.6))
            }
        case .pause:
            p.move(to: .init(x: 5.5, y: 3.5)); p.addLine(to: .init(x: 5.5, y: 12.5))
            p.move(to: .init(x: 10.5, y: 3.5)); p.addLine(to: .init(x: 10.5, y: 12.5))
        case .play:
            p.move(to: .init(x: 5, y: 3.5)); p.addLine(to: .init(x: 12.5, y: 8)); p.addLine(to: .init(x: 5, y: 12.5)); p.closeSubpath()
        case .retry:
            p.addArc(center: .init(x: 8, y: 8.5), radius: 4.8, startAngle: .degrees(-60), endAngle: .degrees(220), clockwise: false)
            p.move(to: .init(x: 10.6, y: 2.6)); p.addLine(to: .init(x: 10.4, y: 4.6)); p.addLine(to: .init(x: 12.4, y: 5.0))
        case .finder:
            // A folder tab with a small forward arrow: "show in Finder".
            p.move(to: .init(x: 2, y: 12.5)); p.addLine(to: .init(x: 2, y: 4)); p.addLine(to: .init(x: 6, y: 4))
            p.addLine(to: .init(x: 7.5, y: 5.5)); p.addLine(to: .init(x: 14, y: 5.5)); p.addLine(to: .init(x: 14, y: 12.5)); p.closeSubpath()
            p.move(to: .init(x: 6.5, y: 9)); p.addLine(to: .init(x: 10.5, y: 9))
            p.move(to: .init(x: 9, y: 7.5)); p.addLine(to: .init(x: 10.5, y: 9)); p.addLine(to: .init(x: 9, y: 10.5))
        case .trash:
            p.move(to: .init(x: 3, y: 4.5)); p.addLine(to: .init(x: 13, y: 4.5))
            p.move(to: .init(x: 6.5, y: 4.5)); p.addLine(to: .init(x: 6.5, y: 2.8)); p.addLine(to: .init(x: 9.5, y: 2.8)); p.addLine(to: .init(x: 9.5, y: 4.5))
            p.move(to: .init(x: 4.5, y: 4.5)); p.addLine(to: .init(x: 5.2, y: 13.2)); p.addLine(to: .init(x: 10.8, y: 13.2)); p.addLine(to: .init(x: 11.5, y: 4.5))
        case .pin:
            // Downward arrow into a tray: kept downloaded.
            p.move(to: .init(x: 8, y: 2.5)); p.addLine(to: .init(x: 8, y: 9.5))
            p.move(to: .init(x: 5, y: 6.8)); p.addLine(to: .init(x: 8, y: 9.8)); p.addLine(to: .init(x: 11, y: 6.8))
            p.move(to: .init(x: 3, y: 10)); p.addLine(to: .init(x: 3, y: 13)); p.addLine(to: .init(x: 13, y: 13)); p.addLine(to: .init(x: 13, y: 10))
        case .pinOff:
            p.move(to: .init(x: 3, y: 10)); p.addLine(to: .init(x: 3, y: 13)); p.addLine(to: .init(x: 13, y: 13)); p.addLine(to: .init(x: 13, y: 10))
            p.move(to: .init(x: 8, y: 9.5)); p.addLine(to: .init(x: 8, y: 2.5))
            p.move(to: .init(x: 5, y: 5.2)); p.addLine(to: .init(x: 8, y: 2.2)); p.addLine(to: .init(x: 11, y: 5.2))
        case .pencil:
            p.move(to: .init(x: 3, y: 13)); p.addLine(to: .init(x: 3.6, y: 10.2)); p.addLine(to: .init(x: 10.6, y: 3.2))
            p.addLine(to: .init(x: 12.8, y: 5.4)); p.addLine(to: .init(x: 5.8, y: 12.4)); p.closeSubpath()
            p.move(to: .init(x: 9, y: 4.8)); p.addLine(to: .init(x: 11.2, y: 7))
        case .close:
            p.move(to: .init(x: 4, y: 4)); p.addLine(to: .init(x: 12, y: 12))
            p.move(to: .init(x: 12, y: 4)); p.addLine(to: .init(x: 4, y: 12))
        case .chevronRight:
            p.move(to: .init(x: 6, y: 3.5)); p.addLine(to: .init(x: 10.5, y: 8)); p.addLine(to: .init(x: 6, y: 12.5))
        case .chevronDown:
            p.move(to: .init(x: 3.5, y: 6)); p.addLine(to: .init(x: 8, y: 10.5)); p.addLine(to: .init(x: 12.5, y: 6))
        case .warning:
            p.move(to: .init(x: 8, y: 2.5)); p.addLine(to: .init(x: 14, y: 13)); p.addLine(to: .init(x: 2, y: 13)); p.closeSubpath()
            p.move(to: .init(x: 8, y: 6.5)); p.addLine(to: .init(x: 8, y: 9.3))
            p.move(to: .init(x: 8, y: 11.2)); p.addLine(to: .init(x: 8, y: 11.3))
        case .check:
            p.move(to: .init(x: 3, y: 8.5)); p.addLine(to: .init(x: 6.5, y: 12)); p.addLine(to: .init(x: 13, y: 4.5))
        case .bucket:
            // An S3 bucket: a tapered pail.
            p.addEllipse(in: CGRect(x: 2.5, y: 2.5, width: 11, height: 3.4))
            p.move(to: .init(x: 2.5, y: 4.2)); p.addLine(to: .init(x: 4.2, y: 12.4))
            p.addQuadCurve(to: .init(x: 11.8, y: 12.4), control: .init(x: 8, y: 14.4))
            p.addLine(to: .init(x: 13.5, y: 4.2))
        case .key:
            p.addEllipse(in: CGRect(x: 2, y: 5, width: 6, height: 6))
            p.move(to: .init(x: 8, y: 8)); p.addLine(to: .init(x: 14, y: 8))
            p.move(to: .init(x: 12, y: 8)); p.addLine(to: .init(x: 12, y: 10.5))
            p.move(to: .init(x: 14, y: 8)); p.addLine(to: .init(x: 14, y: 10))
        case .globe:
            p.addEllipse(in: CGRect(x: 2.5, y: 2.5, width: 11, height: 11))
            p.addEllipse(in: CGRect(x: 5.6, y: 2.5, width: 4.8, height: 11))
            p.move(to: .init(x: 2.5, y: 8)); p.addLine(to: .init(x: 13.5, y: 8))
        case .arrowUp:
            p.move(to: .init(x: 8, y: 13)); p.addLine(to: .init(x: 8, y: 3.5))
            p.move(to: .init(x: 4.5, y: 7)); p.addLine(to: .init(x: 8, y: 3.5)); p.addLine(to: .init(x: 11.5, y: 7))
        case .arrowDown:
            p.move(to: .init(x: 8, y: 3)); p.addLine(to: .init(x: 8, y: 12.5))
            p.move(to: .init(x: 4.5, y: 9)); p.addLine(to: .init(x: 8, y: 12.5)); p.addLine(to: .init(x: 11.5, y: 9))
        case .peak:
            // The menu bar mark: a summit over a drive's base line.
            p.move(to: .init(x: 1.5, y: 11)); p.addLine(to: .init(x: 6, y: 4)); p.addLine(to: .init(x: 8.6, y: 7.8))
            p.addLine(to: .init(x: 10.2, y: 5.8)); p.addLine(to: .init(x: 14.5, y: 11))
            p.move(to: .init(x: 1.5, y: 13.5)); p.addLine(to: .init(x: 14.5, y: 13.5))
        case .dots:
            for x in [3.5, 8.0, 12.5] { p.addEllipse(in: CGRect(x: x - 0.9, y: 7.1, width: 1.8, height: 1.8)) }
        case .info:
            p.addEllipse(in: CGRect(x: 2, y: 2, width: 12, height: 12))
            p.move(to: .init(x: 8, y: 7.2)); p.addLine(to: .init(x: 8, y: 11))
            p.move(to: .init(x: 8, y: 5)); p.addLine(to: .init(x: 8, y: 5.1))
        case .list:
            for y in [4.5, 8.0, 11.5] { p.move(to: .init(x: 3, y: y)); p.addLine(to: .init(x: 13, y: y)) }
        }
        return p
    }

    var filled: Bool { self == .play || self == .dots }
}

/// Draws a glyph at any size with the one stroke weight scaled to fit.
struct GlyphView: View {
    let glyph: Glyph
    var size: CGFloat = DS.Size.glyph
    var tone: DS.Tone = DS.Palette.ink

    init(_ glyph: Glyph, size: CGFloat = DS.Size.glyph, tone: DS.Tone = DS.Palette.ink) {
        self.glyph = glyph
        self.size = size
        self.tone = tone
    }

    var body: some View {
        Canvas { context, canvasSize in
            let scale = canvasSize.width / 16
            let path = glyph.path().applying(CGAffineTransform(scaleX: scale, y: scale))
            if glyph.filled {
                context.fill(path, with: .color(tone.color))
            } else {
                context.stroke(path, with: .color(tone.color),
                               style: StrokeStyle(lineWidth: 1.5 * scale, lineCap: .round, lineJoin: .round))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

extension Glyph {
    /// A template image for the menu bar (the system tints it).
    @MainActor static func menuBarImage(badge: Bool = false) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { rect in
            let scale = rect.width / 16
            let cg = NSGraphicsContext.current!.cgContext
            cg.scaleBy(x: scale, y: scale)
            cg.addPath(Glyph.peak.path().cgPath)
            cg.setLineWidth(1.6)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            cg.setStrokeColor(NSColor.black.cgColor)
            cg.strokePath()
            if badge {
                cg.setFillColor(NSColor.black.cgColor)
                cg.fillEllipse(in: CGRect(x: 11.5, y: 0.5, width: 4.5, height: 4.5))
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Mountwell"
        return image
    }
}
