//  SynthRender.swift
//  web/src/synth.js 의 renderEngine / makeLoop / makeUpshift / makeBlip / makePop / buildPack 이식.

import Foundation

/// 엔진 한 구간을 합성한다. 반환은 [L, R].
/// circular=true: 루프용. 끝과 처음이 이어지도록 원형으로 처리.
/// noise: 배기음 외 부가 소음(흡기 로어·숨소리·기계음)의 양. 0 이면 깔끔한 배기음만 남는다.
func renderEngine(_ E: EngineSpec, _ rpm: RpmSource, _ n: Int, _ load: Bool,
                  _ R: Rng, _ circular: Bool, _ noise: Double) -> [[Float]] {
    var phase = [Double](repeating: 0, count: n)
    if circular {
        let cyc = Double(n) * (rpm.at(0) / 120) / Synth.SR
        for i in 0..<n { phase[i] = Double(i + 1) * cyc / Double(n) }
    } else {
        var acc = 0.0
        for i in 0..<n { acc += rpm.at(i) / 120 / Synth.SR; phase[i] = acc }
    }

    let nb = E.res.count
    let jitter = (E.jitter ?? 0.06) * (load ? 1 : 2.2)
    let ampL = load ? 1.0 : 0.5
    let bdel = E.bankDelay ?? [Double](repeating: 0, count: nb)
    let ncyl = E.cyl.count
    // 연소 시점의 미세한 흔들림(샘플). 금속적인 '기계음' 느낌을 없애 준다.
    let timeJit = 0.00035 * Synth.SR * (load ? 1 : 1.4)
    var banks = [[Float]](repeating: [Float](repeating: 0, count: n), count: nb)
    var gate = [Float](repeating: 0, count: n)

    for c in E.cyl {
        let b = c.bank % nb
        let d = Int(((c.delay + bdel[b]) / 1000 * Synth.SR).rounded())
        for i in firings(phase, c.angle / 720) {
            var p = i + d + Int((timeJit * R.n()).rounded())
            if p >= n || p < 0 {
                if !circular { continue }
                p = ((p % n) + n) % n
            }
            let interval = 120 / max(rpm.at(i), 300) / Double(ncyl)
            // 펄스가 좁으면 고음이 강해진다 → 넓고 부드럽게 (저음 위주)
            let width = min(interval * 0.38, 0.0060) * (load ? 0.85 : 1.15)
            let a = c.gain * ampL * (1 + jitter * R.n())
            addPulse(&banks[b], p, width, a, circular)
            addPulse(&gate, p, width * 2, 1, circular)
        }
    }

    var meanRpm = 0.0
    for i in stride(from: 0, to: n, by: 64) { meanRpm += rpm.at(i) }
    meanRpm /= (Double(n) / 64).rounded(.up)
    let rel = min(meanRpm / E.red, 1.1)
    let tauG = min(0.5 + E.tau * 0.025, 0.78)

    // 배기관 + 차체 공명
    var shaped = [[Float]]()
    shaped.reserveCapacity(nb)
    for b in 0..<nb {
        let g = load ? tauG : tauG + 0.06
        // 배기관 두 개(길이 다름)가 콜렉터에서 합쳐지는 구조.
        // 단일 빗살 공명만 쓰면 '관을 때리는' 금속성 소리가 된다.
        var y = pipe(banks[b], E.res[b] * 0.55, g, 0.28, circular)
        let y2 = pipe(banks[b], E.res[b] * 0.55 * 1.13, g * 0.8, 0.34, circular)
        for i in 0..<n { y[i] = Float(0.74 * Double(y[i]) + 0.40 * Double(y2[i])) }
        let body = filt(y, biquad(.bp, E.res[b], 1.4), circular)
        // 2차 공명(고음 쪽)은 소량만 — 많으면 날카로워진다
        let body2 = filt(y, biquad(.bp, E.res[b] * 2.1, 1.1), circular)
        for i in 0..<n { y[i] = y[i] + 0.95 * body[i] + 0.12 * body2[i] }
        shaped.append(y)
    }

    let sig = rmsOf(shaped[0])
    let zero = [Float](repeating: 0, count: n)

    // 배기음 외 소음들. noise = 0 이면 전부 생략한다.
    var breath = zero
    var breathAmt = 0.0
    var induction = zero
    var mech = zero
    if noise > 0.001 {
        // 흡기·배기 숨소리
        breath = filt(filt(noiseBuf(n, R), biquad(.lp, load ? 2200 : 1200), circular),
                      biquad(.hp, 150), circular)
        breathAmt = (load ? 0.22 : 0.1) * noise * sig / rmsOf(breath)

        // 흡기 로어: 광대역 '우우웅'. rpm 이 오를수록 밝아진다.
        let indRaw = noiseBuf(n, R)
        let ind1 = filt(indRaw, biquad(.bp, 180 + rel * 700, 0.8), circular)
        let ind2 = filt(indRaw, biquad(.bp, 900 + rel * 600, 0.7), circular)
        var ind = [Float](repeating: 0, count: n)
        let indAmt = (load ? 0.22 : 0.06) * noise * sig / rmsOf(ind1)
        for i in 0..<n {
            ind[i] = Float((Double(ind1[i]) + 0.6 * Double(ind2[i])) * indAmt
                           * (0.75 + 0.25 * Double(gate[i])))
        }
        induction = ind

        // 밸브트레인 등 기계 소음 (저회전에서 더 또렷)
        var m = filt(filt(noiseBuf(n, R), biquad(.hp, 3200), circular), biquad(.lp, 7000), circular)
        let mechAmt = 0.06 * noise * (1 - 0.5 * rel) * sig / rmsOf(m)
        for i in 0..<n { m[i] = Float(Double(m[i]) * mechAmt) }
        mech = m
    }

    // 터보/슈퍼차저 와인
    var whine = [Float](repeating: 0, count: n)
    for (key, ratio, base) in [("turbo", 0.42, 0.02), ("supercharger", 0.33, 0.045)] {
        let amount = key == "turbo" ? E.turbo : E.supercharger
        if amount == 0 { continue }
        let amt = base * amount * pow(rel, 1.5)
            * (load ? 1 : (key == "turbo" ? 0.15 : 0.6)) * sig * 4
        var ph = 0.0
        for i in 0..<n {
            var f = rpm.at(i) * ratio
            if circular { f = (f * Double(n) / Synth.SR).rounded() * Synth.SR / Double(n) }
            ph += 2 * Double.pi * f / Synth.SR
            whine[i] += Float(amt * sin(ph))
        }
    }

    // 디젤 노킹
    var clat: [Float]? = nil
    if E.clatter != 0 {
        var c = filt(filt(noiseBuf(n, R), biquad(.hp, 2000), circular), biquad(.lp, 5000), circular)
        let cr = rmsOf(c)
        for i in 0..<n { c[i] = Float(Double(c[i]) * 0.5 * sig / cr * E.clatter) }
        clat = c
    }

    // 스테레오로 펼치기
    var L = [Float](repeating: 0, count: n)
    var Rr = [Float](repeating: 0, count: n)
    let sd = Int((0.00045 * Synth.SR).rounded())
    for i in 0..<n {
        let a = Double(shaped[0][i])
        let b = nb > 1 ? Double(shaped[1][i]) : Double(shaped[0][((i - sd) % n + n) % n])
        let common = Double(breath[i]) * breathAmt * Double(gate[i]) * 0.8
            + Double(breath[(i + 97) % n]) * breathAmt * 0.2
            + Double(whine[i]) + (clat != nil ? Double(clat![i]) * Double(gate[i]) : 0)
            + Double(induction[i]) + Double(mech[i]) * (0.4 + 0.6 * Double(gate[i]))
        L[i] = Float(a * 0.8 + b * 0.35 + common)
        Rr[i] = Float(b * 0.8 + a * 0.35 + common)
    }

    // 머플러: 웹앱의 1.6배는 너무 밝았다 → 1.15배로 낮춰 둔탁하게.
    // 터보차저는 터빈이 고차 배기 성분을 흡수하므로 더 둔탁해진다(실제 특성).
    let turboDamp = 1 - 0.22 * min(E.turbo, 1)
    let cutoff = (load ? E.mon : E.moff) * (0.85 + 0.5 * rel) * 1.15 * turboDamp
    // 중고역 포화(rasp)는 배기 성격이지만 과하면 톱질 소리가 된다 → noise 와 함께 줄인다
    let raspAmt = (load ? 0.55 : 0.18) * (0.6 + 0.6 * rel) * (0.4 + 0.6 * noise)
        * (1 - 0.3 * min(E.turbo, 1))
    var out = [L, Rr].map { x -> [Float] in
        // 배기 '거친 맛'(rasp): 중고역을 살짝 포화시켜 다시 섞음
        let hp = filt(filt(x, biquad(.hp, 900), circular), biquad(.lp, 4500), circular)
        let hr = rmsOf(hp), xr = rmsOf(x)
        var y0 = [Float](repeating: 0, count: n)
        for i in 0..<n {
            y0[i] = Float(Double(x[i]) + raspAmt * xr * tanh(2.2 * Double(hp[i]) / hr) * 0.5)
        }
        var y = filt(y0, biquad(.lp, cutoff), circular)

        // ── 배기 음색(voicing) ──
        // 실제 배기 스펙트럼의 형태: 저역 강세 + 콜렉터/머플러 공명(그로울) + 흡음 딥
        let low = filt(y, biquad(.lp, 120, 0.9), circular)          // 저역 셸프용
        let growl = filt(y, biquad(.bp, E.res[0] * 1.35, 1.1), circular)
        let honk = filt(y, biquad(.bp, min(E.res[0] * 5.5, 1400), 1.4), circular)
        let lowBoost = 0.9 + 0.3 * min(E.turbo, 1)                  // 터보는 더 깊게
        for i in 0..<n {
            y[i] = Float(Double(y[i]) + lowBoost * Double(low[i])
                         + 0.5 * Double(growl[i]) - 0.35 * Double(honk[i]))
        }
        y = filt(y, biquad(.hp, 28), circular)
        return y
    }

    var peak = 1e-9
    for y in out {
        var m = 0.0
        for v in y { m = max(m, abs(Double(v))) }
        peak = max(peak, m * 0.8)
    }
    let k = tanh(1.1)
    for c in 0..<out.count {
        for i in 0..<n { out[c][i] = Float(tanh(1.1 * Double(out[c][i]) / peak) / k) }
    }
    return out
}

