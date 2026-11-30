// ===== 오디오 스레드에서 도는 엔진 (화면/타이머가 느려져도 소리는 매끄럽게) =====
class EngineProc extends AudioWorkletProcessor {
  constructor() {
    super();
    this.pack = null;
    this.voices = [];
    this.ctl = { virtual: false, pedal: 0, shiftMode: 1, pops: 1 };
    this.g0 = 0; this.g1 = 0; this.gt = 0; this.gint = 1; this.aEst = 0; this.lastMeas = null; this.imuA = 0; this.imuOn = false; this.imuAge = 9;
    this.uiT = 0;
    this.port.onmessage = (e) => this.msg(e.data);
  }
  msg(m) {
    if (m.type === 'pack') this.setPack(m);
    else if (m.type === 'stop') { this.pack = null; this.voices = []; }
    else if (m.type === 'gps') {
      // GPS로 측정한 가속도 (두 측정값 차이) → 지수평균 + 데드존: 정속 주행 중 GPS 잡음에 흔들리지 않게
      if (this.lastMeas !== null) {
        const a = (m.v - this.lastMeas) / Math.max(m.interval, 0.3);
        this.aEst = this.aEst * 0.55 + a * 0.45;
      }
      this.lastMeas = m.v;
      this.g0 = this.gpsAt(); this.g1 = m.v; this.gt = 0; this.gint = m.interval;
    }
    else if (m.type === 'ctl') Object.assign(this.ctl, m.ctl);
    else if (m.type === 'imu') { this.imuA = m.a; this.imuOn = m.ok; this.imuAge = 0; }
  }
  gpsAt() { return this.g0 + (this.g1 - this.g0) * Math.min(this.gt / this.gint, 1); }
  setPack(m) {
    const mk = (l) => ({ rpm: l.rpm, L: l.ch[0], R: l.ch[1] || l.ch[0], len: l.ch[0].length, pos: 0, gain: 0, rate: 1 });
    this.pack = {
      on: m.on.map(mk), off: m.off.map(mk), up: m.up, down: m.down, pops: m.pops,
      popRate: m.popRate, custom: m.custom,
    };
    this.spec = m.spec;
    const keepV = this.sim ? this.sim.v : 0;
    this.sim = { gear: 1, rpm: m.spec.idle, thr: 0, over: false, v: keepV, accel: 0, time: 0, lastShift: -10 };
    this.vv = keepV;
    this.load = 0; this.cut = 0; this.lpL = 0; this.lpR = 0;
    this.voices = [];
  }
  play(ch, gain = 1, rate = 1) {
    if (!ch) return;
    this.voices.push({ L: ch[0], R: ch[1] || ch[0], len: ch[0].length, pos: 0, rate, gain });
  }
  raw(g) { const s = this.spec; return this.sim.v / s.tire * 60 * s.gears[g - 1] * s.fd; }
  step(dt) {
    const s = this.spec, m = this.sim, c = this.ctl;
    const lp = (tau) => 1 - Math.exp(-dt / tau);
    let target, tau, thrTau;
    if (c.virtual) {
      const p = c.pedal;
      const a = p > 0 ? 5 * p - 0.2 : p < 0 ? -7 : -1.3 - this.vv * this.vv * 0.0004;
      const vmax = s.red / 60 / (s.gears[s.gears.length - 1] * s.fd) * s.tire * 0.98;
      this.vv = Math.min(Math.max(this.vv + a * dt, 0), vmax);
      target = this.vv; tau = 0.05; thrTau = 0.15;
    } else {
      this.gt += dt; this.imuAge += dt;
      // 마지막 GPS값 + 추정 가속도 × 경과시간 → GPS 지연을 앞당겨 보정
      target = Math.max(0, this.g1 + this.aEst * Math.min(this.gt, 1.5));
      tau = 0.25; thrTau = 0.6;
      this.vv = m.v;
    }
    const useImu = !c.virtual && this.imuOn && this.imuAge < 0.5;
    m.time += dt;
    const prev = m.v;
    if (useImu) {
      // 가속도센서로 즉시 반응 + GPS로 천천히 보정
      m.v = Math.max(0, m.v + this.imuA * dt);
      m.v += (target - m.v) * lp(1.2);
    } else m.v += (target - m.v) * lp(tau);
    m.accel += ((m.v - prev) / dt - m.accel) * lp(0.3);
    if (useImu) {
      const a = Math.abs(this.imuA) < 0.15 ? 0 : this.imuA;
      m.thr += (Math.min(Math.max(a / 2.5, 0), 1) - m.thr) * lp(0.12);
      if (a < -0.6) m.over = true; else if (a > -0.2) m.over = false;
    } else if (c.virtual) {
      m.thr += (Math.min(Math.max(m.accel / 3, 0), 1) - m.thr) * lp(thrTau);
      m.over = m.accel < -0.4;
    } else {
      const a = Math.abs(this.aEst) < 0.25 ? 0 : this.aEst;
      m.thr += (Math.min(Math.max(a / 2.5, 0), 1) - m.thr) * lp(thrTau);
      if (a < -0.7) m.over = true; else if (a > -0.25) m.over = false;   // 히스테리시스
    }
    // 변속
    if (m.v < 1.5) m.gear = 1;
    else if (m.time - m.lastShift >= (c.virtual || useImu ? 0.5 : 1.2)) {
      const k = Math.min(Math.max(c.shiftMode, 0), 2), red = s.red;
      const upL = [0.33, 0.40, 0.55][k], upH = [0.72, 0.92, 0.97][k], dn = [0.20, 0.25, 0.33][k];
      const upAt = red * (upL + (upH - upL) * m.thr), r = this.raw(m.gear);
      let to = 0;
      if (r > upAt && m.gear < s.gears.length) to = m.gear + 1;
      else if (m.gear > 1 && m.thr > 0.8 && r < red * 0.5 && this.raw(m.gear - 1) < red * upH * 0.85) to = m.gear - 1;
      else if (m.gear > 1 && r < red * dn) to = m.gear - 1;
      if (to) {
        const up = to > m.gear;
        m.gear = to; m.lastShift = m.time;
        if (up) { this.cut = 0.8; this.play(this.pack.up); } else this.play(this.pack.down);
      }
    }
    let t = this.raw(m.gear);
    if (m.gear === 1 && m.v < 6) {
      const slip = s.idle + m.thr * s.red * 0.35, fade = Math.min(Math.max((6 - m.v) / 4, 0), 1);
      if (slip > t) t += (slip - t) * fade;
    }
    t = Math.min(Math.max(t, s.idle), s.red);
    m.rpm += (t - m.rpm) * lp(0.12);
  }
  mixLayers(layers, rpm, gain, outL, outR, N) {
    let lo = 0;
    for (let i = 0; i < layers.length; i++) if (layers[i].rpm <= rpm) lo = i;
    const hi = Math.min(lo + 1, layers.length - 1);
    const span = layers[hi].rpm - layers[lo].rpm;
    const x = span > 0 ? Math.min(Math.max((rpm - layers[lo].rpm) / span, 0), 1) : 0;
    for (let i = 0; i < layers.length; i++) {
      const l = layers[i];
      const w = lo === hi && i === lo ? 1 : i === lo ? Math.cos(x * Math.PI / 2) : i === hi ? Math.sin(x * Math.PI / 2) : 0;
      const g1 = w * gain, g0 = l.gain;
      const tr = Math.min(Math.max(rpm / l.rpm, 0.1), 8);
      l.rate += (tr - l.rate) * 0.25;
      const r = l.rate, len = l.len;
      if (g0 < 1e-5 && g1 < 1e-5) {
        l.pos = (l.pos + r * N) % len; l.gain = 0; continue;
      }
      const dg = (g1 - g0) / N, L = l.L, R = l.R;
      let p = l.pos;
      for (let n = 0; n < N; n++) {
        const i0 = p | 0, f = p - i0, i1 = i0 + 1 < len ? i0 + 1 : 0, g = g0 + dg * n;
        outL[n] += (L[i0] + (L[i1] - L[i0]) * f) * g;
        outR[n] += (R[i0] + (R[i1] - R[i0]) * f) * g;
        p += r;
        while (p >= len) p -= len;
      }
      l.pos = p; l.gain = g1;
    }
  }
  process(inputs, outputs) {
    const out = outputs[0], oL = out[0], oR = out[1] || out[0], N = oL.length;
    if (!this.pack) return true;
    const dt = N / sampleRate, m = this.sim, p = this.pack;
    this.blocks = (this.blocks || 0) + 1;
    this.step(dt);
    const target = m.over ? 0 : 0.3 + 0.7 * m.thr;
    this.load += (target - this.load) * (1 - Math.exp(-dt / (this.ctl.virtual || (this.imuOn && this.imuAge < 0.5) ? 0.08 : 0.35)));
    this.cut = Math.max(0, this.cut - dt / 0.15);
    this.mixLayers(p.on, m.rpm, this.load * (1 - this.cut), oL, oR, N);
    if (p.custom) {
      // 내 사운드: 감속 레이어는 저역필터로 둔하게
      const tL = new Float32Array(N), tR = new Float32Array(N);
      this.mixLayers(p.off, m.rpm, (1 - this.load) * 0.55, tL, tR, N);
      const a = 0.12;
      for (let n = 0; n < N; n++) {
        this.lpL += (tL[n] - this.lpL) * a; this.lpR += (tR[n] - this.lpR) * a;
        oL[n] += this.lpL; oR[n] += this.lpR;
      }
    } else this.mixLayers(p.off, m.rpm, (1 - this.load) * 0.85, oL, oR, N);

    if (m.over && m.rpm > this.spec.red * 0.35 && p.pops.length && Math.random() < dt * 2 * p.popRate * this.ctl.pops) {
      this.play(p.pops[(Math.random() * p.pops.length) | 0], 0.5 + 0.5 * Math.random(), 0.9 + 0.25 * Math.random());
    }
    for (let k = this.voices.length - 1; k >= 0; k--) {
      const v = this.voices[k];
      let pos = v.pos;
      for (let n = 0; n < N && pos < v.len - 1; n++) {
        const i0 = pos | 0, f = pos - i0;
        oL[n] += (v.L[i0] + (v.L[i0 + 1] - v.L[i0]) * f) * v.gain;
        oR[n] += (v.R[i0] + (v.R[i0 + 1] - v.R[i0]) * f) * v.gain;
        pos += v.rate;
      }
      v.pos = pos;
      if (pos >= v.len - 1) this.voices.splice(k, 1);
    }
    this.uiT += dt;
    if (this.uiT > 0.05) {
      this.uiT = 0;
      this.port.postMessage({ rpm: m.rpm, gear: m.gear, v: m.v, thr: m.thr, over: m.over, blocks: this.blocks });
    }
    return true;
  }
}
registerProcessor('engine-proc', EngineProc);
