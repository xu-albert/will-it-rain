import CoreLocation
import Foundation
import WidgetKit

nonisolated struct WatchRainComplicationEntry: TimelineEntry, Sendable {
    let snapshot: WatchRainSnapshot

    var date: Date { snapshot.date }
}

private enum ComplicationLocationError: Error {
    case unauthorized
    case unavailable
}

private nonisolated func isLocationAuthorized(_ status: CLAuthorizationStatus) -> Bool {
    status == .authorizedWhenInUse || status == .authorizedAlways
}

@MainActor
private final class ComplicationLocationFetcher: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLLocation, Error>?

    var isAuthorized: Bool {
        isLocationAuthorized(manager.authorizationStatus)
    }

    func fetchLocation() async throws -> CLLocation {
        guard isAuthorized else {
            throw ComplicationLocationError.unauthorized
        }

        // Prefer a recent CoreLocation fix to avoid waking GPS in a widget refresh.
        if let cached = manager.location, Date().timeIntervalSince(cached.timestamp) <= 15 * 60 {
            return cached
        }

        manager.desiredAccuracy = kCLLocationAccuracyKilometer
        manager.delegate = self

        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            self.manager.requestLocation()

            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(6))
                guard let self, let pending = self.continuation else { return }
                self.continuation = nil
                if !self.isAuthorized {
                    pending.resume(throwing: ComplicationLocationError.unauthorized)
                } else if let fallback = self.manager.location {
                    pending.resume(returning: fallback)
                } else {
                    pending.resume(throwing: ComplicationLocationError.unavailable)
                }
            }
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let authorized = isLocationAuthorized(manager.authorizationStatus)
        Task { @MainActor in
            guard !authorized, let pending = self.continuation else { return }
            self.continuation = nil
            pending.resume(throwing: ComplicationLocationError.unauthorized)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let authorized = isLocationAuthorized(manager.authorizationStatus)
        Task { @MainActor in
            guard let pending = self.continuation else { return }
            self.continuation = nil
            if !authorized {
                pending.resume(throwing: ComplicationLocationError.unauthorized)
            } else if let location = locations.first {
                pending.resume(returning: location)
            } else {
                pending.resume(throwing: ComplicationLocationError.unavailable)
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let isDenied = (error as? CLError)?.code == .denied
            || !isLocationAuthorized(manager.authorizationStatus)
        Task { @MainActor in
            guard let pending = self.continuation else { return }
            self.continuation = nil
            if isDenied {
                pending.resume(throwing: ComplicationLocationError.unauthorized)
            } else if let fallback = manager.location {
                pending.resume(returning: fallback)
            } else {
                pending.resume(throwing: ComplicationLocationError.unavailable)
            }
        }
    }
}

nonisolated struct WatchComplicationProvider: TimelineProvider {
    private let store = WatchSnapshotStore.shared()

    func placeholder(in context: Context) -> WatchRainComplicationEntry {
        WatchRainComplicationEntry(snapshot: WatchRainSnapshot.placeholder(at: Date()))
    }

    func getSnapshot(in context: Context, completion: @escaping (WatchRainComplicationEntry) -> Void) {
        if context.isPreview {
            completion(WatchRainComplicationEntry(snapshot: WatchRainSnapshot.placeholder(at: Date())))
            return
        }
        let store = self.store
        Task { @MainActor in
            let now = Date()
            let authorized = isLocationAuthorized(CLLocationManager().authorizationStatus)
            let snapshot = WatchComplicationTimelineBuilder.resolveSnapshot(
                isAuthorized: authorized,
                store: store,
                at: now
            )
            completion(WatchRainComplicationEntry(snapshot: snapshot))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<WatchRainComplicationEntry>) -> Void) {
        let store = self.store
        Task { @MainActor in
            let fetcher = ComplicationLocationFetcher()
            let resolution = await WatchComplicationTimelineBuilder.resolveTimeline(
                isAuthorized: fetcher.isAuthorized,
                store: store,
                clock: Date.init,
                fetchLive: {
                    do {
                        let location = try await fetcher.fetchLocation()
                        let weatherService = WeatherService()
                        return try await weatherService.fetch(location: location, locationName: "")
                    } catch ComplicationLocationError.unauthorized {
                        throw WatchComplicationFetchError.unauthorized
                    }
                },
                isStillAuthorized: { fetcher.isAuthorized }
            )
            let entries = resolution.plan.entries.map(WatchRainComplicationEntry.init)
            completion(Timeline(entries: entries, policy: .after(resolution.plan.nextRefreshDate)))
        }
    }
}
