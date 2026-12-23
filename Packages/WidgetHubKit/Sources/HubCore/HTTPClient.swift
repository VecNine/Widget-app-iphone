import Foundation

/// Normalized HTTP response returned by `HTTPClient`.
public struct HTTPResponse: Sendable, Equatable {
    public let statusCode: Int
    public let headers: [String: String]
    public let body: Data

    public init(statusCode: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
    }

    /// Case-insensitive HTTP header lookup.
    public func header(_ name: String) -> String? {
        let lowercased = name.lowercased()
        return headers.first { $0.key.lowercased() == lowercased }?.value
    }
}

/// Typed errors emitted by networking layers.
public enum HTTPClientError: Error, LocalizedError, Sendable, Equatable {
    case invalidResponse
    case unauthorized
    case httpStatus(Int)
    case transport(String)

    public var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "Nieprawidłowa odpowiedź serwera HTTP."
        case .unauthorized:
            return "Brak autoryzacji (sprawdź token synchronizacji)."
        case .httpStatus(let code):
            return "Błąd serwera HTTP (\(code))."
        case .transport(let message):
            return "Błąd połączenia sieciowego: \(message)"
        }
    }
}

/// Minimal HTTP transport abstraction (Dependency Inversion Principle).
public protocol HTTPClient: Sendable {
    func send(_ request: URLRequest) async throws -> HTTPResponse
}

/// Battery-friendly URLSession-backed HTTP client with short default timeouts.
public final class URLSessionHTTPClient: HTTPClient, Sendable {
    private let session: URLSession

    public init(timeoutIntervalForRequest: TimeInterval = 7, timeoutIntervalForResource: TimeInterval = 12) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeoutIntervalForRequest
        configuration.timeoutIntervalForResource = timeoutIntervalForResource
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        // Allow iOS Widget Extension cold wakeups a brief moment to bring the network path online,
        // while still strictly bounded by `timeoutIntervalForResource`.
        configuration.waitsForConnectivity = true
        self.session = URLSession(configuration: configuration)
    }

    public func send(_ request: URLRequest) async throws -> HTTPResponse {
        do {
            let (data, rawResponse) = try await session.data(for: request)
            guard let http = rawResponse as? HTTPURLResponse else {
                throw HTTPClientError.invalidResponse
            }
            var headers: [String: String] = [:]
            for (key, value) in http.allHeaderFields {
                headers[String(describing: key)] = String(describing: value)
            }
            return HTTPResponse(statusCode: http.statusCode, headers: headers, body: data)
        } catch let error as HTTPClientError {
            throw error
        } catch {
            throw HTTPClientError.transport(error.localizedDescription)
        }
    }
}
