import Combine
import CoreLocation
import Foundation

enum WatchLocationError: LocalizedError, Equatable {
    case permissionNotDetermined
    case permissionDenied
    case noFix

    var errorDescription: String? {
        switch self {
        case .permissionNotDetermined:
            return "Allow location access to check local rain."
        case .permissionDenied:
            return "Enable Location in Settings to check local rain."
        case .noFix:
            return "Couldn't get a location fix. Try again in a moment."
        }
    }
}

/// Multi-waiter continuation-safe CoreLocation wrapper for watchOS.
///
/// Mirrors the iOS `LocationService` pattern so overlapping refresh requests
/// share one in-flight `requestLocation()` call and no continuation is ever
/// left unresumed.
@MainActor
final class WatchLocationService: NSObject, ObservableObject {
    private let manager: CLLocationManager
    private var waiters: [CheckedContinuation<CLLocation, Error>] = []
    private var requestInFlight = false

    @Published private(set) var authorizationStatus: CLAuthorizationStatus

    init(manager: CLLocationManager = CLLocationManager()) {
        self.manager = manager
        self.authorizationStatus = manager.authorizationStatus
        super.init()
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.delegate = self
    }

    @discardableResult
    func syncAuthorizationStatus() -> CLAuthorizationStatus {
        let status = manager.authorizationStatus
        authorizationStatus = status
        return status
    }

    func requestPermission() {
        manager.delegate = self
        manager.requestWhenInUseAuthorization()
    }

    func currentLocation() async throws -> CLLocation {
        let status = syncAuthorizationStatus()

        switch status {
        case .denied, .restricted:
            throw WatchLocationError.permissionDenied
        case .notDetermined:
            throw WatchLocationError.permissionNotDetermined
        case .authorizedWhenInUse, .authorizedAlways:
            break
        @unknown default:
            break
        }

        return try await withCheckedThrowingContinuation { continuation in
            self.waiters.append(continuation)
            self.manager.delegate = self
            if !self.requestInFlight {
                self.requestInFlight = true
                self.manager.requestLocation()
            }
        }
    }

    func reverseGeocode(_ location: CLLocation) async -> String {
        let geocoder = CLGeocoder()
        do {
            let placemarks = try await geocoder.reverseGeocodeLocation(location)
            return placemarks.first?.locality ?? "Nearby"
        } catch {
            return "Nearby"
        }
    }

    private func resumeWaiters(with result: Result<CLLocation, Error>) {
        requestInFlight = false
        let pending = waiters
        waiters.removeAll()
        for continuation in pending {
            continuation.resume(with: result)
        }
    }
}

extension WatchLocationService: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.authorizationStatus = status
            switch status {
            case .denied, .restricted:
                self.resumeWaiters(with: .failure(WatchLocationError.permissionDenied))
            case .notDetermined:
                self.resumeWaiters(with: .failure(WatchLocationError.permissionNotDetermined))
            default:
                break
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.authorizationStatus = status
            switch status {
            case .denied, .restricted:
                self.resumeWaiters(with: .failure(WatchLocationError.permissionDenied))
            case .notDetermined:
                self.resumeWaiters(with: .failure(WatchLocationError.permissionNotDetermined))
            default:
                guard let location = locations.first else {
                    self.resumeWaiters(with: .failure(WatchLocationError.noFix))
                    return
                }
                self.resumeWaiters(with: .success(location))
            }
        }
    }

    nonisolated static func mapLocationError(_ error: Error) -> Error {
        if let clError = error as? CLError {
            switch clError.code {
            case .denied:
                return WatchLocationError.permissionDenied
            case .locationUnknown:
                return WatchLocationError.noFix
            default:
                return clError
            }
        }
        return error
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let status = manager.authorizationStatus
        let mapped: Error
        switch status {
        case .denied, .restricted:
            mapped = WatchLocationError.permissionDenied
        case .notDetermined:
            mapped = WatchLocationError.permissionNotDetermined
        default:
            mapped = Self.mapLocationError(error)
        }
        Task { @MainActor in
            self.authorizationStatus = status
            self.resumeWaiters(with: .failure(mapped))
        }
    }
}
