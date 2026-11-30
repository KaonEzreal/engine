// ===== 저장/설정 =====
const store = {
  get(k, d) { try { const v = localStorage.getItem(k); return v ? JSON.parse(v) : d; } catch (e) { return d; } },
  set(k, v) { try { localStorage.setItem(k, JSON.stringify(v)); } catch (e) { } },
};
const S = Object.assign(
  { engine: 'v8_cross', volume: 0.85, tone: 0.6, bass: 0.5, pops: 1, shift: 1, virtual: false, outMode: 'fast', rate: 0 },
  store.get('es_settings', {})
);
const saveS = () => store.set('es_settings', S);
let customs = store.get('es_customs', []); // [{id,name,baseRpm,redline}]
const saveCustoms = () => store.set('es_customs', customs);

const idb = {
  db: null,
  async open() {
    if (this.db) return this.db;
    this.db = await new Promise((res, rej) => {
      const r = indexedDB.open('engine-sound', 1);
      r.onupgradeneeded = () => r.result.createObjectStore('sounds');
      r.onsuccess = () => res(r.result);
      r.onerror = () => rej(r.error);
    });
    return this.db;
  },
  async op(mode, fn) {
    const db = await this.open();
    return new Promise((res, rej) => {
      const tx = db.transaction('sounds', mode);
      const req = fn(tx.objectStore('sounds'));
      tx.oncomplete = () => res(req && req.result);
      tx.onerror = () => rej(tx.error);
    });
  },
  put(id, buf) { return this.op('readwrite', (s) => s.put(buf, id)); },
  get(id) { return this.op('readonly', (s) => s.get(id)); },
  del(id) { return this.op('readwrite', (s) => s.delete(id)); },
};

