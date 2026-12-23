import Foundation
import HubCore
import Observation
import TransitDomain
import WidgetKit

/// ViewModel managing the top-level list of widget modules and shared `HubConfiguration`.
@Observable
@MainActor
final class HubViewModel {
    private let container: AppContainer

    private(set) var configuration = HubConfiguration()
    private(set) var isLoading = false
    private(set) var lastSyncError: String?
    private(set) var lastSavedAt: Date?

    var modules: [WidgetModuleDescriptor] {
        container.moduleRegistry.modules
    }

    init(container: AppContainer) {
        self.container = container
    }

    func loadConfiguration() async {
        isLoading = true
        defer { isLoading = false }
        do {
            configuration = try await container.configStore.load()
            lastSyncError = nil
        } catch {
            lastSyncError = error.localizedDescription
        }
    }

    func isModuleActive(_ descriptor: WidgetModuleDescriptor) -> Bool {
        configuration.isModuleActive(descriptor.id, defaultValue: descriptor.defaultActive)
    }

    func setModuleActive(_ active: Bool, for descriptor: WidgetModuleDescriptor) {
        var updated = configuration
        updated.setModuleActive(active, for: descriptor.id)
        applyAndSave(updated)
    }

    func updateTransitConfig(_ transitConfig: TransitModuleConfig) {
        var updated = configuration
        do {
            try updated.setTransitConfig(transitConfig)
            applyAndSave(updated)
        } catch {
            lastSyncError = error.localizedDescription
        }
    }

    func summary(for descriptor: WidgetModuleDescriptor) -> String {
        switch descriptor.id {
        case .transit:
            let slots = configuration.transitConfig.slots
            if slots.isEmpty {
                return "Nie wybrano przystanków"
            }
            let stopWord = slots.count == 1 ? "przystanek" : "przystanki"
            let cityNames = Set(slots.compactMap { container.transitRegistry.provider(forCityID: $0.cityID)?.city.name })
            let cityLabel = cityNames.sorted().joined(separator: ", ")
            return cityLabel.isEmpty ? "\(slots.count) \(stopWord)" : "\(cityLabel) · \(slots.count) \(stopWord)"
        default:
            return descriptor.subtitle
        }
    }

    func testCloudSync() async -> Result<String, Error> {
        do {
            try await container.configStore.save(configuration)
            _ = try await container.configStore.load()
            lastSyncError = nil
            lastSavedAt = container.dateProvider.now
            WidgetCenter.shared.reloadAllTimelines()
            return .success("Połączenie działa poprawnie — konfiguracja zsynchronizowana.")
        } catch {
            lastSyncError = error.localizedDescription
            return .failure(error)
        }
    }

    private func applyAndSave(_ updated: HubConfiguration) {
        configuration = updated
        Task {
            do {
                try await container.configStore.save(updated)
                lastSyncError = nil
                lastSavedAt = container.dateProvider.now
                WidgetCenter.shared.reloadAllTimelines()
            } catch {
                lastSyncError = error.localizedDescription
            }
        }
    }
}
