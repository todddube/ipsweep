#!/usr/bin/env swift
//
//  make-icon.swift
//  Scripts · IPSweep
//
//  Renders the app icon (radar sweep over a gradient squircle) into an .appiconset.
//

import AppKit

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: make-icon.swift <AppIcon.appiconset>\n".utf8))
    exit(2)
}
let output = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func render(size: Int) -> Data? {
    let s = CGFloat(size)
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    defer { NSGraphicsContext.restoreGraphicsState() }

    // macOS icon grid: the squircle fills ~80% of the canvas.
    let inset = s * 0.1
    let tile = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let shape = NSBezierPath(roundedRect: tile, xRadius: tile.width * 0.225, yRadius: tile.width * 0.225)
    NSGradient(colors: [NSColor(red: 0.04, green: 0.16, blue: 0.30, alpha: 1),
                        NSColor(red: 0.02, green: 0.40, blue: 0.52, alpha: 1)])?.draw(in: shape, angle: 90)

    let center = NSPoint(x: tile.midX, y: tile.midY)
    let radius = tile.width * 0.36
    shape.addClip()

    // Sweep wedge.
    let wedge = NSBezierPath()
    wedge.move(to: center)
    wedge.appendArc(withCenter: center, radius: radius, startAngle: 20, endAngle: 75)
    wedge.close()
    NSColor(red: 0.35, green: 0.95, blue: 0.75, alpha: 0.35).setFill()
    wedge.fill()

    // Range rings.
    NSColor(red: 0.55, green: 0.95, blue: 0.85, alpha: 0.55).setStroke()
    for fraction in [0.33, 0.66, 1.0] {
        let r = radius * fraction
        let ring = NSBezierPath(ovalIn: NSRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
        ring.lineWidth = max(1, s * 0.012)
        ring.stroke()
    }

    // Detected hosts.
    let blips: [(angle: CGFloat, distance: CGFloat)] = [(55, 0.8), (140, 0.5), (230, 0.9), (310, 0.4), (35, 0.38)]
    NSColor(red: 0.6, green: 1.0, blue: 0.8, alpha: 1).setFill()
    for blip in blips {
        let a = blip.angle * .pi / 180
        let p = NSPoint(x: center.x + cos(a) * radius * blip.distance, y: center.y + sin(a) * radius * blip.distance)
        let d = s * 0.045
        NSBezierPath(ovalIn: NSRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d)).fill()
    }
    return rep.representation(using: .png, properties: [:])
}

// File names follow iconutil's .iconset convention, so the Makefile can reuse the PNGs
// for the SwiftPM build while Xcode compiles the same set from the asset catalog.
var images: [[String: String]] = []
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        guard let data = render(size: base * scale) else { exit(1) }
        try data.write(to: output.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(base)x\(base)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
let json = try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
try json.write(to: output.appendingPathComponent("Contents.json"))
