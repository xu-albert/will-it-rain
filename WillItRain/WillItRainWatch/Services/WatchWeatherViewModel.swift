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
        self.snapshotStore = snapshotStore ?? WatchSnapshotStore()

        resolvedLocationService.$authorizationStatus
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] status in
                guard let self else { return }
                switch status {
                case .authorizedWhenInUse, .authorizedAlways:
                    Task { await self.refresh() }
                case .denied, .restricted:
                    self.state = .permissionNeeded(isDenied: true)
                case .notDetermined:
                    self.state = .permissionNeeded(isDenied: false)
                @unknown default:
                    break
                }
            }
            .store(in: &cancellables)
    }

    func onAppear() async {
        if let cached = snapshotStore.load(maxAge: 30 * 60) {
            state = .loaded(snapshot: cached, isOfflineFallback: false)
        }
        await refresh()
    }

    func requestLocationPermission() {
        locationService.requestPermission()
    }

    /// Re-evaluates the in-memory `RainForecast` at `now` so countdowns stay
    /// accurate while the app stays on screen without extra network calls.
    func tick(at now: Date = Date()) {
        guard let forecast = latestForecast else { return }
        let snapshot = WatchRainSnapshot.from(forecast: forecast, at: now)
        state = .loaded(snapshot: snapshot, isOfflineFallback: false)
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        switch locationService.authorizationStatus {
        case .notDetermined:
            state = .permissionNeeded(isDenied: false)
            return
        case .denied, .restricted:
            state = .permissionNeeded(isDenied: true)
            return
        case .authorizedWhenInUse, .authorizedAlways:
            break
        @unknown default:
            break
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
            let now = Date()
            let snapshot = WatchRainSnapshot.from(forecast: forecast, at: now)
            latestForecast = forecast
            snapshotStore.save(snapshot)
            state = .loaded(snapshot: snapshot, isOfflineFallback: false)
            WidgetCenter.shared.reloadAllTimelines()
        } catch let error as WatchLocationError {
            switch error {
            case .permissionNotDetermined:
                state = .permissionNeeded(isDenied: false)
            case .permissionDenied:
                state = .permissionNeeded(isDenied: true)
            case .noFix:
                handleFetchFailure(message: error.localizedDescription)
            }
        } catch {
            handleFetchFailure(message: "Unable to load forecast. Check your connection.")
        }
    }

    private func handleFetchFailure(message: String) {
        if let cached = snapshotStore.load(maxAge: 2 * 60 * 60) {
            state = .loaded(snapshot: cached, isOfflineFallback: true)
        } else {
            state = .error(message)
        }
    }
}
