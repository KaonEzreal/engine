# 엔진 사운드 앱 — Claude Code 인수인계

claude.ai 채팅에서 진행하던 작업을 이어받는다. 끝까지 읽고 시작할 것.

## 사용자
- 전태민. 장비 제조사 엔터프라이즈 AP 검증팀 엔지니어. 개발 경험 있음(Python 위주).
- 기기: **iPhone (무선 CarPlay 차량)** + **Windows PC**. **Mac 없음.**
- 용도: **본인 혼자 사용**(배포 안 함). **무료 Apple ID** 사용(유료 개발자 계정 없음).
- 응답은 한국어. 사용자가 직접 해야 하는 단계는 짧고 구체적으로 안내.

## 앱 개요
주행 속도에 맞춰 가상 변속기를 돌리고(업/다운시프트·블립·감속 팝), 엔진/배기음을 차 스피커로 재생.
- 엔진 18종 **직접 합성**(외부 녹음 없음, 브랜드·모델명 사용 안 함)
- 사용자 녹음 업로드('내 사운드') → **사운드 변경 가능**(필수 요구사항)
- UI: 타코미터 게이지(rpm·속도·기어·스로틀), 카테고리별 엔진 목록, 볼륨/톤/저음/팝 양, 변속 성향(컴포트/노멀/스포츠), 가상 페달 모드(주차 테스트용)

## 지금까지의 경과 (중요)
1. 네이티브 초안 → Mac이 없어 iOS 빌드 불가로 보류 (`reference/ios_prototype/`, 검증 안 됨, 참고만)
2. **웹앱**으로 전환 (`index.html`, GitHub Pages `https://kaonezreal.github.io/engine/`), v1→v5
   - v3: 엔진 연산을 AudioWorklet(오디오 스레드)로 이동
   - v4: GPS 잡음으로 1초마다 감속 오판하던 문제 제거(히스테리시스), 시동 시 AudioContext 재생성, 진단 표시
   - v5: 출력 방식 선택(저지연 / 미디어 경로 MediaStream→audio / 안정), 샘플레이트 선택, 가속도센서+GPS 융합(RLS로 거치 방향 자동 학습), GPS 데드레커닝
3. **결과: 폰 스피커는 끊김 없음(가상 페달 포함). 무선 CarPlay로 재생하면 심하게 끊김.**
   화면 켜짐·앱 전면 상태, 출력 방식 ②(미디어 경로)도 끊김.
   → **Safari 실시간 웹오디오 → 무선 CarPlay 경로의 한계**로 판단. 웹으로 더 고치지 말 것.
4. 결정: **네이티브 iOS 앱**. 설치는 **SideStore + 무료 Apple ID** (SideStore 최초 설치에 PC 1회 필요 → 사용자 PC 있음)

## 이번 작업 목표
1. `ios/` 에 **SwiftUI + AVAudioEngine** 네이티브 앱
   - `web/src/synth.js`(엔진 합성: 점화 펄스 → 배기관 빗살 공명 → 차체 공명 → 머플러 → 포화, 스테레오, 원형 처리로 이음매 없는 루프),
     `web/src/worklet.js`(가상 변속기, rpm 크로스페이드·피치, 변속음/팝, GPS 예측, 센서 융합),
     `web/src/imu.js`(가속도센서 방향 RLS 학습)를 **Swift로 이식**. 소리·동작이 웹앱과 같아야 함.
   - 오디오: AVAudioSession `.playback`(설정에서 `.mixWithOthers` 선택 가능), `AVAudioSourceNode` 렌더 콜백에서 직접 믹스 → 끊김 없는 연속 재생. 렌더 콜백에서 메모리 할당·락 금지.
   - 센서: CoreLocation(속도, 백그라운드 업데이트) + CoreMotion(userAcceleration)
   - Info.plist: `UIBackgroundModes` = audio, location / 위치 권한 문구 / `NSMotionUsageDescription`
   - **CarPlay entitlement 사용 금지**(무료 계정 불가). 일반 오디오로 CarPlay 스피커에 나가면 됨.
     MPNowPlayingInfoCenter + MPRemoteCommandCenter(재생/정지, 이전/다음 = 엔진 변경) 포함.
   - 무료 계정 서명에서 막히는 capability(푸시, iCloud, App Groups 등) 금지
   - 내 사운드: UIDocumentPicker로 오디오 가져오기 → 앱 Documents에 저장
   - 설정(엔진, 볼륨 등)은 UserDefaults로 저장
