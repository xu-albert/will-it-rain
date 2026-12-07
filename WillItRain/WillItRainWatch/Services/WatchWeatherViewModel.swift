import Combine
import CoreLocation
import Foundation
import WidgetKit

enum WatchLoadState {
    case loading
    case permissionNeeded(isDenied: Bool)
    case loaded(snapshot: WatchRainSnapshot, isOfflineFallback: Bool)
    case error(String)
}

@MainActor
final class WatchWeatherViewModel: ObservableObject {
    @Published private(set) var state: WatchLoadState = .loading
    @Published private(set) var isRefreshing = false

    private let locationService: WatchLocationService
    private let weatherService: WeatherService
    private let snapshotStore: WatchSnapshotStore
    private var latestForecast: RainForecast?
    private var cancellables: Set<AnyCancellable> = []

    init(
        locationService: WatchLocationService? = nil,
        weatherService: WeatherService? = nil,
        snapshotStore: WatchSnapshotStore? = nil
    ) {
        let resolvedLocationService = locationService ?? WatchLocationService()
        self.locationService = resolvedLocationService
        self.weatherService = weatherService ?? WeatherService()
        self.snapshotStore = snapshotStore ?? WatchSnapshotStore.shared()

        resolvedLocationService.$authorizationStatus
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] status in
                guard let self else { return }
                switch status {
                case .authorizedWhenInUse, .authorizedAlways:
                    Task { await self.refresh() }
                case .denied, .restricted:
                    self.transitionToUnauthorized(isDenied: true)
                case .notDetermined:
                    self.transitionToUnauthorized(isDenied: false)
                @unknown default:
                    break
                }
            }
            .store(in: &cancellables)
    }

    func onAppear() async {
        if applyUnauthorizedStateIfNeeded() {
            return
        }
        let now = Date()
        if let cached = snapshotStore.loadForecast(maxAge: 30 * 60, at: now) {
            latestForecast = cached
            state = .loaded(
                snapshot: WatchRainSnapshot.from(forecast: cached, at: now),
                isOfflineFallback: false
            )
        }
        await refresh()
    }

    func requestLocationPermission() {
        locationService.requestPermission()
    }

    /// Re-evaluates the in-memory `RainForecast` at `now` so countdowns stay
    /// accurate while the app stays on screen without extra network calls.
    func tick(at now: Date = Date()) {
        guard case .loaded(_, let isOfflineFallback) = state,
              let forecast = latestForecast else { return }
        let snapshot = WatchRainSnapshot.from(forecast: forecast, at: now)
        state = .loaded(snapshot: snapshot, isOfflineFallback: isOfflineFallback)
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        if applyUnauthorizedStateIfNeeded() {
            return
        }

        if case .error = state {
            state = .loading
        } else if case .permissionNeeded = state {
            state = .loading
        }

        do {
            let location = try await locationService.currentLocation()
            let name = await locationService.reverseGeocode(location)
            let forecast = try await weatherService.fetch(location: location, locationName: name)
            guard !Task.isCancelled else { return }
            if applyUnauthorizedStateIfNeeded() {
                return
            }
            let snapshot = WatchRainSnapshot.from(forecast: forecast, at: forecast.fetchedAt)
            latestForecast = forecast
            snapshotStore.save(forecast)
            state = .loaded(snapshot: snapshot, isOfflineFallback: false)
            WidgetCenter.shared.reloadAllTimelines()
        } catch let error as WatchLocationError {
            switch error {
            case .permissionNotDetermined:
                transitionToUnauthorized(isDenied: false)
            case .permissionDenied:
                transitionToUnauthorized(isDenied: true)
            case .noFix:
                handleFetchFailure(message: error.localizedDescription)
            }
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled {
                return
            }
            handleFetchFailure(message: "Unable to load forecast. Check your connection.")
        }
    }

    private func applyUnauthorizedStateIfNeeded() -> Bool {
        switch locationService.syncAuthorizationStatus() {
        case .notDetermined:
            transitionToUnauthorized(isDenied: false)
            return true
        case .denied, .restricted:
            transitionToUnauthorized(isDenied: true)
            return true
        case .authorizedWhenInUse, .authorizedAlways:
            return false
        @unknown default:
            return false
        }
    }

    private func transitionToUnauthorized(isDenied: Bool) {
        let hadCachedData = latestForecast != nil || snapshotStore.hasStoredForecast
        latestForecast = nil
        snapshotStore.clear()
        let wasAlreadyShowingSameState: Bool
        if case .permissionNeeded(let prevDenied) = state, prevDenied == isDenied {
            wasAlreadyShowingSameState = true
        } else {
            wasAlreadyShowingSameState = false
        }
        state = .permissionNeeded(isDenied: isDenied)
        if hadCachedData || !wasAlreadyShowingSameState {
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    private func handleFetchFailure(message: String) {
        guard !Task.isCancelled else { return }
        if applyUnauthorizedStateIfNeeded() {
            return
        }
        let now = Date()
        if let cached = snapshotStore.loadForecast(maxAge: 2 * 60 * 60, at: now) {
            latestForecast = cached
            state = .loaded(
                snapshot: WatchRainSnapshot.from(forecast: cached, at: now),
                isOfflineFallback: true
            )
        } else {
            latestForecast = nil
            state = .error(message)
        }
    }
}