/// 크로스페이드용 rpm 지점들 (1.45배씩)
func rpmPoints(_ idle: Double, _ red: Double) -> [Double] {
    let top = red * 1.06
    let count = max(5, Int((log(top / idle) / log(1.32)).rounded(.up)) + 1)
    let r = pow(top / idle, 1 / Double(count - 1))
    return (0..<count).map { k in (idle * pow(r, Double(k)) / 10).rounded() * 10 }
}

/// rpm 고정 루프 (정수 사이클이 되도록 길이를 맞춰 이음매 제거)
func makeLoop(_ E: EngineSpec, _ rpm: Double, _ load: Bool, _ R: Rng, _ noise: Double) -> [[Float]] {
    let fc = rpm / 120
    let cycles = max(1, Int((fc * Synth.loopSec).rounded()))
    let n = Int((Double(cycles) / fc * Synth.SR).rounded())
    let rpmEff = Double(cycles) / Double(n) * Synth.SR * 120
    var st = renderEngine(E, RpmSource(rpmEff), n, load, R, true, noise)
    let level = (0.32 + 0.68 * min(rpm / E.red, 1)) * (load ? 1 : 0.55)
    for c in 0..<st.count {
        for i in 0..<n { st[c][i] = Float(Double(st[c][i]) * level) }
    }
    return st
}

