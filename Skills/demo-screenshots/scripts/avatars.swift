import AppKit

// Renders made-up emoji avatars: <localpart>.png, 256×256, emoji on a soft gradient. Its colors are the light ones that
// Ducko gives avatars without a photo: shade 200 to 400 of a hue in Sources/DuckoUI/ContactList/AvatarColors.swift, as Display P3.
// Usage: swift avatars.swift <output-dir>
let outDir = CommandLine.arguments[1]
let avatars: [(String, String, UInt32, UInt32)] = [
    ("tobias", "🦆", 0xFAE792, 0xF5BC1E), // amber
    ("lena", "🦊", 0xF9D8AD, 0xF28F36), // orange
    ("jonas", "🐼", 0xB6F2D2, 0x55D197), // emerald
    ("mia", "🐱", 0xF5D0E7, 0xE96EB3), // pink
    ("priya", "🦉", 0xDCD6FC, 0xA185FC), // violet
    ("marco", "🐻", 0xC4DAFC, 0x65A0FD), // blue
    ("sofia", "🐧", 0xB4F1FB, 0x4BD0EE) // cyan
]

func color(_ rgb: UInt32) -> NSColor {
    let part = { (shift: UInt32) in CGFloat(rgb >> shift & 0xFF) / 255 }
    return NSColor(displayP3Red: part(16), green: part(8), blue: part(0), alpha: 1)
}

let side = 256
for (name, emoji, top, bottom) in avatars {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!.retagging(with: .displayP3)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let rect = NSRect(x: 0, y: 0, width: side, height: side)
    NSGradient(starting: color(top), ending: color(bottom))!.draw(in: rect, angle: -90)
    let text = NSAttributedString(string: emoji, attributes: [.font: NSFont.systemFont(ofSize: 150)])
    let size = text.size()
    text.draw(at: NSPoint(x: (CGFloat(side) - size.width) / 2, y: (CGFloat(side) - size.height) / 2))
    NSGraphicsContext.restoreGraphicsState()
    let url = URL(fileURLWithPath: outDir).appendingPathComponent("\(name).png")
    try rep.representation(using: .png, properties: [:])!.write(to: url)
    print(url.path)
}
