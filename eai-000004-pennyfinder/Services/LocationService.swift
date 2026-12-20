import CoreLocation
import Foundation
import Observation

/// Tracks where the phone is, while the app is in use.
@Observable
final class LocationService: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()

    private(set) var authorization: CLAuthorizationStatus
    private(set) var location: CLLocation?
    private(set) var lastError: String?

    /// Called when the phone has moved (about 75 m) or a fresh fix was asked for. The app
    /// then re-picks the store from the lists it holds; it asks Apple Maps for stores again
    /// only after about 500 m (`AppModel.storeSearchDistance`), and reads no site's page
    /// unless the store in play changed.
    var onMove: ((CLLocation) -> Void)?
    private var lastReported: CLLocation?

    override init() {
        authorization = manager.authorizationStatus
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        manager.distanceFilter = 40
    }

    var isAuthorized: Bool {
        authorization == .authorizedWhenInUse || authorization == .authorizedAlways
    }

    var isDenied: Bool {
        authorization == .denied || authorization == .restricted
    }

    func start() {
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            manager.startUpdatingLocation()
        default:
            break
        }
    }

    /// Asks for one fresh fix: when the app comes back to the foreground, and for the
    /// "Locate me again" button.
    func refresh() {
        guard isAuthorized else {
            start()
            return
        }
        lastReported = nil
        manager.requestLocation()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorization = manager.authorizationStatus
        if isAuthorized {
            manager.startUpdatingLocation()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last, latest.horizontalAccuracy >= 0 else { return }
        location = latest
        lastError = nil
        if let lastReported, lastReported.distance(from: latest) < 75 { return }
        lastReported = latest
        onMove?(latest)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if (error as? CLError)?.code == .locationUnknown { return }
        lastError = error.localizedDescription
    }
}
