import Foundation
import HubCore
import KrakowTransit
import TransitDomain

/// Ultra-light Composition Root for `WidgetNineHubExtension` (optimized for WidgetKit's ~30 MB RAM ceiling).
nonisolated final class WidgetContainer: Sendable {
    let configStore: any ModuleConfigStoring
    let departureService: MultiCityDepartureService
    let policyCalculator: TransitTimelinePolicyCalculator
    let dateProvider: any DateProviding

    init(bundle: Bundle = .main) {
        let httpClient = URLSessionHTTPClient(timeoutIntervalForRequest: 12, timeoutIntervalForResource: 18)
        let dateProvider = SystemDateProvider()
        self.dateProvider = dateProvider

        let localCache = UserDefaultsConfigStore(storageKey: "widgetNineHub.extension.config.v1")
        self.configStore = CloudflareKVConfigStore(
            credentialsProvider: { Self.syncCredentials(from: bundle) },
            httpClient: httpClient,
            localCache: localCache
        )

        var providers: [any TransitCityProvider] = []
        if let dbURL = Self.locateKrakowDatabase(in: bundle),
           let db = try? SQLiteReadOnlyDatabase(path: dbURL.path) {
            let repo = KrakowSQLiteRepository(database: db)
            // Short 3s debounce guards accidental double taps while ensuring manual ↻ taps always check live feeds.
            let liveClient = KrakowLiveFeedClient(
                httpClient: httpClient,
                dateProvider: dateProvider,
                debounceInterval: 3
            )
            providers.append(KrakowTransitProvider(repository: repo, liveClient: liveClient))
        }

        let registry = TransitProviderRegistry(providers: providers)
        self.departureService = MultiCityDepartureService(registry: registry)
        self.policyCalculator = TransitTimelinePolicyCalculator()
    }

    private static func syncCredentials(from bundle: Bundle) -> CloudSyncCredentials? {
        let url = (bundle.object(forInfoDictionaryKey: "WIDGET_SYNC_URL") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let token = (bundle.object(forInfoDictionaryKey: "WIDGET_SYNC_TOKEN") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !url.isEmpty, !token.isEmpty, !url.contains("$("), !token.contains("$(") else {
            return nil
        }
        let creds = CloudSyncCredentials(endpointURLString: url, apiToken: token)
        return creds.isConfigured ? creds : nil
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
