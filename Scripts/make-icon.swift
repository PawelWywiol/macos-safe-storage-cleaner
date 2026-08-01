#!/usr/bin/env swift
// Generates Resources/AppIcon.icns.
//
// Vector-drawn once per size rather than downscaled from 1024, because the ring is thin
// relative to the plate and a resampled 16pt version turns into grey mush.
//
//   swift Scripts/make-icon.swift

import AppKit

let canvas: CGFloat = 1024
let plateInset: CGFloat = 100
let cornerRadius: CGFloat = 185.4

func drawIcon(in ctx: CGContext) {
    let plate = CGRect(
        x: plateInset, y: plateInset,
        width: canvas - 2 * plateInset, height: canvas - 2 * plateInset)
    let plateShape = CGPath(
        roundedRect: plate, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -14), blur: 34,
        color: NSColor.black.withAlphaComponent(0.28).cgColor)
    ctx.addPath(plateShape)
    ctx.setFillColor(NSColor.white.cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(plateShape)
    ctx.clip()
    let gradient = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [
            NSColor(srgbRed: 0.36, green: 0.64, blue: 1.00, alpha: 1).cgColor,
            NSColor(srgbRed: 0.09, green: 0.30, blue: 0.84, alpha: 1).cgColor,
        ] as CFArray,
        locations: [0, 1])!
    ctx.drawLinearGradient(
        gradient, start: CGPoint(x: 0, y: plate.maxY), end: CGPoint(x: 0, y: plate.minY),
        options: [])
    ctx.restoreGState()

    // A gauge rather than a full pie: the gap is the point of the app.
    let center = CGPoint(x: plate.midX, y: plate.midY)
    let radius: CGFloat = 226
    ctx.setLineWidth(108)
    ctx.setLineCap(.butt)

    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.26).cgColor)
    ctx.addArc(center: center, radius: radius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.strokePath()

    let start = CGFloat.pi / 2
    ctx.setStrokeColor(NSColor.white.cgColor)
    ctx.addArc(
        center: center, radius: radius, startAngle: start,
        endAngle: start - .pi * 2 * 0.68, clockwise: true)
    ctx.strokePath()
}

func png(size: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    let gc = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = gc
    gc.cgContext.scaleBy(x: CGFloat(size) / canvas, y: CGFloat(size) / canvas)
    drawIcon(in: gc.cgContext)
    gc.flushGraphics()
    return rep.representation(using: .png, properties: [:])!
}

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let iconset = root.appendingPathComponent("Resources/AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

for base in [16, 32, 128, 256, 512] {
    try png(size: base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try png(size: base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = [
    "--convert", "icns", iconset.path,
    "--output", root.appendingPathComponent("Resources/AppIcon.icns").path,
]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { exit(iconutil.terminationStatus) }

try FileManager.default.removeItem(at: iconset)
print("Resources/AppIcon.icns")
