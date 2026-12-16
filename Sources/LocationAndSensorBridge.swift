import CoreLocation
import Foundation
import UIKit
import WebKit

final class LocationAndSensorBridge: NSObject, CLLocationManagerDelegate {
    static let shared = LocationAndSensorBridge()

    private let manager = CLLocationManager()
    private weak var webView: WKWebView?

    private var lastLocation: CLLocation?
    private var lastHeadingDeg: Double = -1
    private var isInBackground = false
    private var isPowerSaver = false
    private var lastForegroundPushAt: TimeInterval = 0
    private var lastBackgroundPushAt: TimeInterval = 0
    private var started = false
    private var isStill = false
    private var moveAnchor: CLLocation?
    private var lastMoveAt: TimeInterval = 0

    private override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = kCLDistanceFilterNone
        manager.activityType = .fitness
        manager.pausesLocationUpdatesAutomatically = false
        manager.headingFilter = 4.0

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(onBatteryChanged),
            name: UIDevice.batteryLevelDidChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(onBatteryChanged),
            name: UIDevice.batteryStateDidChangeNotification,
            object: nil
        )
    }

    func attach(webView: WKWebView) {
        self.webView = webView
    }

    func start() {
        guard !started else { return }
        started = true
        checkAuthorizationAndRun()
    }

    func setBackgroundState(_ background: Bool) {
        isInBackground = background
        updateAccuracyMode()
        if background, let loc = lastLocation {
            lastBackgroundPushAt = Date().timeIntervalSince1970
            BackgroundFirebaseSync.shared.pushPlayerLocation(
                location: loc,
                headingDeg: lastHeadingDeg,
                batteryPct: currentBatteryPct()
            )
        } else if !background {
            pushCurrentLocationToWeb()
            pushBatteryToWeb()
        }
    }

    func setPowerSaver(_ saver: Bool) {
        isPowerSaver = saver
        updateAccuracyMode()
    }

    private func updateAccuracyMode() {
        if isPowerSaver || isInBackground || isStill {
            manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
            manager.distanceFilter = isStill && !isInBackground ? 8.0 : 4.0
        } else {
            manager.desiredAccuracy = kCLLocationAccuracyBest
            manager.distanceFilter = kCLDistanceFilterNone
        }
    }

    private func checkAuthorizationAndRun() {
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            if let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String],
               modes.contains("location") {
                manager.allowsBackgroundLocationUpdates = true
                manager.showsBackgroundLocationIndicator = true
            }
            manager.startUpdatingLocation()
            if CLLocationManager.headingAvailable() {
                manager.startUpdatingHeading()
            }
        case .denied, .restricted:
            sendGeoErrorToWeb(code: 1, message: "Location permission denied in iOS Settings")
        @unknown default:
            break
        }
    }

    func currentBatteryPct() -> Int {
        let level = UIDevice.current.batteryLevel
        guard level >= 0 else { return -1 }
        return Int((level * 100.0).rounded())
    }

    @objc private func onBatteryChanged() {
        pushBatteryToWeb()
    }

    func pushBatteryToWeb() {
        let level = UIDevice.current.batteryLevel
        guard level >= 0 else { return }
        let charging = UIDevice.current.batteryState == .charging || UIDevice.current.batteryState == .full
        let js = String(format: "window.__ltNativeBattery && window.__ltNativeBattery(%.3f, %@);", level, charging ? "true" : "false")
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    func pushCurrentLocationToWeb() {
        guard let loc = lastLocation ?? manager.location else { return }
        lastLocation = loc
        sendLocationToWeb(loc)
    }

    // MARK: - CLLocationManagerDelegate

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        checkAuthorizationAndRun()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last, loc.horizontalAccuracy >= 0 else { return }
        lastLocation = loc
        if loc.course >= 0 && lastHeadingDeg < 0 {
            lastHeadingDeg = loc.course
        }

        let now = Date().timeIntervalSince1970
        // Battery: 30 s on the same spot asks the GPS less; 8 m of movement restores it.
        if let anchor = moveAnchor, loc.distance(from: anchor) < 8.0 {
            if !isStill && now - lastMoveAt > 30 {
                isStill = true
                updateAccuracyMode()
            }
        } else {
            moveAnchor = loc
            lastMoveAt = now
            if isStill {
                isStill = false
                updateAccuracyMode()
            }
        }
        if isInBackground {
            // In background JS timers pause; send directly to Firebase every ~8 seconds.
            if now - lastBackgroundPushAt >= 7.5 {
                lastBackgroundPushAt = now
                BackgroundFirebaseSync.shared.pushPlayerLocation(
                    location: loc,
                    headingDeg: lastHeadingDeg,
                    batteryPct: currentBatteryPct()
                )
            }
        } else {
            let minInterval: TimeInterval = isPowerSaver ? 7.5 : 0.8
            if now - lastForegroundPushAt >= minInterval {
                lastForegroundPushAt = now
                sendLocationToWeb(loc)
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        guard newHeading.headingAccuracy >= 0 else { return }
        let deg = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        guard deg >= 0 else { return }
        lastHeadingDeg = deg

        guard !isInBackground else { return }
        let js = String(format: "window.__ltNativeHeading && window.__ltNativeHeading(%.1f);", deg)
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if let clErr = error as? CLError, clErr.code == .denied {
            sendGeoErrorToWeb(code: 1, message: "Location denied")
        }
    }

    private func sendLocationToWeb(_ loc: CLLocation) {
        let heading = lastHeadingDeg >= 0 ? lastHeadingDeg : loc.course
        let tsMs = Int64(loc.timestamp.timeIntervalSince1970 * 1000.0)
        let js = String(
            format: "window.__ltNativeGeoFix && window.__ltNativeGeoFix(%.7f, %.7f, %.1f, %.1f, %.1f, %.2f, %lld);",
            loc.coordinate.latitude,
            loc.coordinate.longitude,
            max(loc.horizontalAccuracy, 1.0),
            loc.altitude,
            heading,
            loc.speed,
            tsMs
        )
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    private func sendGeoErrorToWeb(code: Int, message: String) {
        let safeMsg = message.replacingOccurrences(of: "'", with: "")
        let js = "window.__ltNativeGeoError && window.__ltNativeGeoError(\(code), '\(safeMsg)');"
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }
}