// ===== 오디오 =====
let ctx = null, chain = null, silentEl = null, mediaEl = null, engNode = null, audioReady = null;
const eng = { rpm: 0, gear: 1, v: 0, thr: 0 };   // 오디오 스레드가 보내 주는 상태
function ensureAudio() {
  if (!ctx) {
    try { if (navigator.audioSession) navigator.audioSession.type = 'playback'; } catch (e) { }
    const AC = window.AudioContext || window.webkitAudioContext;
    // 출력 방식: fast=최저 지연, stable=큰 버퍼, media=미디어 재생 경로(블루투스/카플레이 호환용)
    const opts = { latencyHint: S.outMode === 'stable' ? 'playback' : 'interactive' };
    if (S.rate) opts.sampleRate = S.rate;
    try { ctx = new AC(opts); } catch (e) { try { ctx = new AC({ latencyHint: opts.latencyHint }); } catch (e2) { ctx = new AC(); } }
    setSampleRate(ctx.sampleRate);
    const bus = ctx.createGain();
    const tone = ctx.createBiquadFilter(); tone.type = 'lowpass';
    const bass = ctx.createBiquadFilter(); bass.type = 'lowshelf'; bass.frequency.value = 140;
    const vol = ctx.createGain();
    const comp = ctx.createDynamicsCompressor();
    comp.threshold.value = -10; comp.ratio.value = 4;
    const verb = ctx.createConvolver();
    verb.buffer = makeRoomIR();
    const wet = ctx.createGain(); wet.gain.value = 0.18;
    bus.connect(tone).connect(bass);
    bass.connect(vol);
    bass.connect(verb).connect(wet).connect(vol);
    vol.connect(comp);
    if (S.outMode === 'media' && ctx.createMediaStreamDestination) {
      const dest = ctx.createMediaStreamDestination();
      comp.connect(dest);
      mediaEl = new Audio();
      mediaEl.setAttribute('playsinline', '');
      mediaEl.srcObject = dest.stream;
    } else comp.connect(ctx.destination);
    chain = { bus, tone, bass, vol };
    applyChain();
    if (!navigator.audioSession) {
      silentEl = new Audio(silentWavUrl());
      silentEl.loop = true;
      silentEl.setAttribute('playsinline', '');
    }
    const url = URL.createObjectURL(new Blob([document.getElementById('wk').textContent], { type: 'application/javascript' }));
    audioReady = ctx.audioWorklet.addModule(url).then(() => {
      engNode = new AudioWorkletNode(ctx, 'engine-proc', { numberOfInputs: 0, numberOfOutputs: 1, outputChannelCount: [2] });
      engNode.port.onmessage = (e) => Object.assign(eng, e.data);
      engNode.connect(chain.bus);
      sendCtl();
    });
  }
  if (ctx.state !== 'running') ctx.resume();
  if (silentEl) silentEl.play().catch(() => { });
  if (mediaEl) mediaEl.play().catch(() => { });
  return audioReady;
}
function sendCtl() { if (engNode) engNode.port.postMessage({ type: 'ctl', ctl: { virtual: S.virtual, pedal, shiftMode: S.shift, pops: S.pops } }); }
function applyChain() {
  if (!chain) return;
  chain.tone.frequency.value = 1200 * Math.pow(2, S.tone * 3.6);
  chain.bass.gain.value = (S.bass - 0.5) * 24;
  chain.vol.gain.value = S.volume * 1.2;
}
function makeRoomIR() {
  const len = Math.floor(ctx.sampleRate * 0.35), b = ctx.createBuffer(2, len, ctx.sampleRate);
  for (let c = 0; c < 2; c++) {
    const d = b.getChannelData(c);
    let lp = 0;
    for (let i = 0; i < len; i++) {
      const t = i / ctx.sampleRate;
      lp = lp * 0.7 + (Math.random() * 2 - 1) * 0.3;
      d[i] = lp * Math.exp(-t / 0.07) * (t < 0.004 ? 0 : 1);
    }
  }
  return b;
}
function silentWavUrl() {
  const n = 44100 * 2, b = new ArrayBuffer(44 + n * 2), v = new DataView(b);
  const w = (o, s) => [...s].forEach((c, i) => v.setUint8(o + i, c.charCodeAt(0)));
  w(0, 'RIFF'); v.setUint32(4, 36 + n * 2, true); w(8, 'WAVEfmt '); v.setUint32(16, 16, true);
  v.setUint16(20, 1, true); v.setUint16(22, 1, true); v.setUint32(24, 44100, true); v.setUint32(28, 88200, true);
  v.setUint16(32, 2, true); v.setUint16(34, 16, true); w(36, 'data'); v.setUint32(40, n * 2, true);
  return URL.createObjectURL(new Blob([b], { type: 'audio/wav' }));
}
const packCache = {};
function getEnginePack(E) {
  if (packCache[E.id]) return packCache[E.id];
  const p = buildPack(E);
  const pack = {
    on: p.on.map((l) => ({ rpm: l.rpm, ch: l.data })),
    off: p.off.map((l) => ({ rpm: l.rpm, ch: l.data })),
    up: p.up, down: p.down, pops: p.pops,
    popRate: E.pops ?? 0.6, custom: false,
    spec: { gears: E.gears, fd: E.fd, tire: 2.0, idle: E.idle, red: E.red },
  };
  packCache[E.id] = pack;
  return pack;
}
let genericPops = null;
// 내 사운드용 변속음: 녹음 루프를 rpm 곡선대로 재생속도를 바꿔 미리 렌더링
function sweep(data, base, dur, rpmAt, envAt) {
  const n = Math.floor(dur * SR), out = new Float32Array(n), len = data.length;
  let p = 0;
  for (let i = 0; i < n; i++) {
    const t = i / SR, i0 = p | 0, f = p - i0, i1 = (i0 + 1) % len;
    out[i] = (data[i0] + (data[i1] - data[i0]) * f) * envAt(t);
    p += rpmAt(t) / base;
    while (p >= len) p -= len;
  }
  return [out, out];
}
async function getCustomPack(c) {
  const key = c.id + ':' + c.baseRpm + ':' + c.redline;
  if (packCache[key]) return packCache[key];
  let data = packCache['buf:' + c.id];
  if (!data) {
    const raw = await idb.get(c.id);
    if (!raw) throw new Error('저장된 사운드 파일을 찾을 수 없어요');
    data = makeLoopable(await ctx.decodeAudioData(raw.slice(0)));
    packCache['buf:' + c.id] = data;
  }
  if (!genericPops) {
    const R = makeRng(1234);
    genericPops = [0.06, 0.09, 0.075].map((d) => makePop({ res: [150] }, R, d));
  }
  const red = c.redline, base = c.baseRpm;
  const up = sweep(data, base, 0.4, (t) => red * (0.85 - 0.25 * Math.min(t / 0.1, 1)),
    (t) => 0.8 * Math.exp(-t / 0.08) * Math.min(t / 0.003, 1));
  const down = sweep(data, base, 0.62, (t) => (t < 0.13 ? red * (0.35 + 0.37 * t / 0.13) : red * (0.72 - 0.22 * Math.min((t - 0.13) / 0.42, 1))),
    (t) => 0.7 * Math.min(t / 0.02, 1) * Math.exp(-Math.max(t - 0.13, 0) / 0.15));
  const pack = {
    on: [{ rpm: base, ch: [data, data] }], off: [{ rpm: base, ch: [data, data] }],
    up, down, pops: genericPops, popRate: 0.8, custom: true,
    spec: { gears: [3.13, 2.59, 1.88, 1.48, 1.18, 0.98, 0.84], fd: 3.6, tire: 2.0, idle: Math.min(800, base), red },
  };
  packCache[key] = pack;
  return pack;
}
// 업로드한 녹음을 모노로 합치고, 앞뒤 무음 제거 + 끝-처음 크로스페이드로 끊김 없는 루프로 만듦
function makeLoopable(ab) {
  const ch = ab.numberOfChannels, len = ab.length, mono = new Float32Array(len);
  for (let c = 0; c < ch; c++) { const d = ab.getChannelData(c); for (let i = 0; i < len; i++) mono[i] += d[i] / ch; }
  let peak = 1e-9; for (const v of mono) peak = Math.max(peak, Math.abs(v));
  const th = peak * 0.02;
  let s = 0, e = len - 1;
  while (s < len && Math.abs(mono[s]) < th) s++;
  while (e > s && Math.abs(mono[e]) < th) e--;
  let data = mono.slice(s, e + 1);
  const F = Math.min(Math.floor(ab.sampleRate * 0.05), Math.floor(data.length / 4));
  const n = data.length - F, out = new Float32Array(Math.max(n, 1));
  for (let i = 0; i < n; i++) out[i] = data[i];
  for (let i = 0; i < F; i++) { const a = i / F; out[i] = data[i] * a + data[n + i] * (1 - a); }
  for (let i = 0; i < out.length; i++) out[i] *= 0.9 / peak;
  return out;
}

