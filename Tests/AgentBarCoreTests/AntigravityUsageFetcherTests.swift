import Foundation
import Testing
@testable import AgentBarCore

/// Shapes copied from the live 2026-11-30 daily-host responses; values made up.
private let summaryFixture = """
{"groups":[{"displayName":"Claude and GPT models","description":"Shared by Claude and GPT models.",
  "buckets":[
    {"bucketId":"3p-weekly","displayName":"Weekly Limit Remaining","window":"weekly","remainingFraction":0.5},
    {"bucketId":"3p-5h","displayName":"Five Hour Limit Remaining","window":"5h","remainingFraction":0.25,
     "resetTime":"2026-11-30T16:00:00Z"}]}],
 "description":"Quota summary."}
"""

private let quotaFixture = """
{"buckets":[
  {"modelId":"gemini-3-flash","tokenType":"WTUS","remainingFraction":0.875,"resetTime":"2026-11-30T15:12:32Z"},
  {"modelId":"gemini-3-pro","tokenType":"WTUS","remainingFraction":0.75,"resetTime":"2026-11-30T15:12:32Z"},
  {"modelId":"claude-sonnet-4-6","tokenType":"WTUS","remainingFraction":0.25,"resetTime":"2026-11-30T16:00:00Z"},
  {"modelId":"tab_flash_lite","tokenType":"WTUS","remainingFraction":0.125}]}
"""

private let codeAssistFixture = """
{"currentTier":{"id":"standard-tier","name":"Antigravity"},"paidTier":{"id":"pro-tier","name":"Google AI Pro"}}
"""

private let base = "https://daily-cloudcode-pa.googleapis.com/v1internal:"

/// One handler that answers by method name, so the test does not depend on
/// call order; an unlisted method gets a 404.
private func transport(
    summary: (Int, String) = (200, summaryFixture),
    quota: (Int, String) = (200, quotaFixture),
    codeAssist: (Int, String) = (200, codeAssistFixture)
) -> MockTransport {
    let replies = ["retrieveUserQuotaSummary": summary, "retrieveUserQuota": quota, "loadCodeAssist": codeAssist]
    return MockTransport([{ request in
        let method = request.url?.absoluteString.replacingOccurrences(of: base, with: "") ?? ""
        let (status, json) = replies[method] ?? (404, "{}")
        return HTTPResponse(status: status, data: Data(json.utf8))
    }])
}

@Suite struct AntigravityUsageFetcherTests {
    let now = ISO8601.parse("2026-11-30T12:00:00Z")!
    let creds = AntigravityCredentials(accessToken: "fake-access", expiresAt: nil, email: "someone@example.com")

    private func fetch(_ transport: MockTransport) async throws -> UsageSnapshot {
        try await AntigravityUsageFetcher.fetch(credentials: creds, transport: transport, now: now)
    }

