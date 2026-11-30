//  EngineProcessor.swift
//  web/src/worklet.js 이식. 오디오 렌더 콜백에서 직접 도는 가상 변속기 + 믹서.
//
//  렌더 콜백 규칙: 메모리 할당 금지, 락 금지, 긴 작업 금지.
//  - 팩 교체는 active=false 로 내린 뒤 메인 스레드에서 교체한다.
//  - GPS/센서 값은 '대기 슬롯 + 플래그'로 전달해 렌더 시작 시점에만 반영한다.

import Foundation

/// 가상 변속기 상태
private struct Sim {
    var gear: Int = 1
    var rpm: Double = 0
    var thr: Double = 0
    var over: Bool = false
    var v: Double = 0
    var accel: Double = 0
    var time: Double = 0
    var lastShift: Double = -10
}

/// 재생 중인 단발 사운드
private struct Voice {
    var active = false
    var L: UnsafeMutablePointer<Float>?
    var R: UnsafeMutablePointer<Float>?
    var len = 0
    var pos = 0.0
    var rate = 1.0
    var gain = 0.0
}

final class EngineProcessor {

    // MARK: 설정 (메인 스레드에서 쓰고 렌더에서 읽음)
    var virtualMode = false
    var pedal: Double = 0
    var shiftMode: Int = 1
    /// 가상 변속기 사용 여부. false 면 업/다운시프트와 그 소리가 없고
    /// rpm 이 가속·감속(스로틀)에 직접 따라간다 (CVT 느낌).
    var useTransmission = false
    /// 속도당 회전수(기어비 느낌). 낮추면 같은 속도에서 rpm 이 낮아져 저음이 된다.
    var gearFeel: Double = 1.0
    var popsAmt: Double = 1
    var volume: Double = 0.85
    /// 팩이 준비되고 재생 중일 때만 true
    var active = false

    /// 사운드는 44.1kHz 로 만들어 두고, 출력 샘플레이트 차이는 여기서 보정한다.
    /// (출력이 바뀌어도 사운드를 다시 만들지 않으므로 끊김이 없다)
    var srRatio: Double = 1

    // MARK: UI 가 읽는 상태
    var uiRpm: Double = 0
    var uiGear: Int = 1
    var uiSpeed: Double = 0
    var uiThr: Double = 0
    var uiOver: Bool = false
    var renderedBlocks: Int = 0
    /// 렌더된 총 프레임 수 (워치독이 '소리가 실제로 나오는지' 확인하는 데 쓴다)
    var renderedFrames: UInt64 = 0
    /// 비활성 상태로 렌더를 마친 횟수 (팩 교체 전에 오디오 스레드가 손을 뗐는지 확인)
    var idleAcks: UInt32 = 0

    // MARK: 내부 상태
    private var pack: EnginePack?
    private var sim = Sim()
    private var sampleRate: Double = 44100

    private var g0 = 0.0, g1 = 0.0, gt = 0.0, gint = 1.0
    private var aEst = 0.0
    private var lastMeas: Double? = nil
    private var imuA = 0.0, imuOn = false, imuAge = 9.0
    private var vv = 0.0
    private var load = 0.0, cut = 0.0
    private var lpL = 0.0, lpR = 0.0

    private var voices = [Voice](repeating: Voice(), count: 8)
    private var rngState: UInt32 = 0x1234_5678

    /// 내 사운드용 임시 믹스 버퍼 (최대 블록 크기만큼 미리 확보)
    private let maxFrames = 8192
    private let tmpL: UnsafeMutablePointer<Float>
    private let tmpR: UnsafeMutablePointer<Float>

    // 대기 슬롯 (다른 스레드 → 렌더)
    private var pendGpsV = 0.0
    private var pendGpsInterval = 1.0
    private var pendGpsFlag = false
    private var pendImuA = 0.0
    private var pendImuOk = false
    private var pendImuFlag = false

    init() {
        tmpL = UnsafeMutablePointer<Float>.allocate(capacity: maxFrames)
        tmpR = UnsafeMutablePointer<Float>.allocate(capacity: maxFrames)
        tmpL.initialize(repeating: 0, count: maxFrames)
        tmpR.initialize(repeating: 0, count: maxFrames)
    }

    deinit {
        tmpL.deallocate()
        tmpR.deallocate()
    }

    // MARK: - 메인 스레드 API

    func setSampleRate(_ sr: Double) { sampleRate = sr }

