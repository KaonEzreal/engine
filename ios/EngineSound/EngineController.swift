//  EngineController.swift
//  앱 전체 조율: 오디오 · GPS · 가속도센서 · 설정 · UI 상태.

import Foundation
import AVFoundation
import Combine
import UIKit

/// 목록에 보이는 항목 (내장 엔진 또는 내 사운드)
enum SoundItem {
    case engine(EngineSpec)
    case custom(CustomSoundItem)

    var id: String {
        switch self {
        case .engine(let e): return e.id
        case .custom(let c): return c.id
        }
    }
    var name: String {
        switch self {
        case .engine(let e): return e.name
        case .custom(let c): return c.name
        }
    }
    var subtitle: String {
        switch self {
        case .engine(let e):
            return "\(e.desc) · 레드존 \(Int(e.red))rpm · \(e.gears.count)단"
        case .custom(let c):
            return "업로드한 녹음 · 기준 \(Int(c.baseRpm))rpm · 레드존 \(Int(c.redline))rpm"
        }
    }
    var redline: Double {
        switch self {
        case .engine(let e): return e.red
        case .custom(let c): return c.redline
        }
    }
}

final class EngineController: ObservableObject {

    let settings = Settings()
    let sounds = CustomSoundStore()
    let audio = AudioOutput()

    private let loc = LocationSpeed()
    private let imu = MotionIMU()
    private let nowPlaying = NowPlayingCenter()

    @Published var running = false
    @Published var busy = false
    @Published var busyMessage = ""
    @Published var alertMessage: String?

    // 게이지 표시값
    @Published var rpm: Double = 0
    @Published var gear: Int = 1
    @Published var speed: Double = 0
    @Published var throttle: Double = 0

    @Published var statusText = "대기"
    @Published var diagText = ""

    private var timer: Timer?
    private var bag = Set<AnyCancellable>()
    private var pedal: Double = 0

    init() {
        // 설정 변경 → 즉시 반영
        settings.$volume.dropFirst().sink { [weak self] _ in self?.applyChain() }.store(in: &bag)
        settings.$tone.dropFirst().sink { [weak self] _ in self?.applyChain() }.store(in: &bag)
        settings.$bass.dropFirst().sink { [weak self] _ in self?.applyChain() }.store(in: &bag)
        settings.$pops.dropFirst().sink { [weak self] v in self?.audio.proc.popsAmt = v }.store(in: &bag)
        settings.$shift.dropFirst().sink { [weak self] v in self?.audio.proc.shiftMode = v }.store(in: &bag)
        settings.$virtualPedal.dropFirst().sink { [weak self] v in
            guard let self = self else { return }
            self.audio.proc.virtualMode = v
            self.pedal = 0
            self.audio.proc.pedal = 0
            if v { self.loc.stop() } else if self.running { self.loc.start() }
        }.store(in: &bag)

        loc.onSpeed = { [weak self] v, iv in
            guard let self = self else { return }
            self.audio.proc.pushGps(v: v, interval: iv)
            self.imu.onGps(v: v, t: CACurrentMediaTimeShim())
        }

        nowPlaying.onPlay = { [weak self] in self?.start() }
        nowPlaying.onPause = { [weak self] in self?.stop() }
        nowPlaying.onNext = { [weak self] in self?.step(1) }
        nowPlaying.onPrev = { [weak self] in self?.step(-1) }
        nowPlaying.wire()

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(routeChanged(_:)),
                       name: AVAudioSession.routeChangeNotification, object: nil)
        nc.addObserver(self, selector: #selector(interrupted(_:)),
                       name: AVAudioSession.interruptionNotification, object: nil)
        nc.addObserver(self, selector: #selector(becameActive),
                       name: UIApplication.didBecomeActiveNotification, object: nil)

