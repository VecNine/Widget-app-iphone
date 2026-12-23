import AppIntents
import Foundation
import WidgetKit

/// Extension-local refresh generation counter driving the 360° ease-out spin animation
/// on the Home Screen widget whenever the user taps the manual refresh button.
nonisolated enum WidgetRefreshSignal {
    private static let spinCountKey = "widgetNineHub.extension.refreshSpinCount"

    static func incrementSpinCount(defaults: UserDefaults = .standard) -> Int {
        let next = defaults.integer(forKey: spinCountKey) + 1
        defaults.set(next, forKey: spinCountKey)
        return next
    }

    static func currentSpinCount(defaults: UserDefaults = .standard) -> Int {
        defaults.integer(forKey: spinCountKey)
    }
}

/// Interactive Home Screen button intent allowing instant live refresh without opening the main app.
struct RefreshTransitWidgetIntent: AppIntent {
    static let title: LocalizedStringResource = "Odśwież odjazdy przystanków"
    static let description = IntentDescription("Pobiera najnowsze czasy przyjazdów na żywo z ZTP Kraków.")

    init() {}

    func perform() async throws -> some IntentResult {
        _ = WidgetRefreshSignal.incrementSpinCount()
        WidgetCenter.shared.reloadTimelines(ofKind: TransitStopsWidget.kind)
        return .result()
    }
}
