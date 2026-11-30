// ===== 가속도센서 + GPS 융합 (지연 최소화) =====
// 폰이 거치대에서 어느 방향으로 꽂혀 있든, GPS로 잰 가속도와 비교해 '앞뒤 방향'을 자동 학습(RLS)
const imu = {
  enabled: false, ok: false, f: [0, 0, 0], sum: [0, 0, 0], n: 0,
  w: [0, 0, 0], P: [[10, 0, 0], [0, 10, 0], [0, 0, 10]],
  nExc: 0, bad: 0, e2: 1, vy: 1, lastSend: 0, lastEvt: 0, prevV: null, prevT: 0,
  est() { return this.w[0] * this.f[0] + this.w[1] * this.f[1] + this.w[2] * this.f[2]; },
  onMotion(a, dtSec) {
    if (!a || a.x === null || a.x === undefined) return;
    const k = 1 - Math.exp(-dtSec / 0.12);            // 진동 제거 (약 1.3Hz 저역)
    this.f[0] += (a.x - this.f[0]) * k; this.f[1] += (a.y - this.f[1]) * k; this.f[2] += (a.z - this.f[2]) * k;
    this.sum[0] += this.f[0]; this.sum[1] += this.f[1]; this.sum[2] += this.f[2]; this.n++;
    this.lastEvt = performance.now();
  },
  // GPS 측정이 들어올 때마다 호출: 이번 구간 평균 센서값 ↔ GPS 가속도로 학습
  onGps(v, tSec) {
    if (this.prevV !== null && this.n > 5) {
      const dt = tSec - this.prevT;
      if (dt > 0.4 && dt < 3) {
        const y = (v - this.prevV) / dt;
        const x = this.sum.map((s) => s / this.n);
        const lam = 0.985, P = this.P;
        const Px = [0, 1, 2].map((i) => P[i][0] * x[0] + P[i][1] * x[1] + P[i][2] * x[2]);
        const den = lam + x[0] * Px[0] + x[1] * Px[1] + x[2] * Px[2];
        const kk = Px.map((p) => p / den);
        const err = y - (this.w[0] * x[0] + this.w[1] * x[1] + this.w[2] * x[2]);
        for (let i = 0; i < 3; i++) this.w[i] += kk[i] * err;
        for (let i = 0; i < 3; i++) for (let j = 0; j < 3; j++) P[i][j] = (P[i][j] - kk[i] * Px[j]) / lam;
        this.e2 = this.e2 * 0.85 + err * err * 0.15;
        this.vy = this.vy * 0.95 + y * y * 0.05;
        if (Math.abs(y) > 0.4) this.nExc++;
        // 한 번 학습되면 유지, 연속으로 크게 틀릴 때만 재학습 (폰을 옮긴 경우)
        if (!this.ok) { if (this.nExc >= 4 && this.e2 < 0.5 * Math.max(this.vy, 0.2)) { this.ok = true; this.bad = 0; } }
        else if (err * err > 4 * Math.max(this.vy, 0.5)) { if (++this.bad >= 4) { this.ok = false; this.nExc = 0; } }
        else this.bad = 0;
      }
    }
    this.prevV = v; this.prevT = tSec;
    this.sum = [0, 0, 0]; this.n = 0;
  },
};
if (typeof module !== 'undefined') module.exports = { imu };
