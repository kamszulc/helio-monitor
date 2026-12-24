// Draws the app icon: the strap with its sensor and a pulse line.
// Run from the repo root: swift scripts/make-icon.swift
import AppKit

let side: CGFloat = 1024

func color(_ hex: UInt32) -> CGColor {
    CGColor(
        srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: 1)
}

func draw(_ name: String, background: UInt32, band: UInt32, seam: UInt32, sensor: UInt32, pulse: UInt32) throws {
    let context = CGContext(
        data: nil, width: Int(side), height: Int(side), bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    // The origin at the top left, y pointing down.
    context.translateBy(x: 0, y: side)
    context.scaleBy(x: 1, y: -1)
    context.setFillColor(color(background))
    context.fill(CGRect(x: 0, y: 0, width: side, height: side))

    context.saveGState()
    context.translateBy(x: side / 2, y: side / 2)
    context.rotate(by: 32 * .pi / 180)
    context.translateBy(x: -side / 2, y: -side / 2)
    context.setFillColor(color(band))
    context.fill(CGRect(x: 352, y: -400, width: 320, height: 1824))
    context.setFillColor(color(seam))
    for x in [407, 607] as [CGFloat] {
        context.fill(CGRect(x: x, y: -400, width: 10, height: 1824))
    }
    context.setFillColor(color(sensor))
    context.addPath(
        CGPath(
            roundedRect: CGRect(x: 292, y: 252, width: 440, height: 520), cornerWidth: 150, cornerHeight: 150,
            transform: nil))
    context.fillPath()
    context.restoreGState()

    context.setStrokeColor(color(pulse))
    context.setLineWidth(54)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.addLines(
        between: [(330, 520), (416, 520), (470, 400), (548, 632), (600, 520), (694, 520)]
            .map { CGPoint(x: $0.0, y: $0.1) })
    context.strokePath()

    let image = NSBitmapImageRep(cgImage: context.makeImage()!)
    let folder = "ios/HelioMonitor/Assets.xcassets/AppIcon.appiconset/"
    try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: folder + name))
}

try draw(
    "icon.png", background: 0x121214, band: 0x3A3A40, seam: 0x4C4C54, sensor: 0xFFB340, pulse: 0x121214)
// iOS colours this one itself, from its brightness.
try draw(
    "icon-tinted.png", background: 0x000000, band: 0x3A3A3A, seam: 0x4C4C4C, sensor: 0xF2F2F2, pulse: 0x000000)
