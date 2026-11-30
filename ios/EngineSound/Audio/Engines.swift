//  Engines.swift
//  엔진 18종 제원 (web/src/synth.js 의 ENGINES 와 동일한 값).
//  브랜드·모델명은 쓰지 않는다.

import Foundation

/// 실린더 하나: 점화 각도(0~720), 배기 뱅크, 추가 지연(ms), 세기
struct Cyl {
    let angle: Double
    let bank: Int
    let delay: Double
    let gain: Double
    init(_ angle: Double, _ bank: Int, _ delay: Double, _ gain: Double) {
        self.angle = angle; self.bank = bank; self.delay = delay; self.gain = gain
    }
}

struct EngineSpec: Identifiable {
    let id: String
    let name: String
    let cat: String
    let desc: String
    let cyl: [Cyl]
    /// 뱅크별 배기관 공명 주파수(Hz)
    let res: [Double]
    /// 뱅크별 추가 지연(ms)
    let bankDelay: [Double]?
    /// 머플러 감쇠 성향 (클수록 둔탁)
    let tau: Double
    let red: Double
    let idle: Double
    /// 가속 시 / 감속 시 머플러 컷오프
    let mon: Double
    let moff: Double
    let turbo: Double
    let supercharger: Double
    let bov: Double
    let clatter: Double
    let jitter: Double?
    let popsAmt: Double?
    let gears: [Double]
    let fd: Double

    init(id: String, name: String, cat: String, desc: String, cyl: [Cyl], res: [Double],
         bankDelay: [Double]? = nil, tau: Double, red: Double, idle: Double,
         mon: Double, moff: Double, turbo: Double = 0, supercharger: Double = 0,
         bov: Double = 0, clatter: Double = 0, jitter: Double? = nil,
         popsAmt: Double? = nil, gears: [Double], fd: Double) {
        self.id = id; self.name = name; self.cat = cat; self.desc = desc
        self.cyl = cyl; self.res = res; self.bankDelay = bankDelay
        self.tau = tau; self.red = red; self.idle = idle; self.mon = mon; self.moff = moff
        self.turbo = turbo; self.supercharger = supercharger; self.bov = bov
        self.clatter = clatter; self.jitter = jitter; self.popsAmt = popsAmt
        self.gears = gears; self.fd = fd
    }
}

// MARK: - 실린더 배열 도움 함수

/// 등간격 점화. alt=true 면 좌우 뱅크 교대.
private func even(_ count: Int, _ alt: Bool = false) -> [Cyl] {
    (0..<count).map { i in Cyl(Double(i) * 720 / Double(count), alt ? i % 2 : 0, 0, 1) }
}

private func withGains(_ cyl: [Cyl], _ gains: [Double]) -> [Cyl] {
    cyl.enumerated().map { i, c in Cyl(c.angle, c.bank, c.delay, gains[i]) }
}

/// 크로스플레인 V8 점화 순서
private let xpOrder = [1, 8, 4, 3, 6, 5, 7, 2]
private func XP(_ gains: [Double]) -> [Cyl] {
    xpOrder.enumerated().map { i, c in Cyl(Double(i) * 90, c % 2 != 0 ? 0 : 1, 0, gains[i]) }
}

private let STD: [Double] = [3.5, 2.2, 1.6, 1.25, 1.0, 0.83]
private let SPORT: [Double] = [3.13, 2.59, 1.88, 1.48, 1.18, 0.98, 0.84]
private let AUTO8: [Double] = [4.71, 3.14, 2.11, 1.67, 1.29, 1.0, 0.84, 0.67]

// MARK: - 엔진 목록

