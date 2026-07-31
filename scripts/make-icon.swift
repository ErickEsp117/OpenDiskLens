// Renders Resources/icon-1024.png with CoreGraphics.
//
// Why generate it in code: actool is a broken shim without Xcode, so there is no
// asset catalog and no Icon Composer. A checked-in generator keeps the icon
// reproducible and reviewable as a diff instead of an opaque binary.
//
// macOS 26 Tahoe force-masks every app icon into the system squircle, so the art
// must be FULL-BLEED square with no self-drawn corner radius and no inset —
// otherwise you get a rounded icon floating inside another rounded plate.
//
// Run:  swift scripts/make-icon.swift
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let side = 1024
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
guard let ctx = CGContext(
    data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
    space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else { fatalError("could not create bitmap context") }

let rect = CGRect(x: 0, y: 0, width: side, height: side)
let c = Double(side) / 2
let center = CGPoint(x: c, y: c)

// Full-bleed diagonal gradient.
let bg = CGGradient(colorsSpace: cs, colors: [
    CGColor(srgbRed: 0.16, green: 0.42, blue: 0.92, alpha: 1),
    CGColor(srgbRed: 0.36, green: 0.20, blue: 0.78, alpha: 1),
] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(bg, start: .zero,
                       end: CGPoint(x: side, y: side), options: [])

// Concentric rings, split into wedges — the sunburst the app is built around.
// Ring radii and wedge counts are chosen so the shape still reads at 16×16.
struct Ring { let inner: Double; let outer: Double; let wedges: [Double] }
let rings: [Ring] = [
    Ring(inner: 0.14, outer: 0.26, wedges: [0.46, 0.28, 0.16, 0.10]),
    Ring(inner: 0.28, outer: 0.40, wedges: [0.30, 0.22, 0.18, 0.16, 0.14]),
]

for (i, ring) in rings.enumerated() {
    var angle = -Double.pi / 2          // start straight up
    let alpha = 0.95 - Double(i) * 0.28
    let gap = 0.030                      // radians of separation between wedges
    for fraction in ring.wedges {
        let sweep = fraction * 2 * .pi
        let path = CGMutablePath()
        path.addArc(center: center, radius: ring.outer * Double(side),
                    startAngle: angle + gap / 2, endAngle: angle + sweep - gap / 2,
                    clockwise: false)
        path.addArc(center: center, radius: ring.inner * Double(side),
                    startAngle: angle + sweep - gap / 2, endAngle: angle + gap / 2,
                    clockwise: true)
        path.closeSubpath()
        ctx.addPath(path)
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: alpha))
        ctx.fillPath()
        angle += sweep
    }
}

// Solid hub, so the very small sizes still have a clear focal point.
ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
ctx.fillEllipse(in: CGRect(
    x: c - 0.105 * Double(side), y: c - 0.105 * Double(side),
    width: 0.21 * Double(side), height: 0.21 * Double(side)))

guard let image = ctx.makeImage() else { fatalError("could not render image") }

let out = URL(filePath: FileManager.default.currentDirectoryPath)
    .appending(path: "Resources/icon-1024.png")
guard let dest = CGImageDestinationCreateWithURL(
    out as CFURL, UTType.png.identifier as CFString, 1, nil
) else { fatalError("could not create \(out.path)") }
CGImageDestinationAddImage(dest, image, nil)
guard CGImageDestinationFinalize(dest) else { fatalError("could not write PNG") }

print("wrote \(out.path(percentEncoded: false)) (\(side)×\(side), full-bleed)")
_ = rect
