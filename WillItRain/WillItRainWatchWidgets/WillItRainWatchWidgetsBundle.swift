import SwiftUI
import WidgetKit

@main
struct WillItRainWatchWidgetsBundle: WidgetBundle {
    var body: some Widget {
        WillItRainWatchComplication()
    }
}

struct WillItRainWatchComplication: Widget {
    let kind = "WillItRainWatchComplication"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: WatchComplicationProvider()) { entry in
            WatchComplicationEntryView(entry: entry)
        }
        .configurationDisplayName("Gonna Rain?")
        .description("Minutes until rain and next-hour intensity.")
        .supportedFamilies([
            .accessoryCircular,
            .accessoryRectangular,
            .accessoryInline,
            .accessoryCorner,
        ])
    }
}
