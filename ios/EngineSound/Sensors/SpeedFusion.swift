//  SpeedFusion.swift
//  GPS 속도 + 가속도센서를 칼만 필터로 융합해 '실제 차 속도'에 최대한 가깝게 만든다.
//
//  왜 이렇게 하나
//  - iPhone 의 CLLocation.speed 는 위치 차이가 아니라 **위성 도플러**로 구한 값이라
//    하늘이 보이는 곳에서는 오차가 작다(보통 ±0.1~0.5 m/s). 이걸 기준점으로 쓴다.
//  - 대신 1초에 한 번만 오고 지연이 있다 → 그 사이는 가속도센서로 메운다.
//  - 고정 시정수로 섞으면 GPS 가 정확할 때도 뭉개지고, 부정확할 때도 그대로 믿는다.
//    그래서 각 측정의 '불확실도'로 가중하는 칼만 필터를 쓴다.
//    GPS 는 speedAccuracy(σ)를, 센서는 적분 오차를 공분산으로 반영한다.
//
//  상태: x = [속도 v, 가속도계 바이어스 b]
//        예측  v ← v + (a - b)·dt
//        관측  z = v (GPS 속도)

import Foundation

final class SpeedFusion {

    /// 융합된 속도 (m/s)
    private(set) var v: Double = 0
    /// 융합된 전후 가속도 (m/s²) — 스로틀/감속 판정에 쓴다
    private(set) var a: Double = 0
    /// 가속도계 바이어스 추정값
    private(set) var bias: Double = 0
    /// 지금 값이 믿을 만한가 (GPS 가 신선하고 센서가 동작 중)
    private(set) var good = false

    /// 마지막 GPS 측정값·불확실도 (진단 표시용)
    private(set) var lastGps: Double = 0
    private(set) var lastSigma: Double = 0
    private(set) var rejected = 0

    // 공분산
    private var p00 = 25.0, p01 = 0.0, p10 = 0.0, p11 = 0.5
    // 프로세스 노이즈: 속도(가속도 오차에서 옴), 바이어스 드리프트
    private let qv = 0.8
    private let qb = 0.002

    private var lastGpsTime: Double = 0
    private var zeroStreak = 0
    private var imuAlive = false
    private var lastImuTime: Double = 0

    func reset() {
        v = 0; a = 0; bias = 0; good = false
        p00 = 25; p01 = 0; p10 = 0; p11 = 0.5
        lastGpsTime = 0; zeroStreak = 0
        lastGps = 0; lastSigma = 0; rejected = 0
        imuAlive = false; lastImuTime = 0
    }

    /// 가속도센서 1샘플로 앞으로 밀기. accel 이 nil 이면 추정 가속도로 민다.
    func predict(accel: Double?, dt: Double) {
        guard dt > 0, dt < 0.5 else { return }
        let now = CACurrentMediaTimeShim()
        var acc: Double
        if let m = accel {
            imuAlive = true
            lastImuTime = now
            acc = m - bias
        } else {
            imuAlive = false
            acc = a                      // GPS 로 추정한 가속도로 외삽
        }
        if abs(acc) < 0.05 { acc = 0 }

        v = max(0, v + acc * dt)
        a += (acc - a) * (1 - exp(-dt / 0.25))

        // P = F P Fᵀ + Q,  F = [[1, -dt], [0, 1]]
        let n00 = p00 - dt * (p10 + p01) + dt * dt * p11 + qv * dt
        let n01 = p01 - dt * p11
        let n10 = p10 - dt * p11
        let n11 = p11 + qb * dt
        p00 = n00; p01 = n01; p10 = n10; p11 = n11

        if v < 0.3 && zeroStreak >= 2 { v = 0 }
        good = imuAlive && (now - lastGpsTime) < 3
    }

    /// GPS 속도 측정 반영.
    /// - z: 속도 m/s, sigma: 속도 오차 추정(m/s), age: 측정 시점부터 지난 시간(초)
    func update(z zRaw: Double, sigma: Double, age: Double) {
        let now = CACurrentMediaTimeShim()
        lastGpsTime = now
        var z = zRaw
        // 1.3 km/h 미만은 정차로 본다 (GPS 떨림 제거)
        if z < 0.35 { z = 0; zeroStreak += 1 } else { zeroStreak = 0 }
        lastGps = z

        // 오래된 측정은 덜 믿는다 (그 사이 가속했을 수 있으므로 age 에 비례해 σ 를 키운다)
        let sEff = (sigma * sigma + pow(0.8 * min(age, 1.5), 2)).squareRoot()
        lastSigma = sEff
        var R = max(sEff * sEff, 0.04)

        let r = z - v
        // 이상치 게이트: 예측과 너무 다르면 버리지 않고 가중만 크게 낮춘다
        let gate = max(3 * (p00 + R).squareRoot(), 4.0)
        if abs(r) > gate {
            R *= 9
            rejected += 1
        }

        // 정차 확정이면 센서 적분 드리프트를 강하게 끊는다
        if z == 0 && zeroStreak >= 2 && abs(a) < 0.4 {
            v = 0
            a = 0
            p00 = min(p00, 0.3)
            return
        }

        let denom = p00 + R
        guard denom > 0 else { return }
        let k0 = p00 / denom
        let k1 = p10 / denom
        v = max(0, v + k0 * r)
        bias += k1 * r
        bias = min(max(bias, -3), 3)

        let n00 = (1 - k0) * p00
        let n01 = (1 - k0) * p01
        let n10 = p10 - k1 * p00
        let n11 = p11 - k1 * p01
        p00 = n00; p01 = n01; p10 = n10; p11 = n11

        // 센서가 없을 때는 GPS 차분으로 가속도를 추정해 둔다 (외삽용)
        if !imuAlive || (now - lastImuTime) > 0.5 {
            let dt = age > 0 ? max(age, 0.3) : 1.0
            let est = r / dt
            a += (min(max(est, -9), 7) - a) * 0.45
        }
    }

    /// 속도 1시그마 (진단 표시용)
    var sigmaV: Double { p00.squareRoot() }
}
