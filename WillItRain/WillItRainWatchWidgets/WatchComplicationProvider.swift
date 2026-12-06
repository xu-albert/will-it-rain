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
    private let store = WatchSnapshotStore()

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
            guard isLocationAuthorized(CLLocationManager().authorizationStatus) else {
                store.clear()
                completion(WatchRainComplicationEntry(
                    snapshot: WatchRainSnapshot.unavailable(at: now, reason: "Enable Location")
                ))
                return
            }
            let snapshot = store.loadForecast(maxAge: 60 * 60, at: now)
                .map { WatchRainSnapshot.from(forecast: $0, at: now) }
                ?? WatchRainSnapshot.placeholder(at: now)
            completion(WatchRainComplicationEntry(snapshot: snapshot))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<WatchRainComplicationEntry>) -> Void) {
        let store = self.store
        Task { @MainActor in
            let fetcher = ComplicationLocationFetcher()
            do {
                let location = try await fetcher.fetchLocation()
                let weatherService = WeatherService()
                let forecast = try await weatherService.fetch(location: location, locationName: "")
                guard fetcher.isAuthorized else {
                    throw ComplicationLocationError.unauthorized
                }
                let plan = WatchComplicationTimelineBuilder.buildPlan(from: forecast, at: forecast.fetchedAt)
                store.save(forecast)
                let entries = plan.entries.map(WatchRainComplicationEntry.init)
                completion(Timeline(entries: entries, policy: .after(plan.nextRefreshDate)))
            } catch ComplicationLocationError.unauthorized {
                store.clear()
                completion(Self.unauthorizedTimeline(at: Date()))
            } catch {
                let now = Date()
                guard fetcher.isAuthorized else {
                    store.clear()
                    completion(Self.unauthorizedTimeline(at: now))
                    return
                }
                if let cached = store.loadForecast(maxAge: 2 * 60 * 60, at: now) {
                    let plan = WatchComplicationTimelineBuilder.buildPlan(from: cached, at: now)
                    let entries = plan.entries.map(WatchRainComplicationEntry.init)
                    completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(15 * 60))))
                } else {
                    let fallback = WatchRainSnapshot.unavailable(at: now, reason: "Offline")
                    let timeline = Timeline(
                        entries: [WatchRainComplicationEntry(snapshot: fallback)],
                        policy: .after(now.addingTimeInterval(15 * 60))
                    )
                    completion(timeline)
                }
            }
        }
    }

    private static func unauthorizedTimeline(at now: Date) -> Timeline<WatchRainComplicationEntry> {
        let fallback = WatchRainSnapshot.unavailable(at: now, reason: "Enable Location")
        return Timeline(
            entries: [WatchRainComplicationEntry(snapshot: fallback)],
            policy: .after(now.addingTimeInterval(30 * 60))
        )
    }
}