        startUITimer()
    }

    // MARK: - 목록

    var allItems: [SoundItem] {
        ENGINES.map { SoundItem.engine($0) } + sounds.items.map { SoundItem.custom($0) }
    }

    var currentItem: SoundItem {
        if let e = engineSpec(id: settings.engine) { return .engine(e) }
        if let c = sounds.item(id: settings.engine) { return .custom(c) }
        return .engine(ENGINES[0])
    }

    /// 리모트 명령(이전/다음 트랙)으로 엔진 바꾸기
    private func step(_ dir: Int) {
        let list = allItems
        guard !list.isEmpty else { return }
        let i = list.firstIndex { $0.id == settings.engine } ?? 0
        let j = (i + dir + list.count) % list.count
        select(list[j].id)
    }

    func select(_ id: String) {
        guard settings.engine != id else { return }
        settings.engine = id
        updateNowPlaying()
        if running { reloadPack() }
    }

    // MARK: - 시동 / 정지

    func toggle() {
        if running { stop() } else { start() }
    }

    func start() {
        guard !busy else { return }
        audio.configureSession(mixWithOthers: settings.mixWithOthers,
                               preferredRate: settings.rate,
                               lowLatency: settings.lowLatency)
        audio.invalidatePacksIfRateChanged()
        audio.rebuildGraph()
        applyChain()
        applyControls()
        audio.proc.reset()
        imu.reset()
        loadPack { [weak self] ok in
            guard let self = self else { return }
            guard ok else { return }
            self.audio.proc.active = true
            self.running = true
            UIApplication.shared.isIdleTimerDisabled = true
            if !self.settings.virtualPedal { self.loc.start() }
            self.imu.start { [weak self] a, ok in
                guard let self = self else { return }
                if self.running && !self.settings.virtualPedal {
                    self.audio.proc.pushImu(a: a, ok: ok)
                }
            }
            self.updateNowPlaying()
        }
    }

    func stop() {
        running = false
        audio.proc.active = false
        audio.proc.reset()
        audio.teardownGraph()
        loc.stop()
        imu.stop()
        UIApplication.shared.isIdleTimerDisabled = false
        rpm = 0; gear = 1; speed = 0; throttle = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        updateNowPlaying()
    }

    /// 엔진·설정이 바뀌어 사운드를 다시 만들어야 할 때
    func reloadPack() {
        guard running else { return }
        audio.proc.active = false
        loadPack { [weak self] ok in
            guard let self = self, ok else { return }
            self.audio.proc.active = true
        }
    }

    private func loadPack(_ done: @escaping (Bool) -> Void) {
        busy = true
        busyMessage = "사운드 준비 중…"
        let finish: (EnginePack?, String?) -> Void = { [weak self] pack, err in
            guard let self = self else { return }
            self.busy = false
            if let pack = pack {
                self.audio.proc.setPack(pack)
                done(true)
            } else {
                self.alertMessage = err ?? "사운드를 만들 수 없어요."
                done(false)
            }
        }
        switch currentItem {
        case .engine(let spec):
            audio.loadEnginePack(spec, done: finish)
        case .custom(let item):
            let url = sounds.fileURL(item)
            guard FileManager.default.fileExists(atPath: url.path) else {
                busy = false
                alertMessage = CustomSoundError.missingFile.localizedDescription
                done(false)
                return
            }
            audio.loadCustomPack(item, fileURL: url, done: finish)
        }
    }

    // MARK: - 설정 적용

    func applyChain() {
        audio.applyChain(tone: settings.tone, bass: settings.bass, volume: settings.volume)
    }

    func applyControls() {
        let p = audio.proc
        p.virtualMode = settings.virtualPedal
        p.pedal = pedal
        p.shiftMode = settings.shift
        p.popsAmt = settings.pops
    }

    /// 출력 방식·샘플레이트가 바뀌면 오디오를 새로 만든다
    func restartAudioIfRunning() {
        guard running else { return }
        stop()
        start()
    }

    func setPedal(_ v: Double) {
        pedal = v
        audio.proc.pedal = v
    }

    // MARK: - 알림

    @objc private func routeChanged(_ note: Notification) {
        guard running else { return }
        // 차량 연결(CarPlay 등) 후 출력 장치가 바뀌면 오디오를 새로 만들어야 끊김이 없음
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.running else { return }
            let before = self.audio.sampleRate
            self.audio.configureSession(mixWithOthers: self.settings.mixWithOthers,
                                        preferredRate: self.settings.rate,
                                        lowLatency: self.settings.lowLatency)
            self.audio.proc.active = false
            self.audio.rebuildGraph()
            self.applyChain()
            if self.audio.sampleRate != before {
                self.audio.invalidatePacksIfRateChanged()
                self.loadPack { ok in if ok { self.audio.proc.active = true } }
            } else {
                self.audio.proc.active = true
            }
        }
    }

    @objc private func interrupted(_ note: Notification) {
        guard let info = note.userInfo,
              let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        if type == .ended && running {
            try? AVAudioSession.sharedInstance().setActive(true)
            audio.restartGraphIfNeeded()
        }
    }

    @objc private func becameActive() {
        if running { audio.restartGraphIfNeeded() }
    }

    // MARK: - UI 갱신

    private func startUITimer() {
        let t = Timer(timeInterval: 1.0 / 20, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        let p = audio.proc
        if running {
            rpm = p.uiRpm
            gear = p.uiGear
            speed = p.uiSpeed
            throttle = p.uiThr
        }
        // 상태 / 진단
        if !running {
            statusText = "대기"
        } else if settings.virtualPedal {
            statusText = "가상 페달"
        } else if !loc.errorText.isEmpty {
            statusText = loc.errorText
        } else if CACurrentMediaTimeShim() - loc.lastUpdate < 3 {
            statusText = "GPS 수신 중"
        } else {
            statusText = "GPS 찾는 중…"
        }

        var s = String(format: "%.1fkHz · 출력지연 %dms · %@",
                       audio.sampleRate / 1000, audio.outputLatencyMs, audio.routeName)
        if running && !settings.virtualPedal {
            let src = loc.source.isEmpty ? "GPS" : loc.source
            let iv = loc.interval > 0 ? String(format: "%.1f초", loc.interval) : "-"
            let sensor = !imu.enabled ? "꺼짐" : (imu.ok ? "사용 중" : "학습 \(min(imu.nExc, 4))/4")
            s += String(format: " · %@ %@ ±%dm · 센서 %@", src, iv, Int(loc.accuracy), sensor)
        }
        diagText = s
    }

    private func updateNowPlaying() {
        let item = currentItem
        nowPlaying.update(title: item.name,
                          subtitle: running ? "재생 중" : "정지",
                          playing: running)
    }
}
