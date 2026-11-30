//  GaugeView.swift
//  웹앱의 캔버스 타코미터를 SwiftUI Canvas 로 옮긴 것 (rpm · 속도 · 기어 · 스로틀).

import SwiftUI

struct GaugeView: View {
    let rpm: Double
    let speed: Double          // m/s
    let gear: Int
    let throttle: Double
    let redline: Double
    let running: Bool

    private let gray = Color(red: 0.54, green: 0.56, blue: 0.60)

    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            let s = min(w, h / 0.97)
            let stroke = s * 0.045
            let r = s * 0.4
            let cx = w / 2
            let cy = r + stroke * 1.5
            let center = CGPoint(x: cx, y: cy)
            let maxRpm = (redline / 1000).rounded(.up) * 1000 + 1000

            func ang(_ v: Double) -> Angle {
                .degrees(135 + 270 * min(max(v / maxRpm, 0), 1))
            }
            func arc(_ a: Double, _ b: Double, _ color: Color, _ cap: CGLineCap = .round) {
                var p = Path()
                p.addArc(center: center, radius: r, startAngle: ang(a), endAngle: ang(b), clockwise: false)
                ctx.stroke(p, with: .color(color),
                           style: StrokeStyle(lineWidth: stroke, lineCap: cap))
            }

            arc(0, maxRpm, Color(red: 0.13, green: 0.15, blue: 0.18))
            arc(redline, maxRpm, Color(red: 1, green: 0.27, blue: 0.23).opacity(0.35), .butt)

            let shown = running ? rpm : 0
            let fr = shown / redline
            if shown > 0 {
                let col: Color = fr > 0.9
                    ? Color(red: 1, green: 0.27, blue: 0.23)
                    : (fr > 0.7 ? Color(red: 1, green: 0.62, blue: 0.04)
                                : Color(red: 0.19, green: 0.82, blue: 0.35))
                arc(0, shown, col)
            }

            // 눈금 + 숫자
            var k = 0.0
            while k <= maxRpm {
                let a = ang(k).radians
                let c = cos(a), sn = sin(a)
                let col = k >= redline ? Color(red: 1, green: 0.27, blue: 0.23) : gray
                var p = Path()
                p.move(to: CGPoint(x: cx + c * (r - stroke * 0.9), y: cy + sn * (r - stroke * 0.9)))
                p.addLine(to: CGPoint(x: cx + c * (r - stroke * 1.6), y: cy + sn * (r - stroke * 1.6)))
                ctx.stroke(p, with: .color(col), style: StrokeStyle(lineWidth: s * 0.006, lineCap: .butt))
                ctx.draw(Text("\(Int(k / 1000))")
                            .font(.system(size: s * 0.045))
                            .foregroundColor(col),
                         at: CGPoint(x: cx + c * (r - stroke * 2.6), y: cy + sn * (r - stroke * 2.6)))
                k += 1000
            }

            // 바늘
            let a = ang(shown).radians
            var needle = Path()
            needle.move(to: center)
            needle.addLine(to: CGPoint(x: cx + cos(a) * (r - stroke * 0.5),
                                       y: cy + sin(a) * (r - stroke * 0.5)))
            let red = Color(red: 1, green: 0.27, blue: 0.23)
            ctx.stroke(needle, with: .color(red), style: StrokeStyle(lineWidth: s * 0.012, lineCap: .round))
            ctx.fill(Path(ellipseIn: CGRect(x: cx - s * 0.02, y: cy - s * 0.02,
                                            width: s * 0.04, height: s * 0.04)),
                     with: .color(red))

            // rpm / 속도
            ctx.draw(Text("\(Int(shown.rounded())) rpm")
                        .font(.system(size: s * 0.04))
                        .foregroundColor(gray),
                     at: CGPoint(x: cx, y: cy - s * 0.12))
            let kmh = running ? Int((speed * 3.6).rounded()) : 0
            ctx.draw(Text("\(kmh)")
                        .font(.system(size: s * 0.16, weight: .light))
                        .foregroundColor(.white),
                     at: CGPoint(x: cx, y: cy + s * 0.15))
            ctx.draw(Text("km/h")
                        .font(.system(size: s * 0.04))
                        .foregroundColor(gray),
                     at: CGPoint(x: cx, y: cy + s * 0.255))

            // 기어 + 스로틀
            let gy = cy + s * 0.37
            ctx.fill(Path(ellipseIn: CGRect(x: cx - s * 0.065, y: gy - s * 0.065,
                                            width: s * 0.13, height: s * 0.13)),
                     with: .color(Color(red: 0.11, green: 0.12, blue: 0.15)))
            ctx.draw(Text(running ? "\(gear)" : "N")
                        .font(.system(size: s * 0.08, weight: .bold))
                        .foregroundColor(running ? .white : Color(red: 0.35, green: 0.37, blue: 0.41)),
                     at: CGPoint(x: cx, y: gy))

            let bx = cx + s * 0.12, bw = s * 0.22, bh = s * 0.012
            ctx.fill(Path(CGRect(x: bx, y: gy - bh / 2, width: bw, height: bh)),
                     with: .color(Color(red: 0.11, green: 0.12, blue: 0.15)))
            ctx.fill(Path(CGRect(x: bx, y: gy - bh / 2,
                                 width: bw * (running ? min(max(throttle, 0), 1) : 0), height: bh)),
                     with: .color(Color(red: 0.04, green: 0.52, blue: 1)))
            ctx.draw(Text("THROTTLE")
                        .font(.system(size: s * 0.032))
                        .foregroundColor(gray),
                     at: CGPoint(x: bx + bw / 2, y: gy + s * 0.045))
        }
        .aspectRatio(1.03, contentMode: .fit)
    }
}