    /// 팩 교체. 반드시 active=false 인 상태에서 호출.
    func setPack(_ p: EnginePack?) {
        let keepV = sim.v
        pack = p
        guard let p = p else { return }
        for i in 0..<p.on.count { p.on[i].pos = 0; p.on[i].gain = 0; p.on[i].rate = 1 }
        for i in 0..<p.off.count { p.off[i].pos = 0; p.off[i].gain = 0; p.off[i].rate = 1 }
        sim = Sim()
        sim.rpm = p.spec.idle
        sim.v = keepV
        vv = keepV
        load = 0; cut = 0; lpL = 0; lpR = 0
        for i in 0..<voices.count { voices[i].active = false }
    }

    func reset() {
        lastMeas = nil
        aEst = 0; g0 = 0; g1 = 0; gt = 0; gint = 1
        imuA = 0; imuOn = false; imuAge = 9
        uiRpm = 0; uiGear = 1; uiSpeed = 0; uiThr = 0; uiOver = false
    }

    /// GPS 측정값 전달 (m/s, 측정 간격 초)
    func pushGps(v: Double, interval: Double) {
        pendGpsV = v
        pendGpsInterval = interval
        pendGpsFlag = true
    }

    /// 센서 추정 가속도 전달 (m/s², 학습 완료 여부)
    func pushImu(a: Double, ok: Bool) {
        pendImuA = a
        pendImuOk = ok
        pendImuFlag = true
    }

    // MARK: - 렌더 스레드

    @inline(__always) private func rnd() -> Double {
        rngState ^= rngState << 13
        rngState ^= rngState >> 17
        rngState ^= rngState << 5
        return Double(rngState) / 4_294_967_296.0
    }

    @inline(__always) private func gpsAt() -> Double {
        g0 + (g1 - g0) * min(gt / gint, 1)
    }

    private func applyPending() {
        if pendGpsFlag {
            pendGpsFlag = false
            let v = pendGpsV, interval = pendGpsInterval
            // GPS로 측정한 가속도 → 지수평균 + 데드존 (정속 주행 중 잡음에 흔들리지 않게)
            if let last = lastMeas {
                let a = (v - last) / max(interval, 0.3)
                aEst = aEst * 0.55 + a * 0.45
            }
            lastMeas = v
            g0 = gpsAt(); g1 = v; gt = 0; gint = interval
        }
        if pendImuFlag {
            pendImuFlag = false
            imuA = pendImuA
            imuOn = pendImuOk
            imuAge = 0
        }
    }

    @inline(__always) private func raw(_ g: Int) -> Double {
        guard let s = pack?.spec, g >= 1, g <= s.gears.count else { return 0 }
        return sim.v / s.tire * 60 * s.gears[g - 1] * s.fd
    }

    private func play(_ shot: Shot, gain: Double = 1, rate: Double = 1) {
        for i in 0..<voices.count where !voices[i].active {
            voices[i].active = true
            voices[i].L = shot.L
            voices[i].R = shot.R
            voices[i].len = shot.len
            voices[i].pos = 0
            voices[i].rate = rate
            voices[i].gain = gain
            return
        }
    }

