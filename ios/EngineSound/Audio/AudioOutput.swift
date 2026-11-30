//  AudioOutput.swift
//  AVAudioSession + AVAudioEngine 구성. 엔진 사운드는 AVAudioSourceNode 렌더 콜백에서 직접 믹스한다.
//  (웹앱의 AudioWorklet → AudioContext 체인에 대응: 톤 저역필터 → 저음 셸프 → 룸 리버브 → 리미터)
//
//  끊김을 막기 위한 설계
//  - 사운드는 항상 44.1kHz 로 만든다. 출력이 44.1k↔48k 로 바뀌어도 다시 만들지 않는다
//    (재생 비율만 보정 → 전환 중 무음 구간이 없다).
//  - CarPlay(유선·무선)로 나갈 때는 IO 버퍼를 크게 잡는다. 무선 CarPlay 는 지연이 커서
//    작은 버퍼를 요구하면 언더런이 난다.
//  - 출력 장치가 바뀌면 그래프만 새로 만든다.

import Foundation
import AVFoundation

final class AudioOutput {

    let proc = EngineProcessor()

    private var engine: AVAudioEngine?
    private var srcNode: AVAudioSourceNode?
    private let eq = AVAudioUnitEQ(numberOfBands: 2)
    private let reverb = AVAudioUnitReverb()
    private var limiter: AVAudioUnitEffect?

    /// 공간감(리버브) 0~1. 그래프를 새로 만들 때도 유지된다.
    private var reverbMix: Double = 0.35

    /// 현재 그래프가 돌고 있는 출력 샘플레이트
    private(set) var sampleRate: Double = 44100

    private var packCache: [String: EnginePack] = [:]
    private var cacheOrder: [String] = []
    private let cacheLimit = 2
    private let buildQueue = DispatchQueue(label: "engine.pack.build", qos: .userInitiated)

    // MARK: - 라우트

