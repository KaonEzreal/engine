//  ContentView.swift
//  웹앱 v5 의 화면 구성을 그대로 옮긴 것.

import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {

    @ObservedObject var c: EngineController
    @ObservedObject var s: Settings
    @ObservedObject var sounds: CustomSoundStore

    @State private var showImporter = false
    @State private var showAlert = false

    private let bg = Color.black
    private let card = Color(red: 0.07, green: 0.08, blue: 0.10)
    private let gray = Color(red: 0.54, green: 0.56, blue: 0.60)
    private let accent = Color(red: 1, green: 0.27, blue: 0.23)

    var body: some View {
        ZStack {
            bg.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 18) {
                    header
                    GaugeView(rpm: c.rpm, speed: c.speed, gearLabel: c.gearLabel,
                              throttle: c.throttle, redline: c.currentItem.redline,
                              running: c.running)
                        .padding(.horizontal, 8)
                    statusBlock
                    startButton
                    if s.virtualPedal { pedals }
                    shiftSection
                    mixerSection
                    engineList
                    customSection
                    outputSection
                    Text("혼자 쓰기용 · 외부 녹음 없이 직접 합성한 사운드")
                        .font(.caption2).foregroundColor(gray.opacity(0.7))
                        .padding(.bottom, 24)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
            if c.busy { busyOverlay }
        }
        .preferredColorScheme(.dark)
        .onChange(of: c.alertMessage) { v in showAlert = (v != nil) }
        .alert("알림", isPresented: $showAlert) {
            Button("확인") { c.alertMessage = nil }
        } message: {
            Text(c.alertMessage ?? "")
        }
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: [.audio, .mp3, .mpeg4Audio, .wav, .aiff],
                      allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                guard let u = urls.first else { return }
                do {
                    let item = try sounds.add(from: u)
                    c.select(item.id)
                } catch {
                    c.alertMessage = error.localizedDescription
                }
            case .failure(let e):
                c.alertMessage = e.localizedDescription
            }
        }
    }

    // MARK: 조각

    private var header: some View {
        VStack(spacing: 4) {
            Text(c.currentItem.name)
                .font(.title3.weight(.semibold))
                .foregroundColor(.white)
            Text(c.currentItem.subtitle)
                .font(.caption)
                .foregroundColor(gray)
                .multilineTextAlignment(.center)
        }
    }

    private var statusBlock: some View {
        VStack(spacing: 2) {
            Text(c.statusText).font(.footnote).foregroundColor(gray)
            Text(c.diagText).font(.caption2).foregroundColor(gray.opacity(0.75))
                .multilineTextAlignment(.center)
        }
    }

    private var startButton: some View {
        Button(action: { c.toggle() }) {
            Text(c.running ? "■  정지" : "▶  시동 걸기")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(c.running ? accent : Color(red: 0.19, green: 0.82, blue: 0.35))
                .foregroundColor(.black)
                .cornerRadius(14)
        }
    }

    private var pedals: some View {
        HStack(spacing: 12) {
            pedalButton("브레이크", -1, Color(red: 0.2, green: 0.22, blue: 0.26))
            pedalButton("가속", 1, Color(red: 0.04, green: 0.52, blue: 1))
        }
    }

    private func pedalButton(_ label: String, _ v: Double, _ color: Color) -> some View {
        Text(label)
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 26)
            .background(color)
            .foregroundColor(.white)
            .cornerRadius(14)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in c.setPedal(v) }
                .onEnded { _ in c.setPedal(0) })
    }

    private var shiftSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("가상 변속기 (업/다운시프트)", isOn: $s.useTransmission)
                .font(.subheadline)
                .foregroundColor(.white)
            Text(s.useTransmission
                 ? "기어를 올리고 내리며 변속음·블립이 재생됩니다."
                 : "변속음 없이 rpm 이 가속·감속에 직접 따라갑니다.")
                .font(.caption2).foregroundColor(gray)
            if s.useTransmission {
                label("주행 모드")
                Picker("", selection: $s.shift) {
                    Text("에코").tag(0)
                    Text("노말").tag(1)
                    Text("스포츠").tag(2)
                }
                .pickerStyle(.segmented)
                Text("변속 속도(가벼운 가속): \(c.shiftSpeedText)")
                    .font(.caption2).foregroundColor(gray)
                Text(["일찍 변속 · 낮은 rpm · 조용한 변속",
                      "일반적인 변속 타이밍 · 블립 있음",
                      "늦게 변속 · 높은 rpm · 레브컷·팝"][min(max(s.shift, 0), 2)])
                    .font(.caption2).foregroundColor(gray)
            }
            Toggle("가상 페달 모드 (주차 테스트)", isOn: $s.virtualPedal)
                .font(.subheadline)
                .foregroundColor(.white)
        }
        .padding(14)
        .background(card)
        .cornerRadius(14)
    }

    private var mixerSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            slider("볼륨", $s.volume, 0, 1)
            slider("톤 (높을수록 밝게)", $s.tone, 0, 1)
            slider("저음", $s.bass, 0, 1)
            slider("공간감 (리버브)", $s.reverb, 0, 1)
            if !s.useTransmission {
                slider("속도당 회전수 (낮추면 저음)", $s.gearFeel, 0.5, 2.0)
            }
            slider("팝 · 크래클 양", $s.pops, 0, 2)
            sliderCommit("배기음 외 소음 (흡기·기계음) — 0 이 가장 깔끔",
                         $s.noise, 0, 1) { c.reloadPack() }
            Text("소음 양을 바꾸면 사운드를 다시 만듭니다 (1초쯤).")
                .font(.caption2).foregroundColor(gray)
        }
        .padding(14)
        .background(card)
        .cornerRadius(14)
    }

    private var engineList: some View {
        VStack(alignment: .leading, spacing: 10) {
            label("엔진")
            ForEach(engineCategories, id: \.self) { cat in
                Text(cat).font(.caption).foregroundColor(gray).padding(.top, 4)
                ForEach(ENGINES.filter { $0.cat == cat }) { e in
                    row(id: e.id, name: e.name,
                        sub: "\(e.desc) · 레드존 \(Int(e.red))rpm · \(e.gears.count)단")
                }
            }
        }
        .padding(14)
        .background(card)
        .cornerRadius(14)
    }

    private var customSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            label("내 사운드")
            ForEach(sounds.items) { item in
                row(id: item.id, name: item.name,
                    sub: "업로드한 녹음 · 기준 \(Int(item.baseRpm))rpm · 레드존 \(Int(item.redline))rpm")
            }
            Button(action: { showImporter = true }) {
                Text("+ 사운드 파일 추가 (녹음·MP3 등)")
                    .font(.subheadline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color(red: 0.11, green: 0.12, blue: 0.15))
                    .foregroundColor(.white)
                    .cornerRadius(10)
            }
            if case .custom(let item) = c.currentItem {
                customEditor(item)
            }
        }
        .padding(14)
        .background(card)
        .cornerRadius(14)
    }

    private func customEditor(_ item: CustomSoundItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            label("내 사운드 설정")
            TextField("이름", text: Binding(
                get: { item.name },
                set: { v in
                    var it = item
                    it.name = v.isEmpty ? item.name : v
                    sounds.update(it)
                }))
                .textFieldStyle(.roundedBorder)
            slider("녹음된 rpm: \(Int(item.baseRpm))", Binding(
                get: { item.baseRpm },
                set: { v in
                    var it = item; it.baseRpm = (v / 100).rounded() * 100
                    sounds.update(it); c.reloadPack()
                }), 800, 7000)
            slider("레드존: \(Int(item.redline))rpm", Binding(
                get: { item.redline },
                set: { v in
                    var it = item; it.redline = (v / 100).rounded() * 100
                    sounds.update(it); c.reloadPack()
                }), 4000, 9500)
            Button(action: {
                let wasCurrent = c.currentItem.id == item.id
                sounds.delete(item)
                if wasCurrent {
                    if c.running { c.stop() }
                    c.select(ENGINES[0].id)
                }
            }) {
                Text("이 사운드 삭제")
                    .font(.subheadline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(accent.opacity(0.2))
                    .foregroundColor(accent)
                    .cornerRadius(10)
            }
        }
        .padding(.top, 6)
    }

    private var outputSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            label("출력")
            Picker("재생 방식", selection: $s.lowLatency) {
                Text("안정 (끊김 방지)").tag(false)
                Text("저지연").tag(true)
            }
            .pickerStyle(.segmented)
            .onChange(of: s.lowLatency) { _ in c.restartAudioIfRunning() }

            Picker("샘플레이트", selection: $s.rate) {
                Text("자동").tag(0.0)
                Text("44.1kHz").tag(44100.0)
                Text("48kHz").tag(48000.0)
            }
            .pickerStyle(.segmented)
            .onChange(of: s.rate) { _ in c.restartAudioIfRunning() }

            Text("CarPlay 연결 시에는 버퍼를 자동으로 더 크게 잡고, 차가 정한 샘플레이트를 그대로 씁니다.")
                .font(.caption2).foregroundColor(gray)
            slider("계기판 보정 (\(Int((s.speedScale - 1) * 100 + 0.5))%)", $s.speedScale, 0.9, 1.15)
            Text("GPS 는 실제 속도, 자동차 계기판은 보통 2~5% 높게 나옵니다. 계기판과 맞추려면 올리세요.")
                .font(.caption2).foregroundColor(gray)
            Toggle("음악과 함께 재생 (배기음 겹치기)", isOn: $s.mixWithOthers)
                .font(.subheadline).foregroundColor(.white)
                .onChange(of: s.mixWithOthers) { _ in c.restartAudioIfRunning() }
        }
        .padding(14)
        .background(card)
        .cornerRadius(14)
    }

    private var busyOverlay: some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView()
                Text(c.busyMessage).font(.footnote).foregroundColor(.white)
            }
            .padding(24)
            .background(card)
            .cornerRadius(14)
        }
    }

    // MARK: 작은 조각

    private func label(_ t: String) -> some View {
        Text(t).font(.subheadline.weight(.semibold)).foregroundColor(.white)
    }

    private func slider(_ t: String, _ v: Binding<Double>, _ lo: Double, _ hi: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(t).font(.caption).foregroundColor(gray)
            Slider(value: v, in: lo...hi)
                .tint(Color(red: 0.04, green: 0.52, blue: 1))
        }
    }

    /// 손을 뗀 뒤에만 반영되는 슬라이더 (사운드 재생성이 필요한 값)
    private func sliderCommit(_ t: String, _ v: Binding<Double>, _ lo: Double, _ hi: Double,
                              _ commit: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(t).font(.caption).foregroundColor(gray)
            Slider(value: v, in: lo...hi, onEditingChanged: { editing in
                if !editing { commit() }
            })
            .tint(Color(red: 0.04, green: 0.52, blue: 1))
        }
    }

    private func row(id: String, name: String, sub: String) -> some View {
        Button(action: { c.select(id) }) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.subheadline).foregroundColor(.white)
                    Text(sub).font(.caption2).foregroundColor(gray)
                        .multilineTextAlignment(.leading)
                }
                Spacer()
                if c.currentItem.id == id {
                    Image(systemName: "checkmark.circle.fill").foregroundColor(accent)
                }
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 10)
            .background(c.currentItem.id == id
                        ? Color(red: 0.15, green: 0.16, blue: 0.19)
                        : Color.clear)
            .cornerRadius(10)
        }
    }
}
