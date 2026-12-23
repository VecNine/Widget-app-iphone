import Foundation
import HubCore
import KrakowTransit
import TransitDomain

/// Composition Root for `WidgetNineHub` (SOLID — Dependency Inversion Principle).
///
/// This is the ONLY place where concrete providers (`KrakowTransitProvider`, `CloudflareKVConfigStore`)
/// and module descriptors are wired together. Adding a future widget module or a future city
/// requires registering it here without modifying core screens or domain logic.
nonisolated final class AppContainer: Sendable {
    let moduleRegistry: ModuleRegistry
    let configStore: any ModuleConfigStoring
    let transitRegistry: TransitProviderRegistry
    let departureService: MultiCityDepartureService
    let timelinePolicyCalculator: TransitTimelinePolicyCalculator
    let dateProvider: any DateProviding
    let krakowDatabaseMetadata: [String: String]
    let krakowDatabaseError: String?

    init(bundle: Bundle = .main) {
        let httpClient = URLSessionHTTPClient(timeoutIntervalForRequest: 7, timeoutIntervalForResource: 12)
        let dateProvider = SystemDateProvider()
        self.dateProvider = dateProvider

        // 1. Registered Widget Modules (add future modules here!)
        self.moduleRegistry = ModuleRegistry(modules: [
            WidgetModuleDescriptor(
                id: .transit,
                title: "Przystanki",
                subtitle: "Odjazdy na żywo (autobusy i tramwaje)",
                systemImage: "bus.fill",
                defaultActive: true
            ),
        ])

        // 2. Config Persistence (Cloudflare Worker KV with local fallback; swappable via protocol)
        let localCache = UserDefaultsConfigStore(storageKey: "widgetNineHub.config.v1")
        self.configStore = CloudflareKVConfigStore(
            credentialsProvider: { SyncCredentialsResolver.currentCredentials(bundle: bundle) },
            httpClient: httpClient,
            localCache: localCache
        )

        // 3. Multi-City Transit Providers (add future cities here!)
        var providers: [any TransitCityProvider] = []
        var dbMetadata: [String: String] = [:]
        var dbError: String?

        if let dbURL = Self.locateKrakowDatabase(in: bundle) {
            do {
                let krakowProvider = try KrakowTransitProvider(
                    databasePath: dbURL.path,
                    httpClient: httpClient,
                    dateProvider: dateProvider
                )
                providers.append(krakowProvider)
                dbMetadata = krakowProvider.databaseMetadata()
            } catch {
                dbError = error.localizedDescription
            }
        } else {
            dbError = "Nie znaleziono pliku krakow_transit.sqlite w paczce aplikacji. Uruchom Tools/gtfs-builder/build_krakow_db.py."
        }

        self.krakowDatabaseMetadata = dbMetadata
        self.krakowDatabaseError = dbError

        let transitRegistry = TransitProviderRegistry(providers: providers)
        self.transitRegistry = transitRegistry
        self.departureService = MultiCityDepartureService(registry: transitRegistry)
        self.timelinePolicyCalculator = TransitTimelinePolicyCalculator()
    }

    private static func locateKrakowDatabase(in bundle: Bundle) -> URL? {
        if let direct = bundle.url(forResource: "krakow_transit", withExtension: "sqlite") {
            return direct
        }
        return bundle.url(
            forResource: "krakow_transit",
            withExtension: "sqlite",
            subdirectory: "SharedResources"
        )
    }
}
