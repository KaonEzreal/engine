//  Settings.swift
//  설정은 UserDefaults 에 저장 (웹앱의 localStorage 와 같은 항목).

import Foundation
import Combine

final class Settings: ObservableObject {

    private let d = UserDefaults.standard

    @Published var engine: String { didSet { d.set(engine, forKey: "engine") } }
    @Published var volume: Double { didSet { d.set(volume, forKey: "volume") } }
    @Published var tone: Double { didSet { d.set(tone, forKey: "tone") } }
    @Published var bass: Double { didSet { d.set(bass, forKey: "bass") } }
    @Published var pops: Double { didSet { d.set(pops, forKey: "pops") } }
    /// 0=컴포트, 1=노멀, 2=스포츠
    @Published var shift: Int { didSet { d.set(shift, forKey: "shift") } }
    /// 배기음 외 소음(흡기 로어·숨소리·기계음)의 양. 0 = 깔끔한 배기음만.
    @Published var noise: Double { didSet { d.set(noise, forKey: "noise") } }
    /// 공간감(리버브) 양 0~1
    @Published var reverb: Double { didSet { d.set(reverb, forKey: "reverb") } }
    /// 가상 변속기(업/다운시프트) 사용. 끄면 rpm 이 가속·감속에 직접 따라간다.
    @Published var useTransmission: Bool { didSet { d.set(useTransmission, forKey: "useTransmission") } }
    /// 가상 페달 모드 (주차 테스트용)
    @Published var virtualPedal: Bool { didSet { d.set(virtualPedal, forKey: "virtualPedal") } }
    /// 저지연(작은 버퍼) / 안정(큰 버퍼). 기본은 안정 — CarPlay 끊김을 막는 쪽.
    @Published var lowLatency: Bool { didSet { d.set(lowLatency, forKey: "lowLatency") } }
    /// 0 = 자동, 44100, 48000
    @Published var rate: Double { didSet { d.set(rate, forKey: "rate") } }
    /// 다른 앱 소리와 함께 재생 (음악 위에 엔진음)
    @Published var mixWithOthers: Bool { didSet { d.set(mixWithOthers, forKey: "mixWithOthers") } }

    init() {
        d.register(defaults: [
            "engine": "v8_cross",
            "volume": 0.85,
            "tone": 0.6,
            "bass": 0.62,
            "pops": 1.0,
            "shift": 1,
            "noise": 0.0,
            "reverb": 0.35,
            "useTransmission": false,
            "virtualPedal": false,
            "lowLatency": false,
            "rate": 0.0,
            "mixWithOthers": true,
        ])
        engine = d.string(forKey: "engine") ?? "v8_cross"
        volume = d.double(forKey: "volume")
        tone = d.double(forKey: "tone")
        bass = d.double(forKey: "bass")
        pops = d.double(forKey: "pops")
        shift = d.integer(forKey: "shift")
        noise = d.double(forKey: "noise")
        reverb = d.double(forKey: "reverb")
        useTransmission = d.bool(forKey: "useTransmission")
        virtualPedal = d.bool(forKey: "virtualPedal")
        lowLatency = d.bool(forKey: "lowLatency")
        rate = d.double(forKey: "rate")
        mixWithOthers = d.bool(forKey: "mixWithOthers")
    }
}
