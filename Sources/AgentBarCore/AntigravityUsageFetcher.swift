import Foundation

/// Antigravity quota from the Cloud Code endpoints the `agy` CLI calls.
/// Undocumented: a shape change surfaces as a row error, never a crash.
public enum AntigravityUsageFetcher {
    /// The only Cloud Code host in the `agy` binary; the prod host reads a
    /// different Gemini pool.
    static let baseURL = "https://daily-cloudcode-pa.googleapis.com/v1internal:"
    static let codeAssistBody = #"{"metadata":{"ideType":"ANTIGRAVITY","platform":"DARWIN_ARM64","pluginType":"GEMINI"}}"#

    public static func fetch(
        credentials: AntigravityCredentials, transport: any HTTPTransport, now: Date
    ) async throws -> UsageSnapshot {
        let summary: QuotaSummary = try await call(
            "retrieveUserQuotaSummary", credentials: credentials, transport: transport, now: now)
        let quota: ModelQuota = try await call(
            "retrieveUserQuota", credentials: credentials, transport: transport, now: now)
        var (session, weekly) = summaryWindows(summary)
        if let gemini = geminiPool(quota) { session.insert(gemini, at: 0) }
        guard !session.isEmpty || !weekly.isEmpty else {
            throw FetchError.decoding("quota response has no buckets")
        }
        // The plan name is a nicety: a failure here must not hide the quota.
        let planLabel = await fetchPlanLabel(credentials: credentials, transport: transport, now: now)
        return UsageSnapshot(
            session: nil, weekly: nil, scopedSession: session, scopedWeekly: weekly,
            planLabel: planLabel, fetchedAt: now)
    }

    public static func fetchPlanLabel(
        credentials: AntigravityCredentials, transport: any HTTPTransport, now: Date
    ) async -> String? {
        let plan: CodeAssist? = try? await call(
            "loadCodeAssist", body: codeAssistBody, credentials: credentials, transport: transport, now: now)
        return plan?.paidTier?.name ?? plan?.currentTier?.name
    }

    private static func call<T: Decodable>(
        _ method: String, body: String = "{}",
        credentials: AntigravityCredentials, transport: any HTTPTransport, now: Date
    ) async throws -> T {
        var request = URLRequest(url: URL(string: baseURL + method)!)
        request.httpMethod = "POST"
        request.httpBody = Data(body.utf8)
        request.setValue("Bearer \(credentials.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Google answers 403 to every call whose User-Agent lacks "antigravity".
        request.setValue("AgentBar antigravity", forHTTPHeaderField: "User-Agent")
        request.httpShouldHandleCookies = false

        let response = try await transport.send(request)
        try response.requireOK(now: now)
        guard let value = try? JSONDecoder().decode(T.self, from: response.data) else {
            throw FetchError.decoding("malformed JSON in \(method) response")
        }
        return value
    }

    /// Each group's 5-hour bucket goes to the session slot and its weekly
    /// bucket to the weekly slot, labelled after the group ("Claude/GPT").
    private static func summaryWindows(_ summary: QuotaSummary) -> (session: [RateWindow], weekly: [RateWindow]) {
        var session: [RateWindow] = []
        var weekly: [RateWindow] = []
        for group in summary.groups ?? [] {
            let label = group.displayName.map(groupLabel)
            for bucket in group.buckets ?? [] {
                let window = window(remaining: bucket.remainingFraction, resetTime: bucket.resetTime, label: label)
                switch bucket.window {
                case "5h": session.append(window)
                case "weekly": weekly.append(window)
                default: continue
                }
            }
        }
        return (session, weekly)
    }

    /// Every `gemini-*` model draws on one pool; the tightest bucket stands
    /// for it. The model id breaks ties so the pick, and its reset, cannot
    /// flip between refreshes when the server reorders buckets.
    private static func geminiPool(_ quota: ModelQuota) -> RateWindow? {
        let gemini = (quota.buckets ?? []).filter { $0.modelId?.hasPrefix("gemini-") == true }
        let tightest = gemini.min {
            ($0.remainingFraction ?? 0, $0.modelId ?? "") < ($1.remainingFraction ?? 0, $1.modelId ?? "")
        }
        return tightest.map { window(remaining: $0.remainingFraction, resetTime: $0.resetTime, label: "Gemini") }
    }

    static func window(remaining: Double?, resetTime: String?, label: String?) -> RateWindow {
        // proto3 JSON omits zero values, so a missing fraction is an empty bucket.
        let remaining = remaining ?? 0
        // A full bucket reports a rolling placeholder (about now plus its
        // window) that would count down to a reset that never arrives.
        let resetsAt = remaining >= 1 ? nil : resetTime.flatMap(ISO8601.parse)
        return RateWindow(usedPercent: (1 - remaining) * 100, resetsAt: resetsAt, label: label)
    }

    /// "Claude and GPT models" → "Claude/GPT"; "Gemini Models" → "Gemini".
    static func groupLabel(_ displayName: String) -> String {
        var label = displayName
        if label.lowercased().hasSuffix(" models") { label.removeLast(" models".count) }
        return label.replacingOccurrences(of: " and ", with: "/")
    }
}

/// Proto3 JSON drops empty lists and zero numbers, so every field is optional.
private struct QuotaSummary: Decodable {
    struct Group: Decodable {
        let displayName: String?
        let buckets: [Bucket]?
    }
    struct Bucket: Decodable {
        let window: String?
        let remainingFraction: Double?
        let resetTime: String?
    }
    let groups: [Group]?
}

private struct ModelQuota: Decodable {
    struct Bucket: Decodable {
        let modelId: String?
        let remainingFraction: Double?
        let resetTime: String?
    }
    let buckets: [Bucket]?
}

private struct CodeAssist: Decodable {
    struct Tier: Decodable {
        let name: String?
    }
    let currentTier: Tier?
    let paidTier: Tier?
}
