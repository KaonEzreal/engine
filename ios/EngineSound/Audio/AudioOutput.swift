//  AudioOutput.swift
//  AVAudioSession + AVAudioEngine 구성. 엔진 사운드는 AVAudioSourceNode 렌더 콜백에서 직접 믹스한다.
//  (웹앱의 AudioWorklet → AudioContext 체인에 대응: 톤 저역필터 → 저음 셸프 → 룸 리버브 → 리미터)

import Foundation
import AVFoundation

final class AudioOutput {

    let proc = EngineProcessor()

    private var engine: AVAudioEngine?
    private var srcNode: AVAudioSourceNode?
    private let eq = AVAudioUnitEQ(numberOfBands: 2)
    private let reverb = AVAudioUnitReverb()
    private var limiter: AVAudioUnitEffect?

    /// 현재 그래프가 돌고 있는 샘플레이트
    private(set) var sampleRate: Double = 44100
    /// 팩을 만들 때 쓴 샘플레이트
    private(set) var packSampleRate: Double = 0

    private var packCache: [String: EnginePack] = [:]
    private let buildQueue = DispatchQueue(label: "engine.pack.build", qos: .userInitiated)

    // MARK: - 세션

    /// 오디오 세션 설정. mixWithOthers 는 설정에서 고를 수 있다.
    func configureSession(mixWithOthers: Bool, preferredRate: Double, lowLatency: Bool) {
        let s = AVAudioSession.sharedInstance()
        var opts: AVAudioSession.CategoryOptions = []
        if mixWithOthers { opts.insert(.mixWithOthers) }
        do {
            try s.setCategory(.playback, mode: .default, options: opts)
        } catch {
            try? s.setCategory(.playback)
        }
        if preferredRate > 0 { try? s.setPreferredSampleRate(preferredRate) }
        // 저지연 / 안정(큰 버퍼) 선택
        try? s.setPreferredIOBufferDuration(lowLatency ? 0.005 : 0.023)
        try? s.setActive(true)
        sampleRate = s.sampleRate > 0 ? s.sampleRate : 44100
    }

    var outputLatencyMs: Int {
        let s = AVAudioSession.sharedInstance()
        return Int(((s.outputLatency + s.ioBufferDuration) * 1000).rounded())
    }

    var routeName: String {
        let outs = AVAudioSession.sharedInstance().currentRoute.outputs
        guard let o = outs.first else { return "-" }
        return o.portName
    }

    // MARK: - 그래프

    /// 출력 장치가 바뀌면(CarPlay 연결 등) 새로 만들어야 끊김이 없다.
    func rebuildGraph() {
        teardownGraph()
        let e = AVAudioEngine()
        guard let fmt = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else { return }
        let p = proc
        p.setSampleRate(sampleRate)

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
        reverb.wetDryMix = 18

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

    func restartGraphIfNeeded() {
        guard let e = engine else { return }
        if !e.isRunning {
            try? e.start()
        }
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

    // MARK: - 팩

    /// 샘플레이트가 바뀌면 만들어 둔 사운드를 모두 버린다.
    func invalidatePacksIfRateChanged() {
        if packSampleRate != sampleRate {
            packCache.removeAll()
            packSampleRate = 0
        }
    }

    /// 내장 엔진 팩 (캐시). 완료는 메인 스레드에서 호출.
    func loadEnginePack(_ spec: EngineSpec, done: @escaping (EnginePack?, String?) -> Void) {
        if let p = packCache[spec.id], packSampleRate == sampleRate {
            done(p, nil); return
        }
        let sr = sampleRate
        buildQueue.async { [weak self] in
            Synth.setSampleRate(sr)
            let pack = buildPack(spec)
            DispatchQueue.main.async {
                guard let self = self else { return }
                if self.packSampleRate != sr { self.packCache.removeAll() }
                self.packSampleRate = sr
                self.packCache[spec.id] = pack
                done(pack, nil)
            }
        }
    }

    /// '내 사운드' 팩 (캐시 키에 rpm 설정 포함)
    func loadCustomPack(_ item: CustomSoundItem, fileURL: URL,
                        done: @escaping (EnginePack?, String?) -> Void) {
        let key = "\(item.id):\(Int(item.baseRpm)):\(Int(item.redline))"
        if let p = packCache[key], packSampleRate == sampleRate {
            done(p, nil); return
        }
        let sr = sampleRate
        buildQueue.async { [weak self] in
            Synth.setSampleRate(sr)
            do {
                let mono = try decodeMono(url: fileURL)
                let loop = makeLoopable(mono)
                guard loop.count > 16 else { throw CustomSoundError.decodeFailed }
                let pack = buildCustomPack(item, samples: loop)
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    if self.packSampleRate != sr { self.packCache.removeAll() }
                    self.packSampleRate = sr
                    self.packCache[key] = pack
                    done(pack, nil)
                }
            } catch {
                DispatchQueue.main.async {
                    done(nil, error.localizedDescription)
                }
            }
        }
    }
}
