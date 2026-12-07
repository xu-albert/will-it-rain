import Combine
import SwiftUI
import WeatherKit

struct WatchContentView: View {
    @StateObject private var viewModel = WatchWeatherViewModel()
    @Environment(\.scenePhase) private var scenePhase
    @State private var showAttribution = false

    private let uiTimer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    var body: some View {
        NavigationStack {
            ZStack {
                LACardPalette.background
                    .ignoresSafeArea()

                switch viewModel.state {
                case .loading:
                    loadingView

                case .permissionNeeded(let isDenied):
                    permissionView(isDenied: isDenied)

                case .loaded(let snapshot, let isOfflineFallback):
                    loadedView(snapshot: snapshot, isOfflineFallback: isOfflineFallback)

                case .error(let message):
                    errorView(message: message)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(LACardPalette.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
        }
        .task {
            await viewModel.onAppear()
        }
        .onReceive(uiTimer) { now in
            viewModel.tick(at: now)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await viewModel.refresh() }
            }
        }
        .sheet(isPresented: $showAttribution) {
            WatchWeatherAttributionSheet()
        }
    }

    // MARK: - Loaded State

    private func loadedView(snapshot: WatchRainSnapshot, isOfflineFallback: Bool) -> some View {
        let style: LAStyle = snapshot.isWintry ? .wintry : .rain

        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                headerRow(snapshot: snapshot)

                if isOfflineFallback {
                    offlineBanner
                }

                heroSection(snapshot: snapshot, style: style)

                sparklineCard(snapshot: snapshot)

                if let windowSummary = snapshot.windowSummary {
                    windowCard(summary: windowSummary, snapshot: snapshot, style: style)
                }

                footerRow(snapshot: snapshot)
            }
            .padding(.horizontal, 10)
            .padding(.top, 4)
            .padding(.bottom, 12)
        }
        .refreshable {
            await viewModel.refresh()
        }
    }

    private func headerRow(snapshot: WatchRainSnapshot) -> some View {
        HStack(spacing: 6) {
            AppIconTile(size: 18)
            Text(snapshot.locationName.isEmpty ? "Gonna Rain?" : snapshot.locationName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.78))
                .lineLimit(1)
            Spacer(minLength: 4)
            Button {
                Task { await viewModel.refresh() }
            } label: {
                Group {
                    if viewModel.isRefreshing {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(.white.opacity(0.8))
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.7))
                    }
                }
                .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Refresh forecast")
        }
    }

    private var offlineBanner: some View {
        HStack(spacing: 5) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 10, weight: .semibold))
            Text("Offline · cached")
                .font(.system(size: 10, weight: .medium))
        }
        .foregroundStyle(.white.opacity(0.75))
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(.white.opacity(0.12)))
    }

    private func heroSection(snapshot: WatchRainSnapshot, style: LAStyle) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Circle()
                    .fill(snapshot.phase == .dry ? .white.opacity(0.45) : style.accent)
                    .frame(width: 6, height: 6)
                    .shadow(color: snapshot.phase == .dry ? .clear : style.glow, radius: 3)
                Text(statusBadge(for: snapshot))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.68))
                    .lineLimit(1)
            }

            Text(snapshot.headline)
                .font(.system(size: 22, weight: .heavy))
                .foregroundStyle(.white)
                .minimumScaleFactor(0.75)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            Text(snapshot.detailLine)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.78))
                .lineLimit(2)
        }
        .padding(.top, 2)
    }

    private func sparklineCard(snapshot: WatchRainSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            WatchPrecipSparklineView(
                buckets: snapshot.buckets,
                midLabel: snapshot.trackMidLabel,
                endLabel: snapshot.trackEndLabel,
                barHeight: 24,
                showLabels: true
            )

            if !snapshot.hasMinuteForecast {
                Text("Hourly forecast")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.white.opacity(0.08))
        )
    }

    private func windowCard(summary: String, snapshot: WatchRainSnapshot, style: LAStyle) -> some View {
        HStack(spacing: 8) {
            Image(systemName: snapshot.symbolName)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(style.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text(snapshot.phase == .precipitating ? "Current window" : "Next window")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.55))
                Text(summary)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.white.opacity(0.08))
        )
    }

    private func footerRow(snapshot: WatchRainSnapshot) -> some View {
        HStack {
            Button {
                showAttribution = true
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "apple.logo")
                        .font(.system(size: 10))
                    Text("Weather")
                        .font(.system(size: 10, weight: .medium))
                }
                .foregroundStyle(.white.opacity(0.55))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Apple Weather. Legal attribution.")

            Spacer()

            Text(updatedTimeString(snapshot.fetchedAt))
                .font(.system(size: 10, weight: .regular))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.45))
        }
        .padding(.top, 2)
    }

    // MARK: - Loading / Permission / Error States

    private var loadingView: some View {
        VStack(spacing: 10) {
            ProgressView()
                .tint(LAStyle.rain.accent)
            Text("Checking the sky...")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.8))
        }
    }

    private func permissionView(isDenied: Bool) -> some View {
        ScrollView {
            VStack(spacing: 8) {
                Image(systemName: isDenied ? "location.slash.fill" : "location.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(LAStyle.rain.accent)

                Text(isDenied ? "Location Off" : "Location Needed")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)

                Text(
                    isDenied
                        ? "Enable Location for Gonna Rain? in Settings."
                        : "Check local rain right where you are."
                )
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.75))
                .multilineTextAlignment(.center)

                if isDenied {
                    Button("Check Again") {
                        Task { await viewModel.refresh() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(LAStyle.rain.accentDeep)
                } else {
                    Button("Allow Location") {
                        viewModel.requestLocationPermission()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(LAStyle.rain.accentDeep)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    private func errorView(message: String) -> some View {
        ScrollView {
            VStack(spacing: 8) {
                Image(systemName: "wifi.slash")
                    .font(.system(size: 24))
                    .foregroundStyle(.white.opacity(0.75))

                Text("Offline")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)

                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.center)

                Button("Try Again") {
                    Task { await viewModel.refresh() }
                }
                .buttonStyle(.borderedProminent)
                .tint(LAStyle.rain.accentDeep)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    // MARK: - Helpers

    private func statusBadge(for snapshot: WatchRainSnapshot) -> String {
        switch snapshot.phase {
        case .precipitating:
            return snapshot.isWintry ? "Falling now" : "Raining now"
        case .approachingSoon:
            return snapshot.isWintry ? "Incoming" : "Rain incoming"
        case .approachingLater:
            return "Clear right now"
        case .dry:
            return "Clear"
        case .unavailable:
            return "Offline"
        }
    }

    private func updatedTimeString(_ date: Date) -> String {
        let f = DateFormatter()
        f.timeStyle = .short
        return f.string(from: date)
    }
}

private struct WatchWeatherAttributionSheet: View {
    @State private var legalText: String?
    @State private var legalURL = URL(string: "https://weatherkit.apple.com/legal-attribution.html")!

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 4) {
                    Image(systemName: "apple.logo")
                        .font(.system(size: 13))
                    Text("Weather")
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(.white)

                Text(legalText ?? "Weather data provided by Apple Weather.")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.8))

                Link(destination: legalURL) {
                    Text(legalURL.absoluteString)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(LAStyle.rain.accent)
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .task {
            if let attribution = try? await WeatherKit.WeatherService.shared.attribution {
                legalText = attribution.legalAttributionText
                legalURL = attribution.legalPageURL
            }
        }
    }
}
