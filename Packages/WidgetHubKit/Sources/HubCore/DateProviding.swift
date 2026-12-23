import Foundation

/// Abstraction over wall-clock time so domain logic and timeline policies are deterministically testable.
public protocol DateProviding: Sendable {
    var now: Date { get }
}

/// Production wall-clock time provider.
public struct SystemDateProvider: DateProviding, Sendable {
    public init() {}

    public var now: Date { Date() }
}
