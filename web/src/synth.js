// ===== 엔진 사운드 합성기 v2 (브라우저에서 직접 생성, 외부 음원 없음) =====
// 점화 펄스(부드러운 압력파) → 뱅크별 배기관 공명(빗살 필터) → 차체 공명 → 머플러(4차 저역) → 부드러운 포화
let SR = 44100;
const LOOP_SEC = 1.3;
function setSampleRate(sr) { SR = Math.min(Math.max(sr, 32000), 48000); }

function makeRng(seed) {
  let a = seed >>> 0, spare = null;
  const u = () => {
    a = (a + 0x6D2B79F5) | 0;
    let t = Math.imul(a ^ (a >>> 15), 1 | a);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
  const n = () => {
    if (spare !== null) { const s = spare; spare = null; return s; }
    let x, y, r;
    do { x = u() * 2 - 1; y = u() * 2 - 1; r = x * x + y * y; } while (r >= 1 || r === 0);
    const m = Math.sqrt(-2 * Math.log(r) / r);
    spare = y * m; return x * m;
  };
  return { u, n };
}

function biquad(type, f, q = Math.SQRT1_2) {
  f = Math.min(f, SR * 0.45);
  const w = 2 * Math.PI * f / SR, c = Math.cos(w), s = Math.sin(w), al = s / (2 * q);
  let b0, b1, b2;
  if (type === 'lp') { b0 = (1 - c) / 2; b1 = 1 - c; b2 = (1 - c) / 2; }
  else if (type === 'hp') { b0 = (1 + c) / 2; b1 = -(1 + c); b2 = (1 + c) / 2; }
  else { b0 = al; b1 = 0; b2 = -al; } // bp (0dB 피크)
  const a0 = 1 + al;
  return [b0 / a0, b1 / a0, b2 / a0, (-2 * c) / a0, (1 - al) / a0];
}

// circular=true 이면 3바퀴 돌려 정상상태를 취함 → 루프 이음매 없음
function filt(x, co, circular) {
  const n = x.length, reps = circular ? 3 : 1, y = new Float32Array(n);
  const [b0, b1, b2, a1, a2] = co;
  let x1 = 0, x2 = 0, y1 = 0, y2 = 0;
  for (let r = 0; r < reps; r++) {
    for (let i = 0; i < n; i++) {
      const xi = x[i];
      const yi = b0 * xi + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2;
      x2 = x1; x1 = xi; y2 = y1; y1 = yi;
      if (r === reps - 1) y[i] = yi;
    }
  }
  return y;
}

// 배기관 공명: 감쇠 저역필터가 들어간 피드백 빗살필터 (관 길이 = 지연)
function pipe(x, freq, g, damp, circular) {
  const n = x.length, D = Math.max(2, Math.round(SR / freq)), reps = circular ? 3 : 1;
  const y = new Float32Array(n), buf = new Float32Array(D);
  let w = 0, z = 0;
  for (let r = 0; r < reps; r++) {
    for (let i = 0; i < n; i++) {
      const old = buf[w];
      z = (1 - damp) * old + damp * z;
      const v = x[i] + g * z;
      buf[w] = v; w = (w + 1) % D;
      if (r === reps - 1) y[i] = v;
    }
  }
  return y;
}

const noise = (n, R) => { const a = new Float32Array(n); for (let i = 0; i < n; i++) a[i] = R.n(); return a; };
const rms = (x) => { let s = 0; for (const v of x) s += v * v; return Math.sqrt(s / x.length) + 1e-9; };
const peakNorm = (x, k = 0.9) => { let m = 1e-9; for (const v of x) m = Math.max(m, Math.abs(v)); for (let i = 0; i < x.length; i++) x[i] *= k / m; return x; };
const stPeak = (st) => Math.max(...st.map((y) => y.reduce((m, v) => Math.max(m, Math.abs(v)), 1e-9)));

function firings(phase, off) {
  const idx = [];
  let prev = Math.floor(phase[0] - off);
  for (let i = 1; i < phase.length; i++) {
    const f = Math.floor(phase[i] - off);
    if (f > prev) idx.push(i);
    prev = f;
  }
  return idx;
}

// 부드러운 배기 압력 펄스 (양압 + 약한 부압 꼬리)
function addPulse(out, pos, width, amp, circular) {
  const n = out.length, W = Math.max(3, Math.round(width * SR));
  for (let j = 0; j < W * 3; j++) {
    let v;
    if (j < W) { const s = Math.sin(Math.PI * j / W); v = s * s; }
    else { const s = Math.sin(Math.PI * (j - W) / (2 * W)); v = -0.35 * s * s; }
    let p = pos + j;
    if (p >= n) { if (!circular) break; p %= n; }
    out[p] += v * amp;
  }
}

/** 반환: [L, R] */
function renderEngine(E, rpm, n, load, R, circular) {
  const phase = new Float64Array(n);
  const rpmAt = (i) => (typeof rpm === 'number' ? rpm : rpm[i]);
  if (circular) {
    const cyc = n * (rpm / 120) / SR;
    for (let i = 0; i < n; i++) phase[i] = (i + 1) * cyc / n;
  } else {
    let acc = 0;
    for (let i = 0; i < n; i++) { acc += rpm[i] / 120 / SR; phase[i] = acc; }
  }
  const nb = E.res.length;
  const jitter = (E.jitter ?? 0.06) * (load ? 1 : 2.2);
  const ampL = load ? 1 : 0.5;
  const bdel = E.bankDelay || new Array(nb).fill(0);
  const ncyl = E.cyl.length;
  const banks = [];
  for (let b = 0; b < nb; b++) banks.push(new Float32Array(n));
  const gate = new Float32Array(n);

  for (const [angle, bank, delay, gain] of E.cyl) {
    const b = bank % nb, d = Math.round((delay + bdel[b]) / 1000 * SR);
    for (const i of firings(phase, angle / 720)) {
      let p = i + d;
      if (p >= n) { if (!circular) continue; p %= n; }
      const interval = 120 / Math.max(rpmAt(i), 300) / ncyl;
      const width = Math.min(interval * 0.32, 0.0042) * (load ? 0.85 : 1.15);
      const a = gain * ampL * (1 + jitter * R.n());
      addPulse(banks[b], p, width, a, circular);
      addPulse(gate, p, width * 2, 1, circular);
    }
  }

  let meanRpm = 0;
  for (let i = 0; i < n; i += 64) meanRpm += rpmAt(i);
  meanRpm /= Math.ceil(n / 64);
  const rel = Math.min(meanRpm / E.red, 1.1);
  const tauG = Math.min(0.5 + E.tau * 0.025, 0.78);

  const shaped = banks.map((x, b) => {
    let y = pipe(x, E.res[b] * 0.55, load ? tauG : tauG + 0.06, 0.28, circular);
    const body = filt(y, biquad('bp', E.res[b], 1.4), circular);
    for (let i = 0; i < n; i++) y[i] = y[i] + 0.8 * body[i];
    return y;
  });

  const breath = filt(filt(noise(n, R), biquad('lp', load ? 2200 : 1200), circular), biquad('hp', 150), circular);
  const sig = rms(shaped[0]);
  const breathAmt = (load ? 0.22 : 0.1) * sig / rms(breath);

  const whine = new Float32Array(n);
  for (const [key, ratio, base] of [['turbo', 0.42, 0.02], ['supercharger', 0.33, 0.045]]) {
    if (!E[key]) continue;
    const amt = base * E[key] * Math.pow(rel, 1.5) * (load ? 1 : (key === 'turbo' ? 0.15 : 0.6)) * sig * 4;
    let ph = 0;
    for (let i = 0; i < n; i++) {
      let f = rpmAt(i) * ratio;
      if (circular) f = Math.round(f * n / SR) * SR / n;
      ph += 2 * Math.PI * f / SR;
      whine[i] += amt * Math.sin(ph);
    }
  }

  let clat = null;
  if (E.clatter) {
    clat = filt(filt(noise(n, R), biquad('hp', 2000), circular), biquad('lp', 5000), circular);
    const cr = rms(clat);
    for (let i = 0; i < n; i++) clat[i] *= 0.5 * sig / cr * E.clatter;
  }

  const L = new Float32Array(n), Rr = new Float32Array(n);
  const sd = Math.round(0.00045 * SR);
  for (let i = 0; i < n; i++) {
    const a = shaped[0][i];
    const b = nb > 1 ? shaped[1][i] : shaped[0][(i - sd + n) % n];
    const common = breath[i] * breathAmt * gate[i] * 0.8 + breath[(i + 97) % n] * breathAmt * 0.2
      + whine[i] + (clat ? clat[i] * gate[i] : 0);
    L[i] = a * 0.8 + b * 0.35 + common;
    Rr[i] = b * 0.8 + a * 0.35 + common;
  }

  const cutoff = (load ? E.mon : E.moff) * (0.85 + 0.5 * rel) * 1.6;
  const raspAmt = (load ? 0.55 : 0.18) * (0.6 + 0.6 * rel);
  const out = [L, Rr].map((x) => {
    // 배기 '거친 맛'(rasp): 중고역을 살짝 포화시켜 다시 섞음
    const hp = filt(filt(x, biquad('hp', 900), circular), biquad('lp', 4500), circular);
    const hr = rms(hp), xr = rms(x);
    const y0 = new Float32Array(n);
    for (let i = 0; i < n; i++) y0[i] = x[i] + raspAmt * xr * Math.tanh(2.2 * hp[i] / hr) * 0.5;
    let y = filt(y0, biquad('lp', cutoff), circular);
    y = filt(y, biquad('hp', 30), circular);
    return y;
  });
  let peak = 1e-9;
  for (const y of out) { let m = 0; for (const v of y) m = Math.max(m, Math.abs(v)); peak = Math.max(peak, m * 0.8); }
  const k = Math.tanh(1.1);
  for (const y of out) for (let i = 0; i < n; i++) y[i] = Math.tanh(1.1 * y[i] / peak) / k;
  return out;
}

function rpmPoints(idle, red) {
  const top = red * 1.06;
  const count = Math.max(5, Math.ceil(Math.log(top / idle) / Math.log(1.45)) + 1);
  const r = Math.pow(top / idle, 1 / (count - 1));
  return Array.from({ length: count }, (_, k) => Math.round(idle * Math.pow(r, k) / 10) * 10);
}

function makeLoop(E, rpm, load, R) {
  const fc = rpm / 120;
  const cycles = Math.max(1, Math.round(fc * LOOP_SEC));
  const n = Math.round(cycles / fc * SR);
  const rpmEff = cycles / n * SR * 120;
  const st = renderEngine(E, rpmEff, n, load, R, true);
  const level = (0.32 + 0.68 * Math.min(rpm / E.red, 1)) * (load ? 1 : 0.55);
  for (const y of st) for (let i = 0; i < n; i++) y[i] *= level;
  return st;
}

function makeUpshift(E, R) {
  const n = Math.floor(0.55 * SR), red = E.red, rpm = new Float32Array(n);
  for (let i = 0; i < n; i++) rpm[i] = red * 0.82 - red * 0.25 * Math.min(i / SR / 0.11, 1);
  const st = renderEngine(E, rpm, n, true, R, false);
  let hiss = null;
  if (E.bov) hiss = peakNorm(filt(filt(noise(n, R), biquad('hp', 1500), false), biquad('lp', 6000), false), 1);
  for (const y of st) {
    for (let i = 0; i < n; i++) {
      const t = i / SR;
      const env = Math.min(t / 0.004, 1) * (t < 0.015 ? 1 : 0.3 + 0.7 * Math.exp(-(t - 0.015) / 0.06)) * Math.exp(-t / 0.22);
      y[i] = y[i] * env + 0.3 * Math.sin(2 * Math.PI * 48 * t) * Math.exp(-t / 0.05) * Math.min(t / 0.003, 1);
      if (hiss) {
        const be = Math.min(Math.max((t - 0.03) / 0.02, 0), 1) * Math.exp(-Math.max(t - 0.05, 0) / 0.18);
        y[i] += 0.45 * hiss[i] * be;
      }
    }
  }
  const p = stPeak(st);
  for (const y of st) for (let i = 0; i < n; i++) y[i] *= 0.85 / p;
  return st;
}

function makeBlip(E, R) {
  const n = Math.floor(0.65 * SR), red = E.red, lo = red * 0.35, hi = red * 0.7, rpm = new Float32Array(n);
  for (let i = 0; i < n; i++) {
    const t = i / SR;
    rpm[i] = t < 0.14 ? lo + (hi - lo) * Math.pow(t / 0.14, 0.6) : hi - (hi - lo) * 0.55 * Math.min((t - 0.14) / 0.5, 1);
  }
  const st = renderEngine(E, rpm, n, true, R, false);
  for (const y of st) for (let i = 0; i < n; i++) {
    const t = i / SR;
    y[i] *= Math.min(t / 0.02, 1) * Math.exp(-Math.max(t - 0.15, 0) / 0.18);
  }
  const p = stPeak(st);
  for (const y of st) for (let i = 0; i < n; i++) y[i] *= 0.8 / p;
  return st;
}

// 팝: 둔탁한 '퍽' (저역 위주)
function makePop(E, R, dur) {
  const n = Math.floor(dur * SR);
  const f0 = E.res[0] * (0.35 + 0.25 * R.u());
  const nz = peakNorm(filt(filt(noise(n, R), biquad('lp', 1400), false), biquad('lp', 1800), false), 1);
  const x = new Float32Array(n);
  for (let i = 0; i < n; i++) {
    const t = i / SR;
    x[i] = (0.7 * nz[i] * Math.exp(-t / (dur / 6)) + Math.sin(2 * Math.PI * f0 * t) * Math.exp(-t / (dur / 4)))
      * Math.min(t / 0.0015, 1);
  }
  peakNorm(x, 0.9);
  const r = new Float32Array(n), d = Math.round(0.0004 * SR);
  for (let i = d; i < n; i++) r[i] = x[i - d];
  return [x, r];
}

function buildPack(E) {
  let seed = 0;
  for (const ch of E.id) seed = (seed * 31 + ch.charCodeAt(0)) | 0;
  const R = makeRng(seed);
  const on = [], off = [];
  for (const r of rpmPoints(E.idle, E.red)) {
    on.push({ rpm: r, data: makeLoop(E, r, true, R) });
    off.push({ rpm: r, data: makeLoop(E, r, false, R) });
  }
  return {
    on, off,
    up: makeUpshift(E, R),
    down: makeBlip(E, R),
    pops: [0.06, 0.09, 0.075, 0.12].map((d) => makePop(E, R, d)),
  };
}

// ===== 엔진 목록 =====
const even = (count, alt) => Array.from({ length: count }, (_, i) => [i * 720 / count, alt ? i % 2 : 0, 0, 1]);
const withGains = (cyl, gains) => cyl.map((c, i) => [c[0], c[1], c[2], gains[i]]);
const XP_ORDER = [1, 8, 4, 3, 6, 5, 7, 2];
const XP = (gains) => XP_ORDER.map((c, i) => [i * 90, c % 2 ? 0 : 1, 0, gains[i]]);
const STD = [3.5, 2.2, 1.6, 1.25, 1.0, 0.83];
const SPORT = [3.13, 2.59, 1.88, 1.48, 1.18, 0.98, 0.84];
const AUTO8 = [4.71, 3.14, 2.11, 1.67, 1.29, 1.0, 0.84, 0.67];

const ENGINES = [
  { id: 'i3_turbo', name: '직렬 3기통 터보', cat: '직렬 엔진', desc: '소형 터보 · 경쾌한 그르렁', cyl: withGains(even(3), [1, 0.9, 1.08]), res: [175], tau: 6.5, red: 6500, idle: 900, mon: 3200, moff: 1300, turbo: 0.9, bov: 1, gears: STD, fd: 4.0 },
  { id: 'i4_na', name: '직렬 4기통 자연흡기', cat: '직렬 엔진', desc: '고회전 NA · 맑은 고음', cyl: withGains(even(4), [1, 0.96, 1.03, 0.98]), res: [230], tau: 5, red: 8000, idle: 850, mon: 4200, moff: 1500, gears: SPORT.slice(0, 6), fd: 4.3 },
  { id: 'i4_turbo', name: '직렬 4기통 터보 (핫해치)', cat: '직렬 엔진', desc: '팝·크래클 + 블로오프', cyl: withGains(even(4), [1, 0.94, 1.05, 0.97]), res: [190], tau: 6, red: 6800, idle: 800, mon: 3400, moff: 1300, turbo: 1, bov: 1, gears: SPORT, fd: 3.6, pops: 1.5 },
  { id: 'i5_turbo', name: '직렬 5기통 터보 (랠리)', cat: '직렬 엔진', desc: '5기통 특유의 워블', cyl: withGains(even(5), [1, 0.9, 1.1, 0.95, 1.05]), res: [215], tau: 6, red: 7000, idle: 850, mon: 3800, moff: 1400, turbo: 1, bov: 1, gears: SPORT, fd: 3.5, pops: 1.2 },
  { id: 'i6_na', name: '직렬 6기통 자연흡기', cat: '직렬 엔진', desc: '실키 식스 · 부드러운 고회전', cyl: even(6), res: [300], tau: 4.2, red: 8000, idle: 800, mon: 5000, moff: 1700, gears: SPORT, fd: 3.6 },
  { id: 'i6_tt', name: '직렬 6기통 트윈터보', cat: '직렬 엔진', desc: '두터운 중저음 + 터보 휘슬', cyl: even(6).map((c, i) => [c[0], i < 3 ? 0 : 1, 0, 1]), res: [260, 275], tau: 5, red: 7200, idle: 750, mon: 3800, moff: 1400, turbo: 1, bov: 1, gears: AUTO8, fd: 3.15, pops: 1 },
  { id: 'i4_diesel', name: '직렬 4기통 디젤', cat: '직렬 엔진', desc: '디젤 노킹 · 저회전 토크', cyl: withGains(even(4), [1, 0.95, 1.04, 0.98]), res: [200], tau: 5, red: 4600, idle: 750, mon: 2400, moff: 1100, turbo: 0.6, clatter: 1, gears: AUTO8, fd: 2.8 },
  { id: 'v8_cross', name: 'V8 크로스플레인 (머슬카)', cat: 'V8', desc: '묵직한 두두둥 버블', cyl: XP([1, 0.95, 1.05, 0.97, 1.02, 0.96, 1.04, 0.99]), res: [135, 150], bankDelay: [0, 0.9], tau: 8.5, red: 6800, idle: 700, mon: 2600, moff: 1000, gears: STD, fd: 3.4, jitter: 0.12, pops: 1 },
  { id: 'v8_sc', name: 'V8 슈퍼차저', cat: 'V8', desc: '머슬 버블 + 슈퍼차저 와인', cyl: XP([1, 0.95, 1.05, 0.97, 1.02, 0.96, 1.04, 0.99]), res: [140, 155], bankDelay: [0, 0.9], tau: 8, red: 6500, idle: 750, mon: 2800, moff: 1050, supercharger: 1, gears: AUTO8, fd: 3.2, jitter: 0.1, pops: 1.2 },
  { id: 'v8_flat', name: 'V8 플랫플레인 (슈퍼카)', cat: 'V8', desc: '날카롭고 높은 레이싱 사운드', cyl: even(8, true), res: [265, 280], bankDelay: [0, 0.3], tau: 4.5, red: 8800, idle: 1000, mon: 5200, moff: 1900, gears: SPORT, fd: 3.7, pops: 1.3 },
  { id: 'v8_tt', name: 'V8 트윈터보 (GT)', cat: 'V8', desc: '두꺼운 저음 + 터보', cyl: XP([1, 0.97, 1.03, 0.98, 1.01, 0.97, 1.03, 0.99]), res: [150, 165], bankDelay: [0, 0.8], tau: 7.5, red: 7200, idle: 750, mon: 3000, moff: 1150, turbo: 1, bov: 1, gears: AUTO8, fd: 2.9, pops: 1.5 },
  { id: 'v6_tt', name: 'V6 트윈터보', cat: 'V6·V10·V12·박서', desc: '단단한 중음 + 터보', cyl: even(6, true), res: [240, 255], bankDelay: [0, 0.4], tau: 5.5, red: 7000, idle: 800, mon: 3600, moff: 1400, turbo: 1, bov: 1, gears: SPORT, fd: 3.4, pops: 1 },
  { id: 'v10_na', name: 'V10 자연흡기 (슈퍼카)', cat: 'V6·V10·V12·박서', desc: '9천rpm 가까이 치솟는 비명', cyl: even(10, true), res: [330, 350], bankDelay: [0, 0.25], tau: 3.6, red: 8700, idle: 1000, mon: 6000, moff: 2100, gears: SPORT, fd: 3.4, pops: 1.6 },
  { id: 'v12_na', name: 'V12 자연흡기 (GT)', cat: 'V6·V10·V12·박서', desc: '가장 매끄럽고 웅장한 고음', cyl: even(12, true), res: [385, 400], bankDelay: [0, 0.2], tau: 3.0, red: 9000, idle: 950, mon: 6800, moff: 2300, gears: SPORT, fd: 3.2, pops: 1 },
  { id: 'h4_turbo', name: '수평대향 4기통 터보 (랠리)', cat: 'V6·V10·V12·박서', desc: '부등장 헤더의 럼블', cyl: [[0, 0, 0, 1], [180, 1, 1.9, 0.92], [360, 0, 0.5, 1.06], [540, 1, 2.7, 0.95]], res: [160, 175], tau: 7, red: 7000, idle: 850, mon: 3000, moff: 1200, turbo: 1, bov: 1, gears: STD, fd: 3.9, jitter: 0.1, pops: 1 },
  { id: 'h6_na', name: '수평대향 6기통 (스포츠카)', cat: 'V6·V10·V12·박서', desc: '금속성 고회전 사운드', cyl: even(6, true), res: [290, 305], bankDelay: [0, 0.3], tau: 4.2, red: 9000, idle: 900, mon: 5600, moff: 2000, gears: SPORT, fd: 3.9, pops: 1 },
  { id: 'rotary', name: '2로터 로터리', cat: '특수', desc: '브랩브랩 · 초고회전', cyl: [[0, 0, 0, 1], [360, 0, 0, 1], [180, 1, 0, 0.95], [540, 1, 0, 0.95]], res: [420, 440], tau: 2.6, red: 9000, idle: 950, mon: 6000, moff: 2000, gears: SPORT.slice(0, 5), fd: 4.1, jitter: 0.18, pops: 2 },
  { id: 'vtwin', name: 'V트윈 45° (크루저 바이크)', cat: '특수', desc: '포테이토-포테이토 공회전', cyl: [[0, 0, 0, 1], [405, 0, 0, 0.9]], res: [105], tau: 11, red: 5800, idle: 900, mon: 2000, moff: 900, gears: [3.0, 2.0, 1.5, 1.2, 1.0, 0.85], fd: 3.0, jitter: 0.15, pops: 1.2 },
];

if (typeof module !== 'undefined') module.exports = { buildPack, ENGINES, rpmPoints, setSampleRate, makePop, makeRng };
