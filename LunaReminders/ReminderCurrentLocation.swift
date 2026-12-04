import CoreLocation

@MainActor
final class ReminderCurrentLocation: NSObject, @preconcurrency CLLocationManagerDelegate {
    private var manager: CLLocationManager?
    private var completion: ((ReminderPlace?) -> Void)?
    private var requestedFix = false
    var isRequesting: Bool { manager != nil }

    func request(completion: @escaping (ReminderPlace?) -> Void) {
        cancel()
        let manager = CLLocationManager()
        self.manager = manager
        self.completion = completion
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        manager.delegate = self
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        } else {
            locationManagerDidChangeAuthorization(manager)
        }
    }

    func cancel() {
        manager?.delegate = nil
        manager?.stopUpdatingLocation()
        manager = nil
        completion = nil
        requestedFix = false
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard manager === self.manager, !requestedFix else { return }
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            requestedFix = true
            manager.requestLocation()
        case .notDetermined:
            break
        default:
            finish(nil)
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard manager === self.manager else { return }
        let place = locations.last.map {
            ReminderPlace(address: String(localized: "Current Location"), coordinate: $0.coordinate)
        }
        finish(place)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard manager === self.manager else { return }
        finish(nil)
    }

    private func finish(_ place: ReminderPlace?) {
        let completion = completion
        cancel()
        completion?(place)
    }
}
