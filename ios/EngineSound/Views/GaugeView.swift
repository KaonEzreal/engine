//  GaugeView.swift
//  웹앱의 캔버스 타코미터를 SwiftUI Canvas 로 옮긴 것 (rpm · 속도 · 기어 · 스로틀).
//  그리기를 작은 함수로 나눠 둔 이유: 한 클로저에 몰면 Swift 타입체커가 포기한다.

import SwiftUI

private let cGray = Color(red: 0.54, green: 0.56, blue: 0.60)
private let cRed = Color(red: 1, green: 0.27, blue: 0.23)
private let cTrack = Color(red: 0.13, green: 0.15, blue: 0.18)
private let cWell = Color(red: 0.11, green: 0.12, blue: 0.15)
private let cBlue = Color(red: 0.04, green: 0.52, blue: 1)

/// 게이지 좌표계
private struct Geo {
    let w: CGFloat
    let s: CGFloat
    let stroke: CGFloat
    let r: CGFloat
    let cx: CGFloat
    let cy: CGFloat
    let maxRpm: Double

    init(size: CGSize, redline: Double) {
        w = size.width
        s = min(size.width, size.height / 0.97)
        stroke = s * 0.045
        r = s * 0.4
        cx = size.width / 2
        cy = r + stroke * 1.5
        maxRpm = (redline / 1000).rounded(.up) * 1000 + 1000
    }

    var center: CGPoint { CGPoint(x: cx, y: cy) }

    func angle(_ v: Double) -> Angle {
        let f = min(max(v / maxRpm, 0), 1)
        return .degrees(135 + 270 * f)
    }

    func point(_ a: Double, _ radius: CGFloat) -> CGPoint {
        CGPoint(x: cx + CGFloat(cos(a)) * radius, y: cy + CGFloat(sin(a)) * radius)
    }
}

struct GaugeView: View {
    let rpm: Double
    let speed: Double          // m/s
    let gear: Int
    let throttle: Double
    let redline: Double
    let running: Bool

    var body: some View {
        Canvas { ctx, size in
            let g = Geo(size: size, redline: redline)
            let shown = running ? rpm : 0
            drawArcs(&ctx, g, shown)
            drawTicks(&ctx, g)
            drawNeedle(&ctx, g, shown)
            drawReadout(&ctx, g, shown)
            drawGearAndThrottle(&ctx, g)
        }
        .aspectRatio(1.03, contentMode: .fit)
    }

    // MARK: 그리기

    private func arc(_ ctx: inout GraphicsContext, _ g: Geo,
                     _ from: Double, _ to: Double, _ color: Color, _ cap: CGLineCap) {
        var p = Path()
        p.addArc(center: g.center, radius: g.r,
                 startAngle: g.angle(from), endAngle: g.angle(to), clockwise: false)
        ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: g.stroke, lineCap: cap))
    }

    private func drawArcs(_ ctx: inout GraphicsContext, _ g: Geo, _ shown: Double) {
        arc(&ctx, g, 0, g.maxRpm, cTrack, .round)
        arc(&ctx, g, redline, g.maxRpm, cRed.opacity(0.35), .butt)
        guard shown > 0 else { return }
        let fr = shown / redline
        let col: Color
        if fr > 0.9 { col = cRed }
        else if fr > 0.7 { col = Color(red: 1, green: 0.62, blue: 0.04) }
        else { col = Color(red: 0.19, green: 0.82, blue: 0.35) }
        arc(&ctx, g, 0, shown, col, .round)
    }

    private func drawTicks(_ ctx: inout GraphicsContext, _ g: Geo) {
        var k = 0.0
        while k <= g.maxRpm {
            let a = g.angle(k).radians
            let col: Color = k >= redline ? cRed : cGray
            var p = Path()
            p.move(to: g.point(a, g.r - g.stroke * 0.9))
            p.addLine(to: g.point(a, g.r - g.stroke * 1.6))
            ctx.stroke(p, with: .color(col), style: StrokeStyle(lineWidth: g.s * 0.006, lineCap: .butt))
            let t = Text("\(Int(k / 1000))").font(.system(size: g.s * 0.045)).foregroundColor(col)
            ctx.draw(t, at: g.point(a, g.r - g.stroke * 2.6))
            k += 1000
        }
    }

    private func drawNeedle(_ ctx: inout GraphicsContext, _ g: Geo, _ shown: Double) {
        let a = g.angle(shown).radians
        var p = Path()
        p.move(to: g.center)
        p.addLine(to: g.point(a, g.r - g.stroke * 0.5))
        ctx.stroke(p, with: .color(cRed), style: StrokeStyle(lineWidth: g.s * 0.012, lineCap: .round))
        let dot = CGRect(x: g.cx - g.s * 0.02, y: g.cy - g.s * 0.02,
                         width: g.s * 0.04, height: g.s * 0.04)
        ctx.fill(Path(ellipseIn: dot), with: .color(cRed))
    }

    private func drawReadout(_ ctx: inout GraphicsContext, _ g: Geo, _ shown: Double) {
        let rpmText = Text("\(Int(shown.rounded())) rpm")
            .font(.system(size: g.s * 0.04)).foregroundColor(cGray)
        ctx.draw(rpmText, at: CGPoint(x: g.cx, y: g.cy - g.s * 0.12))

        let kmh = running ? Int((speed * 3.6).rounded()) : 0
        let kmhText = Text("\(kmh)")
            .font(.system(size: g.s * 0.16, weight: .light)).foregroundColor(.white)
        ctx.draw(kmhText, at: CGPoint(x: g.cx, y: g.cy + g.s * 0.15))

        let unit = Text("km/h").font(.system(size: g.s * 0.04)).foregroundColor(cGray)
        ctx.draw(unit, at: CGPoint(x: g.cx, y: g.cy + g.s * 0.255))
    }

    private func drawGearAndThrottle(_ ctx: inout GraphicsContext, _ g: Geo) {
        let gy = g.cy + g.s * 0.37
        let well = CGRect(x: g.cx - g.s * 0.065, y: gy - g.s * 0.065,
                          width: g.s * 0.13, height: g.s * 0.13)
        ctx.fill(Path(ellipseIn: well), with: .color(cWell))

        let gearColor: Color = running ? .white : Color(red: 0.35, green: 0.37, blue: 0.41)
        let gearText = Text(running ? "\(gear)" : "N")
            .font(.system(size: g.s * 0.08, weight: .bold)).foregroundColor(gearColor)
        ctx.draw(gearText, at: CGPoint(x: g.cx, y: gy))

        let bx = g.cx + g.s * 0.12
        let bw = g.s * 0.22
        let bh = g.s * 0.012
        ctx.fill(Path(CGRect(x: bx, y: gy - bh / 2, width: bw, height: bh)), with: .color(cWell))
        let frac = running ? CGFloat(min(max(throttle, 0), 1)) : 0
        ctx.fill(Path(CGRect(x: bx, y: gy - bh / 2, width: bw * frac, height: bh)),
                 with: .color(cBlue))

        let lab = Text("THROTTLE").font(.system(size: g.s * 0.032)).foregroundColor(cGray)
        ctx.draw(lab, at: CGPoint(x: bx + bw / 2, y: gy + g.s * 0.045))
    }
}