    @Test func mapsGeminiAndGroupPoolsAndPlan() async throws {
        let snap = try await fetch(transport())

        #expect(snap.session == nil)
        #expect(snap.weekly == nil)
        #expect(snap.scopedSession == [
            RateWindow(usedPercent: 25, resetsAt: ISO8601.parse("2026-11-30T15:12:32Z"), label: "Gemini"),
            RateWindow(usedPercent: 75, resetsAt: ISO8601.parse("2026-11-30T16:00:00Z"), label: "Claude/GPT"),
        ])
        #expect(snap.scopedWeekly == [RateWindow(usedPercent: 50, resetsAt: nil, label: "Claude/GPT")])
        #expect(snap.worstSession?.label == "Claude/GPT")
        #expect(snap.planLabel == "Google AI Pro")
        #expect(snap.fetchedAt == now)
    }

    @Test func sendsAuthorizedPostsWithAntigravityUserAgent() async throws {
        let transport = transport()
        _ = try await fetch(transport)

        #expect(transport.requests.map { $0.url?.absoluteString } == [
            base + "retrieveUserQuotaSummary", base + "retrieveUserQuota", base + "loadCodeAssist",
        ])
        #expect(transport.requests.map(\.httpBody) == [
            Data("{}".utf8), Data("{}".utf8),
            Data(#"{"metadata":{"ideType":"ANTIGRAVITY","platform":"DARWIN_ARM64","pluginType":"GEMINI"}}"#.utf8),
        ])
        for request in transport.requests {
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fake-access")
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            #expect(request.value(forHTTPHeaderField: "User-Agent")?.contains("antigravity") == true)
            #expect(request.httpShouldHandleCookies == false)
        }
    }

    @Test func missingFractionReadsFull() async throws {
        let summary = #"{"groups":[{"displayName":"Claude and GPT models","buckets":[{"window":"5h"}]}]}"#
        let quota = #"{"buckets":[{"modelId":"gemini-3-pro","resetTime":"2026-11-30T15:12:32Z"}]}"#
        let snap = try await fetch(transport(summary: (200, summary), quota: (200, quota)))
        #expect(snap.scopedSession == [
            RateWindow(usedPercent: 100, resetsAt: ISO8601.parse("2026-11-30T15:12:32Z"), label: "Gemini"),
            RateWindow(usedPercent: 100, resetsAt: nil, label: "Claude/GPT"),
        ])
    }

    @Test func fullBucketDropsRollingReset() async throws {
        let summary = #"{"groups":[{"displayName":"Claude and GPT models","buckets":"#
            + #"[{"window":"weekly","remainingFraction":1,"resetTime":"2026-12-07T12:00:05Z"}]}]}"#
        let quota = #"{"buckets":[{"modelId":"gemini-3-pro","remainingFraction":1,"resetTime":"2026-11-30T17:00:05Z"}]}"#
        let snap = try await fetch(transport(summary: (200, summary), quota: (200, quota)))
        #expect(snap.scopedSession == [RateWindow(usedPercent: 0, resetsAt: nil, label: "Gemini")])
        #expect(snap.scopedWeekly == [RateWindow(usedPercent: 0, resetsAt: nil, label: "Claude/GPT")])
    }

    @Test func geminiPoolIsTheLowestFractionWithAStableTieBreak() async throws {
        let early = #"{"modelId":"gemini-a","remainingFraction":0.5,"resetTime":"2026-11-30T15:00:00Z"}"#
        let late = #"{"modelId":"gemini-b","remainingFraction":0.5,"resetTime":"2026-11-30T16:00:00Z"}"#
        let fuller = #"{"modelId":"gemini-c","remainingFraction":0.75,"resetTime":"2026-11-30T14:00:00Z"}"#
        for order in [[late, fuller, early], [early, late, fuller]] {
            let quota = #"{"buckets":["# + order.joined(separator: ",") + "]}"
            let snap = try await fetch(transport(summary: (200, "{}"), quota: (200, quota)))
            #expect(snap.scopedSession == [
                RateWindow(usedPercent: 50, resetsAt: ISO8601.parse("2026-11-30T15:00:00Z"), label: "Gemini"),
            ])
        }
    }

    @Test func groupLabelKeepsNamesWithoutTheModelsSuffix() async throws {
        let summary = #"{"groups":[{"displayName":"Premium","buckets":[{"window":"5h","remainingFraction":0.5}]},"#
            + #"{"buckets":[{"window":"5h","remainingFraction":0.75}]}]}"#
        let snap = try await fetch(transport(summary: (200, summary), quota: (200, "{}")))
        #expect(snap.scopedSession.map(\.label) == ["Premium", nil])
    }

    @Test func mapsHTTPFailuresOnRequiredCalls() async {
        for status in [401, 403] {
            await #expect(throws: FetchError.unauthorized) { try await fetch(transport(summary: (status, "{}"))) }
            await #expect(throws: FetchError.unauthorized) { try await fetch(transport(quota: (status, "{}"))) }
        }
        await #expect(throws: FetchError.server(500)) { try await fetch(transport(summary: (500, "{}"))) }
        await #expect(throws: FetchError.decoding("malformed JSON in retrieveUserQuotaSummary response")) {
            try await fetch(transport(summary: (200, "<html>")))
        }
        await #expect(throws: FetchError.decoding("malformed JSON in retrieveUserQuota response")) {
            try await fetch(transport(quota: (200, #"{"buckets":"none"}"#)))
        }
    }

    @Test func failingPlanCallKeepsTheQuota() async throws {
        for codeAssist in [(500, "{}"), (403, "{}"), (200, "<html>")] {
            let snap = try await fetch(transport(codeAssist: codeAssist))
            #expect(snap.planLabel == nil)
            #expect(snap.scopedSession.count == 2)
        }
        let currentOnly = try await fetch(transport(codeAssist: (200, #"{"currentTier":{"name":"Antigravity"}}"#)))
        #expect(currentOnly.planLabel == "Antigravity")
    }

    @Test func noBucketsIsDecodingError() async {
        let unknownWindow = #"{"groups":[{"displayName":"Other","buckets":[{"window":"daily","remainingFraction":0.5}]}]}"#
        let tabOnly = #"{"buckets":[{"modelId":"tab_flash_lite","remainingFraction":0.5}]}"#
        for (summary, quota) in [("{}", "{}"), (unknownWindow, tabOnly)] {
            await #expect(throws: FetchError.decoding("quota response has no buckets")) {
                try await fetch(transport(summary: (200, summary), quota: (200, quota)))
            }
        }
    }
}
