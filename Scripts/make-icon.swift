// Draws the app icon: an isometric block with code lines. Usage: swift make-icon.swift <folder.iconset>
import AppKit

let folder = URL(filePath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func draw(_ pixels: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSGraphicsContext.current!.cgContext.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    let plate = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    NSGradient(starting: NSColor(red: 0.16, green: 0.20, blue: 0.27, alpha: 1), ending: NSColor(red: 0.08, green: 0.10, blue: 0.15, alpha: 1))!.draw(in: plate, angle: -90)
    func shape(_ points: [(CGFloat, CGFloat)], _ color: NSColor) {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: points[0].0, y: points[0].1))
        points.dropFirst().forEach { path.line(to: NSPoint(x: $0.0, y: $0.1)) }
        path.close()
        color.setFill()
        path.fill()
    }
    shape([(512, 800), (762, 660), (512, 520), (262, 660)], NSColor(red: 0.98, green: 0.72, blue: 0.35, alpha: 1))
    shape([(262, 660), (512, 520), (512, 230), (262, 370)], NSColor(red: 0.87, green: 0.48, blue: 0.22, alpha: 1))
    shape([(762, 660), (512, 520), (512, 230), (762, 370)], NSColor(red: 0.66, green: 0.32, blue: 0.16, alpha: 1))
    for (row, width) in [(0, 170), (1, 110), (2, 150)] as [(CGFloat, CGFloat)] {  // code lines on the left face
        let top = 580 - row * 75
        shape([(300, top), (300 + width, top - width * 0.56), (300 + width, top - width * 0.56 - 30), (300, top - 30)], NSColor(white: 1, alpha: 0.9))
    }
    return bitmap.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: folder.appending(path: "icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: folder.appending(path: "icon_\(size)x\(size)@2x.png"))
}
