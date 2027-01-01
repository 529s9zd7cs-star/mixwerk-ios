import CoreLocation
import UIKit

/// Standort für die Web-App (ersetzt navigator.geolocation) und für laufende Routen im Hintergrund.
final class LocationService: NSObject, CLLocationManagerDelegate {
    struct Failure: Error { let code: Int; let text: String }
    private struct Request { let maxAge: TimeInterval; let done: (Result<CLLocation, Failure>) -> Void }

    private let manager = CLLocationManager()
    private var requests: [UUID: Request] = [:]
    private var watching = false
    private(set) var tripRunning = false
    private(set) var last: CLLocation?

    var onLocation: ((CLLocation) -> Void)?
    var onDenied: (() -> Void)?

    override init() {
        super.init()
        manager.delegate = self
        manager.activityType = .otherNavigation
        manager.pausesLocationUpdatesAutomatically = false
    }

    private var allowed: Bool {
        manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways
    }
    private var denied: Bool { manager.authorizationStatus == .denied || manager.authorizationStatus == .restricted }

    /// Wert für navigator.permissions.query
    var status: String { allowed ? "granted" : denied ? "denied" : "prompt" }

    func get(maxAge: TimeInterval, timeout: TimeInterval, done: @escaping (Result<CLLocation, Failure>) -> Void) {
        if denied { return done(.failure(Failure(code: 1, text: "Standort nicht freigegeben"))) }
        if allowed, let l = last ?? manager.location, -l.timestamp.timeIntervalSinceNow <= maxAge { return done(.success(l)) }
        let id = UUID()
        requests[id] = Request(maxAge: maxAge, done: done)
        // Die Zeit für die Rückfrage von iOS zählt nicht mit, deshalb startet die Uhr erst mit der Freigabe.
        pendingTimeouts[id] = timeout
        update()
    }
    private var pendingTimeouts: [UUID: TimeInterval] = [:]

    func watch(_ on: Bool) {
        watching = on
        if on, denied { onDenied?() }
        if on, allowed, let l = last, -l.timestamp.timeIntervalSinceNow < 5 { onLocation?(l) }
        update()
    }

    /// Während einer gestarteten Route mit Mitteilungen bleibt die App im Hintergrund wach.
    func trip(_ on: Bool) {
        tripRunning = on
        update()
    }

    private func update() {
        let needed = watching || !requests.isEmpty || (tripRunning && allowed)
        guard needed else {
            manager.allowsBackgroundLocationUpdates = false
            manager.stopUpdatingLocation()
            return
        }
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization(); return }
        guard allowed else { return }
        for (id, t) in pendingTimeouts {
            pendingTimeouts[id] = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + t) { [weak self] in
                guard let self, let r = self.requests.removeValue(forKey: id) else { return }
                r.done(.failure(Failure(code: 3, text: "Standort dauert zu lange")))
                self.update()
            }
        }
        let precise = watching || !requests.isEmpty
        manager.desiredAccuracy = precise ? kCLLocationAccuracyBest : kCLLocationAccuracyHundredMeters
        manager.allowsBackgroundLocationUpdates = tripRunning
        manager.showsBackgroundLocationIndicator = tripRunning
        manager.startUpdatingLocation()
    }

    func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        if denied {
            let open = requests
            requests = [:]
            pendingTimeouts = [:]
            open.values.forEach { $0.done(.failure(Failure(code: 1, text: "Standort nicht freigegeben"))) }
            if watching { onDenied?() }
        }
        update()
    }

    func locationManager(_ m: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let l = locations.last, l.horizontalAccuracy >= 0 else { return }
        last = l
        let age = -l.timestamp.timeIntervalSinceNow
        for (id, r) in requests where age <= max(r.maxAge, 10) {
            requests[id] = nil
            pendingTimeouts[id] = nil
            r.done(.success(l))
        }
        if watching, age < 15 { onLocation?(l) }
        if !watching, requests.isEmpty { update() }
    }

    func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {
        // Kurzzeitig kein Signal: weiter warten. Fehlende Freigabe meldet locationManagerDidChangeAuthorization.
    }

    static func json(_ l: CLLocation) -> [String: Any] {
        [
            "latitude": l.coordinate.latitude,
            "longitude": l.coordinate.longitude,
            "accuracy": l.horizontalAccuracy,
            "altitude": l.verticalAccuracy >= 0 ? l.altitude as Any : NSNull(),
            "altitudeAccuracy": l.verticalAccuracy >= 0 ? l.verticalAccuracy as Any : NSNull(),
            "heading": l.course >= 0 ? l.course as Any : NSNull(),
            "speed": l.speed >= 0 ? l.speed as Any : NSNull(),
            "timestamp": l.timestamp.timeIntervalSince1970 * 1000,
        ]
    }
}
