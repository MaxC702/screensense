import SwiftUI
import WidgetKit

@main
struct ScreenSenseWidgets: WidgetBundle {
    var body: some Widget { BreaksWidget() }
}

struct BreaksWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "breaks", provider: BreaksProvider()) { entry in
            BreaksWidgetView(entry: entry)
        }
        .configurationDisplayName("Breaks")
        .description("How many breaks you have left today.")
        .supportedFamilies([
            .systemSmall, .systemMedium,
            .accessoryCircular, .accessoryRectangular, .accessoryInline,
        ])
    }
}
