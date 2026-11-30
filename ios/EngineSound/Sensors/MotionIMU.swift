//  MotionIMU.swift
//  web/src/imu.js 이식.
//  폰이 거치대에서 어느 방향으로 꽂혀 있든, GPS로 잰 가속도와 비교해 '앞뒤 방향'을 자동 학습(RLS).

import Foundation
import CoreMotion

final class MotionIMU {

    /// 학습이 끝나 센서값을 믿고 쓰는 상태
    private(set) var ok = false
    /// 유의미한 가감속 횟수 (학습 진행도, 4회면 완료 판정에 들어감)
    private(set) var nExc = 0
    private(set) var enabled = false

    private var f: [Double] = [0, 0, 0]
    private var sum: [Double] = [0, 0, 0]
    private var n = 0
    private var w: [Double] = [0, 0, 0]
    private var P: [[Double]] = [[10, 0, 0], [0, 10, 0], [0, 0, 10]]
    private var bad = 0
    private var e2 = 1.0
    private var vy = 1.0
    private var prevV: Double? = nil
    private var prevT = 0.0

    private let mm = CMMotionManager()
    private let queue = OperationQueue()
    private var lastSend = 0.0

    /// 센서 → 추정 전후 가속도 (m/s²)
    func est() -> Double {
        w[0] * f[0] + w[1] * f[1] + w[2] * f[2]
    }

    /// 33ms 마다 오디오 스레드로 보냄 (웹앱과 동일)
    func start(send: @escaping (Double, Bool) -> Void) {
        guard !enabled, mm.isDeviceMotionAvailable else { return }
        enabled = true
        queue.maxConcurrentOperationCount = 1
        mm.deviceMotionUpdateInterval = 0.02
        mm.startDeviceMotionUpdates(to: queue) { [weak self] dm, _ in
            guard let self = self, let dm = dm else { return }
            // CoreMotion 의 userAcceleration 단위는 G → m/s² 로 변환
            let g = 9.806_65
            self.onMotion(x: dm.userAcceleration.x * g,
                          y: dm.userAcceleration.y * g,
                          z: dm.userAcceleration.z * g,
                          dt: self.mm.deviceMotionUpdateInterval)
            let now = CACurrentMediaTimeShim()
            if now - self.lastSend > 0.033 {
                self.lastSend = now
                send(self.est(), self.ok)
            }
        }
    }

    func stop() {
        guard enabled else { return }
        mm.stopDeviceMotionUpdates()
        enabled = false
    }

    /// 가속도 1샘플
    private func onMotion(x: Double, y: Double, z: Double, dt: Double) {
        let k = 1 - exp(-dt / 0.12)       // 진동 제거 (약 1.3Hz 저역)
        f[0] += (x - f[0]) * k
        f[1] += (y - f[1]) * k
        f[2] += (z - f[2]) * k
        sum[0] += f[0]; sum[1] += f[1]; sum[2] += f[2]
        n += 1
    }

    /// GPS 측정이 들어올 때마다 호출: 이번 구간 평균 센서값 ↔ GPS 가속도로 학습
    func onGps(v: Double, t: Double) {
        if let pv = prevV, n > 5 {
            let dt = t - prevT
            if dt > 0.4 && dt < 3 {
                let y = (v - pv) / dt
                let x = [sum[0] / Double(n), sum[1] / Double(n), sum[2] / Double(n)]
                let lam = 0.985
                var Px = [Double](repeating: 0, count: 3)
                for i in 0..<3 { Px[i] = P[i][0] * x[0] + P[i][1] * x[1] + P[i][2] * x[2] }
                let den = lam + x[0] * Px[0] + x[1] * Px[1] + x[2] * Px[2]
                let kk = Px.map { $0 / den }
                let err = y - (w[0] * x[0] + w[1] * x[1] + w[2] * x[2])
                for i in 0..<3 { w[i] += kk[i] * err }
                for i in 0..<3 {
                    for j in 0..<3 { P[i][j] = (P[i][j] - kk[i] * Px[j]) / lam }
                }
                e2 = e2 * 0.85 + err * err * 0.15
                vy = vy * 0.95 + y * y * 0.05
                if abs(y) > 0.4 { nExc += 1 }
                // 한 번 학습되면 유지, 연속으로 크게 틀릴 때만 재학습 (폰을 옮긴 경우)
                if !ok {
                    if nExc >= 4 && e2 < 0.5 * max(vy, 0.2) { ok = true; bad = 0 }
                } else if err * err > 4 * max(vy, 0.5) {
                    bad += 1
                    if bad >= 4 { ok = false; nExc = 0 }
                } else {
                    bad = 0
                }
            }
        }
        prevV = v
        prevT = t
        sum = [0, 0, 0]
        n = 0
    }

    func reset() {
        ok = false; nExc = 0; bad = 0; e2 = 1; vy = 1
        f = [0, 0, 0]; sum = [0, 0, 0]; n = 0
        w = [0, 0, 0]
        P = [[10, 0, 0], [0, 10, 0], [0, 0, 10]]
        prevV = nil; prevT = 0
    }
}

/// CACurrentMediaTime() 을 QuartzCore 의존 없이 쓰기 위한 래퍼
func CACurrentMediaTimeShim() -> Double {
    Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000
}
