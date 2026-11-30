//  Synth.swift
//  web/src/synth.js 를 그대로 이식한 엔진 사운드 합성기.
//  점화 펄스(부드러운 압력파) → 뱅크별 배기관 공명(빗살 필터) → 차체 공명
//  → 머플러(저역) → 부드러운 포화. 외부 음원 없음.
//
//  주의: 소리가 웹앱과 같아야 하므로 연산 순서/난수 소비 순서를 바꾸지 말 것.

import Foundation

/// 합성에 쓰는 샘플레이트. 팩을 만들기 전에 `Synth.setSampleRate(_:)` 로 설정한다.
enum Synth {
    /// 사운드를 만들 때 쓰는 고정 샘플레이트.
    /// 출력 샘플레이트와 분리해 둔 이유: CarPlay 연결로 출력이 44.1k↔48k 로 바뀌어도
    /// 사운드를 다시 만들지 않아야 한다(다시 만들면 그 동안 소리가 끊긴다).
    /// 재생 쪽에서 44100/출력SR 비율만 곱해 보정한다.
    static let packRate: Double = 44100
    static private(set) var SR: Double = 44100
    /// 루프 길이. 길수록 반복되는 느낌이 줄어 실제 엔진에 가깝다.
    static let loopSec: Double = 1.7

    static func setSampleRate(_ sr: Double) {
        SR = min(max(sr, 32000), 48000)
    }
}

// MARK: - 난수 (JS mulberry32 + Box-Muller 와 비트 단위로 동일)

final class Rng {
    private var a: UInt32
    private var spare: Double?

    init(seed: Int32) { a = UInt32(bitPattern: seed) }

    /// [0,1)
    func u() -> Double {
        a = a &+ 0x6D2B_79F5
        var t = (a ^ (a >> 15)) &* (1 | a)
        t = (t &+ ((t ^ (t >> 7)) &* (61 | t))) ^ t
        return Double(t ^ (t >> 14)) / 4_294_967_296.0
    }

    /// 표준정규
    func n() -> Double {
        if let s = spare { spare = nil; return s }
        var x = 0.0, y = 0.0, r = 0.0
        repeat {
            x = u() * 2 - 1
            y = u() * 2 - 1
            r = x * x + y * y
        } while r >= 1 || r == 0
        let m = (-2 * log(r) / r).squareRoot()
        spare = y * m
        return x * m
    }
}

// MARK: - 필터

typealias Biquad = (b0: Double, b1: Double, b2: Double, a1: Double, a2: Double)

enum FiltKind { case lp, hp, bp }

func biquad(_ kind: FiltKind, _ freq: Double, _ q: Double = 0.707_106_781_186_547_6) -> Biquad {
    let f = min(freq, Synth.SR * 0.45)
    let w = 2 * Double.pi * f / Synth.SR
    let c = cos(w), s = sin(w), al = s / (2 * q)
    var b0 = 0.0, b1 = 0.0, b2 = 0.0
    switch kind {
    case .lp: b0 = (1 - c) / 2; b1 = 1 - c;      b2 = (1 - c) / 2
    case .hp: b0 = (1 + c) / 2; b1 = -(1 + c);   b2 = (1 + c) / 2
    case .bp: b0 = al;          b1 = 0;          b2 = -al
    }
    let a0 = 1 + al
    return (b0 / a0, b1 / a0, b2 / a0, (-2 * c) / a0, (1 - al) / a0)
}

/// circular=true 면 3바퀴 돌려 정상상태를 취함 → 루프 이음매 없음
func filt(_ x: [Float], _ co: Biquad, _ circular: Bool) -> [Float] {
    let n = x.count
    let reps = circular ? 3 : 1
    var y = [Float](repeating: 0, count: n)
    var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
    for r in 0..<reps {
        let last = (r == reps - 1)
        for i in 0..<n {
            let xi = Double(x[i])
            let yi = co.b0 * xi + co.b1 * x1 + co.b2 * x2 - co.a1 * y1 - co.a2 * y2
            x2 = x1; x1 = xi; y2 = y1; y1 = yi
            if last { y[i] = Float(yi) }
        }
    }
    return y
}

/// 배기관 공명: 감쇠 저역필터가 들어간 피드백 빗살필터 (관 길이 = 지연)
func pipe(_ x: [Float], _ freq: Double, _ g: Double, _ damp: Double, _ circular: Bool) -> [Float] {
    let n = x.count
    let D = max(2, Int((Synth.SR / freq).rounded()))
    let reps = circular ? 3 : 1
    var y = [Float](repeating: 0, count: n)
    var buf = [Float](repeating: 0, count: D)
    var w = 0
    var z = 0.0
    for r in 0..<reps {
        let last = (r == reps - 1)
        for i in 0..<n {
            let old = Double(buf[w])
            z = (1 - damp) * old + damp * z
            let v = Double(x[i]) + g * z
            buf[w] = Float(v)
            w = (w + 1) % D
            if last { y[i] = Float(v) }
        }
    }
    return y
}

// MARK: - 작은 도움 함수

func noiseBuf(_ n: Int, _ R: Rng) -> [Float] {
    var a = [Float](repeating: 0, count: n)
    for i in 0..<n { a[i] = Float(R.n()) }
    return a
}

func rmsOf(_ x: [Float]) -> Double {
    var s = 0.0
    for v in x { s += Double(v) * Double(v) }
    return (s / Double(x.count)).squareRoot() + 1e-9
}

@discardableResult
func peakNorm(_ x: inout [Float], _ k: Double = 0.9) -> [Float] {
    var m = 1e-9
    for v in x { m = max(m, abs(Double(v))) }
    for i in 0..<x.count { x[i] = Float(Double(x[i]) * k / m) }
    return x
}

func stereoPeak(_ st: [[Float]]) -> Double {
    var p = 1e-9
    for y in st {
        var m = 1e-9
        for v in y { m = max(m, abs(Double(v))) }
        p = max(p, m)
    }
    return p
}

/// rpm 곡선(또는 고정 rpm)
struct RpmSource {
    let constant: Double?
    let curve: [Float]?
    init(_ v: Double) { constant = v; curve = nil }
    init(_ v: [Float]) { constant = nil; curve = v }
    @inline(__always) func at(_ i: Int) -> Double {
        if let c = constant { return c }
        return Double(curve![i])
    }
}

/// 위상 배열에서 해당 실린더가 점화하는 샘플 인덱스
func firings(_ phase: [Double], _ off: Double) -> [Int] {
    var idx: [Int] = []
    idx.reserveCapacity(64)
    var prev = Int(floor(phase[0] - off))
    for i in 1..<phase.count {
        let f = Int(floor(phase[i] - off))
        if f > prev { idx.append(i) }
        prev = f
    }
    return idx
}

/// 부드러운 배기 압력 펄스 (양압 + 약한 부압 꼬리)
func addPulse(_ out: inout [Float], _ pos: Int, _ width: Double, _ amp: Double, _ circular: Bool) {
    let n = out.count
    let W = max(3, Int((width * Synth.SR).rounded()))
    for j in 0..<(W * 3) {
        var v: Double
        if j < W {
            let s = sin(Double.pi * Double(j) / Double(W))
            v = s * s
        } else {
            let s = sin(Double.pi * Double(j - W) / Double(2 * W))
            v = -0.35 * s * s
        }
        var p = pos + j
        if p >= n {
            if !circular { break }
            p %= n
        }
        out[p] += Float(v * amp)
    }
}
