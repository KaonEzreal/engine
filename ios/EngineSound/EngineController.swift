//  EngineController.swift
//  앱 전체 조율: 오디오 · GPS · 가속도센서 · 설정 · UI 상태.
//
//  끊김 방지 장치
//  1) 팩 교체는 오디오 스레드가 손을 뗀 것을 확인한 뒤에만 한다 (idleAcks 확인)
//  2) 출력 장치가 바뀌면 그래프만 새로 만든다 (사운드는 44.1kHz 고정이라 재생성 없음)
//  3) 1초마다 워치독: 엔진이 멈췄거나 프레임이 안 나가면 세션·그래프를 되살린다
//  4) 인터럽션(전화 등) 종료 시 자동 복귀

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
    private let fusion = SpeedFusion()
    /// GPS·센서·융합을 한 줄로 직렬화하는 큐 (경쟁 상태 방지)
    private let speedQueue = DispatchQueue(label: "engine.speed", qos: .userInitiated)
    private var speedTimer: DispatchSourceTimer?
    private var lastPredict: Double = 0
    /// 센서 큐에서 읽는 값은 메인에서 캐시해 둔다
    private var speedScaleCached: Double = 1.0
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
    /// 오디오가 끊겨 자동 복구한 횟수 (진단 표시용)
    @Published var recoveries = 0

    private var timer: Timer?
    private var bag = Set<AnyCancellable>()
    private var pedal: Double = 0
    private var wdTicks = 0
    private var lastFrames: UInt64 = 0
    /// 통화 등 인터럽션 중에는 되살리려 하지 않는다 (복구를 방해한다)
    private var isInterrupted = false
    private var lastRecoveryAt: Double = 0
    /// 라우트가 실제로 바뀌었는지 비교용
    private var lastRouteWasBig = false
    private var lastRouteName = ""

    init() {
        // 사운드는 항상 44.1kHz 로 만든다
        Synth.setSampleRate(Synth.packRate)

        // 설정 변경 → 즉시 반영
        settings.$volume.dropFirst().sink { [weak self] _ in self?.applyChain() }.store(in: &bag)
        settings.$tone.dropFirst().sink { [weak self] _ in self?.applyChain() }.store(in: &bag)
        settings.$bass.dropFirst().sink { [weak self] _ in self?.applyChain() }.store(in: &bag)
        settings.$reverb.dropFirst().sink { [weak self] v in self?.audio.applyReverb(v) }.store(in: &bag)
        settings.$pops.dropFirst().sink { [weak self] v in self?.audio.proc.popsAmt = v }.store(in: &bag)
        settings.$shift.dropFirst().sink { [weak self] v in self?.audio.proc.shiftMode = v }.store(in: &bag)
        settings.$useTransmission.dropFirst().sink { [weak self] v in
            self?.audio.proc.useTransmission = v
        }.store(in: &bag)
        settings.$gearFeel.dropFirst().sink { [weak self] v in
            self?.audio.proc.gearFeel = v
        }.store(in: &bag)
        speedScaleCached = settings.speedScale
        settings.$speedScale.sink { [weak self] v in self?.speedScaleCached = v }.store(in: &bag)
        settings.$virtualPedal.dropFirst().sink { [weak self] v in
            guard let self = self else { return }
            self.audio.proc.virtualMode = v
            self.pedal = 0
            self.audio.proc.pedal = 0
            if v { self.loc.stop() } else if self.running { self.loc.start() }
        }.store(in: &bag)

        loc.onSpeed = { [weak self] v, sigma, age in
            guard let self = self else { return }
            self.speedQueue.async {
                self.imu.onGps(v: v, t: CACurrentMediaTimeShim())
                self.fusion.update(z: v, sigma: sigma, age: age)
                self.pushFused()
            }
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
        nc.addObserver(self, selector: #selector(engineConfigChanged(_:)),
                       name: .AVAudioEngineConfigurationChange, object: nil)
        nc.addObserver(self, selector: #selector(becameActive),
                       name: UIApplication.didBecomeActiveNotification, object: nil)
        nc.addObserver(self, selector: #selector(mediaServicesReset),
                       name: AVAudioSession.mediaServicesWereResetNotification, object: nil)

        startUITimer()
    }

    // MARK: - 목록

    var allItems: [SoundItem] {
        ENGINES.map { SoundItem.engine($0) } + sounds.items.map { SoundItem.custom($0) }
    }

    /// 현재 엔진·모드의 변속 제원 (UI 표시용)
    var simSpec: SimSpec {
        switch currentItem {
        case .engine(let e):
            return SimSpec(gears: e.gears, fd: e.fd, tire: 2.0, idle: e.idle, red: e.red)
        case .custom(let c):
            return SimSpec(gears: [3.13, 2.59, 1.88, 1.48, 1.18, 0.98, 0.84],
                           fd: 3.6, tire: 2.0, idle: min(800, c.baseRpm), red: c.redline)
        }
    }

    /// "15 · 26 · 38 … km/h" — 가벼운 가속 시 업시프트가 일어나는 속도
    var shiftSpeedText: String {
        let v = EngineProcessor.upshiftSpeeds(mode: settings.shift, spec: simSpec, throttle: 0.2)
        guard !v.isEmpty else { return "-" }
        return v.map { String(Int(($0 * 3.6).rounded())) }.joined(separator: " · ") + " km/h"
    }

    /// 게이지에 보일 기어 표시 (변속 없는 모드에서는 D)
    var gearLabel: String {
        guard running else { return "N" }
        return settings.useTransmission ? "\(gear)" : "D"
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
        configureAudio()
        audio.rebuildGraph()
        applyChain()
        applyControls()
        audio.proc.reset()
        imu.reset()
        loadPack { [weak self] ok in
            guard let self = self, ok else { return }
            self.audio.proc.active = true
            self.running = true
            self.lastFrames = 0
            UIApplication.shared.isIdleTimerDisabled = true
            if !self.settings.virtualPedal { self.loc.start() }
            self.fusion.reset()
            self.lastPredict = CACurrentMediaTimeShim()
            self.imu.start(on: self.speedQueue) { [weak self] a, _, dt in
                guard let self = self, self.running else { return }
                self.fusion.predict(accel: a, dt: dt)
                self.lastPredict = CACurrentMediaTimeShim()
            }
            self.startSpeedTimer()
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
        stopSpeedTimer()
        UIApplication.shared.isIdleTimerDisabled = false
        rpm = 0; gear = 1; speed = 0; throttle = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        updateNowPlaying()
    }

    private func configureAudio() {
        audio.configureSession(mixWithOthers: settings.mixWithOthers,
                               preferredRate: settings.rate,
                               lowLatency: settings.lowLatency)
    }

    /// 엔진·설정이 바뀌어 사운드를 다시 만들어야 할 때
    func reloadPack() {
        guard running else { return }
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
            guard let pack = pack else {
                self.busy = false
                self.alertMessage = err ?? "사운드를 만들 수 없어요."
                done(false)
                return
            }
            self.swapPack(pack) {
                self.busy = false
                done(true)
            }
        }
        switch currentItem {
        case .engine(let spec):
            audio.loadEnginePack(spec, noise: settings.noise, done: finish)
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

    /// 오디오 스레드가 팩에서 손을 뗀 것을 확인한 뒤 교체한다 (렌더 중 교체 금지)
    private func swapPack(_ pack: EnginePack, done: @escaping () -> Void) {
        let p = audio.proc
        p.active = false
        let before = p.idleAcks
        var tries = 0
        func check() {
            tries += 1
            if p.idleAcks != before || tries > 8 || !audio.isGraphRunning {
                p.setPack(pack)
                done()
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { check() }
            }
        }
        check()
    }

    // MARK: - 설정 적용

    func applyChain() {
        audio.applyChain(tone: settings.tone, bass: settings.bass, volume: settings.volume)
        audio.applyReverb(settings.reverb)
    }

    func applyControls() {
        let p = audio.proc
        p.virtualMode = settings.virtualPedal
        p.pedal = pedal
        p.shiftMode = settings.shift
        p.useTransmission = settings.useTransmission
        p.gearFeel = settings.gearFeel
        p.popsAmt = settings.pops
    }

    /// 버퍼·샘플레이트·믹스 설정이 바뀌면 오디오 경로만 새로 만든다 (사운드는 그대로 유지)
    func restartAudioIfRunning() {
        guard running else { return }
        rebuildKeepingSound()
    }

    // MARK: - 속도 융합

    /// 50Hz 로 융합값을 오디오 쪽에 넘긴다. 센서가 없으면 여기서 외삽도 한다.
    private func startSpeedTimer() {
        stopSpeedTimer()
        let t = DispatchSource.makeTimerSource(queue: speedQueue)
        t.schedule(deadline: .now() + 0.02, repeating: 0.02, leeway: .milliseconds(5))
        t.setEventHandler { [weak self] in
            guard let self = self else { return }
            let now = CACurrentMediaTimeShim()
            if !self.imu.enabled {
                let dt = min(max(now - self.lastPredict, 0.001), 0.2)
                self.fusion.predict(accel: nil, dt: dt)
                self.lastPredict = now
            }
            self.pushFused()
        }
        t.resume()
        speedTimer = t
    }

    private func stopSpeedTimer() {
        speedTimer?.cancel()
        speedTimer = nil
    }

    /// 계기판 보정(speedScale)을 적용해 전달
    private func pushFused() {
        let k = speedScaleCached
        audio.proc.pushSpeed(v: fusion.v * k, a: fusion.a * k, good: fusion.good)
    }

    func setPedal(_ v: Double) {
        pedal = v
        audio.proc.pedal = v
    }

    // MARK: - 알림

    @objc private func routeChanged(_ note: Notification) {
        guard running else { return }
        let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 0
        let reason = AVAudioSession.RouteChangeReason(rawValue: raw) ?? .unknown
        switch reason {
        case .newDeviceAvailable, .oldDeviceUnavailable, .override, .categoryChange:
            // 차량 연결/해제 → 버퍼 크기와 그래프를 다시 맞춘다
            DispatchQueue.main.async { [weak self] in self?.rebuildKeepingSound() }
        case .routeConfigurationChange:
            // 같은 장치의 설정 변경은 대부분 재구성이 필요 없다.
            // 괜히 다시 만들면 그때마다 짧은 공백이 생긴다 → 정말 바뀐 경우만.
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                if self.audio.needsBigBuffer != self.lastRouteWasBig
                    || self.audio.routeName != self.lastRouteName {
                    self.rebuildKeepingSound()
                } else if !self.audio.isGraphRunning {
                    if self.audio.restartGraphIfNeeded() { self.recoveries += 1 }
                }
            }
        default:
            break
        }
    }

    /// 사운드(팩)는 유지하고 세션·그래프만 다시 만든다 → 무음 구간이 거의 없다
    private func rebuildKeepingSound() {
        guard running else { return }
        audio.proc.active = false
        configureAudio()
        audio.rebuildGraph()
        applyChain()
        applyControls()
        audio.proc.active = true
        lastRouteWasBig = audio.needsBigBuffer
        lastRouteName = audio.routeName
        lastRecoveryAt = CACurrentMediaTimeShim()
        lastFrames = audio.proc.renderedFrames
    }

    @objc private func interrupted(_ note: Notification) {
        guard let info = note.userInfo,
              let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        if type == .began {
            isInterrupted = true
        } else if type == .ended {
            isInterrupted = false
            if running {
                DispatchQueue.main.async { [weak self] in self?.rebuildKeepingSound() }
            }
        }
    }

    @objc private func engineConfigChanged(_ note: Notification) {
        guard running else { return }
        DispatchQueue.main.async { [weak self] in self?.rebuildKeepingSound() }
    }

    @objc private func mediaServicesReset() {
        guard running else { return }
        DispatchQueue.main.async { [weak self] in self?.rebuildKeepingSound() }
    }

    @objc private func becameActive() {
        guard running else { return }
        if audio.restartGraphIfNeeded() { recoveries += 1 }
    }

    // MARK: - 워치독 / UI 갱신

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

        wdTicks += 1
        if wdTicks >= 20 {
            wdTicks = 0
            watchdog()
        }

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

        var s = String(format: "%.1fkHz · 버퍼 %dms · %@%@",
                       audio.sampleRate / 1000, audio.outputLatencyMs,
                       audio.routeName, audio.isCarAudio ? " (차량)" : "")
        if running && !settings.virtualPedal {
            let src = loc.source.isEmpty ? "GPS" : loc.source
            let iv = loc.interval > 0 ? String(format: "%.1f초", loc.interval) : "-"
            let sensor = !imu.enabled ? "꺼짐" : (imu.ok ? "사용 중" : "학습 \(min(imu.nExc, 4))/4")
            s += String(format: " · %@ %@ σ%.1f · 융합 ±%.1f · 센서 %@",
                        src, iv, loc.speedSigma, fusion.sigmaV, sensor)
            s += String(format: " · GPS %.0f / 적용 %.0f km/h",
                        loc.rawSpeed * 3.6, speed * 3.6)
            if fusion.rejected > 0 { s += " · 튐 \(fusion.rejected)" }
        }
        if recoveries > 0 { s += " · 복구 \(recoveries)회" }
        diagText = s
    }

    /// 1초마다: 오디오가 실제로 나가고 있는지 확인하고, 멈췄으면 되살린다
    private func watchdog() {
        guard running, !busy, !isInterrupted else {
            lastFrames = audio.proc.renderedFrames
            return
        }
        // 되살리기는 3초에 한 번까지 (실패를 반복하면 오히려 복구를 막는다)
        guard CACurrentMediaTimeShim() - lastRecoveryAt > 3 else {
            lastFrames = audio.proc.renderedFrames
            return
        }
        let frames = audio.proc.renderedFrames
        let advanced = frames != lastFrames
        lastFrames = frames

        if !audio.isGraphRunning {
            recoveries += 1
            rebuildKeepingSound()
            lastFrames = audio.proc.renderedFrames
            return
        }
        if !advanced && audio.proc.active {
            // 그래프는 돌고 있다는데 프레임이 안 나간다 → 세션부터 되살린다
            recoveries += 1
            rebuildKeepingSound()
            lastFrames = audio.proc.renderedFrames
        }
    }

    private func updateNowPlaying() {
        let item = currentItem
        nowPlaying.update(title: item.name,
                          subtitle: running ? "재생 중" : "정지",
                          playing: running)
    }
}
