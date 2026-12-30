import ActivityKit
import SwiftUI
import WidgetKit

// The ActivityKit wiring only. The views and the rain/wintry palette live in
// Shared/LiveActivityCardViews.swift so the app can render the lock-screen card
// too — see the header there for why.

struct RainLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RainActivityAttributes.self) { context in
            LockScreenActivityView(state: context.state, isStale: context.isStale)
                .activityBackgroundTint(LACardPalette.bgBottom)
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let style = LAStyle.of(context.state)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    ExpandedLeadingView(state: context.state)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if !context.state.rightText.isEmpty {
                        Text(context.state.rightText)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.62))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .padding(.trailing, 4)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 14) {
                        ExpandedCountdownRow(
                            state: context.state,
                            isStale: context.isStale,
                            fallbackText: "Updating"
                        )
                        SlimTrackView(
                            state: context.state,
                            showPhaseFlag: true,
                            isStale: context.isStale || (context.state.countdownTarget.map { $0 <= .now } ?? false)
                        )
                    }
                    .padding(.horizontal, 4)
                    .padding(.top, 6)
                }
            } compactLeading: {
                CompactLeadingPhaseView(state: context.state)
            } compactTrailing: {
                CompactCountdownView(state: context.state, isStale: context.isStale)
            } minimal: {
                MinimalPhaseView(state: context.state, isStale: context.isStale)
            }
            .keylineTint(style.accent)
        }
    }
}
