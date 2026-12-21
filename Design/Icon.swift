// Dot Connect · Made by Convallaria
// A broken orbit joins a single dot. Draw each resolution from geometry.
import AppKit

let colors = CGColorSpace(name: CGColorSpace.sRGB)!
func ink(_ value: Int) -> CGColor {
    CGColor(colorSpace: colors, components: [
        CGFloat(value >> 16) / 255, CGFloat(value >> 8 & 255) / 255,
        CGFloat(value & 255) / 255, 1
    ])!
}

func render(_ pixels: Int, menu: Bool = false) -> Data {
    let c = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                      bytesPerRow: pixels * 4, space: colors,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(pixels) / (menu ? 650 : 1024)
    c.translateBy(x: CGFloat(pixels)/2, y: CGFloat(pixels)/2)
    c.scaleBy(x: scale, y: scale)

    func gradient(_ palette: [Int], _ start: CGPoint, _ end: CGPoint) {
        let gradient = CGGradient(colorsSpace: colors, colors: palette.map(ink) as CFArray, locations: nil)!
        c.drawLinearGradient(gradient, start: start, end: end,
                             options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    if !menu {
        let tile = CGPath(roundedRect: CGRect(x: -412, y: -412, width: 824, height: 824),
                          cornerWidth: 188, cornerHeight: 188, transform: nil)
        c.saveGState()
        c.setShadow(offset: .init(width: 0, height: -10), blur: 20,
                    color: CGColor(gray: 0, alpha: 0.22))
        c.addPath(tile)
        c.fillPath()
        c.restoreGState()
        c.saveGState()
        c.addPath(tile)
        c.clip()
        gradient([0x343546, 0x191925, 0x0B0B13], .init(x: -260, y: 440), .init(x: 210, y: -410))
        c.addPath(tile)
        c.setStrokeColor(CGColor(gray: 1, alpha: 0.15))
        c.setLineWidth(7)
        c.strokePath()
        c.restoreGState()
    }
    let width: CGFloat = menu ? 90 : 98
    c.setLineCap(.round)
    c.setLineWidth(width)
    c.setStrokeColor(ink(0))
    c.addArc(center: .zero, radius: 224, startAngle: .pi / 4, endAngle: 7 * .pi / 4, clockwise: false)
    c.replacePathWithStrokedPath()
    c.saveGState()
    c.clip()
    gradient(menu ? [0,0] : [0x93ABFF,0xC9CDFF,0xFFFFFF],
             .init(x: 90,y: -231),.init(x: -24,y: 238))
    c.restoreGState()
    c.setFillColor(ink(menu ? 0 : 0x79F0C1))
    c.fillEllipse(in: CGRect(x: -72,y: -72,width: 144,height: 144))
    c.setStrokeColor(ink(menu ? 0 : 0x79F0C1))
    c.setLineWidth(menu ? 74 : 78)
    c.move(to: CGPoint(x: 12, y: 0))
    c.addLine(to: CGPoint(x: 211, y: 0))
    c.strokePath()
    c.fillEllipse(in: CGRect(x: 174,y: -58,width: 116,height: 116))
    return NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
}

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let directory = output.appendingPathComponent("DotConnect.iconset")
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    for zoom in [1, 2] {
        let name = "icon_\(size)x\(size)" + (zoom == 2 ? "@2x" : "") + ".png"
        try render(size*zoom).write(to: directory.appendingPathComponent(name))
    }
}
try render(36, menu: true).write(to: output.appendingPathComponent("Menu.png"))
