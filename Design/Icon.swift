// Dot Connect · A set of polished lenses around a single point.
// The menu template and the Dock artwork use the same geometry.
import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let directory = output.appendingPathComponent("DotConnect.iconset")
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
typealias RGB = SIMD3<Double>

func clamp(_ x: Double) -> Double { max(0, min(1, x)) }
func mix(_ a: RGB, _ b: RGB, _ t: Double) -> RGB { a + (b - a) * clamp(t) }
func bell(_ x: Double) -> Double { exp(-x * x) }

// Continuous corners, 824 pt silhouette on a 1024 pt canvas.
func glass(_ size: Int) -> CGImage {
  var data = [UInt8](repeating: 0, count: size * size * 4)
  for row in 0..<size {
    let y = (Double(row) + 0.5) * 1024 / Double(size) - 512
    for col in 0..<size {
      let x = (Double(col) + 0.5) * 1024 / Double(size) - 512
      let a = max(0, abs(x) - 162)
      let b = max(0, abs(y) - 162)
      let d = 250 - pow(pow(a, 2.64) + pow(b, 2.64), 1 / 2.64)
      let i = (row * size + col) * 4
      if d < 0 {
        let shadow = 250 - pow(pow(a, 2.64) + pow(max(0, abs(y - 12) - 162), 2.64), 1 / 2.64)
        data[i + 3] = UInt8(46 * bell(min(0, shadow) / 17) + 22 * bell(min(0, shadow) / 37))
        continue
      }
      let u = x / 412
      let v = y / 412
      let corner = atan2(y, x)
      let glint = bell((corner + 2.42) / 0.21) + bell((corner - 0.67) / 0.25)
      let side = pow(abs(u), 4.0)
      let low = pow(clamp(0.5 + 0.5 * v), 4.3)
      let bottom = bell((v - 1.12 - 0.07 * u) / 0.42)
      var pixel = RGB(6, 10, 17) + RGB(19, 23, 29) * bell((v + 1.28 + 0.18 * u) / 0.62)
      pixel += RGB(0, 27, 62) * side * (0.65 + 0.35 * v)
      pixel += RGB(2, 55, 121) * bottom
      pixel += RGB(1, 64, 70) * low * bell((u + 0.45) / 0.86)
      pixel += RGB(0, 38, 58) * bell(d / 64) * clamp(v + 0.68)
      pixel += RGB(34, 72, 81) * bell(d / 25) * (0.14 + 0.50 * low + glint)
      let rim = (0.16 + 0.08 * cos(corner * 4.0 + 0.8) + low * 0.52 + 0.83 * glint)
      pixel = mix(pixel, RGB(198, 237, 255), rim * bell((d - 4.2) / 6))
      pixel += RGB(63, 76, 80) * bell((d - 1.7) / 2.2)
      pixel += RGB(49, 42, 17) * low * bell(d / 37)
      pixel += RGB(15, 23, 31) * glint * bell(d / 104)
      for k in 0..<3 { data[i + k] = UInt8(clamping: Int(pixel[k].rounded())) }
      data[i + 3] = 255
    }
  }
  return CGImage(
    width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
    space: rgb, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
    provider: CGDataProvider(data: Data(data) as CFData)!, decode: nil, shouldInterpolate: true,
    intent: .defaultIntent)!
}

struct Lens {
  let x, y, rx, ry, angle: CGFloat
  init(_ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat, _ angle: CGFloat) {
    self.x = x
    self.y = y
    self.rx = rx
    self.ry = ry
    self.angle = angle
  }
}
let lenses: [Lens] = [
  Lens(189, -137, 68, 34, 53),
  Lens(38, -219, 75, 42, 10),
  Lens(-133, -178, 80, 54, -38),
  Lens(-217, -8, 90, 64, 90),
  Lens(-146, 166, 83, 56, 40),
  Lens(33, 221, 76, 45, -10),
  Lens(188, 138, 68, 34, -53),
  Lens(22, 0, 85, 85, 0),
]