    /// 물리/변속 1스텝
    private func step(_ dt: Double) {
        guard let p = pack else { return }
        let s = p.spec
        @inline(__always) func lp(_ tau: Double) -> Double { 1 - exp(-dt / tau) }

        var target = 0.0, tau = 0.25, thrTau = 0.6
        if virtualMode {
            let pd = pedal
            let a = pd > 0 ? 5 * pd - 0.2 : (pd < 0 ? -7 : -1.3 - vv * vv * 0.0004)
            let vmax = s.red / 60 / (s.gears[s.gears.count - 1] * s.fd) * s.tire * 0.98
            vv = min(max(vv + a * dt, 0), vmax)
            target = vv; tau = 0.05; thrTau = 0.15
        } else {
            gt += dt
            imuAge += dt
            // 마지막 GPS값 + 추정 가속도 × 경과시간 → GPS 지연을 앞당겨 보정
            target = max(0, g1 + aEst * min(gt, 1.5))
            tau = 0.25; thrTau = 0.6
            vv = sim.v
        }

        let useImu = !virtualMode && imuOn && imuAge < 0.5
        sim.time += dt
        let prev = sim.v
        if useImu {
            // 가속도센서로 즉시 반응 + GPS로 천천히 보정
            sim.v = max(0, sim.v + imuA * dt)
            sim.v += (target - sim.v) * lp(1.2)
        } else {
            sim.v += (target - sim.v) * lp(tau)
        }
        sim.accel += ((sim.v - prev) / dt - sim.accel) * lp(0.3)

        if useImu {
            let a = abs(imuA) < 0.15 ? 0 : imuA
            sim.thr += (min(max(a / 2.5, 0), 1) - sim.thr) * lp(0.12)
            if a < -0.6 { sim.over = true } else if a > -0.2 { sim.over = false }
        } else if virtualMode {
            sim.thr += (min(max(sim.accel / 3, 0), 1) - sim.thr) * lp(thrTau)
            sim.over = sim.accel < -0.4
        } else {
            let a = abs(aEst) < 0.25 ? 0 : aEst
            sim.thr += (min(max(a / 2.5, 0), 1) - sim.thr) * lp(thrTau)
            if a < -0.7 { sim.over = true } else if a > -0.25 { sim.over = false }
        }

        if !useTransmission {
            // 변속 없는 모드: 실제 차처럼 rpm 은 '속도'에 비례한다.
            // 스로틀은 회전수를 약간 올리는 역할만 한다 — 스로틀을 주인공으로 두면
            // 정지 상태에서도 rpm 이 치솟아 '헛바퀴 도는 소리'가 된다.
            sim.gear = 1
            let vmax = s.red / 60 / (s.gears[s.gears.count - 1] * s.fd) * s.tire
            let vn = min(max(sim.v / max(vmax, 1) * gearFeel, 0), 1)
            let fromSpeed = pow(vn, 0.9)
            let x = min(max(fromSpeed * (0.82 + 0.18 * sim.thr) + 0.10 * sim.thr, 0), 1)
            var t = s.idle + (s.red * 0.88 - s.idle) * x
            if sim.over { t -= (t - s.idle) * 0.10 }   // 감속 중엔 조금 더 내린다
            t = min(max(t, s.idle), s.red)
            // 올라갈 때는 빠르게, 내려갈 때는 엔진 관성처럼 천천히
            sim.rpm += (t - sim.rpm) * lp(t > sim.rpm ? 0.22 : 0.40)
            return
        }

        // 변속
        if sim.v < 1.5 {
            sim.gear = 1
        } else if sim.time - sim.lastShift >= ((virtualMode || useImu) ? 0.5 : 1.2) {
            let k = min(max(shiftMode, 0), 2)
            let red = s.red
            let upL = [0.33, 0.40, 0.55][k]
            let upH = [0.72, 0.92, 0.97][k]
            let dn = [0.20, 0.25, 0.33][k]
            let upAt = red * (upL + (upH - upL) * sim.thr)
            let r = raw(sim.gear)
            var to = 0
            if r > upAt && sim.gear < s.gears.count {
                to = sim.gear + 1
            } else if sim.gear > 1 && sim.thr > 0.8 && r < red * 0.5
                        && raw(sim.gear - 1) < red * upH * 0.85 {
                to = sim.gear - 1
            } else if sim.gear > 1 && r < red * dn {
                to = sim.gear - 1
            }
            if to != 0 {
                let up = to > sim.gear
                sim.gear = to
                sim.lastShift = sim.time
                if up {
                    cut = 0.8
                    play(p.up)
                } else {
                    play(p.down)
                }
            }
        }

        var t = raw(sim.gear)
        if sim.gear == 1 && sim.v < 6 {
            // 출발 클러치 슬립
            let slip = s.idle + sim.thr * s.red * 0.35
            let fade = min(max((6 - sim.v) / 4, 0), 1)
            if slip > t { t += (slip - t) * fade }
        }
        t = min(max(t, s.idle), s.red)
        sim.rpm += (t - sim.rpm) * lp(0.12)
    }

