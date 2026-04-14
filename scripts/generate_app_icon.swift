#!/usr/bin/env swift

import AppKit

let destinationPath = CommandLine.arguments.dropFirst().first ?? "SlidePanel/Assets.xcassets/AppIcon.appiconset"
let destinationURL = URL(fileURLWithPath: destinationPath, isDirectory: true)

let iconOutputs: [(size: Int, filename: String)] = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png"),
]

let backgroundTop = NSColor(srgbRed: 0.05, green: 0.12, blue: 0.28, alpha: 1.0)
let backgroundBottom = NSColor(srgbRed: 0.10, green: 0.38, blue: 0.76, alpha: 1.0)
let topHighlight = NSColor.white.withAlphaComponent(0.10)
let symbolColor = NSColor.white.withAlphaComponent(0.96)

func roundedPath(_ rect: CGRect, radius: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
}

func fillRounded(_ rect: CGRect, radius: CGFloat, color: NSColor) {
    color.setFill()
    roundedPath(rect, radius: radius).fill()
}

func drawIcon(size: CGFloat) {
    let canvas = CGRect(x: 0, y: 0, width: size, height: size)
    let cornerRadius = size * 0.22
    let backgroundPath = roundedPath(canvas, radius: cornerRadius)

    backgroundPath.addClip()
    NSGradient(starting: backgroundTop, ending: backgroundBottom)?.draw(in: canvas, angle: -90)

    let highlightRect = CGRect(x: size * 0.10, y: size * 0.62, width: size * 0.52, height: size * 0.24)
    NSGradient(colors: [topHighlight, .clear])?.draw(in: NSBezierPath(ovalIn: highlightRect), relativeCenterPosition: .zero)

    let symbolPointSize = size * 0.60
    let configuration = NSImage.SymbolConfiguration(pointSize: symbolPointSize, weight: .regular)
    guard
        let baseSymbol = NSImage(systemSymbolName: "sidebar.right", accessibilityDescription: "SideDock"),
        let symbolImage = baseSymbol.withSymbolConfiguration(configuration)
    else {
        return
    }

    symbolImage.isTemplate = false
    let tintedSymbol = symbolImage.copy() as? NSImage ?? symbolImage
    tintedSymbol.lockFocus()
    symbolColor.set()
    NSRect(origin: .zero, size: tintedSymbol.size).fill(using: .sourceAtop)
    tintedSymbol.unlockFocus()

    let symbolSize = tintedSymbol.size
    let symbolRect = CGRect(
        x: (size - symbolSize.width) / 2,
        y: (size - symbolSize.height) / 2,
        width: symbolSize.width,
        height: symbolSize.height
    )

    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.20)
    shadow.shadowBlurRadius = size * 0.025
    shadow.shadowOffset = CGSize(width: 0, height: -size * 0.008)

    NSGraphicsContext.current?.saveGraphicsState()
    shadow.set()
    tintedSymbol.draw(in: symbolRect)
    NSGraphicsContext.current?.restoreGraphicsState()

    NSGraphicsContext.current?.saveGraphicsState()
    NSShadow().set()
    let outerStroke = roundedPath(canvas.insetBy(dx: size * 0.006, dy: size * 0.006), radius: cornerRadius - size * 0.006)
    NSColor.white.withAlphaComponent(0.14).setStroke()
    outerStroke.lineWidth = max(1, size * 0.008)
    outerStroke.stroke()
    NSGraphicsContext.current?.restoreGraphicsState()
}

func writePNG(size: Int, to url: URL) throws {
    guard let rep = NSBitmapImageRep(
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
    ) else {
        throw NSError(domain: "SideDockIcon", code: 1, userInfo: [NSLocalizedDescriptionKey: "failed to create bitmap representation"])
    }

    rep.size = NSSize(width: size, height: size)

    guard let context = NSGraphicsContext(bitmapImageRep: rep) else {
        throw NSError(domain: "SideDockIcon", code: 2, userInfo: [NSLocalizedDescriptionKey: "failed to create graphics context"])
    }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.shouldAntialias = true
    context.imageInterpolation = .high
    NSColor.clear.setFill()
    NSBezierPath(rect: CGRect(x: 0, y: 0, width: size, height: size)).fill()
    drawIcon(size: CGFloat(size))
    NSGraphicsContext.restoreGraphicsState()

    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "SideDockIcon", code: 3, userInfo: [NSLocalizedDescriptionKey: "failed to encode png"])
    }

    try data.write(to: url)
}

try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)

for output in iconOutputs {
    try writePNG(size: output.size, to: destinationURL.appendingPathComponent(output.filename))
    print("wrote \(output.filename)")
}
