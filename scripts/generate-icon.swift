#!/usr/bin/env swift
import AppKit
import CoreGraphics

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate-icon.swift <output-dir-for-iconset>\n", stderr)
    exit(1)
}

let iconsetPath = CommandLine.arguments[1]
let fm = FileManager.default
try? fm.removeItem(atPath: iconsetPath)
try fm.createDirectory(atPath: iconsetPath, withIntermediateDirectories: true)

func renderIcon(size: Int) -> Data {
    let s = CGFloat(size)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext

    let inset = s * 0.08
    let bgRect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = bgRect.width * 0.225
    let squircle = CGPath(roundedRect: bgRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    // Background gradient (deep charcoal -> midnight slate)
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()
    let colors = [
        CGColor(red: 0.14, green: 0.15, blue: 0.19, alpha: 1.0),
        CGColor(red: 0.07, green: 0.08, blue: 0.11, alpha: 1.0)
    ] as CFArray
    let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: s), end: CGPoint(x: s, y: 0), options: [])
    ctx.restoreGState()

    // Subtle rim border
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.16))
    ctx.setLineWidth(max(1, s * 0.014))
    ctx.strokePath()
    ctx.restoreGState()

    // Dynamic viewfinder brackets (4 crisp white corner brackets)
    let frameInset = s * 0.24
    let frameRect = CGRect(x: frameInset, y: frameInset, width: s - frameInset * 2, height: s - frameInset * 2)
    let arm = frameRect.width * 0.26
    let strokeW = max(2, s * 0.042)

    ctx.saveGState()
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.92))
    ctx.setLineWidth(strokeW)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    let corners: [(CGPoint, CGPoint, CGPoint)] = [
        // top-left
        (CGPoint(x: frameRect.minX, y: frameRect.maxY - arm), CGPoint(x: frameRect.minX, y: frameRect.maxY), CGPoint(x: frameRect.minX + arm, y: frameRect.maxY)),
        // top-right
        (CGPoint(x: frameRect.maxX - arm, y: frameRect.maxY), CGPoint(x: frameRect.maxX, y: frameRect.maxY), CGPoint(x: frameRect.maxX, y: frameRect.maxY - arm)),
        // bottom-left
        (CGPoint(x: frameRect.minX, y: frameRect.minY + arm), CGPoint(x: frameRect.minX, y: frameRect.minY), CGPoint(x: frameRect.minX + arm, y: frameRect.minY)),
        // bottom-right
        (CGPoint(x: frameRect.maxX - arm, y: frameRect.minY), CGPoint(x: frameRect.maxX, y: frameRect.minY), CGPoint(x: frameRect.maxX, y: frameRect.minY + arm))
    ]
    for (p1, corner, p2) in corners {
        ctx.move(to: p1)
        ctx.addLine(to: corner)
        ctx.addLine(to: p2)
    }
    ctx.strokePath()
    ctx.restoreGState()

    // Glowing coral-red record circle in center
    let dotR = s * 0.145
    let dotRect = CGRect(x: s / 2 - dotR, y: s / 2 - dotR, width: dotR * 2, height: dotR * 2)
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: s * 0.06, color: CGColor(red: 1.0, green: 0.24, blue: 0.20, alpha: 0.65))
    ctx.setFillColor(CGColor(red: 0.98, green: 0.26, blue: 0.23, alpha: 1.0))
    ctx.fillEllipse(in: dotRect)
    ctx.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (name, px) in specs {
    let url = URL(fileURLWithPath: iconsetPath).appendingPathComponent(name)
    try renderIcon(size: px).write(to: url)
}
print("Generated iconset at \(iconsetPath)")
