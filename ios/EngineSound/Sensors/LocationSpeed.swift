//  LocationSpeed.swift
//  web/src/app.js 의 GPS 처리 이식.
//  - 0.8 m/s 미만은 0 (정차 중 떨림 제거)
//  - 측정 간 변화 5 m/s² 초과는 제한 (비현실적인 튐)
//  - 속도값이 없을 때만 위치 차이로 계산 (정확도 25m 미만일 때만)

import Foundation
import CoreLocation

final class LocationSpeed: NSObject, CLLocationManagerDelegate {

    /// (속도 m/s, 측정 간격 초) 를 받는다
    var onSpeed: ((Double, Double) -> Void)?

    private(set) var errorText = ""
    private(set) var accuracy: Double = 0
    private(set) var interval: Double = 0
    private(set) var source = ""
    private(set) var lastUpdate: Double = 0
    private(set) var authDenied = false

    private let lm = CLLocationManager()
    private var prev: CLLocation?
    private var sent: Double = 0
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
        sent = 0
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

        var v: Double? = loc.speed >= 0 ? loc.speed : nil
        if v == nil, let p = prev, loc.horizontalAccuracy < 25 {
            // 속도값이 없을 때만 위치 차이로 계산
            let dt = loc.timestamp.timeIntervalSince(p.timestamp)
            if dt > 0.5 {
                v = loc.distance(from: p) / dt
                source = "위치계산"
            }
        }
        prev = loc

        guard var speed = v, speed.isFinite else { return }
        let now = CACurrentMediaTimeShim()
        if speed < 0.8 { speed = 0 }                                  // 정차 중 GPS 떨림 제거
        let iv = lastTime > 0 ? min(max(now - lastTime, 0.3), 2.5) : 1.0
        let maxDv = 5 * iv                                            // 5 m/s² 제한
        speed = min(max(speed, sent - maxDv), sent + maxDv)
        sent = max(0, speed)
        onSpeed?(sent, iv)
        lastTime = now
        lastUpdate = now
        errorText = ""
        interval = iv
    }
}
