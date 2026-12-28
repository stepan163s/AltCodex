import SwiftUI

extension Color {
  init(rgb: Int) {
    self.init(
      red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
      blue: Double(rgb & 255) / 255)
  }
  static let ink = Color(rgb: 0x181819), panel = Color(rgb: 0x212123), mist = Color(rgb: 0xA9A9AE),
    pearl = Color(rgb: 0xE2E2E3), sun = Color(rgb: 0xCDB18B), border = Color.white.opacity(0.10)
}
struct Brand: View {
  var size: CGFloat = 23
  var body: some View {
    HStack(spacing: size * 0.39) {
      Canvas { c, s in
        var path = Path()
        path.move(to: .init(x: s.width * 0.08, y: s.height * 0.83))
        path.addLine(to: .init(x: s.width * 0.45, y: s.height * 0.15))
        path.addLine(to: .init(x: s.width * 0.82, y: s.height * 0.83))
        path.move(to: .init(x: s.width * 0.43, y: s.height * 0.83))
        path.addLine(to: .init(x: s.width * 0.93, y: s.height * 0.83))
        c.stroke(
          path, with: .color(.pearl),
          style: StrokeStyle(lineWidth: s.width * 0.135, lineCap: .round, lineJoin: .round))
      }.frame(width: size * 1.24, height: size * 1.24)
      Text("AltCodex").font(.system(size: size, weight: .semibold)).tracking(-size * 0.04)
    }
  }
}

