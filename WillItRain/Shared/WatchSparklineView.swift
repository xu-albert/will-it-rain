import SwiftUI
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Compact precipitation intensity sparkline + slim baseline rail shared by the
/// watchOS companion app and watchOS `accessoryRectangular` complication.
///
/// Mirrors the iOS Live Activity's `SlimTrackView` visual language (`LAStyle.rain`
/// cyan vs `LAStyle.wintry` frost, white "now" dot, and time labels).
struct WatchPrecipSparklineView: View {
    let buckets: [WatchTimelineBucket]
    let midLabel: String
    let endLabel: String
    var barHeight: CGFloat = 24
    var showLabels: Bool = true
    var accentWetBars: Bool = false

    private var hasWintryWet: Bool {
        buckets.contains { $0.isWet && $0.isWintry }
    }

    private var style: LAStyle {
        hasWintryWet ? .wintry : .rain
    }

    var body: some View {
        VStack(spacing: showLabels ? 4 : 0) {
            ZStack(alignment: .bottomLeading) {
                // Baseline rail along the bottom edge
                Capsule()
                    .fill(.white.opacity(0.18))
                    .frame(height: 2)

                // Intensity bars
                HStack(alignment: .bottom, spacing: 3) {
                    ForEach(buckets) { bucket in
                        barView(for: bucket)
                    }
                }
                .frame(height: barHeight, alignment: .bottom)

                // White "now" dot anchoring the left edge of the rail
                Circle()
                    .fill(.white)
                    .frame(width: 5, height: 5)
                    .background {
                        Circle()
                            .stroke(style.nowRing, lineWidth: 1.5)
                    }
                    .offset(x: -1, y: 1.5)
            }
            .frame(height: barHeight)

            if showLabels {
                HStack {
                    Text("Now")
                    Spacer()
                    Text(midLabel)
                    Spacer()
                    Text(endLabel)
                }
                .font(.system(size: 9, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.55))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary)
    }

    @ViewBuilder
    private func barView(for bucket: WatchTimelineBucket) -> some View {
        let bucketStyle: LAStyle = bucket.isWintry ? .wintry : .rain
        if bucket.isWet {
            let h = max(5, barHeight * CGFloat(bucket.intensityLevel))
            let bar = Capsule()
                .fill(
                    LinearGradient(
                        colors: [bucketStyle.accent, bucketStyle.accentDeep],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(maxWidth: .infinity)
                .frame(height: h)
                .shadow(color: bucketStyle.glow.opacity(0.45), radius: 2.5)
            #if os(watchOS)
            if accentWetBars {
                bar.widgetAccentable()
            } else {
                bar
            }
            #else
            bar
            #endif
        } else {
            Capsule()
                .fill(.white.opacity(0.14))
                .frame(maxWidth: .infinity)
                .frame(height: 2.5)
        }
    }

    private var accessibilitySummary: String {
        let wetCount = buckets.filter(\.isWet).count
        if wetCount == 0 {
            return "Dry across the timeline"
        }
        return "Precipitation in \(wetCount) of \(buckets.count) intervals"
    }
}
