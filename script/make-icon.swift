#!/usr/bin/env swift
// Draws Mountwell's app icon from vector geometry and writes:
//   App/Resources/AppIcon.icon/Assets/{light,dark,tinted}.png  (1024 px, full bleed; macOS applies the shape)
//   App/Resources/AppIcon.icon/icon.json
//   Design/AppIcon-light.svg, Design/AppIcon-dark.svg           (the same geometry as SVG, the vector master)
//
// The idea: a trail map. A hill drawn as topographic contours with hypsometric tints, a dashed trail
// climbing to a summit marker. The interface palette is taken from these colours (docs/design-system.md).
//
// Run from the repository root:  swift script/make-icon.swift
import AppKit
import CoreGraphics
import Foundation

struct RGB { let r, g, b: Double
    init(_ hex: UInt32) { r = Double((hex >> 16) & 0xFF) / 255; g = Double((hex >> 8) & 0xFF) / 255; b = Double(hex & 0xFF) / 255 }
    var cg: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: 1) }
    var hex: String { String(format: "#%02X%02X%02X", Int(r * 255 + 0.5), Int(g * 255 + 0.5), Int(b * 255 + 0.5)) }
    var gray: RGB { let l = 0.2126 * r + 0.7152 * g + 0.0722 * b; let v = UInt32(l * 255 + 0.5); return RGB(v << 16 | v << 8 | v) }
}

struct Palette {
    let paper: RGB
    let bands: [RGB]      // outermost to summit
    let line: RGB
    let trail: RGB
    let markerRing: RGB
}

let light = Palette(
    paper: RGB(0xEEEADF),
    bands: [RGB(0xDCE2D2), RGB(0xC6D2BC), RGB(0xADC0A4), RGB(0x91AA8A), RGB(0x739170), RGB(0x587658)],
    line: RGB(0x3E5543), trail: RGB(0xB5582A), markerRing: RGB(0xF6F3EA))
let dark = Palette(
    paper: RGB(0x1A1F1B),
    bands: [RGB(0x232A24), RGB(0x2C362E), RGB(0x384538), RGB(0x465846), RGB(0x587056), RGB(0x6E8B69)],
    line: RGB(0xA9BDA2), trail: RGB(0xE07B45), markerRing: RGB(0x1A1F1B))
let tinted = Palette(
    paper: light.paper.gray, bands: light.bands.map(\.gray), line: light.line.gray, trail: RGB(0x4A4A4A), markerRing: light.markerRing.gray)

let size: CGFloat = 1024
let center = CGPoint(x: 492, y: 600)

/// One contour as a closed list of points (y down, like SVG).
func contour(_ k: Int) -> [CGPoint] {
    let radii: [CGFloat] = [520, 432, 348, 268, 192, 118]
    let r = radii[k]
    let c = CGPoint(x: center.x + CGFloat(k) * 16, y: center.y - CGFloat(k) * 30)
    let amp = 0.085 - Double(k) * 0.009
    var points: [CGPoint] = []
    let steps = 360
    for i in 0..<steps {
        let t = Double(i) / Double(steps) * 2 * .pi
        let wobble = 1 + amp * sin(2 * t + 0.6) + amp * 0.7 * sin(3 * t + 1.9 + Double(k) * 0.35) + amp * 0.35 * sin(5 * t + 0.4 + Double(k) * 0.8)
        let x = c.x + CGFloat(cos(t) * wobble) * r
        let y = c.y + CGFloat(sin(t) * wobble) * r * 0.80
        points.append(CGPoint(x: x, y: y))
    }
    return points
}

let summit: CGPoint = {
    let c5 = CGPoint(x: center.x + 5 * 16, y: center.y - 5 * 30)
    return CGPoint(x: c5.x + 6, y: c5.y + 4)
}()

/// The trail: from the lower left edge up to the summit, as cubic segments.
let trail: [(CGPoint, CGPoint, CGPoint, CGPoint)] = [
    (CGPoint(x: 96, y: 1024), CGPoint(x: 210, y: 900), CGPoint(x: 330, y: 905), CGPoint(x: 410, y: 800)),
    (CGPoint(x: 410, y: 800), CGPoint(x: 480, y: 708), CGPoint(x: 380, y: 640), CGPoint(x: 452, y: 560)),
    (CGPoint(x: 452, y: 560), CGPoint(x: 510, y: 496), CGPoint(x: 560, y: 520), summit),
]

func path(_ points: [CGPoint]) -> CGPath {
    let p = CGMutablePath()
    p.addLines(between: points)
    p.closeSubpath()
    return p
}