    /// rpm 에 맞춰 두 레이어를 크로스페이드 + 피치 보정해 더함
    private func mixLayers(_ layers: inout [Layer], _ rpm: Double, _ gain: Double,
                           _ outL: UnsafeMutablePointer<Float>,
                           _ outR: UnsafeMutablePointer<Float>, _ N: Int) {
        let count = layers.count
        if count == 0 { return }
        var lo = 0
        for i in 0..<count where layers[i].rpm <= rpm { lo = i }
        let hi = min(lo + 1, count - 1)
        let span = layers[hi].rpm - layers[lo].rpm
        let x = span > 0 ? min(max((rpm - layers[lo].rpm) / span, 0), 1) : 0

        for i in 0..<count {
            let w: Double
            if lo == hi && i == lo { w = 1 }
            else if i == lo { w = cos(x * Double.pi / 2) }
            else if i == hi { w = sin(x * Double.pi / 2) }
            else { w = 0 }

            let g1v = w * gain
            let g0v = layers[i].gain
            let len = layers[i].len
            if len < 2 { continue }
            let tr = min(max(rpm / layers[i].rpm, 0.1), 8)
            layers[i].rate += (tr - layers[i].rate) * 0.25
            let r = layers[i].rate

            if g0v < 1e-5 && g1v < 1e-5 {
                layers[i].pos = (layers[i].pos + r * srRatio * Double(N))
                    .truncatingRemainder(dividingBy: Double(len))
                layers[i].gain = 0
                continue
            }
            let dg = (g1v - g0v) / Double(N)
            let step = r * srRatio
            let L = layers[i].L, R = layers[i].R
            var p = layers[i].pos
            for n in 0..<N {
                let i0 = Int(p)
                let f = p - Double(i0)
                let i1 = i0 + 1 < len ? i0 + 1 : 0
                let g = g0v + dg * Double(n)
                outL[n] += Float((Double(L[i0]) + (Double(L[i1]) - Double(L[i0])) * f) * g)
                outR[n] += Float((Double(R[i0]) + (Double(R[i1]) - Double(R[i0])) * f) * g)
                p += step
                while p >= Double(len) { p -= Double(len) }
            }
            layers[i].pos = p
            layers[i].gain = g1v
        }
    }

    /// 오디오 렌더 콜백 본체
    func render(frames N: Int, outL: UnsafeMutablePointer<Float>, outR: UnsafeMutablePointer<Float>) {
        outL.update(repeating: 0, count: N)
        if outR != outL { outR.update(repeating: 0, count: N) }
        guard active, let p = pack, N <= maxFrames else {
            idleAcks &+= 1
            return
        }
        renderedFrames &+= UInt64(N)

        applyPending()
        let dt = Double(N) / sampleRate
        renderedBlocks += 1
        step(dt)

        let target = sim.over ? 0 : 0.3 + 0.7 * sim.thr
        let fast = virtualMode || (imuOn && imuAge < 0.5)
        load += (target - load) * (1 - exp(-dt / (fast ? 0.08 : 0.35)))
        cut = max(0, cut - dt / 0.15)

        mixLayers(&p.on, sim.rpm, load * (1 - cut), outL, outR, N)

        if p.custom {
            // 내 사운드: 감속 레이어는 저역필터로 둔하게
            tmpL.update(repeating: 0, count: N)
            tmpR.update(repeating: 0, count: N)
            mixLayers(&p.off, sim.rpm, (1 - load) * 0.55, tmpL, tmpR, N)
            let a = 0.12
            for n in 0..<N {
                lpL += (Double(tmpL[n]) - lpL) * a
                lpR += (Double(tmpR[n]) - lpR) * a
                outL[n] += Float(lpL)
                outR[n] += Float(lpR)
            }
        } else {
            mixLayers(&p.off, sim.rpm, (1 - load) * 0.85, outL, outR, N)
        }

        // 감속 팝
        if sim.over && sim.rpm > p.spec.red * 0.35 && !p.pops.isEmpty
            && rnd() < dt * 2 * p.popRate * popsAmt {
            let idx = min(Int(rnd() * Double(p.pops.count)), p.pops.count - 1)
            play(p.pops[idx], gain: 0.5 + 0.5 * rnd(), rate: 0.9 + 0.25 * rnd())
        }

        // 단발 사운드
        for k in 0..<voices.count where voices[k].active {
            guard let vL = voices[k].L, let vR = voices[k].R else { voices[k].active = false; continue }
            var pos = voices[k].pos
            let len = voices[k].len
            let gain = voices[k].gain
            let rate = voices[k].rate * srRatio
            var n = 0
            while n < N && pos < Double(len - 1) {
                let i0 = Int(pos)
                let f = pos - Double(i0)
                outL[n] += Float((Double(vL[i0]) + (Double(vL[i0 + 1]) - Double(vL[i0])) * f) * gain)
                outR[n] += Float((Double(vR[i0]) + (Double(vR[i0 + 1]) - Double(vR[i0])) * f) * gain)
                pos += rate
                n += 1
            }
            voices[k].pos = pos
            if pos >= Double(len - 1) { voices[k].active = false }
        }

        // 볼륨 (웹앱과 같은 위치: 톤/저음 뒤, 리미터 앞)
        let vol = Float(volume * 1.2)
        for n in 0..<N { outL[n] *= vol }
        if outR != outL {
            for n in 0..<N { outR[n] *= vol }
        }

        uiRpm = sim.rpm
        uiGear = sim.gear
        uiSpeed = sim.v
        uiThr = sim.thr
        uiOver = sim.over
    }
}
