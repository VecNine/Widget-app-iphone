import AppIntents
import SwiftUI
import TransitUI
import WidgetKit

/// WidgetKit widget displaying up to 2 monitored stops with live arrival countdowns and a manual refresh button.
struct TransitStopsWidget: Widget {
    nonisolated static let kind = "vecnine.WidgetNineHub.TransitStopsWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: TransitStopsTimelineProvider()) { entry in
            TransitStopsWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Przystanki")
        .description("Odjazdy na żywo (autobusy i tramwaje) dla wybranych przystanków.")
        .supportedFamilies([.systemMedium])
    }
}

private struct TransitStopsWidgetView: View {
    let entry: TransitWidgetEntry

    var body: some View {
        TransitWidgetCardView(
            isModuleActive: entry.isModuleActive,
            boards: entry.boards,
            referenceDate: entry.date,
            maxDeparturesPerStop: entry.maxDeparturesPerStop
        ) {
            Button(intent: RefreshTransitWidgetIntent()) {
                Image(systemName: "arrow.clockwise")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(Double(entry.refreshSpinCount) * 360))
                    .animation(.easeOut(duration: 0.75), value: entry.refreshSpinCount)
                    .padding(4)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Odśwież odjazdy")
        }
    }
}

#Preview(as: .systemMedium) {
    TransitStopsWidget()
} timeline: {
    TransitStopsTimelineProvider.sampleEntry(now: Date())
}