// ===== 속도 (GPS) =====
const gps = { last: 0, prev: null, watch: null, error: '', sent: 0, iv: 0, acc: 0, src: '' };
function haversine(a, b) {
  const R = 6371000, r = Math.PI / 180;
  const dLat = (b.latitude - a.latitude) * r, dLon = (b.longitude - a.longitude) * r;
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(a.latitude * r) * Math.cos(b.latitude * r) * Math.sin(dLon / 2) ** 2;
  return 2 * R * Math.asin(Math.sqrt(h));
}
function startGPS() {
  if (gps.watch !== null || !navigator.geolocation) return;
  gps.watch = navigator.geolocation.watchPosition((p) => {
    let v = p.coords.speed;
    gps.acc = p.coords.accuracy || 0;
    gps.src = 'GPS';
    if (v === null || isNaN(v) || v < 0) {
      v = null;
      // 속도값이 없을 때만 위치 차이로 계산 (정확도 나쁜 값은 버림)
      if (gps.prev && p.coords.accuracy < 25) {
        const dt = (p.timestamp - gps.prev.timestamp) / 1000;
        if (dt > 0.5) { v = haversine(gps.prev.coords, p.coords) / dt; gps.src = '위치계산'; }
      }
    }
    gps.prev = p;
    if (v !== null && isFinite(v)) {
      const now = performance.now();
      if (v < 0.8) v = 0;                                    // 정차 중 GPS 떨림 제거
      const iv = gps.last ? Math.min(Math.max(now - gps.last, 300), 2500) : 1000;
      const maxDv = 5 * iv / 1000;                           // 비현실적인 튐 제한 (5 m/s²)
      v = Math.min(Math.max(v, gps.sent - maxDv), gps.sent + maxDv);
      gps.sent = Math.max(0, v);
      // 다음 GPS 값이 올 때까지 오디오 스레드가 직선으로 이어 줌
      if (engNode) engNode.port.postMessage({ type: 'gps', v: gps.sent, interval: iv / 1000 });
      imu.onGps(gps.sent, now / 1000);
      gps.last = now; gps.error = ''; gps.iv = iv;
    }
  }, (e) => { gps.error = e.code === 1 ? '위치 권한 거부됨' : 'GPS 오류'; },
  { enableHighAccuracy: true, maximumAge: 0, timeout: 15000 });
}
function stopGPS() { if (gps.watch !== null) { navigator.geolocation.clearWatch(gps.watch); gps.watch = null; } }