2. **GitHub Actions(macos 러너)로 서명 없는 IPA 빌드**
   - 프로젝트 파일은 손으로 쓴 pbxproj 대신 **XcodeGen(`ios/project.yml`)** 으로 러너에서 생성(`brew install xcodegen`)
   - `xcodebuild ... -sdk iphoneos -configuration Release CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build`
     → `Payload/EngineSound.app` zip → `EngineSound.ipa` 를 Artifact + GitHub Release(최신 태그) 로 업로드
   - 실패 시 `gh run view --log-failed` 로 로그 확인 → 수정 → 재실행. **성공할 때까지 반복.**
3. 완료 후 사용자 안내: IPA 받는 법 → SideStore 설치(PC: iTunes + iloader, 폰: LocalDevVPN) → SideStore로 IPA 설치 → 권한 허용(위치 '항상', 동작 및 피트니스) → 주차 상태 가상 페달 테스트 → 무선 CarPlay 테스트

## 저장소 구조
- `index.html` : 배포 중인 웹앱 v5 (GitHub Pages). **삭제·덮어쓰기 금지** (웹 수정 시 `python web/build_web.py`로 재생성)
- `web/src/` : 웹앱 소스(분리본), `test.html` = CarPlay 재생 방식 비교 테스트
- `reference/ios_prototype/` : 초기 iOS 초안(검증 안 됨)

## 검증된 수치 (웹앱 기준)
- 변속점(노멀): 업 = 레드존 × (0.40 + 0.52×스로틀), 다운 = 레드존 × 0.25. 컴포트 0.33/0.72/0.20, 스포츠 0.55/0.97/0.33
- 변속 쿨다운 0.5s(센서·가상) / 1.2s(GPS만). 킥다운: 스로틀 > 0.8 이고 rpm < 레드존 50%
- 스로틀 = 가속도 / 2.5~3 m/s² (0~1). 오버런 히스테리시스: 진입 < -0.6~-0.7, 해제 > -0.2~-0.25 m/s²
- 출발 클러치 슬립: 1단·6 m/s 미만에서 idle + 스로틀×레드존×0.35 로 서서히 수렴
- GPS: 0.8 m/s 미만 = 0, 측정 간 변화 5 m/s² 초과 제한, 예측 = 마지막 값 + 추정가속도 × 경과시간(최대 1.5s)
- 센서 융합: 속도 += 센서가속도·dt, GPS 예측값으로 1.2s 시정수 보정. 학습 완료 = 유의미한 가감속 4회 + 오차 < 분산의 50%

## 현재 상태 (2026-11-30)
네이티브 iOS 앱과 IPA 빌드까지 완료. 빌드는 성공했으나 **실기기 동작은 아직 검증 안 됨**(Mac·기기 없음).

- `ios/` : SwiftUI + AVAudioEngine 앱
  - `Audio/Synth.swift`, `SynthRender.swift`, `Engines.swift` : `web/src/synth.js` 이식(난수·연산 순서 동일)
  - `Audio/EngineProcessor.swift` : `web/src/worklet.js` 이식. AVAudioSourceNode 렌더 콜백에서 직접 믹스
    (할당·락 없음. 팩 교체는 `active=false` 로 내린 뒤, 센서/GPS 값은 단일 슬롯+플래그로 전달)
  - `Audio/AudioOutput.swift` : 세션(.playback, mixWithOthers 선택) + 그래프
    (EQ 저역=톤 / 로우셸프 140Hz=저음 → 리버브 smallRoom wet18 → PeakLimiter → 믹서)
  - `Sensors/MotionIMU.swift` : `web/src/imu.js` 이식. CoreMotion userAcceleration(G) × 9.80665
  - `Sensors/LocationSpeed.swift` : GPS 필터(0.8 m/s 하한, 5 m/s² 제한, 위치차 보조) 동일
  - `Audio/NowPlaying.swift` : MPNowPlayingInfoCenter + 리모트(재생/정지, 이전·다음 = 엔진 변경)
  - entitlement 파일 없음(무료 계정 서명 가능). CarPlay entitlement 미사용
- `ios/project.yml` : XcodeGen 스펙(러너에서 생성). 번들 ID `com.kaonezreal.enginesound`, 최소 iOS 16.0
- `.github/workflows/ios.yml` : macos-15 + xcodegen + 서명 없는 Release 빌드 → `EngineSound.ipa`
  → Artifact + Release(`build-<run_number>`, latest). 첫 성공: build-2 (IPA 약 197KB)
- 웹앱과 다른 점(의도적): 리버브는 생성 IR 대신 `.smallRoom` 프리셋, 컴프레서 대신 PeakLimiter

### 끊김 방지 설계 (중요 — 되돌리지 말 것)
- **사운드는 항상 44.1kHz 로 만든다**(`Synth.packRate`). 출력 SR 차이는 재생 시 `proc.srRatio` 로 보정.
  → CarPlay 연결로 48k 가 되어도 팩을 다시 만들지 않으므로 무음 구간이 없다.
