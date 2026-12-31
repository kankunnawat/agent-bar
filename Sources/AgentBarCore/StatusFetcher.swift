import Foundation

public enum StatusIndicator: String, Sendable {
    case none, minor, major, critical, unknown

    public var incidentDescription: String? {
        switch self {
        case .minor, .major: "service disruption"
        case .critical: "service outage"
        case .none, .unknown: nil
        }
    }
}

public struct ProviderStatus: Sendable, Equatable {
    public var indicator: StatusIndicator
    public var description: String
    public init(indicator: StatusIndicator, description: String) {
        self.indicator = indicator
        self.description = description
    }
}

public enum StatusFetcher {
    /// nil when the provider has no status page (Antigravity).
    public static func url(for provider: Provider) -> URL? {
        switch provider {
        case .claude: URL(string: "https://status.claude.com/api/v2/status.json")!
        case .codex: URL(string: "https://status.openai.com/api/v2/status.json")!
        case .cursor: URL(string: "https://status.cursor.com/api/v2/status.json")!
        case .antigravity: nil
        }
    }

    /// Whose status page to ask whether the network works: not a provider that
    /// just failed, unless all of them did.
    public static func witness(avoiding failed: Set<Provider>) -> Provider {
        Provider.allCases.first { url(for: $0) != nil && !failed.contains($0) } ?? .claude
    }

    /// nil, without a request, for a provider with no status page.
    public static func fetch(provider: Provider, transport: any HTTPTransport) async -> ProviderStatus? {
        guard let url = url(for: provider) else { return nil }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard
            let response = try? await transport.send(request),
            response.status == 200,
            let root = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any],
            let status = root["status"] as? [String: Any],
            let raw = status["indicator"] as? String
        else {
            return ProviderStatus(indicator: .unknown, description: "status unavailable")
        }
        let indicator = StatusIndicator(rawValue: raw) ?? .unknown
        let description = (status["description"] as? String) ?? raw
        return ProviderStatus(indicator: indicator, description: description)
    }
}