// Static illustration. All coordinates scale with the panel, including the ridgeline detail.
struct Alpine: View {
  var body: some View {
    Canvas { c, s in
      let w = s.width
      let h = s.height
      func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * w, y: y * h) }
      func rnd(_ n: Double) -> Double {
        let f = sin(n * 78.233 + 2.17) * 43758.5453
        return f - floor(f)
      }
      let sky = Path(CGRect(origin: .zero, size: s))
      c.fill(
        sky,
        with: .linearGradient(
          Gradient(
            colors: [0x191A1E, 0x34363C, 0x63666E, 0xAAACB0, 0x3D3F45].map { Color(rgb: $0) }),
          startPoint: .zero, endPoint: point(0, 0.82)))
      let center = point(0.63, 0.436)
      c.fill(
        sky,
        with: .radialGradient(
          Gradient(colors: [Color(rgb: 0xDDDCDA).opacity(0.38), Color.pearl.opacity(0.1), .clear]),
          center: center, startRadius: 1, endRadius: w * 0.56))
      for i in 1...63 {
        let n = Double(i)
        let r = rnd(n) * 1.3 + 0.25
        let p = point(rnd(n + 113), rnd(n + 605) * 0.49)
        c.fill(
          Path(ellipseIn: CGRect(x: p.x, y: p.y, width: r, height: r)),
          with: .color(.white.opacity(rnd(n + 33) * 0.42)))
      }
      let rad = min(w * 0.111, h * 0.079)
      c.fill(
        Path(
          ellipseIn: CGRect(x: center.x - rad, y: center.y - rad, width: 2 * rad, height: 2 * rad)),
        with: .linearGradient(
          Gradient(colors: [Color(rgb: 0xE2E1DF), Color(rgb: 0xBEBEBF)]),
          startPoint: point(0, 0.36), endPoint: point(0, 0.53)))
      let ridges: [[Double]] = [
        [0.46, 0.49, 0.45, 0.48, 0.51, 0.49, 0.52, 0.48, 0.45, 0.46, 0.42],
        [0.42, 0.45, 0.49, 0.51, 0.53, 0.55, 0.57, 0.54, 0.51, 0.49, 0.47],
        [0.54, 0.54, 0.56, 0.57, 0.61, 0.61, 0.58, 0.56, 0.55, 0.51, 0.49],
        [0.49, 0.53, 0.55, 0.59, 0.62, 0.64, 0.66, 0.65, 0.64, 0.61, 0.6],
        [0.68, 0.69, 0.71, 0.7, 0.68, 0.67, 0.65, 0.62, 0.60, 0.58, 0.55],
        [0.61, 0.65, 0.68, 0.7, 0.74, 0.76, 0.77, 0.78, 0.77, 0.77, 0.73],
        [0.87, 0.86, 0.85, 0.84, 0.83, 0.8, 0.77, 0.73, 0.72, 0.69, 0.64],
        [0.75, 0.78, 0.81, 0.85, 0.88, 0.9, 0.92, 0.91, 0.9, 0.88, 0.83],
      ]
      let colors = [0x82858C, 0x6B6D74, 0x565960, 0x44464E, 0x35373E, 0x292B31, 0x202126, 0x161719]
      for (layer, ridge) in ridges.enumerated() {
        let col = Color(rgb: colors[layer])
        func altitude(_ x: Double) -> Double {
          let v = x * 10
          let k = min(Int(v), 9)
          var y = ridge[k] + (v - Double(k)) * (ridge[k + 1] - ridge[k])
          for f in [17.0, 38, 92, 205, 490] {
            let t = x * f
            let offset = Double(layer * 670) + floor(t)
            y +=
              ((rnd(offset) - 0.5) * (1 - t + floor(t)) + (rnd(offset + 1) - 0.5) * (t - floor(t)))
              * 0.038 * pow(17 / f, 0.78)
          }
          return y
        }
        var shape = Path()
        shape.move(to: point(0, 1))
        for i in 0...760 {
          let x = Double(i) / 760
          shape.addLine(to: point(x, altitude(x)))
        }
        shape.addLine(to: point(1, 1))
        shape.closeSubpath()
        c.fill(
          shape,
          with: .linearGradient(
            Gradient(colors: [
              col, layer == 7 ? Color(rgb: 0x131416) : Color(rgb: colors[max(0, layer - 1)]),
            ]), startPoint: point(0, ridge.min()!), endPoint: point(0, ridge.max()! + 0.07)))
        if layer >= 3 {
          var trees = Path()
          for i in 0...420 {
            let n = Double(i + layer * 431)
            let x = Double(i) / 420
            let base = altitude(x) + 0.006
            let ht = (0.006 + pow(rnd(n), 3) * 0.015) * pow(1.51, Double(layer - 3))
            let half = ht * h / w * 0.15
            trees.move(to: point(x, base - ht))
            for side in [-1.0, 1.0] {
              for j in 1...12 {
                let v = Double(side < 0 ? j : 13 - j) / 12
                let y = base - ht * (1 - v)
                trees.addLine(to: point(x + side * half * v * (0.6 + 0.55 * rnd(n + Double(j))), y))
                trees.addLine(to: point(x + side * half * v * 0.42, y - ht * 0.04))
              }
            }
            trees.closeSubpath()
          }
          c.fill(trees, with: .color(col))
        }
      }
    }.drawingGroup()
  }
}
struct ActionStyle: ButtonStyle {
  var primary = false
  var wide = false
  @Environment(\.isEnabled) var enabled
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(.system(size: 13, weight: .semibold)).padding(.horizontal, 15).frame(
      maxWidth: wide ? .infinity : nil
    ).frame(height: wide ? 44 : 36)
      .foregroundStyle(primary ? Color.ink : Color.white)
      .background(
        primary ? Color.pearl : Color.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 8)
      )
      .overlay(RoundedRectangle(cornerRadius: 8).stroke(primary ? .clear : Color.border))
      .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.68 : 1)
      .contentShape(Rectangle())
  }
}
extension View {
  func tile(_ chosen: Bool = false) -> some View {
    self.padding(16).background(
      chosen ? Color.pearl.opacity(0.075) : Color.panel, in: RoundedRectangle(cornerRadius: 8)
    )
    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.clear))
  }
  func heading(_ size: CGFloat = 25) -> some View {
    self.font(.system(size: size, weight: .semibold)).tracking(-0.65)
  }
  func hint() -> some View {
    self.font(.system(size: 13)).foregroundStyle(Color.mist).lineSpacing(3).fixedSize(
      horizontal: false, vertical: true)
  }
}
