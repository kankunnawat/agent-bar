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

    @Test func gaugeLabelNamesScopedPoolsAcrossBothDimensions() {
        #expect(PrimaryPresentation.gaugeLabel(
            for: RateWindow(usedPercent: 10, resetsAt: nil), kind: .session) == "5h")
        #expect(PrimaryPresentation.gaugeLabel(
            for: RateWindow(usedPercent: 10, resetsAt: nil, periodLabel: "mo"), kind: .session) == "mo")
        #expect(PrimaryPresentation.gaugeLabel(
            for: RateWindow(usedPercent: 40, resetsAt: nil, label: "api", periodLabel: "mo"), kind: .session)
            == "api mo")
        #expect(PrimaryPresentation.gaugeLabel(
            for: RateWindow(usedPercent: 10, resetsAt: nil, label: "Claude/GPT"), kind: .session)
            == "Claude/GPT 5h")
        #expect(PrimaryPresentation.gaugeLabel(
            for: RateWindow(usedPercent: 92, resetsAt: nil), kind: .weekly) == "wk")
        #expect(PrimaryPresentation.gaugeLabel(
            for: RateWindow(usedPercent: 12, resetsAt: nil, label: "Grok"), kind: .weekly) == "Grok wk")
        #expect(PrimaryPresentation.gaugeLabel(
            for: RateWindow(usedPercent: 20, resetsAt: nil, label: "Claude/GPT"), kind: .weekly)
            == "Claude/GPT wk")
    }

    @Test func heroScopedSummaryCoversClaudeCursorAndAntigravityShapes() {
        let alerts = AlertsConfig()
        // Claude: unscoped weekly (92%) is on the main gauge -> Fable (69%) appears in the sub-line.
        let claude = UsageSnapshot(
            session: RateWindow(usedPercent: 0, resetsAt: nil),
            weekly: RateWindow(usedPercent: 92, resetsAt: nil),
            scopedWeekly: [RateWindow(usedPercent: 69, resetsAt: nil, label: "Fable")],
            fetchedAt: now)
        #expect(PrimaryPresentation.heroScopedSummary(claude, alerts: alerts, now: now)
            == PrimaryPresentation.CompactCaption(text: "Fable wk 69%", isHot: false))

        // Claude when scoped Fable (81%) beats unscoped weekly (71%) -> sub-line shows all wk.
        let scopedTighter = UsageSnapshot(
            session: RateWindow(usedPercent: 10, resetsAt: nil),
            weekly: RateWindow(usedPercent: 71, resetsAt: nil),
            scopedWeekly: [RateWindow(usedPercent: 81, resetsAt: nil, label: "Fable")],
            fetchedAt: now)
        #expect(PrimaryPresentation.heroScopedSummary(scopedTighter, alerts: alerts, now: now)
            == PrimaryPresentation.CompactCaption(text: "all wk 71%", isHot: false))

        // Real Cursor shape: Grok in unscoped `weekly`, api/auto in `scopedSession`, plus on-demand spend.
        let cursor = UsageSnapshot(
            session: nil,
            weekly: RateWindow(usedPercent: 9, resetsAt: nil, label: "Grok"),
            scopedSession: [
                RateWindow(usedPercent: 40, resetsAt: nil, label: "api", periodLabel: "mo"),
                RateWindow(usedPercent: 12, resetsAt: nil, label: "auto", periodLabel: "mo"),
            ],
            spendSummary: "on-demand $4.50",
            fetchedAt: now)
        #expect(PrimaryPresentation.heroScopedSummary(cursor, alerts: alerts, now: now)
            == PrimaryPresentation.CompactCaption(text: "auto mo 12% · on-demand $4.50", isHot: false))

        // Real Antigravity shape: all windows are scoped (session == nil, weekly == nil).
        let antigravity = UsageSnapshot(
            session: nil,
            weekly: nil,
            scopedSession: [
                RateWindow(usedPercent: 30, resetsAt: nil, label: "Gemini"),
                RateWindow(usedPercent: 15, resetsAt: nil, label: "Claude/GPT"),
            ],
            scopedWeekly: [
                RateWindow(usedPercent: 22, resetsAt: nil, label: "Claude/GPT"),
            ],
            fetchedAt: now)
        #expect(PrimaryPresentation.heroScopedSummary(antigravity, alerts: alerts, now: now)
            == PrimaryPresentation.CompactCaption(text: "Claude/GPT 5h 15%", isHot: false))

        let spendOnly = UsageSnapshot(
            session: RateWindow(usedPercent: 20, resetsAt: nil),
            weekly: nil,
            spendSummary: "extra $1.20 of $10.00",
            fetchedAt: now)
        #expect(PrimaryPresentation.heroScopedSummary(spendOnly, alerts: alerts, now: now)
            == PrimaryPresentation.CompactCaption(text: "extra $1.20 of $10.00", isHot: false))
    }

    @Test func heroScopedSummarySurfacesNonWorstPoolRisk() {
        // Antigravity: Claude/GPT 90% resets in 10m (on gauge, under pace); Gemini 85%
        // projects full in 0:10 -> cue stays on Gemini in the footer, never on Claude/GPT's gauge.
        let antigravity = UsageSnapshot(
            session: nil,
            weekly: nil,
            scopedSession: [
                RateWindow(usedPercent: 90, resetsAt: now.addingTimeInterval(10 * 60), label: "Claude/GPT"),
                RateWindow(usedPercent: 85, resetsAt: now.addingTimeInterval(4 * 3600), label: "Gemini"),
            ],
            fetchedAt: now)
        #expect(PrimaryPresentation.heroScopedSummary(antigravity, alerts: AlertsConfig(), now: now)
            == PrimaryPresentation.CompactCaption(text: "Gemini 5h 85% (FULL 0:10)", isHot: true))
    }

    @Test func heroResetSummaryNamesLabelledPoolsAndKeepsMonthlyAlongsideGrok() {
        let wedReset = ISO8601.parse("2026-12-09T03:00:00Z")! // Wed 9 Dec, 10:00 +07
        let monReset = ISO8601.parse("2026-12-08T00:00:00Z")! // Tue 8 Dec, 07:00 +07
        let janReset = ISO8601.parse("2027-01-05T17:00:00Z")! // Wed 6 Jan, 00:00 +07

        // Claude/Codex: unscoped weekly -> plain "resets ..."
        let claude = UsageSnapshot(
            session: RateWindow(usedPercent: 0, resetsAt: now.addingTimeInterval(3_600)),
            weekly: RateWindow(usedPercent: 92, resetsAt: wedReset),
            fetchedAt: now)
        #expect(PrimaryPresentation.heroResetSummary(claude, now: now, timeZone: bangkok, locale: gb24)
            == "resets Wed 9 Dec, 10:00")

        // Real Cursor shape: monthly cycle in scopedSession + Grok in weekly -> gauge-style names.
        let cursor = UsageSnapshot(
            session: nil,
            weekly: RateWindow(usedPercent: 9, resetsAt: monReset, label: "Grok"),
            scopedSession: [
                RateWindow(usedPercent: 40, resetsAt: janReset, label: "api", periodLabel: "mo"),
            ],
            fetchedAt: now)
        #expect(PrimaryPresentation.heroResetSummary(cursor, now: now, timeZone: bangkok, locale: gb24)
            == "api mo resets Wed 6 Jan, 00:00 · Grok wk resets Tue 8 Dec, 07:00")

        // Real Antigravity shape: scoped weekly carries gauge-style name ("Claude/GPT wk").
        let antigravity = UsageSnapshot(
            session: nil,
            weekly: nil,
            scopedSession: [RateWindow(usedPercent: 10, resetsAt: now.addingTimeInterval(3_600), label: "Gemini")],
            scopedWeekly: [RateWindow(usedPercent: 25, resetsAt: wedReset, label: "Claude/GPT")],
            fetchedAt: now)
        #expect(PrimaryPresentation.heroResetSummary(antigravity, now: now, timeZone: bangkok, locale: gb24)
            == "Claude/GPT wk resets Wed 9 Dec, 10:00")

        // Short session-only reset stays on the 5h gauge row, not duplicated in the footer.
        let shortSessionOnly = UsageSnapshot(
            session: RateWindow(usedPercent: 20, resetsAt: now.addingTimeInterval(3_600)),
            weekly: nil,
            fetchedAt: now)
        #expect(PrimaryPresentation.heroResetSummary(shortSessionOnly, now: now, timeZone: bangkok, locale: gb24) == nil)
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
}