// ===== 가속도센서 =====
let motionOn = false;
function enableMotion() {
  if (motionOn) return;
  const attach = () => {
    motionOn = true;
    window.addEventListener('devicemotion', (e) => {
      let iv = e.interval || 0.016; if (iv > 1) iv /= 1000;   // iOS는 초, 일부 브라우저는 ms 단위
      imu.onMotion(e.acceleration, iv);
      const now = performance.now();
      if (engNode && running && !S.virtual && now - imu.lastSend > 33) {
        imu.lastSend = now;
        engNode.port.postMessage({ type: 'imu', a: imu.est(), ok: imu.ok });
      }
    });
  };
  const DME = window.DeviceMotionEvent;
  if (DME && typeof DME.requestPermission === 'function') {
    DME.requestPermission().then((r) => { if (r === 'granted') attach(); }).catch(() => { });
  } else if (DME) attach();
}

// ===== 실행 =====
let running = false, curPack = null, pedal = 0, wakeLock = null;
async function keepAwake() { try { if ('wakeLock' in navigator) wakeLock = await navigator.wakeLock.request('screen'); } catch (e) { } }
document.addEventListener('visibilitychange', () => {
  if (document.visibilityState === 'visible' && running) { keepAwake(); if (ctx && ctx.state !== 'running') ctx.resume(); }
});

function currentItem() {
  return ENGINES.find((e) => e.id === S.engine) || customs.find((c) => c.id === S.engine) || ENGINES[0];
}
async function loadCurrentPack() {
  const item = currentItem();
  showBusy(true, '사운드 준비 중…');
  await new Promise((r) => setTimeout(r, 30));
  try {
    return item.cyl ? getEnginePack(item) : await getCustomPack(item);
  } finally { showBusy(false); }
}
function resetAudio() {
  // 차량 연결(CarPlay 등) 후 출력 장치가 바뀌면 오디오를 새로 만들어야 끊김이 없음
  // (iOS는 터치 직후에만 오디오를 켤 수 있어서 기다리지 않고 바로 교체)
  if (ctx) { const old = ctx; old.close().catch(() => { }); }
  if (mediaEl) { mediaEl.pause(); mediaEl.srcObject = null; }
  ctx = null; chain = null; engNode = null; audioReady = null; mediaEl = null;
}
let lastRate = 0;
async function startEngine() {
  if (!running) resetAudio();
  const ready = ensureAudio();
  if (ctx.sampleRate !== lastRate) { for (const k in packCache) delete packCache[k]; genericPops = null; lastRate = ctx.sampleRate; }
  try { await ready; } catch (e) { alert('이 브라우저는 지원되지 않아요. iOS 15 이상 Safari나 최신 Chrome을 사용해 주세요.'); return; }
  try { curPack = await loadCurrentPack(); } catch (e) { alert(e.message); return; }
  engNode.port.postMessage(Object.assign({ type: 'pack' }, curPack));
  sendCtl();
  startGPS();
  keepAwake();
  running = true;
  render();
}
function stopEngine() {
  running = false;
  if (engNode) engNode.port.postMessage({ type: 'stop' });
  stopGPS();
  Object.assign(eng, { rpm: 0, gear: 1, v: 0, thr: 0 });
  if (wakeLock) { wakeLock.release().catch(() => { }); wakeLock = null; }
  render();
}

