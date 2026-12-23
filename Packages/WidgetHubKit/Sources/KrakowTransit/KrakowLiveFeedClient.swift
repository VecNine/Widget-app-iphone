import Foundation
import HubCore

/// Battery-conscious live GTFS-RT feed client with per-feed conditional HTTP (`ETag` / `If-Modified-Since`)
/// and short debounce caching so rapid refreshes never waste bandwidth or battery.
public actor KrakowLiveFeedClient {
    private struct CachedFeed {
        let etag: String?
        let lastModified: String?
        let fetchedAt: Date
        let data: Data
    }

    private let httpClient: any HTTPClient
    private let decoder: GTFSRealtimeTripUpdateDecoder
    private let dateProvider: any DateProviding
    private let debounceInterval: TimeInterval
    private var cache: [KrakowFeed: CachedFeed] = [:]

    public init(
        httpClient: any HTTPClient,
        decoder: GTFSRealtimeTripUpdateDecoder = GTFSRealtimeTripUpdateDecoder(),
        dateProvider: any DateProviding = SystemDateProvider(),
        debounceInterval: TimeInterval = 15
    ) {
        self.httpClient = httpClient
        self.decoder = decoder
        self.dateProvider = dateProvider
        self.debounceInterval = debounceInterval
    }

    /// Fetches and decodes ONLY the requested feeds in parallel, filtering to relevant `tripIDs`.
    public func fetchFeeds(
        _ feeds: Set<KrakowFeed>,
        tripIDsByFeed: [KrakowFeed: Set<String>]
    ) async -> [KrakowFeed: GTFSRealtimeTripFeed] {
        guard !feeds.isEmpty else { return [:] }

        var results: [KrakowFeed: GTFSRealtimeTripFeed] = [:]
        await withTaskGroup(of: (KrakowFeed, GTFSRealtimeTripFeed?).self) { group in
            for feed in feeds {
                let filter = tripIDsByFeed[feed]
                group.addTask {
                    guard let data = await self.fetchRawFeedData(feed) else {
                        return (feed, nil)
                    }
                    let decoded = try? self.decoder.decode(data: data, tripIDFilter: filter)
                    return (feed, decoded)
                }
            }
            for await (feed, decoded) in group {
                if let decoded {
                    results[feed] = decoded
                }
            }
        }
        return results
    }

    private func fetchRawFeedData(_ feed: KrakowFeed) async -> Data? {
        let now = dateProvider.now
        if let cached = cache[feed], now.timeIntervalSince(cached.fetchedAt) < debounceInterval {
            return cached.data
        }

        var request = URLRequest(url: feed.tripUpdatesURL)
        request.httpMethod = "GET"
        request.setValue("WidgetNineHub/1.0", forHTTPHeaderField: "User-Agent")
        if let etag = cache[feed]?.etag {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        if let lastModified = cache[feed]?.lastModified {
            request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
        }

        // Retry once quickly on transient cold-wakeup transport errors before falling back to static schedule.
        for attempt in 0..<2 {
            do {
                let response = try await httpClient.send(request)
                if response.statusCode == 304, let cached = cache[feed] {
                    cache[feed] = CachedFeed(
                        etag: cached.etag,
                        lastModified: cached.lastModified,
                        fetchedAt: now,
                        data: cached.data
                    )
                    return cached.data
                }
                if response.statusCode == 200, !response.body.isEmpty {
                    cache[feed] = CachedFeed(
                        etag: response.header("ETag"),
                        lastModified: response.header("Last-Modified"),
                        fetchedAt: now,
                        data: response.body
                    )
                    return response.body
                }
                return cache[feed]?.data
            } catch {
                if attempt == 0 {
                    try? await Task.sleep(for: .milliseconds(350))
                    continue
                }
            }
        }

        // Network offline or timeout: return stale cache only if fresh (< 3 min), otherwise fallback to static schedule.
        if let cached = cache[feed], now.timeIntervalSince(cached.fetchedAt) < 180 {
            return cached.data
        }
        return nil
    }
}