- 차량·블루투스·AirPlay 출력(`needsBigBuffer`)은 IO 버퍼를 23ms(저지연) / 46ms(안정)로 키우고,
  차가 정한 샘플레이트를 그대로 쓴다(리샘플링 금지). 폰 스피커는 5ms / 23ms.
- 기본값: 안정 버퍼(`lowLatency=false`), `mixWithOthers=true`(음악 위에 배기음).
- 팩 교체는 `active=false` 후 `idleAcks` 변화를 확인한 뒤에만(렌더 중 교체 금지).
  엔진 변경 시 빌드가 끝날 때까지 기존 팩이 계속 재생된다.
- 라우트 `routeConfigurationChange` 는 출력/지연 등급이 실제로 바뀐 경우만 재구성(매번 하면 공백 발생).
- 1초 워치독: 엔진 정지 또는 `renderedFrames` 정체 시 세션·그래프 복구. 인터럽션 중 금지, 3초 쿨다운.
  복구 횟수는 진단줄에 '복구 N회'로 표시된다.
- 팩 빌드는 레이어별 독립 난수로 `DispatchQueue.concurrentPerform` 병렬 처리. 캐시는 최근 2개만(1개 10MB+).

### 사운드 현실감 (웹앱 v5 대비 변경됨)
루프 1.7s, rpm 격자 비 1.32(촘촘), 연소 시점 지터 ±1ms, 차체 공명 2번째 피크(res×2.1),
흡기 로어(노이즈 bp 180+rel×700 / 900+rel×600), 밸브트레인 소음(hp3.2k~lp7k).
→ **웹앱과 소리가 같지 않다**(의도적). 더 두텁고 덜 금속적.

### 실차 테스트 1회차 피드백 반영 (build-6, build-7)
- 변속음(업/다운시프트)이 어색하다 → **가상 변속기 토글, 기본 꺼짐**(`useTransmission=false`).
  꺼면 rpm = idle + (red×0.93 - idle) × clamp(0.34×(v/vmax)^0.6 + 0.78×스로틀), 상승 0.18s / 하강 0.33s,
  오버런 시 -18%. 변속음·블립·레브컷 없음, 게이지는 'D' 표시.
- 배기음 외 노이즈가 많다 → **노이즈 양 설정, 기본 0**. 0 이면 숨소리·흡기 로어·기계음을 만들지 않고,
  rasp 도 40% 로 줄인다(`0.4 + 0.6×noise`). 팩 캐시 키에 노이즈 양 포함 → 슬라이더 놓을 때만 재생성.
- **리버브 슬라이더**(0~1 → wetDryMix 0~45), 그래프 재생성 후에도 유지. 저음 기본값 0.5→0.62.

### 실차 테스트 2회차 피드백 반영 (build-8 ~ build-10)
사용자 평: "너무 고음이 많다", "공회전에 엑셀 밟는 헛바퀴 소리 같다", "저음이 더 필요".

1. **원인: 변속 없는 모드의 rpm 공식이 스로틀 지배적**(0.78×스로틀)이어서 속도와 무관하게 rpm 이 치솟았다.
   → 속도 지배로 변경: `x = (v/vmax)^0.9 × (0.82 + 0.18×스로틀) + 0.10×스로틀`, 목표 = idle + (red×0.88 - idle)×x.
   상승 0.22s / 하강 0.40s. **스로틀은 거드는 역할만** (정지 중 rpm 치솟음 방지).
   `gearFeel`(0.5~2.0, 설정 '속도당 회전수')로 vn 을 스케일 → 사용자가 귀로 맞춘다.
2. **고음 원인 3개 제거**: 점화 펄스 폭 0.32/4.2ms → 0.38/6.0ms(넓고 부드럽게),
   차체 2차 공명 0.35 → 0.12, 머플러 컷오프 배수 1.6 → 1.15. 기본 톤 0.6→0.45, 저음 0.5→0.72.
3. **배기 음색(voicing) 단계 추가**(머플러 뒤): 저역 셸프(lp 120Hz, 0.9+0.3×터보)
   + 그로울 공명(bp res×1.35, Q1.1, 0.5) − honk 딥(bp min(res×5.5,1400), Q1.4, 0.35).
   실제 배기 스펙트럼 형태(저역 강세 + 콜렉터 공명 + 머플러 흡음 딥)를 모사.
