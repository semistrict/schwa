#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// Renders a crisp macOS squircle icon with subtle acoustic rings and an iconic `ə` centerpiece,
// then builds Resources/Schwa.icns via iconutil.

let repoRoot = URL(fileURLWithPath: CommandLine.arguments[0])
    .resolvingSymlinksInPath()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
let resourcesDir = repoRoot.appendingPathComponent("Resources", isDirectory: true)
let iconsetDir = resourcesDir.appendingPathComponent("Schwa.iconset", isDirectory: true)
let icnsURL = resourcesDir.appendingPathComponent("Schwa.icns")
let previewPNG = resourcesDir.appendingPathComponent("icon-preview.png")

try FileManager.default.createDirectory(at: resourcesDir, withIntermediateDirectories: true)
try? FileManager.default.removeItem(at: iconsetDir)
try FileManager.default.createDirectory(at: iconsetDir, withIntermediateDirectories: true)

func renderIcon(size px: Int) -> Data {
    let s = CGFloat(px)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: px,
        height: px,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fatalError("Failed to create CGContext")
    }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // macOS app icon inset (~10% padding) + continuous rounded rect
    let inset = s * 0.088
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = rect.width * 0.225
    let squircle = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    // Subtle drop shadow
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.018),
        blur: s * 0.036,
        color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.35)
    )
    ctx.addPath(squircle)
    ctx.setFillColor(CGColor(red: 0.07, green: 0.08, blue: 0.13, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // Clip to squircle for background gradient + acoustic rings
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    // Deep midnight slate -> warm indigo gradient
    let bgColors = [
        CGColor(red: 0.12, green: 0.14, blue: 0.24, alpha: 1.0),
        CGColor(red: 0.06, green: 0.07, blue: 0.12, alpha: 1.0),
    ] as CFArray
    if let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: s * 0.5, y: rect.maxY),
            end: CGPoint(x: s * 0.5, y: rect.minY),
            options: []
        )
    }

    // Soft radial accent glow behind the glyph (warm amber-coral + electric cyan tint)
    let glowColors = [
        CGColor(red: 0.38, green: 0.56, blue: 1.0, alpha: 0.30),
        CGColor(red: 0.38, green: 0.56, blue: 1.0, alpha: 0.0),
    ] as CFArray
    if let radial = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0]) {
        ctx.drawRadialGradient(
            radial,
            startCenter: CGPoint(x: s * 0.5, y: s * 0.54),
            startRadius: 0,
            endCenter: CGPoint(x: s * 0.5, y: s * 0.54),
            endRadius: rect.width * 0.55,
            options: []
        )
    }

    // Concentric subtle acoustic rings
    let center = CGPoint(x: s * 0.5, y: s * 0.5)
    for (idx, frac) in [0.29, 0.38, 0.47].enumerated() {
        let r = rect.width * CGFloat(frac)
        let alpha = 0.14 - Double(idx) * 0.035
        ctx.setStrokeColor(CGColor(red: 0.65, green: 0.78, blue: 1.0, alpha: alpha))
        ctx.setLineWidth(max(1.0, s * 0.0055))
        ctx.addEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
        ctx.strokePath()
    }

    // Top inner rim highlight
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.14))
    ctx.setLineWidth(max(1.0, s * 0.009))
    ctx.addPath(squircle)
    ctx.strokePath()

    ctx.restoreGState()

    // Draw iconic `ə` centered cleanly using AppKit graphics context
    let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = nsCtx

    let glyph = "ə" as NSString
    let fontSize = rect.width * 0.68
    let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
    let shadow = NSShadow()
    shadow.shadowOffset = NSSize(width: 0, height: -s * 0.012)
    shadow.shadowBlurRadius = s * 0.03
    shadow.shadowColor = NSColor(calibratedRed: 0.12, green: 0.25, blue: 0.65, alpha: 0.55)

    let attrs: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: NSColor(calibratedRed: 0.96, green: 0.97, blue: 1.0, alpha: 1.0),
        .shadow: shadow,
    ]
    let glyphSize = glyph.size(withAttributes: attrs)
    // Optical centering for lowercase `ə` inside the concentric rings
    let drawPoint = NSPoint(
        x: (s - glyphSize.width) / 2.0,
        y: (s - glyphSize.height) / 2.0 + s * 0.078
    )
    glyph.draw(at: drawPoint, withAttributes: attrs)

    // Small glowing coral voice-active dot in upper-right corner of glyph
    let dotR = rect.width * 0.044
    let dotRect = CGRect(
        x: rect.maxX - rect.width * 0.21 - dotR,
        y: rect.maxY - rect.height * 0.21 - dotR,
        width: dotR * 2,
        height: dotR * 2
    )
    ctx.saveGState()
    ctx.setShadow(
        offset: .zero,
        blur: s * 0.028,
        color: CGColor(red: 1.0, green: 0.34, blue: 0.28, alpha: 0.85)
    )
    ctx.setFillColor(CGColor(red: 1.0, green: 0.38, blue: 0.32, alpha: 1.0))
    ctx.fillEllipse(in: dotRect)
    ctx.restoreGState()

    NSGraphicsContext.restoreGraphicsState()

    guard let cgImage = ctx.makeImage() else {
        fatalError("Failed to create CGImage")
    }
    let rep = NSBitmapImageRep(cgImage: cgImage)
    guard let png = rep.representation(using: .png, properties: [:]) else {
        fatalError("Failed to encode PNG")
    }
    return png
}

let entries: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for (name, px) in entries {
    let data = renderIcon(size: px)
    try data.write(to: iconsetDir.appendingPathComponent(name))
    if px == 512 && name == "icon_512x512.png" {
        try data.write(to: previewPNG)
    }
}

let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", iconsetDir.path, "-o", icnsURL.path]
try proc.run()
proc.waitUntilExit()
guard proc.terminationStatus == 0 else {
    fatalError("iconutil failed with status \(proc.terminationStatus)")
}

try? FileManager.default.removeItem(at: iconsetDir)
try? FileManager.default.removeItem(at: previewPNG)
print("Generated \(icnsURL.path)")
