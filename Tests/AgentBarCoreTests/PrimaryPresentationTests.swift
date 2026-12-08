import Foundation
import Testing
@testable import AgentBarCore

@Suite struct PrimaryPresentationTests {
    let now = ISO8601.parse("2026-12-06T14:20:00Z")!
    let bangkok = TimeZone(secondsFromGMT: 7 * 3600)!
    let gb24 = Locale(identifier: "en_GB")

    @Test func providerPrefixOmitsMatchingSingleAccountNames() {
        let work = Account(provider: .claude, path: "/a", label: "work", hidden: false)
        let codex = Account(provider: .codex, path: "/b", label: "default", hidden: false)
        let cursor = Account(provider: .cursor, path: "/c", label: "Cursor", hidden: false)
        let agy = Account(provider: .antigravity, path: "/d", label: "Antigravity", hidden: false)
        #expect(PrimaryPresentation.providerPrefix(for: work) == "Claude")
        #expect(PrimaryPresentation.providerPrefix(for: codex) == "Codex")
        #expect(PrimaryPresentation.providerPrefix(for: cursor) == nil)
        #expect(PrimaryPresentation.providerPrefix(for: agy) == nil)
    }

    @Test func compactCostCaptionRoundsAtTenDollarsAndDropsZero() {
        #expect(PrimaryPresentation.compactCostCaption(nil) == nil)
        #expect(PrimaryPresentation.compactCostCaption(.zero) == nil)
        #expect(PrimaryPresentation.compactCostCaption(UsageCost(today: 0, thirtyDay: 42)) == nil)
        #expect(PrimaryPresentation.compactCostCaption(UsageCost(today: 4.2, thirtyDay: 50)) == "$4.20")
        #expect(PrimaryPresentation.compactCostCaption(UsageCost(today: 27.15, thirtyDay: 200)) == "$27")
    }