let ENGINES: [EngineSpec] = [
    EngineSpec(id: "i3_turbo", name: "직렬 3기통 터보", cat: "직렬 엔진", desc: "소형 터보 · 경쾌한 그르렁",
               cyl: withGains(even(3), [1, 0.9, 1.08]), res: [175], tau: 6.5, red: 6500, idle: 900,
               mon: 3200, moff: 1300, turbo: 0.9, bov: 1, gears: STD, fd: 4.0),

    EngineSpec(id: "i4_na", name: "직렬 4기통 자연흡기", cat: "직렬 엔진", desc: "고회전 NA · 맑은 고음",
               cyl: withGains(even(4), [1, 0.96, 1.03, 0.98]), res: [230], tau: 5, red: 8000, idle: 850,
               mon: 4200, moff: 1500, gears: Array(SPORT.prefix(6)), fd: 4.3),

    EngineSpec(id: "i4_turbo", name: "직렬 4기통 터보 (핫해치)", cat: "직렬 엔진", desc: "팝·크래클 + 블로오프",
               cyl: withGains(even(4), [1, 0.94, 1.05, 0.97]), res: [190], tau: 6, red: 6800, idle: 800,
               mon: 3400, moff: 1300, turbo: 1, bov: 1, popsAmt: 1.5, gears: SPORT, fd: 3.6),

    EngineSpec(id: "i5_turbo", name: "직렬 5기통 터보 (랠리)", cat: "직렬 엔진", desc: "5기통 특유의 워블",
               cyl: withGains(even(5), [1, 0.9, 1.1, 0.95, 1.05]), res: [215], tau: 6, red: 7000, idle: 850,
               mon: 3800, moff: 1400, turbo: 1, bov: 1, popsAmt: 1.2, gears: SPORT, fd: 3.5),

    EngineSpec(id: "i6_na", name: "직렬 6기통 자연흡기", cat: "직렬 엔진", desc: "실키 식스 · 부드러운 고회전",
               cyl: even(6), res: [300], tau: 4.2, red: 8000, idle: 800,
               mon: 5000, moff: 1700, gears: SPORT, fd: 3.6),

    EngineSpec(id: "i6_tt", name: "직렬 6기통 트윈터보", cat: "직렬 엔진", desc: "두터운 중저음 + 터보 휘슬",
               cyl: even(6).enumerated().map { i, c in Cyl(c.angle, i < 3 ? 0 : 1, 0, 1) },
               res: [260, 275], tau: 5, red: 7200, idle: 750,
               mon: 3800, moff: 1400, turbo: 1, bov: 1, popsAmt: 1, gears: AUTO8, fd: 3.15),

    EngineSpec(id: "i4_diesel", name: "직렬 4기통 디젤", cat: "직렬 엔진", desc: "디젤 노킹 · 저회전 토크",
               cyl: withGains(even(4), [1, 0.95, 1.04, 0.98]), res: [200], tau: 5, red: 4600, idle: 750,
               mon: 2400, moff: 1100, turbo: 0.6, clatter: 1, gears: AUTO8, fd: 2.8),

    EngineSpec(id: "v8_cross", name: "V8 크로스플레인 (머슬카)", cat: "V8", desc: "묵직한 두두둥 버블",
               cyl: XP([1, 0.95, 1.05, 0.97, 1.02, 0.96, 1.04, 0.99]), res: [135, 150],
               bankDelay: [0, 0.9], tau: 8.5, red: 6800, idle: 700,
               mon: 2600, moff: 1000, jitter: 0.12, popsAmt: 1, gears: STD, fd: 3.4),

    EngineSpec(id: "v8_sc", name: "V8 슈퍼차저", cat: "V8", desc: "머슬 버블 + 슈퍼차저 와인",
               cyl: XP([1, 0.95, 1.05, 0.97, 1.02, 0.96, 1.04, 0.99]), res: [140, 155],
               bankDelay: [0, 0.9], tau: 8, red: 6500, idle: 750,
               mon: 2800, moff: 1050, supercharger: 1, jitter: 0.1, popsAmt: 1.2, gears: AUTO8, fd: 3.2),

    EngineSpec(id: "v8_flat", name: "V8 플랫플레인 (슈퍼카)", cat: "V8", desc: "날카롭고 높은 레이싱 사운드",
               cyl: even(8, true), res: [265, 280], bankDelay: [0, 0.3], tau: 4.5, red: 8800, idle: 1000,
               mon: 5200, moff: 1900, popsAmt: 1.3, gears: SPORT, fd: 3.7),

    EngineSpec(id: "v8_tt", name: "V8 트윈터보 (GT)", cat: "V8", desc: "두꺼운 저음 + 터보",
               cyl: XP([1, 0.97, 1.03, 0.98, 1.01, 0.97, 1.03, 0.99]), res: [150, 165],
               bankDelay: [0, 0.8], tau: 7.5, red: 7200, idle: 750,
               mon: 3000, moff: 1150, turbo: 1, bov: 1, popsAmt: 1.5, gears: AUTO8, fd: 2.9),

    EngineSpec(id: "v6_na", name: "V6 자연흡기 (스포츠)", cat: "V6·V10·V12·박서", desc: "경쾌한 중고음 · 선형적인 고회전",
               cyl: even(6, true), res: [250, 265], bankDelay: [0, 0.35], tau: 4.8, red: 7600, idle: 800,
               mon: 4400, moff: 1600, popsAmt: 0.8, gears: Array(SPORT.prefix(6)), fd: 3.7),

    EngineSpec(id: "v6_tt", name: "V6 트윈터보", cat: "V6·V10·V12·박서", desc: "단단한 중음 + 터보",
               cyl: even(6, true), res: [240, 255], bankDelay: [0, 0.4], tau: 5.5, red: 7000, idle: 800,
               mon: 3600, moff: 1400, turbo: 1, bov: 1, popsAmt: 1, gears: SPORT, fd: 3.4),

    EngineSpec(id: "v10_na", name: "V10 자연흡기 (슈퍼카)", cat: "V6·V10·V12·박서", desc: "9천rpm 가까이 치솟는 비명",
               cyl: even(10, true), res: [330, 350], bankDelay: [0, 0.25], tau: 3.6, red: 8700, idle: 1000,
               mon: 6000, moff: 2100, popsAmt: 1.6, gears: SPORT, fd: 3.4),

    EngineSpec(id: "v12_na", name: "V12 자연흡기 (GT)", cat: "V6·V10·V12·박서", desc: "가장 매끄럽고 웅장한 고음",
               cyl: even(12, true), res: [385, 400], bankDelay: [0, 0.2], tau: 3.0, red: 9000, idle: 950,
               mon: 6800, moff: 2300, popsAmt: 1, gears: SPORT, fd: 3.2),

    EngineSpec(id: "v12_tt", name: "V12 트윈터보 (하이퍼카)", cat: "V6·V10·V12·박서", desc: "깊고 두터운 저음 + 터보",
               cyl: even(12, true), res: [330, 345], bankDelay: [0, 0.25], tau: 4.2, red: 7500, idle: 800,
               mon: 4200, moff: 1500, turbo: 1, bov: 1, popsAmt: 1.2, gears: AUTO8, fd: 3.0),

    EngineSpec(id: "h4_turbo", name: "수평대향 4기통 터보 (랠리)", cat: "V6·V10·V12·박서", desc: "부등장 헤더의 럼블",
               cyl: [Cyl(0, 0, 0, 1), Cyl(180, 1, 1.9, 0.92), Cyl(360, 0, 0.5, 1.06), Cyl(540, 1, 2.7, 0.95)],
               res: [160, 175], tau: 7, red: 7000, idle: 850,
               mon: 3000, moff: 1200, turbo: 1, bov: 1, jitter: 0.1, popsAmt: 1, gears: STD, fd: 3.9),

    EngineSpec(id: "h6_na", name: "수평대향 6기통 (스포츠카)", cat: "V6·V10·V12·박서", desc: "금속성 고회전 사운드",
               cyl: even(6, true), res: [290, 305], bankDelay: [0, 0.3], tau: 4.2, red: 9000, idle: 900,
               mon: 5600, moff: 2000, popsAmt: 1, gears: SPORT, fd: 3.9),

    EngineSpec(id: "rotary", name: "2로터 로터리", cat: "특수", desc: "브랩브랩 · 초고회전",
               cyl: [Cyl(0, 0, 0, 1), Cyl(360, 0, 0, 1), Cyl(180, 1, 0, 0.95), Cyl(540, 1, 0, 0.95)],
               res: [420, 440], tau: 2.6, red: 9000, idle: 950,
               mon: 6000, moff: 2000, jitter: 0.18, popsAmt: 2, gears: Array(SPORT.prefix(5)), fd: 4.1),

    EngineSpec(id: "vtwin", name: "V트윈 45° (크루저 바이크)", cat: "특수", desc: "포테이토-포테이토 공회전",
               cyl: [Cyl(0, 0, 0, 1), Cyl(405, 0, 0, 0.9)], res: [105], tau: 11, red: 5800, idle: 900,
               mon: 2000, moff: 900, jitter: 0.15, popsAmt: 1.2,
               gears: [3.0, 2.0, 1.5, 1.2, 1.0, 0.85], fd: 3.0),
]

let engineCategories: [String] = {
    var seen: [String] = []
    for e in ENGINES where !seen.contains(e.cat) { seen.append(e.cat) }
    return seen
}()

func engineSpec(id: String) -> EngineSpec? { ENGINES.first { $0.id == id } }
