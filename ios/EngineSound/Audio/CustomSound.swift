//  CustomSound.swift
//  '내 사운드' (업로드한 녹음) 처리. web/src/app.js 의 makeLoopable / sweep / getCustomPack 이식.

import Foundation
import AVFoundation

/// 사용자가 추가한 사운드 하나
struct CustomSoundItem: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var baseRpm: Double
    var redline: Double
    /// Documents/sounds/ 안의 파일 이름
    var fileName: String
}

enum CustomSoundError: LocalizedError {
    case decodeFailed
    case missingFile

    var errorDescription: String? {
        switch self {
        case .decodeFailed: return "이 파일은 재생할 수 없어요. MP3·M4A·WAV 파일을 사용해 주세요."
        case .missingFile: return "저장된 사운드 파일을 찾을 수 없어요."
        }
    }
}

// MARK: - 디코딩

/// 오디오 파일을 모노 Float 배열로 읽어 현재 합성 샘플레이트에 맞춘다.
func decodeMono(url: URL) throws -> [Float] {
    guard let file = try? AVAudioFile(forReading: url) else { throw CustomSoundError.decodeFailed }
    let fmt = file.processingFormat
    let frames = AVAudioFrameCount(file.length)
    guard frames > 0, let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frames) else {
        throw CustomSoundError.decodeFailed
    }
    do { try file.read(into: buf) } catch { throw CustomSoundError.decodeFailed }
    guard let chans = buf.floatChannelData else { throw CustomSoundError.decodeFailed }

    let n = Int(buf.frameLength)
    let ch = Int(fmt.channelCount)
    var mono = [Float](repeating: 0, count: n)
    for c in 0..<ch {
        let d = chans[c]
        for i in 0..<n { mono[i] += d[i] / Float(ch) }
    }

    // 합성 샘플레이트로 선형 리샘플 (런타임에 다시 피치를 바꾸므로 선형으로 충분)
    let srcSR = fmt.sampleRate
    if abs(srcSR - Synth.SR) < 1 { return mono }
    let ratio = srcSR / Synth.SR
    let outN = max(2, Int(Double(n) / ratio))
    var out = [Float](repeating: 0, count: outN)
    for i in 0..<outN {
        let p = Double(i) * ratio
        let i0 = min(Int(p), n - 1)
        let i1 = min(i0 + 1, n - 1)
        let f = Float(p - Double(i0))
        out[i] = mono[i0] + (mono[i1] - mono[i0]) * f
    }
    return out
}

/// 앞뒤 무음 제거 + 끝-처음 크로스페이드로 끊김 없는 루프로 만듦
func makeLoopable(_ mono: [Float]) -> [Float] {
    let len = mono.count
    guard len > 8 else { return mono }
    var peak: Float = 1e-9
    for v in mono { peak = max(peak, abs(v)) }
    let th = peak * 0.02
    var s = 0, e = len - 1
    while s < len && abs(mono[s]) < th { s += 1 }
    while e > s && abs(mono[e]) < th { e -= 1 }
    if s >= e { return mono }
    let data = Array(mono[s...e])

    let F = min(Int(Synth.SR * 0.05), data.count / 4)
    let n = max(data.count - F, 1)
    var out = [Float](repeating: 0, count: n)
    for i in 0..<min(n, data.count) { out[i] = data[i] }
    if F > 0 {
        for i in 0..<F where n + i < data.count {
            let a = Float(i) / Float(F)
            out[i] = data[i] * a + data[n + i] * (1 - a)
        }
    }
    for i in 0..<out.count { out[i] *= 0.9 / peak }
    return out
}

/// 녹음 루프를 rpm 곡선대로 재생속도를 바꿔 미리 렌더링 (변속음 만들기)
private func sweep(_ data: [Float], _ base: Double, _ dur: Double,
                   _ rpmAt: (Double) -> Double, _ envAt: (Double) -> Double) -> [[Float]] {
    let n = Int(dur * Synth.SR)
    let len = data.count
    guard len > 1, n > 0 else { return [[0], [0]] }
    var out = [Float](repeating: 0, count: n)
    var p = 0.0
    for i in 0..<n {
        let t = Double(i) / Synth.SR
        let i0 = Int(p)
        let f = p - Double(i0)
        let i1 = (i0 + 1) % len
        out[i] = Float((Double(data[i0]) + (Double(data[i1]) - Double(data[i0])) * f) * envAt(t))
        p += rpmAt(t) / base
        while p >= Double(len) { p -= Double(len) }
    }
    return [out, out]
}

/// '내 사운드' 팩 생성
func buildCustomPack(_ item: CustomSoundItem, samples: [Float]) -> EnginePack {
    var owned: [UnsafeMutablePointer<Float>] = []
    let red = item.redline
    let base = max(item.baseRpm, 200)

    let up = sweep(samples, base, 0.4,
                   { t in red * (0.85 - 0.25 * min(t / 0.1, 1)) },
                   { t in 0.8 * exp(-t / 0.08) * min(t / 0.003, 1) })
    let down = sweep(samples, base, 0.62,
                     { t in t < 0.13
                         ? red * (0.35 + 0.37 * t / 0.13)
                         : red * (0.72 - 0.22 * min((t - 0.13) / 0.42, 1)) },
                     { t in 0.7 * min(t / 0.02, 1) * exp(-max(t - 0.13, 0) / 0.15) })

    let R = Rng(seed: 1234)
    let pops = [0.06, 0.09, 0.075].map { d in
        makeShot(makePop(res0: 150, R, d), owned: &owned)
    }

    let layerOn = makeLayer(rpm: base, [samples, samples], owned: &owned)
    let layerOff = makeLayer(rpm: base, [samples, samples], owned: &owned)

    return EnginePack(
        on: [layerOn], off: [layerOff],
        up: makeShot(up, owned: &owned),
        down: makeShot(down, owned: &owned),
        pops: pops, popRate: 0.8, custom: true,
        spec: SimSpec(gears: [3.13, 2.59, 1.88, 1.48, 1.18, 0.98, 0.84],
                      fd: 3.6, tire: 2.0, idle: min(800, base), red: red),
        owned: owned)
}
