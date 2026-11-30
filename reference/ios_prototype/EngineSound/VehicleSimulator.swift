import Foundation

enum ShiftEvent {
    case upshift(from: Int, to: Int)
    case downshift(from: Int, to: Int)
}

/// GPS 속도 → 가속도/스로틀 추정 → 가상 변속기 → 엔진 rpm
final class VehicleSimulator {
    let spec: VehicleSpec
    private(set) var gear = 1
    private(set) var rpm: Double
    private(set) var throttle: Double = 0   // 0~1 (가속도로 추정)
    private(set) var isOverrun = false      // 감속 중(엔진브레이크)
    private(set) var speedMps: Double = 0
    var onShift: ((ShiftEvent) -> Void)?
    var shiftMode = 1          // 0 컴포트, 1 노멀, 2 스포츠
    var speedTau = 0.6         // GPS 0.6, 가상 페달 0.05

    private var target: Double = 0
    private var accel: Double = 0
    private var time: Double = 0
    private var lastShift: Double = -10
    private let upLightF = [0.33, 0.40, 0.55]
    private let upHardF = [0.72, 0.92, 0.97]
    private let downF = [0.20, 0.25, 0.33]

    init(spec: VehicleSpec) {
        self.spec = spec
        rpm = spec.idleRpm
    }

    func setMeasuredSpeed(_ mps: Double) { target = max(0, mps) }

    private func lp(_ dt: Double, _ tau: Double) -> Double { 1 - exp(-dt / tau) }

    func step(dt: Double) {
        time += dt
        let prev = speedMps
        speedMps += (target - speedMps) * lp(dt, speedTau)          // 1Hz GPS 계단 평활화
        accel += ((speedMps - prev) / dt - accel) * lp(dt, 0.3)
        throttle += (min(max(accel / 3.0, 0), 1) - throttle) * lp(dt, 0.15) // 3m/s² ≈ 풀스로틀
        isOverrun = accel < -0.4

        updateGear()
        var t = rawRpm(gear)
        if gear == 1 && speedMps < 4 {                          // 출발 시 클러치 슬립
            t = max(t, spec.idleRpm + throttle * spec.redlineRpm * 0.35)
        }
        t = min(max(t, spec.idleRpm), spec.redlineRpm)
        rpm += (t - rpm) * lp(dt, 0.12)                          // 변속 시 rpm 부드럽게 이동
    }

    private func rawRpm(_ g: Int) -> Double {
        speedMps / spec.tireCircumferenceM * 60 * spec.gearRatios[g - 1] * spec.finalDrive
    }

    private func updateGear() {
        if speedMps < 1.5 { gear = 1; return }
        if time - lastShift < 0.5 { return }
        let m = min(max(shiftMode, 0), 2)
        let red = spec.redlineRpm
        let upAt = red * (upLightF[m] + (upHardF[m] - upLightF[m]) * throttle)
        let r = rawRpm(gear)
        if r > upAt && gear < spec.gearRatios.count {
            shift(to: gear + 1)
        } else if gear > 1 && throttle > 0.8 && r < red * 0.5 && rawRpm(gear - 1) < red * upHardF[m] * 0.85 {
            shift(to: gear - 1)                                   // 킥다운
        } else if gear > 1 && r < red * downF[m] {
            shift(to: gear - 1)
        }
    }

    private func shift(to newGear: Int) {
        let from = gear
        gear = newGear
        lastShift = time
        onShift?(newGear > from ? .upshift(from: from, to: newGear) : .downshift(from: from, to: newGear))
    }
}
