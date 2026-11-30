//  Pack.swift
//  오디오 렌더 콜백에서 쓰는 사운드 묶음.
//  샘플 데이터는 전부 미리 할당한 raw 버퍼에 담아 둔다 (렌더 중 할당 금지).

import Foundation

/// 변속음·팝처럼 한 번 재생되고 끝나는 샘플
struct Shot {
    var L: UnsafeMutablePointer<Float>
    var R: UnsafeMutablePointer<Float>
    var len: Int
}

/// rpm 구간별 루프 레이어 (재생 위치·게인·피치를 들고 있음)
struct Layer {
    var rpm: Double
    var L: UnsafeMutablePointer<Float>
    var R: UnsafeMutablePointer<Float>
    var len: Int
    var pos: Double = 0
    var gain: Double = 0
    var rate: Double = 1
}

/// 가상 변속기 제원
struct SimSpec {
    var gears: [Double]
    var fd: Double
    var tire: Double
    var idle: Double
    var red: Double
}

/// 한 엔진(또는 '내 사운드') 하나의 전체 사운드 묶음
final class EnginePack {
    var on: [Layer]
    var off: [Layer]
    var up: Shot
    var down: Shot
    var pops: [Shot]
    var popRate: Double
    var custom: Bool
    var spec: SimSpec

    /// 해제할 버퍼 목록
    private var owned: [UnsafeMutablePointer<Float>]

    init(on: [Layer], off: [Layer], up: Shot, down: Shot, pops: [Shot],
         popRate: Double, custom: Bool, spec: SimSpec,
         owned: [UnsafeMutablePointer<Float>]) {
        self.on = on; self.off = off; self.up = up; self.down = down
        self.pops = pops; self.popRate = popRate; self.custom = custom
        self.spec = spec; self.owned = owned
    }

    deinit {
        for p in owned { p.deallocate() }
    }
}

/// [Float] 를 수동 할당 버퍼로 복사
func allocBuf(_ src: [Float]) -> UnsafeMutablePointer<Float> {
    let p = UnsafeMutablePointer<Float>.allocate(capacity: max(src.count, 1))
    p.initialize(repeating: 0, count: max(src.count, 1))
    src.withUnsafeBufferPointer { buf in
        if let base = buf.baseAddress { p.update(from: base, count: src.count) }
    }
    return p
}

/// 스테레오 [[Float]] (2채널) 를 Shot 으로
func makeShot(_ st: [[Float]], owned: inout [UnsafeMutablePointer<Float>]) -> Shot {
    let l = allocBuf(st[0])
    let r = allocBuf(st.count > 1 ? st[1] : st[0])
    owned.append(l); owned.append(r)
    return Shot(L: l, R: r, len: st[0].count)
}

func makeLayer(rpm: Double, _ st: [[Float]], owned: inout [UnsafeMutablePointer<Float>]) -> Layer {
    let l = allocBuf(st[0])
    let r = allocBuf(st.count > 1 ? st[1] : st[0])
    owned.append(l); owned.append(r)
    return Layer(rpm: rpm, L: l, R: r, len: st[0].count)
}
