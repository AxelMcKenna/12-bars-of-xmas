import CoreLocation
import UIKit

@MainActor
final class LocationSharing: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var permission: CheckedContinuation<Bool,Never>?
    private var deadline: Date?
    private var expiry: Task<Void,Never>?
    private var last: CLLocation?
    private var submittedAt: Date?
    private var requestedAlways = false
    private var send: ((CLLocation) -> Void)?
    private var running = false
    private var background = false

    override init() {
        super.init()
        manager.delegate = self
        manager.activityType = .fitness
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        manager.distanceFilter = 15
        manager.pausesLocationUpdatesAutomatically = true
        manager.showsBackgroundLocationIndicator = true
    }

    func authorize() async -> Bool {
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse: return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                permission?.resume(returning:false)
                permission = continuation
                manager.requestWhenInUseAuthorization()
            }
        default: return false
        }
    }
    func requestBackground() {
        if manager.authorizationStatus == .authorizedWhenInUse && !requestedAlways {
            requestedAlways = true
            manager.requestAlwaysAuthorization()
        }
    }

    func configure(until: Date, background: Bool, send: @escaping (CLLocation) -> Void) {
        guard until > .now, manager.authorizationStatus == .authorizedAlways || manager.authorizationStatus == .authorizedWhenInUse else {
            stop(); return
        }
        self.send = send
        if deadline != until {
            expiry?.cancel()
            deadline = until
            expiry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(0,until.timeIntervalSinceNow)))
                if !Task.isCancelled { self?.stop() }
            }
        }
        if running && self.background == background { return }
        self.background = background
        manager.allowsBackgroundLocationUpdates = background
        running = true
        manager.startUpdatingLocation()
    }

    func stop() {
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        expiry?.cancel()
        expiry = nil; deadline = nil; send = nil; last = nil; submittedAt = nil
        running = false
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let state = manager.authorizationStatus
        if state != .notDetermined {
            permission?.resume(returning:state == .authorizedAlways || state == .authorizedWhenInUse)
            permission = nil
        }
        if state == .denied || state == .restricted { stop() }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations updates: [CLLocation]) {
        let now = Date()
        guard let deadline, now < deadline else { stop(); return }
        guard let point = updates.last, point.horizontalAccuracy >= 0, point.horizontalAccuracy <= 100_000,
              abs(point.timestamp.timeIntervalSince(now)) < 60 else { return }
        if let last, let submittedAt {
            let seconds = now.timeIntervalSince(submittedAt)
            if seconds < 15 || (seconds < 55 && point.distance(from: last) < 14) { return }
        }
        last = point
        submittedAt = now
        send?(point)
    }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if (error as? CLError)?.code == .denied { stop() }
    }
}
