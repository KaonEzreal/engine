import Foundation
import CoreLocation
import MediaPlayer

/// 폰 UI와 CarPlay가 공유하는 단일 컨트롤러
final class DriveController: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = DriveController()

    @Published private(set) var packs: [SoundPack] = []
    @Published private(set) var selectedID: String?
    @Published private(set) var isRunning = false
    @Published private(set) var kmh: Double = 0
    @Published private(set) var rpm: Double = 0
    @Published private(set) var gear = 1
    @Published private(set) var throttle: Double = 0
    @Published private(set) var gpsOK = false

    // 설정 (UserDefaults 저장)
    @Published var volume: Double = 0.85 { didSet { audio.masterVolume = Float(volume); save() } }
    @Published var virtualMode = false { didSet { save() } }
    @Published var mixWithMusic = false { didSet { save(); if isRunning { restart() } } }
    @Published var shiftMode = 1 { didSet { save() } }

    /// 가상 페달: 1 액셀, -1 브레이크, 0 뗌 (tick 큐에서 읽음)
    var pedal: Double = 0

    var selectedPack: SoundPack? { packs.first { $0.id == selectedID } }
    var redline: Double { selectedPack?.vehicle.redlineRpm ?? 8000 }

    private let audio = EngineAudioEngine()
    private let location = CLLocationManager()
    private let queue = DispatchQueue(label: "engine.tick", qos: .userInteractive)
    private let defaults = UserDefaults.standard
    private var sim: VehicleSimulator?
    private var timer: DispatchSourceTimer?
    private var virtualSpeed: Double = 0
    private var lastFix = Date.distantPast
    private var frame = 0
    private var loading = true

    override init() {
        super.init()
        packs = SoundPack.loadAll()
        let saved = defaults.string(forKey: "pack")
        selectedID = packs.contains { $0.id == saved } ? saved : packs.first?.id
        if defaults.object(forKey: "volume") != nil { volume = defaults.double(forKey: "volume") }
        virtualMode = defaults.bool(forKey: "virtual")
        if defaults.object(forKey: "mix") != nil { mixWithMusic = defaults.bool(forKey: "mix") }
        if defaults.object(forKey: "shift") != nil { shiftMode = defaults.integer(forKey: "shift") }
        loading = false
        audio.masterVolume = Float(volume)

        location.delegate = self
        location.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        location.activityType = .automotiveNavigation
        location.distanceFilter = kCLDistanceFilterNone
        location.pausesLocationUpdatesAutomatically = false
        setupRemoteCommands()
        updateNowPlaying()
    }

    private func save() {
        guard !loading else { return }
        defaults.set(selectedID, forKey: "pack")
        defaults.set(volume, forKey: "volume")
        defaults.set(virtualMode, forKey: "virtual")
        defaults.set(mixWithMusic, forKey: "mix")
        defaults.set(shiftMode, forKey: "shift")
    }

    func requestPermission() { location.requestAlwaysAuthorization() }

    func select(packID: String) {
        selectedID = packID
        save()
        if isRunning { restart() } else { updateNowPlaying() }
    }

    func toggle() { if isRunning { stop() } else { start() } }

    private func restart() { stop(); start() }

    func skip(_ dir: Int) {
        guard !packs.isEmpty else { return }
        let i = packs.firstIndex { $0.id == selectedID } ?? 0
        select(packID: packs[(i + dir + packs.count) % packs.count].id)
        if !isRunning { start() }
    }

    func start() {
        guard !isRunning, let pack = selectedPack else { return }
        audio.mixWithOthers = mixWithMusic
        do {
            try audio.load(pack: pack)
            try audio.start()
        } catch {
            print("오디오 시작 실패: \(error)")
            return
        }
        let s = VehicleSimulator(spec: pack.vehicle)
        s.onShift = { [weak self] e in self?.audio.play(shift: e) }
        queue.sync { self.sim = s; self.virtualSpeed = 0 }
        location.allowsBackgroundLocationUpdates = true
        location.startUpdatingLocation()
        startTimer()
        isRunning = true
        updateNowPlaying()
    }

    func stop() {
        timer?.cancel(); timer = nil
        queue.sync { self.sim = nil }
        location.stopUpdatingLocation()
        audio.stop()
        isRunning = false
        kmh = 0; rpm = 0; gear = 1; throttle = 0
        updateNowPlaying()
    }

    private func startTimer() {
        let dt = 1.0 / 60.0
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: dt)
        t.setEventHandler { [weak self] in self?.tick(dt: dt) }
        t.resume()
        timer = t
    }

    private func tick(dt: Double) {
        guard let sim, let pack = selectedPack else { return }
        sim.shiftMode = shiftMode
        if virtualMode {
            sim.speedTau = 0.05
            let a: Double
            if pedal > 0.02 { a = 5.0 * pedal - 0.2 }
            else if pedal < -0.02 { a = -7.0 }
            else { a = -1.3 - virtualSpeed * virtualSpeed * 0.0004 }
            let v = pack.vehicle
            let vmax = v.redlineRpm / 60 / (v.gearRatios.last! * v.finalDrive) * v.tireCircumferenceM * 0.98
            virtualSpeed = min(max(virtualSpeed + a * dt, 0), vmax)
            sim.setMeasuredSpeed(virtualSpeed)
        } else {
            sim.speedTau = 0.6
        }
        sim.step(dt: dt)
        audio.update(rpm: sim.rpm, throttle: sim.throttle, overrun: sim.isOverrun, dt: dt)
        frame += 1
        if frame % 3 == 0 {
            let k = sim.speedMps * 3.6, r = sim.rpm, g = sim.gear, th = sim.throttle
            let gps = Date().timeIntervalSince(lastFix) < 3
            let meta = frame % 60 == 0
            DispatchQueue.main.async {
                self.kmh = k; self.rpm = r; self.gear = g; self.throttle = th; self.gpsOK = gps
                if meta { self.updateNowPlaying() }
            }
        }
    }

    // MARK: - GPS
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last, loc.speed >= 0 else { return }
        let v = loc.speed
        queue.async {
            self.lastFix = Date()
            if !self.virtualMode { self.sim?.setMeasuredSpeed(v) }
        }
    }

    // MARK: - 재생 제어 (CarPlay Now Playing, 잠금화면, 스티어링 휠)
    private func setupRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in self?.start(); return .success }
        c.pauseCommand.addTarget { [weak self] _ in self?.stop(); return .success }
        c.stopCommand.addTarget { [weak self] _ in self?.stop(); return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in self?.toggle(); return .success }
        c.nextTrackCommand.addTarget { [weak self] _ in self?.skip(1); return .success }
        c.previousTrackCommand.addTarget { [weak self] _ in self?.skip(-1); return .success }
    }

    func updateNowPlaying() {
        let name = selectedPack?.displayName ?? "엔진 사운드"
        let src = virtualMode ? "가상 페달" : (gpsOK ? "GPS" : "GPS 대기")
        let detail = isRunning
            ? String(format: "%d단 · %d rpm · %d km/h · %@", gear, Int(rpm), Int(kmh), src)
            : "재생을 눌러 시동"
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: name,
            MPMediaItemPropertyArtist: detail,
            MPNowPlayingInfoPropertyIsLiveStream: true,
            MPNowPlayingInfoPropertyPlaybackRate: isRunning ? 1.0 : 0.0,
        ]
    }
}
