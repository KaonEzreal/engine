import AVFoundation

enum EngineAudioError: Error { case noFolder, buffer }

/// rpm별 루프 샘플을 동시에 재생하면서, 현재 rpm을 감싸는 두 샘플만
/// 등파워 크로스페이드 + Varispeed(피치)로 이어 붙이는 방식.
final class EngineAudioEngine {
    private struct Layer {
        let player: AVAudioPlayerNode
        let varispeed: AVAudioUnitVarispeed
        let rpm: Double
    }

    private let engine = AVAudioEngine()
    private var onLayers: [Layer] = []
    private var offLayers: [Layer] = []
    private let shiftPlayer = AVAudioPlayerNode()
    private let popPlayer = AVAudioPlayerNode()
    private var oneShotsReady = false
    private var upshiftBuf: AVAudioPCMBuffer?
    private var downshiftBuf: AVAudioPCMBuffer?
    private var popBufs: [AVAudioPCMBuffer] = []
    private var smoothedLoad: Double = 0
    private var cutGain: Double = 0   // 업시프트 순간 점화컷
    private var popRate = 0.6
    private var redline = 8000.0

    var masterVolume: Float = 0.85 {
        didSet { engine.mainMixerNode.outputVolume = masterVolume }
    }
    var mixWithOthers = true         // true면 음악 위에 겹쳐 재생

    func load(pack: SoundPack) throws {
        stop()
        popRate = pack.popRate
        redline = pack.vehicle.redlineRpm
        guard let dir = pack.folder else { throw EngineAudioError.noFolder }
        (onLayers + offLayers).forEach { engine.detach($0.player); engine.detach($0.varispeed) }
        onLayers = try pack.on.sorted { $0.rpm < $1.rpm }
            .map { try makeLayer(dir.appendingPathComponent($0.file), rpm: $0.rpm) }
        offLayers = try pack.off.sorted { $0.rpm < $1.rpm }
            .map { try makeLayer(dir.appendingPathComponent($0.file), rpm: $0.rpm) }
        upshiftBuf = try pack.upshift.map { try readBuffer(dir.appendingPathComponent($0)) }
        downshiftBuf = try pack.downshift.map { try readBuffer(dir.appendingPathComponent($0)) }
        popBufs = try pack.crackles.map { try readBuffer(dir.appendingPathComponent($0)) }

        // 원샷 사운드는 모두 같은 포맷(48kHz 모노 권장)이어야 함
        let fmt = upshiftBuf?.format ?? downshiftBuf?.format ?? popBufs.first?.format
        oneShotsReady = fmt != nil
        for p in [shiftPlayer, popPlayer] {
            if p.engine == nil { engine.attach(p) } else { engine.disconnectNodeOutput(p) }
            if let fmt { engine.connect(p, to: engine.mainMixerNode, format: fmt) }
        }
    }

    func start() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, options: mixWithOthers ? [.mixWithOthers] : [])
        try session.setActive(true)
        engine.mainMixerNode.outputVolume = masterVolume
        try engine.start()
        (onLayers + offLayers).forEach { $0.player.play() }
        if oneShotsReady { shiftPlayer.play(); popPlayer.play() }
    }

    func stop() {
        (onLayers + offLayers).forEach { $0.player.stop() }
        shiftPlayer.stop(); popPlayer.stop()
        engine.stop()
    }

    /// 60Hz로 호출
    func update(rpm: Double, throttle: Double, overrun: Bool, dt: Double) {
        let targetLoad = overrun ? 0.0 : 0.3 + 0.7 * throttle   // 정속 주행도 약간의 부하음
        smoothedLoad += (targetLoad - smoothedLoad) * (1 - exp(-dt / 0.1))
        cutGain = max(0, cutGain - dt / 0.15)
        apply(onLayers, rpm: rpm, gain: smoothedLoad * (1 - cutGain))
        apply(offLayers, rpm: rpm, gain: (1 - smoothedLoad) * 0.8)

        // 감속 + 고회전에서 가끔 팝·크래클
        if oneShotsReady, overrun, rpm > redline * 0.35, let pop = popBufs.randomElement(),
           Double.random(in: 0..<1) < dt * 2.0 * popRate {
            popPlayer.scheduleBuffer(pop, at: nil, options: [])
        }
    }

    func play(shift event: ShiftEvent) {
        guard oneShotsReady else { return }
        switch event {
        case .upshift:
            cutGain = 0.8
            if let b = upshiftBuf { shiftPlayer.scheduleBuffer(b, at: nil, options: .interrupts) }
        case .downshift:
            if let b = downshiftBuf { shiftPlayer.scheduleBuffer(b, at: nil, options: .interrupts) }
        }
    }

    private func apply(_ layers: [Layer], rpm: Double, gain: Double) {
        guard !layers.isEmpty else { return }
        var lo = 0
        for (i, l) in layers.enumerated() where l.rpm <= rpm { lo = i }
        let hi = min(lo + 1, layers.count - 1)
        let span = layers[hi].rpm - layers[lo].rpm
        let x = span > 0 ? min(max((rpm - layers[lo].rpm) / span, 0), 1) : 0
        for (i, l) in layers.enumerated() {
            let w: Double
            if lo == hi && i == lo { w = 1 }
            else if i == lo { w = cos(x * .pi / 2) }
            else if i == hi { w = sin(x * .pi / 2) }
            else { w = 0 }
            l.player.volume = Float(w * gain)
            l.varispeed.rate = Float(min(max(rpm / l.rpm, 0.25), 4.0))
        }
    }

    private func readBuffer(_ url: URL) throws -> AVAudioPCMBuffer {
        let file = try AVAudioFile(forReading: url)
        guard let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                         frameCapacity: AVAudioFrameCount(file.length))
        else { throw EngineAudioError.buffer }
        try file.read(into: buf)
        return buf
    }

    private func makeLayer(_ url: URL, rpm: Double) throws -> Layer {
        let buf = try readBuffer(url)
        let p = AVAudioPlayerNode(), v = AVAudioUnitVarispeed()
        engine.attach(p); engine.attach(v)
        engine.connect(p, to: v, format: buf.format)
        engine.connect(v, to: engine.mainMixerNode, format: buf.format)
        p.scheduleBuffer(buf, at: nil, options: .loops)
        p.volume = 0
        return Layer(player: p, varispeed: v, rpm: rpm)
    }
}
