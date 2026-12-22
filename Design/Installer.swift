import AppKit

// The two icons and their localized labels are drawn by Finder.
let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let width = 620, height = 362
guard let brand = NSImage(contentsOfFile: CommandLine.arguments[2]) else {
    fatalError("Missing Convallaria artwork")
}
for scale in [1, 2] {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width * scale, pixelsHigh: height * scale,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    let canvas = context.cgContext
    canvas.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    let colors = CGColorSpace(name: CGColorSpace.sRGB)!
    let wash = CGGradient(
        colorsSpace: colors, colors: [
            CGColor(srgbRed: 0.84, green: 0.91, blue: 0.97, alpha: 1),
            CGColor(srgbRed: 0.99, green: 0.99, blue: 1, alpha: 1),
            CGColor(srgbRed: 0.87, green: 0.95, blue: 0.99, alpha: 1),
        ] as CFArray, locations: nil)!
    canvas.drawLinearGradient(wash, start: CGPoint(x: 0, y: height), end: CGPoint(x: width, y: 0), options: [])
    let ink = NSColor(srgbRed: 0.10, green: 0.11, blue: 0.18, alpha: 1)
    func label(_ text: String, _ size: CGFloat, _ weight: NSFont.Weight, _ y: CGFloat, _ alpha: CGFloat) {
        let line = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: ink.withAlphaComponent(alpha),
        ])
        line.draw(at: CGPoint(x: (CGFloat(width) - line.size().width) / 2, y: y))
    }
    label("Dot Connect", 26, .bold, 289, 1)
    label("Drag Dot Connect to Applications to install.", 14, .regular, 263, 0.78)
    canvas.setStrokeColor(ink.withAlphaComponent(0.65).cgColor)
    canvas.setLineWidth(2.6)
    canvas.setLineCap(.round)
    canvas.setLineJoin(.round)
    canvas.move(to: CGPoint(x: 289, y: 176))
    canvas.addLine(to: CGPoint(x: 331, y: 176))
    canvas.move(to: CGPoint(x: 321, y: 186))
    canvas.addLine(to: CGPoint(x: 331, y: 176))
    canvas.addLine(to: CGPoint(x: 321, y: 166))
    canvas.strokePath()
    let credit = NSAttributedString(string: "Made by", attributes: [
        .font: NSFont.systemFont(ofSize: 12, weight: .regular),
        .foregroundColor: ink.withAlphaComponent(0.74),
    ])
    let logoWidth: CGFloat = 112
    let x = (CGFloat(width) - credit.size().width - 8 - logoWidth) / 2
    credit.draw(at: CGPoint(x: x, y: 29))
    brand.draw(in: CGRect(x: x + credit.size().width + 8, y: 29, width: logoWidth,
                          height: logoWidth * 160.2 / 1187.75), from: .zero, operation: .sourceOver, fraction: 0.87)
    NSGraphicsContext.restoreGraphicsState()
    let filename = scale == 1 ? "Install.png" : "Install@2x.png"
    try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(filename))
}