4. **부등장 헤더**: 뱅크당 길이 다른 관 2개 합성 (res×0.55 와 ×1.13 배, 0.74 : 0.40) → 단일 빗살의 금속성 제거.
5. **터보 특성**: 터빈이 고차 성분을 흡수 → 컷오프 ×(1-0.22×turbo), rasp ×(1-0.3×turbo), 저역 셸프 증가.
6. **엔진 2종 추가**: `v6_na`(V6 자연흡기), `v12_tt`(V12 트윈터보) → 총 20종.

### 주행 모드별 변속 스케줄 (가상 변속기 ON)
`shiftProfiles` (에코/노말/스포츠). **변속 rpm 을 정하면 기어비가 변속 속도를 결정**하는 구조
(실제 자동변속기와 같은 방식). UI 에 해당 엔진의 변속 속도(km/h)를 계산해 표시한다.

| | 업 rpm(저부하→전부하) | 다운 | 쿨다운 | 컷 | 변속음 | 블립 | 변속후 τ | 업시프트 팝 | 감속팝 |
|---|---|---|---|---|---|---|---|---|---|
| 에코 | 0.28 → 0.62 ×red | 0.18 | 0.8s | 0.25/0.10s | 0.45 | 없음 | 0.30 | 0 | ×0.3 |
| 노말 | 0.36 → 0.80 | 0.24 | 0.6s | 0.60/0.13s | 0.85 | 0.6 | 0.18 | 0.25 | ×1.0 |
| 스포츠 | 0.50 → 0.97 | 0.34 | 0.4s | 1.00/0.18s | 1.15 | 1.0 | 0.09 | 0.8 | ×1.7 |

- **변속음 피치를 변속 시점 rpm 에 맞춘다**: 업 `rate = rpm/(red×0.82)`, 블립 `rate = rpm/(red×0.55)`, 0.35~1.6 클램프.
  (고정 피치로 틀면 에코 모드에서도 레이싱 변속음이 난다)
- GPS 만 쓸 때는 쿨다운을 최소 1.2s 로 (측정이 느려 오판)

### 속도 정확도 (build-10 이후) — 칼만 융합
사용자 요구: "GPS 오차 없이 실제 차 속도와 거의 똑같게".

- **iPhone 의 `CLLocation.speed` 는 위성 도플러 값**이라 위치 차분보다 훨씬 정확하다(보통 ±0.1~0.5 m/s).
  `speedAccuracy`(1σ)도 함께 주는데 이전 코드는 둘 다 버리고 있었다.
- **제거한 인위적 가공**(이게 실제 속도와 멀어지게 만들던 원인):
  0.8 m/s 데드존 → 0.35 m/s(융합기 내부), 5 m/s² 슬루 제한 → 삭제(칼만 게이트로 대체).
- `Sensors/SpeedFusion.swift`: 2상태 칼만 필터. 상태 x = [속도 v, 가속도계 바이어스 b].
  - 예측(50Hz, 센서): `v += (a - b)·dt`, F = [[1,-dt],[0,1]], Q = (qv 0.8, qb 0.002)
  - 관측(GPS): R = σ² 이고 **σ 를 측정 지연(age)으로 부풀린다** `σ² + (0.8·age)²` → 늦게 온 값은 덜 믿는다
  - 이상치 게이트: |잔차| > max(3√(P+R), 4) 면 버리지 않고 R×9
  - 정차 검출: GPS 0 이 2회 연속 + |a|<0.4 → v=0 강제 (센서 적분 드리프트 차단. 주차 중 rpm 상승 방지)
  - 센서가 없으면 GPS 차분으로 가속도를 추정해 외삽
- **오디오 쪽은 자체 데드레커닝을 하지 않는다.** 융합된 (v, a, good) 를 50Hz 로 받아 그대로 추종
  (`proc.pushSpeed`). 추종 시정수 0.10s(융합 양호) / 0.20s. 스로틀·오버런도 융합 가속도로 판정.
- GPS·CoreMotion·융합은 모두 `speedQueue` 직렬 큐에서 실행(경쟁 상태 방지). 설정값은 메인에서 캐시.
- **계기판 보정**(`speedScale`, 0.9~1.15, 기본 1.0): GPS 는 실제 속도, 자동차 계기판은 보통 2~5% 높다.
- 진단줄에 `GPS ○ / 적용 ○ km/h`, `σ`, `융합 ±`, `튐 N` 표시 → 계기판과 바로 비교 가능.

### 다음에 할 일
- 실기기 테스트: 유선/무선 CarPlay 끊김, 진단줄의 '복구 N회'(0이어야 정상), 버퍼 23↔46ms 비교
- 소리는 직접 들어보고 조정 필요: 흡기 로어 양(`indAmt`), 기계음(`mechAmt`), 리버브 `wetDryMix`
- 빌드: build-4 기준 IPA 약 209KB
