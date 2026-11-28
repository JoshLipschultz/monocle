import Foundation

/// The only way this kit reaches the network: fetch the bytes at a URL.
/// Inject a fake in tests; the app injects `URLSessionRateTransport`.
public protocol RateTransport: Sendable {
    func fetch(_ url: URL) async throws -> Data
}

/// Source of "now", injected so tests can move time.
public protocol RateClock: Sendable {
    func now() -> Date
}

public struct SystemRateClock: RateClock {
    public init() {}
    public func now() -> Date { Date() }
}

public enum RateTransportError: Error, Sendable, Equatable {
    /// Only https URLs are fetched.
    case unsupportedURL
    case notHTTP
    case badStatus(Int)
    case tooLarge
}

/// The real transport: one https GET through an ephemeral `URLSession`
/// (no cookies, no disk cache, no credentials), a timeout, a status check and
/// a 1 MiB response cap.
///
/// UNVERIFIED: never run against the network in this kit's tests. Only the
/// pre-flight URL check, which runs before any request is made, is tested.
public struct URLSessionRateTransport: RateTransport {
    public var timeout: TimeInterval
    public static let maxResponseBytes = 1 << 20

    public init(timeout: TimeInterval = 10) {
        self.timeout = timeout
    }

    /// Throws `RateTransportError.unsupportedURL` unless `url` is https with
    /// a host. No I/O.
    public static func validate(_ url: URL) throws(RateTransportError) {
        guard url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty else { throw .unsupportedURL }
    }

    public func fetch(_ url: URL) async throws -> Data {
        try Self.validate(url)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout * 2
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw RateTransportError.notHTTP }
        guard http.statusCode == 200 else { throw RateTransportError.badStatus(http.statusCode) }
        guard data.count <= Self.maxResponseBytes else { throw RateTransportError.tooLarge }
        return data
    }
}
