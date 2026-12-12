// Generates the placeholder app icon (1024 x 1024, no transparency, as the App Store requires).
//
// Design (2026-10-09): a yellowish paper-like background, the two kanji 週刊 (shūkan,
// "weekly") stacked vertically in black at the top right, and a red vertical line to their
// right, like a weekly magazine's masthead. It stands in until the real icon (milestone M23).
//
// Usage: swiftc -o make-app-icon make-app-icon.swift && ./make-app-icon path/to/AppIcon.png
import AppKit
import UniformTypeIdentifiers

let side = 1024
let output = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.png"

// An opaque bitmap: the alpha slot is skipped, so the PNG has no transparency at all.
guard let cgContext = CGContext(
    data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
else {
    fatalError("could not create the bitmap")
}
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(cgContext: cgContext, flipped: false)

func rgb(_ r: Int, _ g: Int, _ b: Int) -> NSColor {
    NSColor(deviceRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
}

let full = NSRect(x: 0, y: 0, width: side, height: side)

// Paper: warm pale yellow, slightly lighter towards the top left.
NSGradient(starting: rgb(246, 233, 186), ending: rgb(236, 217, 160))!
    .draw(in: full, angle: -45)

// Layout, measured from the top right (AppKit's origin is the bottom left).
let ink = rgb(20, 20, 20)
let red = rgb(196, 30, 46)
let characterSize: CGFloat = 340
let top: CGFloat = 96
let lineWidth: CGFloat = 16
let lineCenterX = CGFloat(side) - 118
let characterCenterX = lineCenterX - lineWidth / 2 - 40 - characterSize / 2

guard let font = NSFont(name: "HiraMinProN-W6", size: characterSize) else {
    fatalError("Hiragino Mincho ProN W6 is not installed")
}
var bottom = CGFloat(side) - top
for character in ["週", "刊"] {
    let text = NSAttributedString(string: character, attributes: [.font: font, .foregroundColor: ink])
    let extent = text.size()
    let cell = characterSize * 1.02
    let centerY = bottom - cell / 2
    text.draw(at: NSPoint(x: characterCenterX - extent.width / 2, y: centerY - extent.height / 2))
    bottom -= cell
}

// The red rule to the right of the title, as long as the title.
red.setFill()
let ruleTop = CGFloat(side) - top + 8
NSRect(x: lineCenterX - lineWidth / 2, y: bottom - 8, width: lineWidth, height: ruleTop - bottom + 8).fill()

NSGraphicsContext.restoreGraphicsState()

guard let image = cgContext.makeImage(),
      let destination = CGImageDestinationCreateWithURL(
        URL(fileURLWithPath: output) as CFURL, UTType.png.identifier as CFString, 1, nil)
else {
    fatalError("could not prepare the PNG")
}
CGImageDestinationAddImage(destination, image, nil)
guard CGImageDestinationFinalize(destination) else {
    fatalError("could not write the PNG")
}
print("wrote \(output)")
