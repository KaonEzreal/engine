import SwiftUI

@main
struct EngineSoundApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView().preferredColorScheme(.dark)
        }
    }
}

private let bg = Color(red: 0.055, green: 0.063, blue: 0.08)
private let card = Color(red: 0.09, green: 0.10, blue: 0.125)
private let accent = Color(red: 1, green: 0.27, blue: 0.23)

struct ContentView: View {
    @ObservedObject private var c = DriveController.shared

    private var categories: [String] {
        var seen = Set<String>()
        return c.packs.map(\.category).filter { seen.insert($0).inserted }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                GaugeView(rpm: c.isRunning ? c.rpm : 0, redline: c.redline, kmh: c.kmh,
                          gear: c.gear, throttle: c.throttle, active: c.isRunning)
                    .frame(height: 320)
                VStack(spacing: 2) {
                    Text(c.selectedPack?.displayName ?? "엔진 없음").font(.title3.bold())
                    Text(c.selectedPack?.description ?? "").font(.footnote).foregroundColor(.gray)
                }.frame(maxWidth: .infinity)

                Button(action: c.toggle) {
                    Text(c.isRunning ? "■  정지" : "▶  시동 걸기")
                        .font(.title3.bold()).frame(maxWidth: .infinity).frame(height: 58)
                        .background(c.isRunning ? Color.gray.opacity(0.35) : accent)
                        .foregroundColor(.white).cornerRadius(16)
                }

                if c.virtualMode { pedals }

                Text("엔진 선택").font(.headline).padding(.top, 12)
                ForEach(categories, id: \.self) { cat in
                    Text(cat).font(.caption.bold()).foregroundColor(.gray).padding(.top, 6)
                    ForEach(c.packs.filter { $0.category == cat }) { p in
                        Button { c.select(packID: p.id) } label: { packRow(p) }
                    }
                }

                Text("설정").font(.headline).padding(.top, 12)
                settings
                help
            }
            .padding(20)
        }
        .background(bg.ignoresSafeArea())
        .onAppear { c.requestPermission() }
    }

    private var header: some View {
        HStack {
            Text("ENGINE SOUND").font(.title2.bold())
            Spacer()
            Text(statusText).font(.caption).foregroundColor(.gray)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(card).cornerRadius(12)
        }
    }

    private var statusText: String {
        if !c.isRunning { return "대기" }
        if c.virtualMode { return "가상 페달" }
        return c.gpsOK ? "GPS 수신 중" : "GPS 찾는 중…"
    }

    private var pedals: some View {
        HStack(spacing: 12) {
            PedalButton(title: "브레이크", color: Color.gray.opacity(0.4)) { c.pedal = $0 ? -1 : 0 }
                .frame(maxWidth: .infinity)
            PedalButton(title: "액셀 (누르고 있기)", color: .blue) { c.pedal = $0 ? 1 : 0 }
                .frame(maxWidth: .infinity).layoutPriority(1)
        }
        .frame(height: 72)
    }

    private func packRow(_ p: SoundPack) -> some View {
        let selected = p.id == c.selectedID
        return VStack(alignment: .leading, spacing: 3) {
            Text(p.displayName).font(.body.bold()).foregroundColor(.white)
            Text("\(p.description) · 레드존 \(Int(p.vehicle.redlineRpm))rpm · \(p.vehicle.gearRatios.count)단")
                .font(.caption).foregroundColor(.gray)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(selected ? Color.blue.opacity(0.18) : card)
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(selected ? Color.blue : .clear, lineWidth: 2))
        .cornerRadius(14)
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading) {
                Text("볼륨").font(.footnote).foregroundColor(.gray)
                Slider(value: $c.volume, in: 0...1)
            }
            VStack(alignment: .leading) {
                Text("변속 성향").font(.footnote).foregroundColor(.gray)
                Picker("변속 성향", selection: $c.shiftMode) {
                    Text("컴포트").tag(0); Text("노멀").tag(1); Text("스포츠").tag(2)
                }.pickerStyle(.segmented)
            }
            Toggle(isOn: $c.virtualMode) {
                VStack(alignment: .leading) {
                    Text("가상 페달 모드")
                    Text("주차 상태에서 액셀 버튼으로 테스트").font(.caption).foregroundColor(.gray)
                }
            }
            Toggle(isOn: $c.mixWithMusic) {
                VStack(alignment: .leading) {
                    Text("음악과 함께 재생")
                    Text("켜면 CarPlay 재생 화면에 정보가 안 보일 수 있음").font(.caption).foregroundColor(.gray)
                }
            }
        }
        .padding(16).background(card).cornerRadius(14)
    }

    private var help: some View {
        Text("""
        CarPlay 사용법
        1. 이 앱을 한 번 실행해 위치 권한을 '항상'으로 허용하세요.
        2. 차량에 연결하면 CarPlay 화면에 '엔진 사운드' 아이콘이 나타납니다.
        3. 엔진을 탭하면 재생, 스티어링 이전/다음 버튼으로 엔진 변경.
        """)
        .font(.caption).foregroundColor(.gray)
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(card).cornerRadius(12)
    }
}