    @Test func compactCaptionPrioritizesRiskThenJoinsCostAndReset() {
        let resets = now.addingTimeInterval(3 * 3600 + 49 * 60)
        let calm = UsageSnapshot(
            session: RateWindow(usedPercent: 2, resetsAt: resets),
            weekly: RateWindow(usedPercent: 5, resetsAt: nil),
            fetchedAt: now)
        #expect(PrimaryPresentation.compactCaption(
            for: calm, cost: UsageCost(today: 27.15, thirtyDay: 100), alerts: AlertsConfig(), now: now)
            == PrimaryPresentation.CompactCaption(text: "$27 · 3:49", isHot: false))
        #expect(PrimaryPresentation.compactCaption(
            for: calm, cost: UsageCost(today: 0, thirtyDay: 10), alerts: AlertsConfig(), now: now)
            == PrimaryPresentation.CompactCaption(text: "3:49", isHot: false))

        let hot = UsageSnapshot(
            session: RateWindow(usedPercent: 90, resetsAt: now.addingTimeInterval(WindowKind.session.duration / 2)),
            weekly: nil,
            fetchedAt: now)
        let hotCap = PrimaryPresentation.compactCaption(
            for: hot, cost: UsageCost(today: 50, thirtyDay: 200), alerts: AlertsConfig(), now: now)
        #expect(hotCap == PrimaryPresentation.CompactCaption(text: "FULL 0:16", isHot: true))

        let bare = UsageSnapshot(
            session: RateWindow(usedPercent: 0, resetsAt: nil), weekly: nil, fetchedAt: now)
        #expect(PrimaryPresentation.compactCaption(for: bare, cost: nil, alerts: AlertsConfig(), now: now) == nil)
    }

    @Test func bindingWeeklyNeverShowsSessionResetCountdown() {
        // Weekly binds at 85% (below default 90% weekly alert mark, so no risk cue)
        // and resets in 3 days; the 3:49 session countdown must NOT appear beside 85%.
        let sessionReset = now.addingTimeInterval(3 * 3600 + 49 * 60)
        let farWeeklyReset = now.addingTimeInterval(3 * 86_400)
        let farWeekly = UsageSnapshot(
            session: RateWindow(usedPercent: 10, resetsAt: sessionReset),
            weekly: RateWindow(usedPercent: 85, resetsAt: farWeeklyReset),
            fetchedAt: now)
        #expect(PrimaryPresentation.compactCaption(
            for: farWeekly, cost: UsageCost(today: 27.15, thirtyDay: 100), alerts: AlertsConfig(), now: now)
            == PrimaryPresentation.CompactCaption(text: "$27", isHot: false))
        #expect(PrimaryPresentation.compactCaption(
            for: farWeekly, cost: nil, alerts: AlertsConfig(), now: now) == nil)

        // When the binding weekly window itself resets within 24h, show its countdown.
        let nearWeekly = UsageSnapshot(
            session: RateWindow(usedPercent: 10, resetsAt: sessionReset),
            weekly: RateWindow(usedPercent: 85, resetsAt: now.addingTimeInterval(6 * 3600 + 30 * 60)),
            fetchedAt: now)
        #expect(PrimaryPresentation.compactCaption(
            for: nearWeekly, cost: nil, alerts: AlertsConfig(), now: now)
            == PrimaryPresentation.CompactCaption(text: "6:30", isHot: false))

        // When weekly binds at 88% and session 85% projects full in 0:26, name 5h.
        let sessionRiskUnderWeekly = UsageSnapshot(
            session: RateWindow(usedPercent: 85, resetsAt: now.addingTimeInterval(WindowKind.session.duration / 2)),
            weekly: RateWindow(usedPercent: 88, resetsAt: farWeeklyReset),
            fetchedAt: now)
        #expect(PrimaryPresentation.compactCaption(
            for: sessionRiskUnderWeekly, cost: nil, alerts: AlertsConfig(), now: now)
            == PrimaryPresentation.CompactCaption(text: "5h FULL 0:26", isHot: true))
    }

    @Test func bindingReadingBoundariesAndFallbacks() {
        let justUnder70 = UsageSnapshot(
            session: RateWindow(usedPercent: 10, resetsAt: nil),
            weekly: RateWindow(usedPercent: 69.9, resetsAt: nil),
            fetchedAt: now)
        #expect(RowPresentation.bindingReading(for: justUnder70)
            == BindingReading(percent: 10, tint: .normal, isWeekly: false))

        let exact70WeeklyWins = UsageSnapshot(
            session: RateWindow(usedPercent: 69, resetsAt: nil),
            weekly: RateWindow(usedPercent: 70, resetsAt: nil),
            fetchedAt: now)
        #expect(RowPresentation.bindingReading(for: exact70WeeklyWins)
            == BindingReading(percent: 70, tint: .warning, isWeekly: true))

        let exact70TieSessionWins = UsageSnapshot(
            session: RateWindow(usedPercent: 70, resetsAt: nil),
            weekly: RateWindow(usedPercent: 70, resetsAt: nil),
            fetchedAt: now)
        #expect(RowPresentation.bindingReading(for: exact70TieSessionWins)
            == BindingReading(percent: 70, tint: .warning, isWeekly: false))

        let hotWeekly = UsageSnapshot(
            session: RateWindow(usedPercent: 0, resetsAt: nil),
            weekly: RateWindow(usedPercent: 92, resetsAt: nil),
            fetchedAt: now)
        #expect(RowPresentation.bindingReading(for: hotWeekly)
            == BindingReading(percent: 92, tint: .critical, isWeekly: true))

        let weeklyOnly = UsageSnapshot(
            session: nil,
            weekly: RateWindow(usedPercent: 45, resetsAt: nil),
            fetchedAt: now)
        #expect(RowPresentation.bindingReading(for: weeklyOnly)
            == BindingReading(percent: 45, tint: .normal, isWeekly: true))

        let empty = UsageSnapshot(session: nil, weekly: nil, fetchedAt: now)
        #expect(RowPresentation.bindingReading(for: empty)
            == BindingReading(percent: 0, tint: .normal, isWeekly: false))
    }

    @Test func unpinnedIconSurfacesHotWeeklyOverCalmSession() {
        let personal = UsageSnapshot(
            session: RateWindow(usedPercent: 0, resetsAt: nil),
            weekly: RateWindow(usedPercent: 92, resetsAt: nil),
            fetchedAt: now)
        let work = UsageSnapshot(
            session: RateWindow(usedPercent: 2, resetsAt: nil),
            weekly: RateWindow(usedPercent: 5, resetsAt: nil),
            fetchedAt: now)
        let state = IconStateBuilder.build(
            states: [("personal", .ok(personal)), ("work", .ok(work))], pinnedID: nil)
        #expect(state == .normal(percent: 92, tint: .critical, isWeekly: true))
    }

    @Test func unpinnedIconTieBreakPrefersSessionOverWeekly() {
        let wkHot = UsageSnapshot(
            session: RateWindow(usedPercent: 0, resetsAt: nil),
            weekly: RateWindow(usedPercent: 85, resetsAt: nil),
            fetchedAt: now)
        let sessHot = UsageSnapshot(
            session: RateWindow(usedPercent: 85, resetsAt: nil),
            weekly: RateWindow(usedPercent: 20, resetsAt: nil),
            fetchedAt: now)
        let state = IconStateBuilder.build(
            states: [("a", .ok(wkHot)), ("b", .ok(sessHot))], pinnedID: nil)
        #expect(state == .normal(percent: 85, tint: .warning, isWeekly: false))
    }

    @Test func meterWindowFallsBackToWeeklyWithoutSession() {
        let session = RateWindow(usedPercent: 12, resetsAt: nil)
        let weekly = RateWindow(usedPercent: 40, resetsAt: nil)
        let both = RowPresentation.meterWindow(
            for: UsageSnapshot(session: session, weekly: weekly, fetchedAt: now))
        #expect(both?.window == session)
        #expect(both?.kind == .session)
        let weeklyOnly = RowPresentation.meterWindow(
            for: UsageSnapshot(session: nil, weekly: weekly, fetchedAt: now))
        #expect(weeklyOnly?.window == weekly)
        #expect(weeklyOnly?.kind == .weekly)
        #expect(RowPresentation.meterWindow(
            for: UsageSnapshot(session: nil, weekly: nil, fetchedAt: now)) == nil)
    }
}
