import Foundation

/// Sync endpoint credentials for Cloudflare Worker KV config sync.
public struct CloudSyncCredentials: Equatable, Codable, Sendable {
    public var endpointURLString: String
    public var apiToken: String

    public init(endpointURLString: String, apiToken: String) {
        self.endpointURLString = endpointURLString
        self.apiToken = apiToken
    }

    public var configEndpointURL: URL? {
        let trimmed = endpointURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let base = URL(string: trimmed) else { return nil }
        if base.path.hasSuffix("/v1/config") {
            return base
        }
        return base.appendingPathComponent("v1").appendingPathComponent("config")
    }

    public var isConfigured: Bool {
        configEndpointURL != nil && apiToken.trimmingCharacters(in: .whitespacesAndNewlines).count >= 16
    }
}

/// Errors emitted by configuration persistence stores.
public enum ConfigStoreError: Error, LocalizedError, Sendable, Equatable {
    case invalidEndpoint
    case encodingFailed
    case decodingFailed
    case remoteError(HTTPClientError)

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint:
            return "Nieprawidłowy adres URL Workera synchronizacji."
        case .encodingFailed:
            return "Nie udało się zapisać konfiguracji."
        case .decodingFailed:
            return "Nie udało się odczytać konfiguracji."
        case .remoteError(let error):
            return error.localizedDescription
        }
    }
}

/// Single-purpose persistence contract for `HubConfiguration` (Dependency Inversion).
/// Allows swapping between local UserDefaults, AppGroup storage, and Cloudflare Worker KV.
public protocol ModuleConfigStoring: Sendable {
    func load() async throws -> HubConfiguration
    func save(_ configuration: HubConfiguration) async throws
}

/// Local UserDefaults-backed configuration store (works both standalone and with an App Group suite).
public final class UserDefaultsConfigStore: ModuleConfigStoring, @unchecked Sendable {
    private let defaults: UserDefaults
    private let storageKey: String
    private let etagKey: String
    private let lock = NSLock()

    public init(suiteName: String? = nil, storageKey: String = "widgetNineHub.config.v1") {
        if let suiteName, let suite = UserDefaults(suiteName: suiteName) {
            self.defaults = suite
        } else {
            self.defaults = .standard
        }
        self.storageKey = storageKey
        self.etagKey = "\(storageKey).etag"
    }

    public func load() async throws -> HubConfiguration {
        lock.withLock {
            guard let data = defaults.data(forKey: storageKey) else {
                return HubConfiguration()
            }
            return (try? JSONDecoder().decode(HubConfiguration.self, from: data)) ?? HubConfiguration()
        }
    }

    public func save(_ configuration: HubConfiguration) async throws {
        let data: Data
        do {
            data = try JSONEncoder().encode(configuration)
        } catch {
            throw ConfigStoreError.encodingFailed
        }
        lock.withLock {
            defaults.set(data, forKey: storageKey)
        }
    }

    public func loadCachedETag() -> String? {
        lock.withLock { defaults.string(forKey: etagKey) }
    }

    public func saveCachedETag(_ etag: String?) {
        lock.withLock {
            if let etag {
                defaults.set(etag, forKey: etagKey)
            } else {
                defaults.removeObject(forKey: etagKey)
            }
        }
    }
}

/// Synchronizes `HubConfiguration` with our lightweight Cloudflare Worker KV using ETag caching
/// (`304 Not Modified` = 0 bytes downloaded when unchanged) and automatic local cache fallback.
public final class CloudflareKVConfigStore: ModuleConfigStoring, Sendable {
    private let credentialsProvider: @Sendable () -> CloudSyncCredentials?
    private let httpClient: any HTTPClient
    private let localCache: UserDefaultsConfigStore

    public init(
        credentialsProvider: @escaping @Sendable () -> CloudSyncCredentials?,
        httpClient: any HTTPClient,
        localCache: UserDefaultsConfigStore
    ) {
        self.credentialsProvider = credentialsProvider
        self.httpClient = httpClient
        self.localCache = localCache
    }

    public func load() async throws -> HubConfiguration {
        guard let credentials = credentialsProvider(),
              credentials.isConfigured,
              let url = credentials.configEndpointURL else {
            return try await localCache.load()
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(credentials.apiToken)", forHTTPHeaderField: "Authorization")
        if let cachedETag = localCache.loadCachedETag() {
            request.setValue(cachedETag, forHTTPHeaderField: "If-None-Match")
        }

        do {
            let response = try await httpClient.send(request)
            switch response.statusCode {
            case 304:
                return try await localCache.load()
            case 200:
                let decoded = try JSONDecoder().decode(HubConfiguration.self, from: response.body)
                try await localCache.save(decoded)
                if let etag = response.header("ETag") {
                    localCache.saveCachedETag(etag)
                }
                return decoded
            case 404:
                return try await localCache.load()
            case 401:
                throw ConfigStoreError.remoteError(.unauthorized)
            default:
                throw ConfigStoreError.remoteError(.httpStatus(response.statusCode))
            }
        } catch let error as ConfigStoreError {
            // Preserve auth failures so the user notices a bad token in the app,
            // while gracefully falling back on transient network outages.
            if case .remoteError(.unauthorized) = error {
                throw error
            }
            return try await localCache.load()
        } catch {
            return try await localCache.load()
        }
    }

    public func save(_ configuration: HubConfiguration) async throws {
        // Always persist locally first so the UI stays instant even offline.
        try await localCache.save(configuration)

        guard let credentials = credentialsProvider(),
              credentials.isConfigured,
              let url = credentials.configEndpointURL else {
            return
        }

        let body: Data
        do {
            body = try JSONEncoder().encode(configuration)
        } catch {
            throw ConfigStoreError.encodingFailed
        }

        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue("Bearer \(credentials.apiToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        do {
            let response = try await httpClient.send(request)
            switch response.statusCode {
            case 200..<300:
                if let etag = response.header("ETag") {
                    localCache.saveCachedETag(etag)
                }
            case 401:
                throw ConfigStoreError.remoteError(.unauthorized)
            default:
                throw ConfigStoreError.remoteError(.httpStatus(response.statusCode))
            }
        } catch let error as ConfigStoreError {
            throw error
        } catch let error as HTTPClientError {
            throw ConfigStoreError.remoteError(error)
        } catch {
            throw ConfigStoreError.remoteError(.transport(error.localizedDescription))
        }
    }
}
