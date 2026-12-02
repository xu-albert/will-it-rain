import SwiftUI
import WidgetKit

struct WatchComplicationEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: WatchRainComplicationEntry

    private var snapshot: WatchRainSnapshot { entry.snapshot }
    private var style: LAStyle { snapshot.isWintry ? .wintry : .rain }

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular:
                circularView
            case .accessoryRectangular:
                rectangularView
            case .accessoryInline:
                inlineView
            case .accessoryCorner:
                cornerView
            default:
                circularView
            }
        }
        .containerBackground(for: .widget) {
            Color.clear
        }
    }

    // MARK: - accessoryCircular

    @ViewBuilder
    private var circularView: some View {
        if let progress = snapshot.gaugeProgress {
            Gauge(value: progress, in: 0...1) {
                Image(systemName: snapshot.symbolName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(style.accent)
            } currentValueLabel: {
                Text(snapshot.circularValue)
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
            }
            .gaugeStyle(.accessoryCircular)
            .tint(style.accent)
            .widgetAccentable()
            .accessibilityLabel(snapshot.inlineText)
        } else {
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 1) {
                    Image(systemName: snapshot.symbolName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(snapshot.phase == .dry ? .secondary : style.accent)
                        .widgetAccentable()
                    Text(snapshot.circularValue)
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
            }
            .accessibilityLabel(snapshot.inlineText)
        }
    }

    // MARK: - accessoryRectangular

    private var rectangularView: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: snapshot.symbolName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(snapshot.phase == .dry ? .secondary : style.accent)
                    .widgetAccentable()
                Text(snapshot.shortStatus)
                    .font(.system(size: 14, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }

            WatchPrecipSparklineView(
                buckets: snapshot.buckets,
                midLabel: snapshot.trackMidLabel,
                endLabel: snapshot.trackEndLabel,
                barHeight: 14,
                showLabels: false,
                accentWetBars: true
            )

            Text(snapshot.rectangularFooter)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(snapshot.headline). \(snapshot.rectangularFooter)")
    }

    // MARK: - accessoryInline

    private var inlineView: some View {
        Label(snapshot.inlineText, systemImage: snapshot.symbolName)
            .accessibilityLabel(snapshot.inlineText)
    }

    // MARK: - accessoryCorner

    private var cornerView: some View {
        Group {
            if snapshot.phase == .approachingSoon || snapshot.phase == .precipitating {
                Text(snapshot.circularValue)
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .foregroundStyle(style.accent)
                    .widgetCurvesContent()
                    .widgetAccentable()
            } else {
                Image(systemName: snapshot.symbolName)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(snapshot.phase == .dry ? .primary : style.accent)
                    .widgetAccentable()
            }
        }
        .widgetLabel {
            if let progress = snapshot.gaugeProgress {
                Gauge(value: progress, in: 0...1) {
                    Text(snapshot.cornerText)
                } currentValueLabel: {
                    Text(snapshot.circularValue)
                } minimumValueLabel: {
                    Text("")
                } maximumValueLabel: {
                    Text("")
                }
                .tint(style.accent)
            } else {
                Text(snapshot.cornerText)
            }
        }
        .accessibilityLabel(snapshot.inlineText)
    }
}