// ===== UI =====
const $ = (s) => document.querySelector(s);
const el = (tag, attrs = {}, ...kids) => {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) k.startsWith('on') ? e.addEventListener(k.slice(2), v) : e.setAttribute(k, v);
  kids.forEach((k) => e.append(k));
  return e;
};
function showBusy(on, msg) { $('#busy').style.display = on ? 'flex' : 'none'; if (msg) $('#busyMsg').textContent = msg; }

function render() {
  const item = currentItem();
  $('#engName').textContent = item.name;
  $('#engDesc').textContent = item.cyl ? item.desc : `내 사운드 · 기준 ${item.baseRpm}rpm`;
  const btn = $('#startBtn');
  btn.textContent = running ? '■  정지' : '▶  시동 걸기';
  btn.classList.toggle('on', running);
  $('#pedals').style.display = S.virtual ? 'flex' : 'none';

  const list = $('#list'); list.innerHTML = '';
  let cat = '';
  for (const e of ENGINES) {
    if (e.cat !== cat) { cat = e.cat; list.append(el('div', { class: 'cat' }, cat)); }
    list.append(row(e.id, e.name, `${e.desc} · 레드존 ${e.red.toLocaleString()}rpm · ${e.gears.length}단`));
  }
  list.append(el('div', { class: 'cat' }, '내 사운드'));
  for (const c of customs) list.append(row(c.id, c.name, `업로드한 녹음 · 기준 ${c.baseRpm}rpm · 레드존 ${c.redline}rpm`));
  list.append(el('label', { class: 'add' }, '+ 사운드 파일 추가 (녹음·MP3 등)',
    el('input', { type: 'file', accept: 'audio/*,.mp3,.m4a,.wav,.aac,.ogg', onchange: onUpload })));

  const ce = $('#customEdit'); ce.innerHTML = '';
  if (!item.cyl) {
    ce.append(
      el('div', { class: 'lbl' }, '내 사운드 설정'),
      el('input', { class: 'txt', value: item.name, onchange: (e) => { item.name = e.target.value || item.name; saveCustoms(); render(); } }),
      slider(`녹음된 rpm: ${item.baseRpm}`, 800, 7000, 100, item.baseRpm, (v) => { item.baseRpm = v; saveCustoms(); restartIfRunning(); }),
      slider(`레드존: ${item.redline}rpm`, 4000, 9500, 100, item.redline, (v) => { item.redline = v; saveCustoms(); restartIfRunning(); }),
      el('button', { class: 'del', onclick: () => deleteCustom(item) }, '이 사운드 삭제'),
    );
  }
  document.querySelectorAll('.seg button').forEach((b, i) => b.classList.toggle('sel', i === S.shift));
  $('#virtual').checked = S.virtual;
}
function row(id, name, sub) {
  return el('div', {
    class: 'row' + (id === S.engine ? ' sel' : ''),
    onclick: () => { ensureAudio(); S.engine = id; saveS(); render(); restartIfRunning(); },
  }, el('div', { class: 'nm' }, name), el('div', { class: 'sub' }, sub));
}
function slider(label, min, max, step, val, onSet) {
  const lab = el('div', { class: 'lbl' }, label);
  const inp = el('input', { type: 'range', min, max, step, value: val });
  inp.addEventListener('input', () => { lab.textContent = label.replace(/[\d,]+(?=rpm|$)/, inp.value); });
  inp.addEventListener('change', () => { onSet(Number(inp.value)); render(); });
  return el('div', {}, lab, inp);
}
function ensureAudioRestart() { if (running) { running = false; startEngine(); } }
async function restartIfRunning() { if (running) { running = false; await startEngine(); } }

