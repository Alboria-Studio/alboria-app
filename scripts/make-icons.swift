#!/usr/bin/env swift
// Renders the app icons (published and DEV) into the asset catalog.
// Run from the repository root: `swift scripts/make-icons.swift`. The PNGs are committed, so this is
// only needed when the artwork or the DEV mark changes.
//
// Large sizes are cut from Design/AppIcon/artwork.png (the twilight icon, 1024 px, full-bleed square).
// At small sizes the artwork's 3D shading, stars and seam blur into the background, so those sizes are
// drawn here in vector instead: the same twilight gradient and the Alboria logo (the website's
// Logo.tsx geometry), larger and flat, so the planet stays crisp.
// The DEV set is the published icon plus an orange band, drawn here, never part of the artwork.

import AppKit

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let artworkURL = root.appendingPathComponent("Design/AppIcon/artwork.png")
guard let artwork = NSImage(contentsOf: artworkURL) else {
    fatalError("Cannot read \(artworkURL.path)")
}

/// Every size macOS asks of an app icon: (points, scale).
let sizes: [(Int, Int)] = [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)]

/// Bitmaps up to this many pixels wide use the simplified vector drawing.
let smallMaxPixels = 32

/// Colours shared with the website's logo and the artwork's background.
let planetFill = NSColor(srgbRed: 1.0, green: 0.878, blue: 0.478, alpha: 1)      // #ffe07a
let planetLine = NSColor(srgbRed: 0.118, green: 0.165, blue: 0.310, alpha: 1)    // #1e2a4f
let ringColor = NSColor(srgbRed: 0.353, green: 0.663, blue: 0.941, alpha: 1)     // #5aa9f0
let twilightTop = NSColor(srgbRed: 0.18, green: 0.27, blue: 0.53, alpha: 1)
let twilightBottom = NSColor(srgbRed: 0.07, green: 0.10, blue: 0.22, alpha: 1)
let devOrange = NSColor(srgbRed: 0.96, green: 0.52, blue: 0.13, alpha: 1)

/// Draws the logo (Logo.tsx: a 40 × 40 viewBox) into `rect`: the back of the ring, the planet, then
/// the front of the ring, clipped to the lower half. SVG's y axis points down, so it is flipped here.
func drawLogo(in rect: NSRect) {
    NSGraphicsContext.saveGraphicsState()
    let t = NSAffineTransform()
    t.translateX(by: rect.minX, yBy: rect.maxY)
    t.scaleX(by: rect.width / 40, yBy: -rect.height / 40)
    t.concat()

    func ring() -> NSBezierPath {
        let p = NSBezierPath(ovalIn: NSRect(x: 1, y: 14, width: 38, height: 12))
        let r = NSAffineTransform()
        r.translateX(by: 20, yBy: 20); r.rotate(byDegrees: -18); r.translateX(by: -20, yBy: -20)
        p.transform(using: r as AffineTransform)
        p.lineWidth = 3
        return p
    }
    ringColor.setStroke()
    ring().stroke()

    let planet = NSBezierPath(ovalIn: NSRect(x: 8, y: 8, width: 24, height: 24))
    planet.lineWidth = 3
    planetFill.setFill(); planet.fill()
    planetLine.setStroke(); planet.stroke()

    // The front of the ring: the same ellipse, kept only below the planet's centre (y > 20 in SVG).
    NSGraphicsContext.saveGraphicsState()
    let r = NSAffineTransform()
    r.translateX(by: 20, yBy: 20); r.rotate(byDegrees: -18); r.translateX(by: -20, yBy: -20)
    r.concat()
    NSBezierPath(rect: NSRect(x: -5, y: 20, width: 50, height: 25)).addClip()
    r.invert(); r.concat()
    ringColor.setStroke()
    ring().stroke()
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.restoreGraphicsState()
}

/// Draws the icon at `pixels` square on the macOS grid (a rounded square 824/1024 of the canvas,
/// centred, with a soft shadow). `dev` adds the DEV band across the bottom.
func render(pixels: Int, dev: Bool) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current!.imageInterpolation = .high
    let s = CGFloat(pixels)
    let small = pixels <= smallMaxPixels

    // Small icons use a little more of the canvas: a 100/1024 margin would waste whole pixels.
    let inset = small ? s * 0.0625 : s * 100 / 1024
    let tile = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let shape = NSBezierPath(roundedRect: tile, xRadius: tile.width * 0.225, yRadius: tile.width * 0.225)

    if !small {
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = s * 0.03
        shadow.shadowOffset = NSSize(width: 0, height: -s * 0.012)
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.set()
        NSColor.black.setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    NSGraphicsContext.saveGraphicsState()
    shape.addClip()
    if small {
        NSGradient(starting: twilightTop, ending: twilightBottom)!.draw(in: shape, angle: -90)
        // The logo fills most of the tile; on DEV it moves up so the band does not hide the planet.
        let side = tile.width * (dev ? 0.92 : 1.0)
        let lift = dev ? tile.height * 0.12 : 0
        drawLogo(in: NSRect(x: tile.midX - side / 2, y: tile.midY - side / 2 + lift, width: side, height: side))
    } else {
        artwork.draw(in: tile, from: .zero, operation: .sourceOver, fraction: 1)
    }

    if dev {
        // The DEV mark: an orange band across the bottom of the tile. The word fits only from 64 px up.
        let band = NSRect(x: tile.minX, y: tile.minY, width: tile.width, height: tile.height * (small ? 0.28 : 0.20))
        devOrange.setFill()
        band.fill()
        if !small {
            let font = NSFont.systemFont(ofSize: band.height * 0.62, weight: .heavy)
            let text = NSAttributedString(string: "DEV", attributes: [.font: font, .foregroundColor: NSColor.white,
                                                                     .kern: band.height * 0.04])
            let size = text.size()
            text.draw(at: NSPoint(x: band.midX - size.width / 2, y: band.midY - size.height / 2))
        }
    }
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (set, dev) in [("AppIcon", false), ("AppIcon-Dev", true)] {
    let dir = root.appendingPathComponent("App/Resources/Assets.xcassets/\(set).appiconset")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    var images: [[String: String]] = []
    for (points, scale) in sizes {
        let name = "icon_\(points)x\(points)@\(scale)x.png"
        try render(pixels: points * scale, dev: dev).write(to: dir.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
    }
    let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
    let json = try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    try json.write(to: dir.appendingPathComponent("Contents.json"))
    print("Wrote \(set)")
}