func draw(_ c: CGContext, menu: Bool, phase: CGFloat = 0) {
  for (i, lens) in lenses.enumerated() {
    c.saveGState()
    defer { c.restoreGState() }
    let last = i == lenses.count - 1
    let t = min(1, max(0, (phase - CGFloat(i) * 0.09) / 0.37))
    let pulse = sin(t * .pi)
    c.translateBy(x: lens.x, y: lens.y)
    c.rotate(by: lens.angle * .pi / 180)
    let widen: CGFloat = menu && !last ? 6 : 0
    let r = CGRect(
      x: -lens.rx, y: -lens.ry - widen, width: 2 * lens.rx, height: 2 * (lens.ry + widen))
    if menu {
      let scale = (last ? 1 : 0.90) * (1 - 0.4 * pulse)
      c.scaleBy(x: scale, y: scale)
      c.setFillColor(CGColor(gray: 0, alpha: 1 - 0.54 * pulse))
      c.fillEllipse(in: r)
      continue
    }
    c.setFillColor(CGColor(gray: 1, alpha: 1))
    c.setShadow(offset: .init(width: 0, height: -8), blur: 19, color: CGColor(gray: 0, alpha: 0.36))
    c.fillEllipse(in: r)
    c.setShadow(offset: .zero, blur: 0, color: nil)
    c.addEllipse(in: r)
    c.clip()
    c.rotate(by: -lens.angle * .pi / 180)
    let radius = max(lens.rx, lens.ry)
    let palette: [CGColor] = [
      CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
      CGColor(srgbRed: 0.965, green: 0.986, blue: 1, alpha: 1),
      CGColor(srgbRed: 0.73, green: 0.855, blue: 0.97, alpha: 1),
    ]
    let g = CGGradient(colorsSpace: rgb, colors: palette as CFArray, locations: [0, 0.52, 1])!
    c.drawLinearGradient(
      g, start: .init(x: -radius * 0.4, y: -radius * 0.94),
      end: .init(x: radius * 0.4, y: radius * 0.94),
      options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    if last {
      let shine = CGGradient(
        colorsSpace: rgb,
        colors: [
          CGColor(srgbRed: 0.70, green: 0.96, blue: 1, alpha: 0.75),
          CGColor(srgbRed: 0.60, green: 0.89, blue: 1, alpha: 0),
        ] as CFArray, locations: [0, 1])!
      c.drawRadialGradient(
        shine, startCenter: .init(x: -46, y: 49), startRadius: 0,
        endCenter: .init(x: -46, y: 49), endRadius: 91, options: [])
    }
    c.rotate(by: lens.angle * .pi / 180)
    c.setStrokeColor(CGColor(gray: 1, alpha: 0.82))
    c.setLineWidth(4)
    c.strokeEllipse(in: r)
  }
}

func render(_ pixels: Int, background: CGImage? = nil, phase: CGFloat = 0) -> Data {
  let menu = background == nil
  let size = max(pixels, menu ? 144 : 512)
  func bitmap(_ n: Int) -> CGContext {
    CGContext(
      data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: rgb,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  }
  let c = bitmap(size)
  if let background { c.draw(background, in: CGRect(x: 0, y: 0, width: size, height: size)) }
  let scale = CGFloat(size) / (menu ? 620 : 1024)
  c.translateBy(x: CGFloat(size) / 2, y: CGFloat(size) / 2)
  c.scaleBy(x: scale, y: -scale)
  draw(c, menu: menu, phase: phase)
  let out = bitmap(pixels)
  out.interpolationQuality = .high
  out.draw(c.makeImage()!, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
  return NSBitmapImageRep(cgImage: out.makeImage()!).representation(using: .png, properties: [:])!
}
let plate = glass(1536)
for size in [16, 32, 128, 256, 512] {
  for zoom in [1, 2] {
    let name = "icon_\(size)x\(size)" + (zoom == 2 ? "@2x" : "") + ".png"
    try render(size * zoom, background: plate).write(to: directory.appendingPathComponent(name))
  }
}
try render(36).write(to: output.appendingPathComponent("Menu.png"))
for i in 1...23 {
  try render(36, phase: CGFloat(i) / 24).write(
    to: output.appendingPathComponent("MenuPulse\(i).png"))
}
