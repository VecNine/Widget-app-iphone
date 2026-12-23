import SwiftUI
import WidgetKit

/// Root `WidgetBundle` for `WidgetNineHub`.
/// Open/Closed: when you add new widget modules (e.g. Weather, Habits), register them here.
@main
struct WidgetNineHubBundle: WidgetBundle {
    var body: some Widget {
        TransitStopsWidget()
    }
}