/// 누르고 있는 동안 true
struct PedalButton: View {
    let title: String
    let color: Color
    let onChange: (Bool) -> Void
    @State private var pressed = false

    var body: some View {
        Text(title).font(.headline).foregroundColor(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(color.opacity(pressed ? 0.6 : 1)).cornerRadius(16)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in if !pressed { pressed = true; onChange(true) } }
                    .onEnded { _ in pressed = false; onChange(false) }
            )
    }
}

/// 타코미터 + 속도 + 기어 + 스로틀
struct GaugeView: View {
    let rpm: Double, redline: Double, kmh: Double
    let gear: Int, throttle: Double, active: Bool

    var body: some View {
        Canvas { ctx, size in
            let s = min(size.width, size.height / 0.86)
            let stroke = s * 0.045
            let r = s * 0.40
            let center = CGPoint(x: size.width / 2, y: r + stroke * 1.5)
            let maxRpm = (ceil(redline / 1000) * 1000) + 1000
            func ang(_ v: Double) -> Angle { .degrees(135 + 270 * min(max(v / maxRpm, 0), 1)) }
            func arc(_ a: Double, _ b: Double) -> Path {
                var p = Path()
                p.addArc(center: center, radius: r, startAngle: ang(a), endAngle: ang(b), clockwise: false)
                return p
            }
            let round = StrokeStyle(lineWidth: stroke, lineCap: .round)
            ctx.stroke(arc(0, maxRpm), with: .color(Color(white: 0.15)), style: round)
            ctx.stroke(arc(redline, maxRpm), with: .color(.red.opacity(0.35)), style: StrokeStyle(lineWidth: stroke))
            let frac = rpm / redline
            let col: Color = !active ? Color(white: 0.25) : frac > 0.9 ? .red : frac > 0.7 ? .orange : .green
            if rpm > 0 { ctx.stroke(arc(0, rpm), with: .color(col), style: round) }

            var k = 0.0
            while k <= maxRpm {
                let a = ang(k).radians
                let c = CGFloat(cos(a)), sn = CGFloat(sin(a))
                let tickColor: Color = k >= redline ? .red : .gray
                var t = Path()
                t.move(to: CGPoint(x: center.x + c * (r - stroke * 0.9), y: center.y + sn * (r - stroke * 0.9)))
                t.addLine(to: CGPoint(x: center.x + c * (r - stroke * 1.6), y: center.y + sn * (r - stroke * 1.6)))
                ctx.stroke(t, with: .color(tickColor), lineWidth: s * 0.006)
                let lr = r - stroke * 2.6
                ctx.draw(Text("\(Int(k / 1000))").font(.system(size: s * 0.045)).foregroundColor(tickColor),
                         at: CGPoint(x: center.x + c * lr, y: center.y + sn * lr))
                k += 1000
            }

            let a = ang(rpm).radians
            var n = Path()
            n.move(to: center)
            n.addLine(to: CGPoint(x: center.x + CGFloat(cos(a)) * (r - stroke * 0.5),
                                  y: center.y + CGFloat(sin(a)) * (r - stroke * 0.5)))
            ctx.stroke(n, with: .color(.red), style: StrokeStyle(lineWidth: s * 0.012, lineCap: .round))
            ctx.fill(Path(ellipseIn: CGRect(x: center.x - s * 0.02, y: center.y - s * 0.02, width: s * 0.04, height: s * 0.04)), with: .color(.red))

            ctx.draw(Text("\(Int(rpm)) rpm").font(.system(size: s * 0.04)).foregroundColor(.gray),
                     at: CGPoint(x: center.x, y: center.y - s * 0.12))
            ctx.draw(Text("\(Int(kmh))").font(.system(size: s * 0.16, weight: .light)).foregroundColor(.white),
                     at: CGPoint(x: center.x, y: center.y + s * 0.15))
            ctx.draw(Text("km/h").font(.system(size: s * 0.04)).foregroundColor(.gray),
                     at: CGPoint(x: center.x, y: center.y + s * 0.255))

            let gy = center.y + s * 0.37
            ctx.fill(Path(ellipseIn: CGRect(x: center.x - s * 0.065, y: gy - s * 0.065, width: s * 0.13, height: s * 0.13)),
                     with: .color(Color(white: 0.12)))
            ctx.draw(Text(active ? "\(gear)" : "N").font(.system(size: s * 0.08, weight: .bold))
                        .foregroundColor(active ? .white : .gray), at: CGPoint(x: center.x, y: gy))

            let bx = center.x + s * 0.12, bw = s * 0.22, bh = s * 0.012
            ctx.fill(Path(CGRect(x: bx, y: gy - bh / 2, width: bw, height: bh)), with: .color(Color(white: 0.12)))
            ctx.fill(Path(CGRect(x: bx, y: gy - bh / 2, width: bw * min(max(throttle, 0), 1), height: bh)), with: .color(.blue))
            ctx.draw(Text("THROTTLE").font(.system(size: s * 0.032)).foregroundColor(.gray),
                     at: CGPoint(x: bx + bw / 2, y: gy + s * 0.04))
        }
    }
}
