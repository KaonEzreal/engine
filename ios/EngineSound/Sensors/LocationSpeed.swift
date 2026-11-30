//  LocationSpeed.swift
//  web/src/app.js 의 GPS 처리 이식.
//  - 0.8 m/s 미만은 0 (정차 중 떨림 제거)
//  - 측정 간 변화 5 m/s² 초과는 제한 (비현실적인 튐)
//  - 속도값이 없을 때만 위치 차이로 계산 (정확도 25m 미만일 때만)

import Foundation
import CoreLocation

final class LocationSpeed: NSObject, CLLocationManagerDelegate {

    /// (속도 m/s, 속도오차 σ m/s, 측정 시점부터 지난 시간 초) 를 받는다
    var onSpeed: ((Double, Double, Double) -> Void)?

    private(set) var errorText = ""
    private(set) var accuracy: Double = 0
    private(set) var interval: Double = 0
    private(set) var source = ""
    private(set) var lastUpdate: Double = 0
    private(set) var authDenied = false
    /// 마지막 GPS 원값과 그 오차 (진단 표시용)
    private(set) var rawSpeed: Double = 0
    private(set) var speedSigma: Double = 0

    private let lm = CLLocationManager()
    private var prev: CLLocation?
    private var lastTime: Double = 0
    private var started = false

    override init() {
        super.init()
        lm.delegate = self
        lm.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        lm.activityType = .automotiveNavigation
        lm.pausesLocationUpdatesAutomatically = false
        lm.distanceFilter = kCLDistanceFilterNone
    }

    func requestAuthorization() {
        // 백그라운드에서도 속도를 받으려면 '항상' 권한이 필요
        switch lm.authorizationStatus {
        case .notDetermined:
            lm.requestWhenInUseAuthorization()
        case .authorizedWhenInUse:
            lm.requestAlwaysAuthorization()
        default:
            break
        }
    }

    func start() {
        guard !started else { return }
        started = true
        requestAuthorization()
        let st = lm.authorizationStatus
        if st == .authorizedAlways || st == .authorizedWhenInUse {
            if st == .authorizedAlways { lm.allowsBackgroundLocationUpdates = true }
        }
        lm.startUpdatingLocation()
    }

    func stop() {
        guard started else { return }
        started = false
        lm.stopUpdatingLocation()
        lm.allowsBackgroundLocationUpdates = false
        prev = nil
        lastTime = 0
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .denied, .restricted:
            authDenied = true
            errorText = "위치 권한 거부됨"
        case .authorizedAlways:
            authDenied = false
            errorText = ""
            if started { manager.allowsBackgroundLocationUpdates = true }
        case .authorizedWhenInUse:
            authDenied = false
            errorText = ""
            manager.requestAlwaysAuthorization()
        default:
            break
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if let e = error as? CLError, e.code == .denied {
            errorText = "위치 권한 거부됨"
        } else {
            errorText = "GPS 오류"
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        accuracy = max(loc.horizontalAccuracy, 0)
        source = "GPS"

        // 아이폰의 speed 는 위성 도플러 값이라 위치 차분보다 훨씬 정확하다.
        // speedAccuracy(1σ)를 같이 받아 융합기에서 가중치로 쓴다.
        var v: Double? = loc.speed >= 0 ? loc.speed : nil
        var sigma = loc.speedAccuracy >= 0 ? max(loc.speedAccuracy, 0.15) : 1.2
        if v == nil, let p = prev, loc.horizontalAccuracy < 25 {
            // 속도값이 없을 때만 위치 차이로 계산 (오차가 크므로 σ 를 크게)
            let dt = loc.timestamp.timeIntervalSince(p.timestamp)
            if dt > 0.5 {
                v = loc.distance(from: p) / dt
                sigma = max(loc.horizontalAccuracy / dt, 1.5)
                source = "위치계산"
            }
        }
        prev = loc

        guard let speed = v, speed.isFinite else { return }
        let now = CACurrentMediaTimeShim()
        // 측정 시점부터 지난 시간 → 오래된 측정은 융합기가 덜 믿는다
        let age = max(0, min(-loc.timestamp.timeIntervalSinceNow, 3))
        let iv = lastTime > 0 ? min(max(now - lastTime, 0.2), 3.0) : 1.0

        rawSpeed = max(0, speed)
        speedSigma = sigma
        // 데드존·슬루 제한은 두지 않는다. 그런 인위적 가공이 오히려 실제 속도와 멀어지게 한다.
        onSpeed?(rawSpeed, sigma, age)
        lastTime = now
        lastUpdate = now
        errorText = ""
        interval = iv
    }
}
