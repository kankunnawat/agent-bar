import Foundation
import os

public enum Connectivity: Sendable, Equatable {
    case online
    case offline
    /// No request got an answer, but nothing proves the Mac is offline: the
    /// provider may be down, or no account had a usable token to send.
    case unknown

    /// The Mac itself has no usable network.
    private static let offlineCodes: Set<URLError.Code> = [
        .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff,
    ]
    /// No answer from this host: a dead router, or only this provider is down.
    private static let noAnswerCodes: Set<URLError.Code> = [
        .networkConnectionLost, .timedOut, .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost,
    ]

    public static func isUnreachable(_ error: URLError) -> Bool {
        offlineCodes.contains(error.code) || noAnswerCodes.contains(error.code)
    }

    static func isOffline(_ error: URLError) -> Bool { offlineCodes.contains(error.code) }
}

/// Passes requests through and remembers what the latest conclusive one said
/// about the network. Any HTTP answer, even a refusal, means online.
public final class ConnectivityTransport: HTTPTransport {
    private let base: any HTTPTransport
    private let latest = OSAllocatedUnfairLock(initialState: Connectivity.unknown)

    public init(_ base: any HTTPTransport) { self.base = base }

    public var connectivity: Connectivity { latest.withLock { $0 } }

    public func send(_ request: URLRequest) async throws -> HTTPResponse {
        do {
            let response = try await base.send(request)
            latest.withLock { $0 = .online }
            return response
        } catch let error as URLError where Connectivity.isOffline(error) {
            latest.withLock { $0 = .offline }
            throw error
        }
    }
}
