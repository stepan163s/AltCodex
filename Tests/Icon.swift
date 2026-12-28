import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
for size in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let n = size * scale
    let img = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: img)
    let a = NSAffineTransform()
    a.scale(by: CGFloat(n) / 1024)
    a.concat()
    let bg = NSBezierPath(
      roundedRect: NSRect(x: 65, y: 65, width: 894, height: 894), xRadius: 210, yRadius: 210)
    NSGradient(
      starting: NSColor(srgbRed: 0.22, green: 0.22, blue: 0.24, alpha: 1),
      ending: NSColor(srgbRed: 0.06, green: 0.06, blue: 0.07, alpha: 1))!.draw(in: bg, angle: 290)
    func stroke(_ pts: [(Int, Int)], _ c: NSColor) {
      let p = NSBezierPath()
      p.lineWidth = 83
      p.lineCapStyle = .round
      p.lineJoinStyle = .round
      for (i, t) in pts.enumerated() {
        let point = NSPoint(x: t.0, y: t.1)
        if i == 0 { p.move(to: point) } else { p.line(to: point) }
      }
      c.setStroke()
      p.stroke()
    }
    stroke([(248, 320), (466, 726), (685, 320)], .white)
    stroke([(480, 320), (776, 320)], NSColor(srgbRed: 0.81, green: 0.81, blue: 0.84, alpha: 1))
    NSGraphicsContext.current = nil
    try img.representation(using: .png, properties: [:])!.write(
      to: out.appendingPathComponent("icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"))
  }
}