func draw(_ palette: Palette, into ctx: CGContext) {
    // CoreGraphics is y-up; flip so the geometry above (y-down) reads the same as the SVG.
    ctx.translateBy(x: 0, y: size)
    ctx.scaleBy(x: 1, y: -1)
    ctx.setFillColor(palette.paper.cg)
    ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
    for k in 0..<6 {
        let p = path(contour(k))
        ctx.addPath(p)
        ctx.setFillColor(palette.bands[k].cg)
        ctx.fillPath()
        ctx.addPath(p)
        ctx.setStrokeColor(palette.line.cg.copy(alpha: 0.55)!)
        ctx.setLineWidth(k == 0 ? 5 : 6)
        ctx.strokePath()
    }
    // Fine contour lines between the main ones.
    for k in 0..<5 {
        let a = contour(k), b = contour(k + 1)
        ctx.addPath(path(zip(a, b).map { CGPoint(x: ($0.x + $1.x) / 2, y: ($0.y + $1.y) / 2) }))
        ctx.setStrokeColor(palette.line.cg.copy(alpha: 0.28)!)
        ctx.setLineWidth(2.5)
        ctx.strokePath()
    }
    // Trail
    let t = CGMutablePath()
    t.move(to: trail[0].0)
    for seg in trail { t.addCurve(to: seg.3, control1: seg.1, control2: seg.2) }
    ctx.addPath(t)
    ctx.setStrokeColor(palette.trail.cg)
    ctx.setLineWidth(18)
    ctx.setLineCap(.round)
    ctx.setLineDash(phase: 0, lengths: [30, 26])
    ctx.strokePath()
    ctx.setLineDash(phase: 0, lengths: [])
    // Summit marker: a ring and a disc.
    ctx.setFillColor(palette.markerRing.cg)
    ctx.fillEllipse(in: CGRect(x: summit.x - 56, y: summit.y - 56, width: 112, height: 112))
    ctx.setFillColor(palette.trail.cg)
    ctx.fillEllipse(in: CGRect(x: summit.x - 38, y: summit.y - 38, width: 76, height: 76))
}

func png(_ palette: Palette, to url: URL) throws {
    let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    draw(palette, into: ctx)
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    try rep.representation(using: .png, properties: [:])!.write(to: url)
}

func svg(_ palette: Palette) -> String {
    func d(_ pts: [CGPoint]) -> String {
        "M" + pts.map { String(format: "%.1f %.1f", $0.x, $0.y) }.joined(separator: " L") + " Z"
    }
    var out = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 1024 1024\" width=\"1024\" height=\"1024\">\n"
    out += "  <rect width=\"1024\" height=\"1024\" fill=\"\(palette.paper.hex)\"/>\n"
    for k in 0..<6 {
        out += "  <path d=\"\(d(contour(k)))\" fill=\"\(palette.bands[k].hex)\" stroke=\"\(palette.line.hex)\" stroke-opacity=\"0.55\" stroke-width=\"\(k == 0 ? 5 : 6)\"/>\n"
    }
    for k in 0..<5 {
        let a = contour(k), b = contour(k + 1)
        out += "  <path d=\"\(d(zip(a, b).map { CGPoint(x: ($0.x + $1.x) / 2, y: ($0.y + $1.y) / 2) }))\" fill=\"none\" stroke=\"\(palette.line.hex)\" stroke-opacity=\"0.28\" stroke-width=\"2.5\"/>\n"
    }
    var td = String(format: "M%.1f %.1f", trail[0].0.x, trail[0].0.y)
    for s in trail { td += String(format: " C%.1f %.1f %.1f %.1f %.1f %.1f", s.1.x, s.1.y, s.2.x, s.2.y, s.3.x, s.3.y) }
    out += "  <path d=\"\(td)\" fill=\"none\" stroke=\"\(palette.trail.hex)\" stroke-width=\"18\" stroke-linecap=\"round\" stroke-dasharray=\"30 26\"/>\n"
    out += String(format: "  <circle cx=\"%.1f\" cy=\"%.1f\" r=\"56\" fill=\"%@\"/>\n", summit.x, summit.y, palette.markerRing.hex)
    out += String(format: "  <circle cx=\"%.1f\" cy=\"%.1f\" r=\"38\" fill=\"%@\"/>\n", summit.x, summit.y, palette.trail.hex)
    out += "</svg>\n"
    return out
}

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let iconDir = root.appendingPathComponent("App/Resources/AppIcon.icon")
let assets = iconDir.appendingPathComponent("Assets")
try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
try png(light, to: assets.appendingPathComponent("light.png"))
try png(dark, to: assets.appendingPathComponent("dark.png"))
try png(tinted, to: assets.appendingPathComponent("tinted.png"))
let json = """
{
  "groups" : [
    {
      "layers" : [
        {
          "glass" : false,
          "image-name-specializations" : [
            { "value" : "light.png" },
            { "appearance" : "dark", "value" : "dark.png" },
            { "appearance" : "tinted", "value" : "tinted.png" }
          ],
          "name" : "Trail map"
        }
      ],
      "shadow" : { "kind" : "none", "opacity" : 0 },
      "specular" : false,
      "translucency" : { "enabled" : false, "value" : 0 }
    }
  ],
  "supported-platforms" : {
    "squares" : [ "macOS" ]
  }
}

"""
try json.write(to: iconDir.appendingPathComponent("icon.json"), atomically: true, encoding: .utf8)
let design = root.appendingPathComponent("Design")
try FileManager.default.createDirectory(at: design, withIntermediateDirectories: true)
try svg(light).write(to: design.appendingPathComponent("AppIcon-light.svg"), atomically: true, encoding: .utf8)
try svg(dark).write(to: design.appendingPathComponent("AppIcon-dark.svg"), atomically: true, encoding: .utf8)
print("Wrote \(iconDir.path) and Design/AppIcon-*.svg")
print("Palette (light): paper \(light.paper.hex), bands \(light.bands.map(\.hex)), line \(light.line.hex), trail \(light.trail.hex)")
