import Foundation
import Testing
@testable import HubCore
@testable import TransitDomain

/// Thread-safe mock HTTP client for deterministic unit tests (Dependency Inversion).
final class MockHTTPClient: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: @Sendable (URLRequest) throws -> HTTPResponse
    private(set) var recordedRequests: [URLRequest] = []

    init(handler: @escaping @Sendable (URLRequest) throws -> HTTPResponse) {
        self.handler = handler
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        let currentHandler: @Sendable (URLRequest) throws -> HTTPResponse = lock.withLock {
            recordedRequests.append(request)
            return handler
        }
        return try currentHandler(request)
    }

    func setHandler(_ newHandler: @escaping @Sendable (URLRequest) throws -> HTTPResponse) {
        lock.withLock { handler = newHandler }
    }
}

struct FixedDateProvider: DateProviding, Sendable {
    let now: Date
}

@Suite("HubCore & ConfigSync Tests")
struct HubCoreTests {
    @Test("HubConfiguration encodes and decodes extensible per-module configs cleanly")
    func extensibleModuleConfig() throws {
        var config = HubConfiguration()
        #expect(config.isModuleActive(.transit) == true)

        let slot = MonitoredStopSlot(
            cityID: TransitCity.krakow.id,
            stopID: "bus:646-09",
            stopName: "Bieżanowska 09",
            shortLabel: "Dom",
            transportMode: .bus,
            directionHint: "Nowy Bieżanów Południe",
            sourceFeeds: ["A"],
            activeLines: ["173", "179"]
        )
        try config.setTransitConfig(TransitModuleConfig(slots: [slot], maxDeparturesPerStop: 3))
        config.setModuleActive(false, for: .transit)

        // Add a hypothetical future module without modifying HubCore
        let weatherID = WidgetModuleID(rawValue: "weather")
        config.setModuleActive(true, for: weatherID)
        try config.setModuleConfig(["city": "Kraków"], for: weatherID)

        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(HubConfiguration.self, from: data)

        #expect(decoded.schemaVersion == HubConfiguration.currentSchemaVersion)
        #expect(decoded.isModuleActive(.transit) == false)
        #expect(decoded.isModuleActive(weatherID) == true)
        #expect(decoded.transitConfig.slots.count == 1)
        #expect(decoded.transitConfig.slots[0].activeLines == ["173", "179"])
        #expect(decoded.moduleConfig(for: weatherID, as: [String: String].self)?["city"] == "Kraków")
    }

    @Test("CloudflareKVConfigStore caches ETag and handles 304 Not Modified with zero payload")
    func cloudflareConfigETagAndFallback() async throws {
        let suiteName = "test.widgetNineHub.\(UUID().uuidString)"
        let localCache = UserDefaultsConfigStore(suiteName: suiteName)
        let creds = CloudSyncCredentials(
            endpointURLString: "https://example.workers.dev",
            apiToken: "super-secret-token-123456"
        )

        var configToSave = HubConfiguration()
        configToSave.setModuleActive(true, for: .transit)
        let encodedPayload = try JSONEncoder().encode(configToSave)

        let http = MockHTTPClient { request in
            if request.httpMethod == "PUT" {
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(creds.apiToken)")
                return HTTPResponse(statusCode: 200, headers: ["ETag": "\"abc123\""], body: Data())
            }
            if request.value(forHTTPHeaderField: "If-None-Match") == "\"abc123\"" {
                return HTTPResponse(statusCode: 304, headers: ["ETag": "\"abc123\""], body: Data())
            }
            return HTTPResponse(statusCode: 200, headers: ["ETag": "\"abc123\""], body: encodedPayload)
        }

        let store = CloudflareKVConfigStore(
            credentialsProvider: { creds },
            httpClient: http,
            localCache: localCache
        )

        try await store.save(configToSave)
        #expect(localCache.loadCachedETag() == "\"abc123\"")

        let loaded = try await store.load()
        #expect(loaded == configToSave)
        #expect(http.recordedRequests.count == 2)
        #expect(http.recordedRequests[1].value(forHTTPHeaderField: "If-None-Match") == "\"abc123\"")

        // Simulate offline outage -> falls back seamlessly to local cache
        http.setHandler { _ in throw HTTPClientError.transport("Offline") }
        let offlineLoaded = try await store.load()
        #expect(offlineLoaded == configToSave)
    }
}

@Suite("TransitTimelinePolicyCalculator Tests")
struct TimelinePolicyTests {
    @Test("Inactive module schedules zero background network reloads")
    func inactiveModuleNeverReloads() {
        let calc = TransitTimelinePolicyCalculator()
        let now = Date(timeIntervalSince1970: 1_766_500_000)
        let slot = MonitoredStopSlot(
            cityID: "krakow",
            stopID: "bus:646-09",
            stopName: "Bieżanowska 09",
            transportMode: .bus,
            activeLines: ["173"]
        )
        let plan = calc.makePlan(
            isModuleActive: false,
            slots: [slot],
            boards: [],
            nextFutureScheduledDeparture: now.addingTimeInterval(300),
            now: now
        )
        #expect(plan.nextNetworkReloadDate == nil)
        #expect(plan.entryDates == [now])
    }

    @Test("Daytime active service creates 1-minute countdown entries and reloads after 15 minutes")
    func daytimeCountdownAndReload() {
        let calc = TransitTimelinePolicyCalculator(daytimeReloadInterval: 15 * 60)
        let now = Date(timeIntervalSince1970: 1_766_500_000)
        let slot = MonitoredStopSlot(
            cityID: "krakow",
            stopID: "bus:646-09",
            stopName: "Bieżanowska 09",
            transportMode: .bus,
            activeLines: ["173"]
        )
        let dep = TransitDeparture(
            id: "1",
            lineCode: "173",
            transportMode: .bus,
            headsign: "Azory",
            scheduledTime: now.addingTimeInterval(420),
            expectedTime: now.addingTimeInterval(420),
            isLive: true
        )
        let board = StopDepartureBoard(slot: slot, departures: [dep], fetchedAt: now, usedLiveFeed: true)

        let plan = calc.makePlan(
            isModuleActive: true,
            slots: [slot],
            boards: [board],
            nextFutureScheduledDeparture: nil,
            now: now
        )
        #expect(plan.entryDates.count >= 15)
        #expect(plan.nextNetworkReloadDate == now.addingTimeInterval(15 * 60))
    }

    @Test("Night quiet hours sleep until 15 minutes before the first morning departure")
    func nightQuietHoursSleep() {
        let calc = TransitTimelinePolicyCalculator()
        let now = Date(timeIntervalSince1970: 1_766_530_000) // e.g. 00:30
        let firstMorningBus = now.addingTimeInterval(4 * 3600) // 4 hours later
        let slot = MonitoredStopSlot(
            cityID: "krakow",
            stopID: "bus:646-09",
            stopName: "Bieżanowska 09",
            transportMode: .bus,
            activeLines: ["173"]
        )
        let emptyBoard = StopDepartureBoard(slot: slot, departures: [], fetchedAt: now, usedLiveFeed: true)

        let plan = calc.makePlan(
            isModuleActive: true,
            slots: [slot],
            boards: [emptyBoard],
            nextFutureScheduledDeparture: firstMorningBus,
            now: now
        )
        #expect(plan.entryDates == [now])
        #expect(plan.nextNetworkReloadDate == firstMorningBus.addingTimeInterval(-15 * 60))
    }
}