    /// CarPlay·차량 오디오로 나가는 중인가 (유선/무선 모두 .carAudio 로 보고된다)
    var isCarAudio: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .carAudio }
    }

    /// 지연이 큰 출력(차량·블루투스·AirPlay)은 버퍼를 넉넉히 줘야 언더런이 안 난다
    var needsBigBuffer: Bool {
        let types: Set<AVAudioSession.Port> = [.carAudio, .bluetoothA2DP, .bluetoothLE, .airPlay]
        return AVAudioSession.sharedInstance().currentRoute.outputs.contains { types.contains($0.portType) }
    }

    var routeName: String {
        let outs = AVAudioSession.sharedInstance().currentRoute.outputs
        guard let o = outs.first else { return "-" }
        return o.portName
    }

    var outputLatencyMs: Int {
        let s = AVAudioSession.sharedInstance()
        return Int(((s.outputLatency + s.ioBufferDuration) * 1000).rounded())
    }

    // MARK: - 세션

    /// 오디오 세션 설정. mixWithOthers 를 켜면 음악 위에 엔진음이 겹쳐 재생된다.
    func configureSession(mixWithOthers: Bool, preferredRate: Double, lowLatency: Bool) {
        let s = AVAudioSession.sharedInstance()
        var opts: AVAudioSession.CategoryOptions = []
        if mixWithOthers { opts.insert(.mixWithOthers) }
        do {
            try s.setCategory(.playback, mode: .default, options: opts)
        } catch {
            try? s.setCategory(.playback)
        }

        // 차량 오디오는 차가 정한 샘플레이트를 그대로 쓴다 (리샘플링은 CPU 와 글리치의 원인)
        if preferredRate > 0 && !needsBigBuffer {
            try? s.setPreferredSampleRate(preferredRate)
        }
        try? s.setPreferredIOBufferDuration(bufferDuration(lowLatency: lowLatency))
        try? s.setActive(true)

        // 활성화 후에 라우트가 확정되므로 한 번 더 맞춘다
        try? s.setPreferredIOBufferDuration(bufferDuration(lowLatency: lowLatency))
        sampleRate = s.sampleRate > 0 ? s.sampleRate : 44100
        proc.setSampleRate(sampleRate)
        proc.srRatio = Synth.packRate / sampleRate
    }

    /// 무선 CarPlay 는 지연이 크다 → 버퍼를 넉넉히. 폰 스피커는 작게 잡아도 문제없다.
    private func bufferDuration(lowLatency: Bool) -> Double {
        if needsBigBuffer { return lowLatency ? 0.023 : 0.046 }
        return lowLatency ? 0.005 : 0.023
    }

    // MARK: - 그래프

    /// 출력 장치가 바뀌면(CarPlay 연결 등) 새로 만들어야 끊김이 없다.
    func rebuildGraph() {
        teardownGraph()
        let e = AVAudioEngine()
        guard let fmt = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else { return }
        let p = proc
        p.setSampleRate(sampleRate)
        p.srRatio = Synth.packRate / sampleRate

        let node = AVAudioSourceNode(format: fmt) { _, _, frameCount, ablPointer -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(ablPointer)
            let n = Int(frameCount)
            guard abl.count > 0,
                  let l = abl[0].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let r = abl.count > 1
                ? (abl[1].mData?.assumingMemoryBound(to: Float.self) ?? l)
                : l
            p.render(frames: n, outL: l, outR: r)
            return noErr
        }

        reverb.loadFactoryPreset(.smallRoom)
        reverb.wetDryMix = Float(min(max(reverbMix, 0), 1) * 45)

        var desc = AudioComponentDescription()
        desc.componentType = kAudioUnitType_Effect
        desc.componentSubType = kAudioUnitSubType_PeakLimiter
        desc.componentManufacturer = kAudioUnitManufacturer_Apple
        let lim = AVAudioUnitEffect(audioComponentDescription: desc)
        limiter = lim

        e.attach(node)
        e.attach(eq)
        e.attach(reverb)
        e.attach(lim)
        e.connect(node, to: eq, format: fmt)
        e.connect(eq, to: reverb, format: fmt)
        e.connect(reverb, to: lim, format: fmt)
        e.connect(lim, to: e.mainMixerNode, format: fmt)
        e.mainMixerNode.outputVolume = 1.0

        engine = e
        srcNode = node
        e.prepare()
        do {
            try e.start()
        } catch {
            NSLog("EngineSound: audio engine start failed: \(error.localizedDescription)")
        }
    }

    func teardownGraph() {
        proc.active = false
        if let e = engine {
            e.stop()
            if let n = srcNode { e.detach(n) }
            e.detach(eq)
            e.detach(reverb)
            if let l = limiter { e.detach(l) }
        }
        engine = nil
        srcNode = nil
        limiter = nil
    }

    var isGraphRunning: Bool { engine?.isRunning ?? false }

    /// 멈춰 있으면 다시 돌린다 (인터럽션·백그라운드 복귀용)
    func restartGraphIfNeeded() -> Bool {
        guard let e = engine else { return false }
        if !e.isRunning {
            try? AVAudioSession.sharedInstance().setActive(true)
            do {
                try e.start()
                return true
            } catch {
                return false
            }
        }
        return false
    }

    // MARK: - 톤 / 저음 / 볼륨 (웹앱과 같은 식)

    func applyChain(tone: Double, bass: Double, volume: Double) {
        let b0 = eq.bands[0]
        b0.filterType = .lowPass
        b0.frequency = Float(min(1200 * pow(2, tone * 3.6), sampleRate * 0.45))
        b0.bypass = false
        let b1 = eq.bands[1]
        b1.filterType = .lowShelf
        b1.frequency = 140
        b1.gain = Float((bass - 0.5) * 24)
        b1.bypass = false
        eq.globalGain = 0
        proc.volume = volume
    }

    /// 공간감. 0 이면 완전히 드라이(마른 소리).
    func applyReverb(_ amount: Double) {
        reverbMix = min(max(amount, 0), 1)
        reverb.wetDryMix = Float(reverbMix * 45)
    }

    // MARK: - 팩

    private func cache(_ key: String, _ pack: EnginePack) {
        packCache[key] = pack
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
        // 팩 하나가 10MB 가 넘으므로 최근 것만 들고 있는다
        while cacheOrder.count > cacheLimit {
            let old = cacheOrder.removeFirst()
            packCache.removeValue(forKey: old)
        }
    }

    /// 내장 엔진 팩 (캐시). 완료 콜백은 메인 스레드.
    func loadEnginePack(_ spec: EngineSpec, noise: Double,
                        done: @escaping (EnginePack?, String?) -> Void) {
        // 노이즈 양이 바뀌면 사운드를 다시 만들어야 하므로 캐시 키에 포함
        let key = "\(spec.id):n\(Int((noise * 100).rounded()))"
        if let p = packCache[key] {
            cache(key, p)
            done(p, nil)
            return
        }
        buildQueue.async { [weak self] in
            Synth.setSampleRate(Synth.packRate)
            let pack = buildPack(spec, noise: noise)
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.cache(key, pack)
                done(pack, nil)
            }
        }
    }

    /// '내 사운드' 팩 (캐시 키에 rpm 설정 포함)
    func loadCustomPack(_ item: CustomSoundItem, fileURL: URL,
                        done: @escaping (EnginePack?, String?) -> Void) {
        let key = "\(item.id):\(Int(item.baseRpm)):\(Int(item.redline))"
        if let p = packCache[key] {
            cache(key, p)
            done(p, nil)
            return
        }
        buildQueue.async { [weak self] in
            Synth.setSampleRate(Synth.packRate)
            do {
                let mono = try decodeMono(url: fileURL)
                let loop = makeLoopable(mono)
                guard loop.count > 16 else { throw CustomSoundError.decodeFailed }
                let pack = buildCustomPack(item, samples: loop)
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    self.cache(key, pack)
                    done(pack, nil)
                }
            } catch {
                DispatchQueue.main.async { done(nil, error.localizedDescription) }
            }
        }
    }
}