async function onUpload(ev) {
  const f = ev.target.files[0];
  if (!f) return;
  ensureAudio();
  showBusy(true, '파일 불러오는 중…');
  try {
    const raw = await f.arrayBuffer();
    await ctx.decodeAudioData(raw.slice(0)); // 재생 가능한지 확인
    const c = { id: 'c_' + Date.now(), name: f.name.replace(/\.[^.]+$/, '').slice(0, 24), baseRpm: 3000, redline: 7000 };
    await idb.put(c.id, raw);
    customs.push(c); saveCustoms();
    S.engine = c.id; saveS();
  } catch (e) {
    alert('이 파일은 재생할 수 없어요. MP3·M4A·WAV 파일을 사용해 주세요.');
  }
  showBusy(false);
  render(); restartIfRunning();
}
async function deleteCustom(c) {
  if (!confirm(`'${c.name}'을(를) 삭제할까요?`)) return;
  customs = customs.filter((x) => x.id !== c.id); saveCustoms();
  try { await idb.del(c.id); } catch (e) { }
  S.engine = ENGINES[0].id; saveS();
  if (running) stopEngine();
  render();
}

// 게이지
let lastDraw = 0;
function drawGauge(ts) {
  requestAnimationFrame(drawGauge);
  if (ts - lastDraw < 33) return;
  lastDraw = ts;
  const cv = $('#gauge'), dpr = Math.min(window.devicePixelRatio || 1, 2);
  const w = cv.clientWidth, h = cv.clientHeight;
  if (cv.width !== w * dpr) { cv.width = w * dpr; cv.height = h * dpr; }
  const g = cv.getContext('2d');
  g.setTransform(dpr, 0, 0, dpr, 0, 0);
  g.clearRect(0, 0, w, h);
  const item = currentItem();
  const red = item.cyl ? item.red : item.redline;
  const rpm = running ? eng.rpm : 0;
  const s = Math.min(w, h / 0.97), stroke = s * 0.045, r = s * 0.4, cx = w / 2, cy = r + stroke * 1.5;
  const max = Math.ceil(red / 1000) * 1000 + 1000;
  const ang = (v) => (135 + 270 * Math.min(Math.max(v / max, 0), 1)) * Math.PI / 180;
  const arc = (a, b, col, cap = 'round') => { g.beginPath(); g.arc(cx, cy, r, ang(a), ang(b)); g.strokeStyle = col; g.lineWidth = stroke; g.lineCap = cap; g.stroke(); };
  arc(0, max, '#22262e');
  arc(red, max, 'rgba(255,69,58,.35)', 'butt');
  const fr = rpm / red;
  if (rpm > 0) arc(0, rpm, !running ? '#3a3f48' : fr > 0.9 ? '#ff453a' : fr > 0.7 ? '#ff9f0a' : '#30d158');
  g.font = `${s * 0.045}px -apple-system, sans-serif`; g.textAlign = 'center'; g.textBaseline = 'middle';
  for (let k = 0; k <= max; k += 1000) {
    const a = ang(k), c = Math.cos(a), sn = Math.sin(a), col = k >= red ? '#ff453a' : '#8a8f98';
    g.beginPath(); g.moveTo(cx + c * (r - stroke * 0.9), cy + sn * (r - stroke * 0.9));
    g.lineTo(cx + c * (r - stroke * 1.6), cy + sn * (r - stroke * 1.6));
    g.strokeStyle = col; g.lineWidth = s * 0.006; g.lineCap = 'butt'; g.stroke();
    g.fillStyle = col; g.fillText(String(k / 1000), cx + c * (r - stroke * 2.6), cy + sn * (r - stroke * 2.6));
  }
  const a = ang(rpm);
  g.beginPath(); g.moveTo(cx, cy); g.lineTo(cx + Math.cos(a) * (r - stroke * 0.5), cy + Math.sin(a) * (r - stroke * 0.5));
  g.strokeStyle = '#ff453a'; g.lineWidth = s * 0.012; g.lineCap = 'round'; g.stroke();
  g.beginPath(); g.arc(cx, cy, s * 0.02, 0, Math.PI * 2); g.fillStyle = '#ff453a'; g.fill();
  const kmh = running ? Math.round(eng.v * 3.6) : 0;
  g.fillStyle = '#8a8f98'; g.font = `${s * 0.04}px -apple-system, sans-serif`;
  g.fillText(`${Math.round(rpm).toLocaleString()} rpm`, cx, cy - s * 0.12);
  g.fillStyle = '#fff'; g.font = `300 ${s * 0.16}px -apple-system, sans-serif`;
  g.fillText(String(kmh), cx, cy + s * 0.15);
  g.fillStyle = '#8a8f98'; g.font = `${s * 0.04}px -apple-system, sans-serif`;
  g.fillText('km/h', cx, cy + s * 0.255);
  const gy = cy + s * 0.37;
  g.beginPath(); g.arc(cx, gy, s * 0.065, 0, Math.PI * 2); g.fillStyle = '#1c1f26'; g.fill();
  g.fillStyle = running ? '#fff' : '#5a5f68'; g.font = `700 ${s * 0.08}px -apple-system, sans-serif`;
  g.fillText(running ? String(eng.gear) : 'N', cx, gy + 1);
  const bx = cx + s * 0.12, bw = s * 0.22, bh = s * 0.012;
  g.fillStyle = '#1c1f26'; g.fillRect(bx, gy - bh / 2, bw, bh);
  g.fillStyle = '#0a84ff'; g.fillRect(bx, gy - bh / 2, bw * (running ? eng.thr : 0), bh);
  g.fillStyle = '#8a8f98'; g.font = `${s * 0.032}px -apple-system, sans-serif`;
  g.fillText('THROTTLE', bx + bw / 2, gy + s * 0.045);

  const dg = $('#diag');
  if (ctx) dg.textContent = `${(ctx.sampleRate / 1000).toFixed(1)}kHz · 출력지연 ${Math.round(((ctx.baseLatency || 0) + (ctx.outputLatency || 0)) * 1000)}ms · ${ctx.state}`
    + (running && !S.virtual ? ` · ${gps.src || 'GPS'} ${gps.iv ? (gps.iv / 1000).toFixed(1) + '초' : '-'} ±${Math.round(gps.acc)}m`
      + ` · 센서 ${!motionOn ? '꺼짐' : imu.ok ? '사용 중' : `학습 ${Math.min(imu.nExc, 4)}/4`}` : '');
  const st = $('#status');
  st.textContent = !running ? '대기' : S.virtual ? '가상 페달' : gps.error ? gps.error
    : performance.now() - gps.last < 3000 ? 'GPS 수신 중' : 'GPS 찾는 중…';
}