/// 업시프트: rpm 이 뚝 떨어지며 '컷' + 블로오프 히스
func makeUpshift(_ E: EngineSpec, _ R: Rng, _ noise: Double) -> [[Float]] {
    let n = Int(0.55 * Synth.SR)
    let red = E.red
    var rpm = [Float](repeating: 0, count: n)
    for i in 0..<n {
        rpm[i] = Float(red * 0.82 - red * 0.25 * min(Double(i) / Synth.SR / 0.11, 1))
    }
    var st = renderEngine(E, RpmSource(rpm), n, true, R, false, noise)
    var hiss: [Float]? = nil
    if E.bov != 0 {
        var h = filt(filt(noiseBuf(n, R), biquad(.hp, 1500), false), biquad(.lp, 6000), false)
        peakNorm(&h, 1)
        hiss = h
    }
    for c in 0..<st.count {
        for i in 0..<n {
            let t = Double(i) / Synth.SR
            let env = min(t / 0.004, 1)
                * (t < 0.015 ? 1 : 0.3 + 0.7 * exp(-(t - 0.015) / 0.06))
                * exp(-t / 0.22)
            var v = Double(st[c][i]) * env
                + 0.3 * sin(2 * Double.pi * 48 * t) * exp(-t / 0.05) * min(t / 0.003, 1)
            if let h = hiss {
                let be = min(max((t - 0.03) / 0.02, 0), 1) * exp(-max(t - 0.05, 0) / 0.18)
                v += 0.45 * Double(h[i]) * be
            }
            st[c][i] = Float(v)
        }
    }
    let p = stereoPeak(st)
    for c in 0..<st.count {
        for i in 0..<n { st[c][i] = Float(Double(st[c][i]) * 0.85 / p) }
    }
    return st
}