function bindPedal(id, val) {
  const b = $(id);
  const down = (e) => { e.preventDefault(); ensureAudio(); pedal = val; sendCtl(); b.classList.add('press'); };
  const up = () => { pedal = 0; sendCtl(); b.classList.remove('press'); };
  b.addEventListener('pointerdown', down);
  ['pointerup', 'pointercancel', 'pointerleave'].forEach((t) => b.addEventListener(t, up));
  b.addEventListener('contextmenu', (e) => e.preventDefault());
}

function init() {
  $('#startBtn').addEventListener('click', () => { if (running) stopEngine(); else { enableMotion(); startEngine(); } });
  const om = $('#outMode'); om.value = S.outMode;
  om.addEventListener('change', () => { S.outMode = om.value; saveS(); ensureAudioRestart(); });
  const rt = $('#rate'); rt.value = String(S.rate);
  rt.addEventListener('change', () => { S.rate = Number(rt.value); saveS(); ensureAudioRestart(); });
  bindPedal('#gas', 1); bindPedal('#brake', -1);
  const bindRange = (id, key, fn) => {
    const i = $(id); i.value = S[key];
    i.addEventListener('input', () => { S[key] = Number(i.value); fn && fn(); });
    i.addEventListener('change', saveS);
  };
  bindRange('#vol', 'volume', applyChain);
  bindRange('#tone', 'tone', applyChain);
  bindRange('#bass', 'bass', applyChain);
  bindRange('#pops', 'pops', sendCtl);
  document.querySelectorAll('.seg button').forEach((b, i) => b.addEventListener('click', () => { S.shift = i; saveS(); sendCtl(); render(); }));
  $('#virtual').addEventListener('change', (e) => { S.virtual = e.target.checked; saveS(); sendCtl(); render(); });
  render();
  requestAnimationFrame(drawGauge);
}
document.addEventListener('DOMContentLoaded', init);