/// 다운시프트 블립: rpm 을 한 번 올렸다 내림
func makeBlip(_ E: EngineSpec, _ R: Rng, _ noise: Double) -> [[Float]] {
    let n = Int(0.65 * Synth.SR)
    let red = E.red, lo = red * 0.35, hi = red * 0.7
    var rpm = [Float](repeating: 0, count: n)
    for i in 0..<n {
        let t = Double(i) / Synth.SR
        rpm[i] = Float(t < 0.14
            ? lo + (hi - lo) * pow(t / 0.14, 0.6)
            : hi - (hi - lo) * 0.55 * min((t - 0.14) / 0.5, 1))
    }
    var st = renderEngine(E, RpmSource(rpm), n, true, R, false, noise)
    for c in 0..<st.count {
        for i in 0..<n {
            let t = Double(i) / Synth.SR
            st[c][i] = Float(Double(st[c][i]) * min(t / 0.02, 1) * exp(-max(t - 0.15, 0) / 0.18))
        }
    }
    let p = stereoPeak(st)
    for c in 0..<st.count {
        for i in 0..<n { st[c][i] = Float(Double(st[c][i]) * 0.8 / p) }
    }
    return st
}

/// 감속 팝: 둔탁한 '퍽' (저역 위주)
func makePop(res0: Double, _ R: Rng, _ dur: Double) -> [[Float]] {
    let n = Int(dur * Synth.SR)
    let f0 = res0 * (0.35 + 0.25 * R.u())
    var nz = filt(filt(noiseBuf(n, R), biquad(.lp, 1400), false), biquad(.lp, 1800), false)
    peakNorm(&nz, 1)
    var x = [Float](repeating: 0, count: n)
    for i in 0..<n {
        let t = Double(i) / Synth.SR
        x[i] = Float((0.7 * Double(nz[i]) * exp(-t / (dur / 6))
            + sin(2 * Double.pi * f0 * t) * exp(-t / (dur / 4)))
            * min(t / 0.0015, 1))
    }
    peakNorm(&x, 0.9)
    var r = [Float](repeating: 0, count: n)
    let d = Int((0.0004 * Synth.SR).rounded())
    if d < n {
        for i in d..<n { r[i] = x[i - d] }
    }
    return [x, r]
}

/// 엔진 하나의 전체 사운드 묶음 생성 (무거움 → 백그라운드에서 호출)
///
/// 레이어마다 난수를 따로 주기 때문에 코어를 나눠 동시에 만들 수 있다.
/// (순차로 만들면 시동 버튼을 누른 뒤 몇 초를 기다려야 한다)
func buildPack(_ E: EngineSpec, noise: Double) -> EnginePack {
    var seed: Int32 = 0
    for ch in E.id.unicodeScalars { seed = seed &* 31 &+ Int32(bitPattern: ch.value) }

    let points = rpmPoints(E.idle, E.red)
    let count = points.count
    var onData = [[[Float]]](repeating: [], count: count)
    var offData = [[[Float]]](repeating: [], count: count)

    onData.withUnsafeMutableBufferPointer { onBuf in
        offData.withUnsafeMutableBufferPointer { offBuf in
            DispatchQueue.concurrentPerform(iterations: count * 2) { k in
                let i = k / 2
                let load = (k % 2 == 0)
                let r = Rng(seed: seed &+ Int32(truncatingIfNeeded: k &* 7919))
                let st = makeLoop(E, points[i], load, r, noise)
                if load { onBuf[i] = st } else { offBuf[i] = st }
            }
        }
    }

    var owned: [UnsafeMutablePointer<Float>] = []
    var on: [Layer] = []
    var off: [Layer] = []
    for i in 0..<count {
        on.append(makeLayer(rpm: points[i], onData[i], owned: &owned))
        off.append(makeLayer(rpm: points[i], offData[i], owned: &owned))
    }

    let shiftRng = Rng(seed: seed &+ 104_729)
    let up = makeShot(makeUpshift(E, shiftRng, noise), owned: &owned)
    let down = makeShot(makeBlip(E, shiftRng, noise), owned: &owned)
    let popRng = Rng(seed: seed &+ 15_485_863)
    let pops = [0.06, 0.09, 0.075, 0.12].map { d in
        makeShot(makePop(res0: E.res[0], popRng, d), owned: &owned)
    }
    return EnginePack(
        on: on, off: off, up: up, down: down, pops: pops,
        popRate: E.popsAmt ?? 0.6, custom: false,
        spec: SimSpec(gears: E.gears, fd: E.fd, tire: 2.0, idle: E.idle, red: E.red),
        owned: owned)
}
