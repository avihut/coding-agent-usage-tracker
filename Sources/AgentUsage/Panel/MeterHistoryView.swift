import Charts
import SwiftUI
import UsageCore

/// Per-limit history and forecast: the meter's sampled percent overlaid with
/// every model's cumulative token curve (normalized to the plot height), in
/// either the History span's trailing window or the limit window start-to-reset — the
/// latter with a now-notch separating measured from predicted, and the
/// prediction engine's dashed trajectory to the reset. The breakdown table
/// doubles as a legend: hovering a curve or its row focuses the pair and
/// dims the rest — one `focusedModel` drives both surfaces, so they can
/// never disagree.
struct MeterHistoryView: View {
    let meter: Meter
    let samples: [UsageSample]
    let timeline: [TokenSlot]
    let pricing: PricingTable
    let prediction: UsagePrediction?
    /// The forecast's overshoot for this meter's live window, when the host
    /// already priced one (the engine's map / the digest's mirror). Nil —
    /// the default — makes the card measure it itself from the very inputs
    /// it already holds, so the phrase renders whatever the caller knows.
    let overshoot: ForecastOvershoot?
    /// Closed-window records — with the samples' reset stamps, the pages
    /// the Current span can turn back to.
    let outcomes: [WindowOutcome]
    /// Names whose local sessions feed the breakdown, in the footer note.
    let agentName: String
    /// The harness this card belongs to (0.101.0). EXPLICIT, never an
    /// environment: the meter popover is hoisted to the panel's wrapper and
    /// the menu bar's hover card is its own hosting controller, so neither
    /// sits inside the section whose harness it shows.
    let style: HarnessStyle

    /// One-word span choices: a trailing window ending now, or the limit
    /// window itself, start to reset.
    enum Span: String, CaseIterable {
        case history = "History"
        case current = "Current"

        /// Legacy tolerance: this popover's per-meter @AppStorage choice was
        /// persisted as "Sliding"/"Window" before the rename — accept both
        /// so an existing on-disk choice keeps meaning what it meant instead
        /// of silently resetting to the default. The compiler still
        /// synthesizes the `rawValue` getter from each case's literal, so
        /// new choices persist as "History"/"Current".
        init?(rawValue: String) {
            switch rawValue {
            case "History", "Sliding": self = .history
            case "Current", "Window": self = .current
            default: return nil
            }
        }
    }

    /// The History span's trailing frame. Week-to-date follows the
    /// calendar locale's first weekday (Sunday or Monday).
    enum HistoryFrame: String, CaseIterable {
        case h5 = "5h"
        case h12 = "12h"
        case h24 = "24h"
        case week = "wk"
        case d7 = "7d"
        case d30 = "30d"

        func length(now: Date) -> TimeInterval {
            switch self {
            case .h5: return 5 * 3600
            case .h12: return 12 * 3600
            case .h24: return 24 * 3600
            case .week:
                let start = Calendar.current.dateInterval(of: .weekOfYear, for: now)?.start
                // A week only seconds old still deserves a visible frame.
                return max(3600, now.timeIntervalSince(start ?? now))
            case .d7: return 7 * 86400
            case .d30: return 30 * 86400
            }
        }

        var label: String {
            switch self {
            case .h5: return "last 5h"
            case .h12: return "last 12h"
            case .h24: return "last 24h"
            case .week: return "this week"
            case .d7: return "last 7 days"
            case .d30: return "last 30 days"
            }
        }
    }

    /// The span choice, remembered per meter across popover dismissals and
    /// relaunches — the single shared popover would otherwise leak one
    /// meter's choice onto the next while sweeping rows.
    @AppStorage private var span: Span
    /// The History frame, remembered the same way; defaults to the
    /// meter's native window scale.
    @AppStorage private var historyFrame: HistoryFrame
    /// Idle tolerance for the activity strip — adjustable in Settings.
    @AppStorage(ActivityGrace.storageKey)
    private var graceSeconds = ActivityGrace.defaultSeconds
    @State private var hoverDate: Date?
    /// The focused model — set by hovering its curve or its legend row.
    @State private var focusedModel: String?
    /// The activity-strip nub under the cursor, if any.
    @State private var hoveredSegment: ActivitySegment?
    /// The reset line under the cursor — its whole ended window lights up.
    @State private var hoveredReset: Date?
    /// A mid-window reset line under the cursor — a grant that emptied
    /// the meter without closing its window. Held apart from
    /// `hoveredReset` because nothing about it lights a window.
    @State private var hoveredGrant: ResetCliffs.Cliff?
    /// A reset lit by the notice that opened this card (v0.93.0): the moment
    /// a click on "Limit reset" points at. Drawn with a halo and spelled in
    /// the readout until the pointer takes over the chart. Held apart from
    /// `hoveredGrant` because nothing hovered put it there.
    @State private var pinnedReset: Date?
    /// Span/frame chosen FOR the pinned reset when the remembered ones
    /// don't contain it — transient, never written to the per-meter prefs.
    @State private var spanOverride: Span?
    @State private var frameOverride: HistoryFrame?
    /// Which limit window the Current span shows: 0 = the live one, k = the
    /// k-th observed window before it (`pastWindows[k - 1]`). Paged by the
    /// ‹ › arrows under the chart and by a two-finger horizontal swipe.
    @State private var windowOffset = 0
    /// Which way the last page turn went (-1 earlier, +1 later): an earlier
    /// window slides in from the left, the way a timeline reads.
    @State private var pageSlide = -1

    /// A reset moment to light on open — the notices section's click-through.
    let highlightReset: Date?
    /// Provider incidents for the outage floor under the session strip
    /// (v0.94.0). The floor exists only while the frame holds one.
    let outages: [OutageSpan]
    /// A click on an outage nub — the owner resolves the destination through
    /// the provider (`outageDestination`). Nil = nubs are hover-only.
    let onOpenOutage: ((OutageSpan) -> Void)?
    /// The outage nub under the cursor, on the second floor.
    @State private var hoveredOutage: WindowPlot.OutageNub?

    /// Whose card this is, when more than one account is metered — a
    /// monogram chip and the account's label above the header. Nil on a
    /// one-account Mac, where the card is exactly what it always was.
    struct AccountTitle: Equatable {
        let monogram: String
        let label: String
        /// "Payment due" while the account's sign-in or plan has lapsed
        /// (`UsageError.accountLabel`) — worn beside its name.
        var standing: String?
        /// Whether that lapse makes the account unusable (the red chip).
        var standingBlocks = false
    }

    let accountTitle: AccountTitle?
    /// "as of Wed 20:13" while the reading is OLD (`ReadingAge`): beside the
    /// meter's name, since nothing on the card is current — and no forecast
    /// is drawn (the owner hands none). Nil while current.
    let asOfCaption: String?

    init(
        meter: Meter, samples: [UsageSample], timeline: [TokenSlot],
        pricing: PricingTable, prediction: UsagePrediction?,
        overshoot: ForecastOvershoot? = nil,
        outcomes: [WindowOutcome] = [],
        agentName: String, providerID: String,
        style: HarnessStyle = .bundled,
        accountTitle: AccountTitle? = nil,
        asOfCaption: String? = nil,
        highlightReset: Date? = nil,
        outages: [OutageSpan] = [],
        onOpenOutage: ((OutageSpan) -> Void)? = nil
    ) {
        self.accountTitle = accountTitle
        self.asOfCaption = asOfCaption
        self.highlightReset = highlightReset
        self.outages = outages
        self.onOpenOutage = onOpenOutage
        self.meter = meter
        self.samples = samples
        self.timeline = timeline
        self.pricing = pricing
        self.prediction = prediction
        self.overshoot = overshoot
        self.outcomes = outcomes
        self.agentName = agentName
        self.style = style
        // Meter.id is positional within one provider's snapshot — the
        // provider prefix keeps two harnesses' "0-session" prefs apart.
        _span = AppStorage(
            wrappedValue: .history, "meterPopoverSpan-\(providerID).\(meter.id)")
        _historyFrame = AppStorage(
            wrappedValue: Self.defaultFrame(limitWindow: meter.limitWindow),
            "meterSlidingFrame-\(providerID).\(meter.id)")
    }

    /// A meter's native scale picks its default frame: 5h windows read at
    /// 5h, daily windows at 24h, weekly at 7d.
    private static func defaultFrame(limitWindow: TimeInterval?) -> HistoryFrame {
        let window = limitWindow ?? .infinity
        if window <= 6 * 3600 { return .h5 }
        if window <= 24 * 3600 { return .h24 }
        return .d7
    }

    /// The card's width: the plot, its bounds row and every one-line text
    /// are exactly this wide, and only the breakdown grid may widen the card
    /// (its model names never truncate). The hover popover pins its incident
    /// banner to it.
    static let chartWidth: CGFloat = 300
    private static let baseChartHeight: CGFloat = 124
    /// One floor's worth of height (≈1pt per domain unit at this size), so
    /// adding the outage floor never squeezes the plot.
    private static let outageFloorHeight: CGFloat = 7
    /// The chart grows by a floor while the frame holds an outage, and
    /// only then — a rare event shouldn't tax every chart. The popover
    /// resizes once, discretely, like the grid below it on a page turn.
    private var chartHeight: CGFloat {
        Self.baseChartHeight + (hasOutageFloor ? Self.outageFloorHeight : 0)
    }
    private var hasOutageFloor: Bool {
        let (start, end) = domain
        return !WindowPlot.outageNubs(outages, start: start, end: end, now: Date()).isEmpty
    }
    /// One width for Y-axis labels in both modes — sized for the widest
    /// token string TokenFormat.compact emits ("838.9M", six characters),
    /// so nothing wraps or truncates and the axis flipping between percent
    /// and tokens never resizes the plot.
    private static let axisLabelWidth: CGFloat = 42
    /// Vertical room (in domain percent units — the plot maps ~1 unit per
    /// point) a Y-axis label needs; standard marks closer than this to the
    /// projection mark are dropped instead of overlapped.
    private static let axisLabelClearance = 12.0
    /// The plot's own width: the chart frame less the Y-axis label column.
    /// X-axis eclipse math runs in this track space — a fraction-of-domain
    /// reach can't answer "would these two labels overlap", since a label's
    /// width is points and a domain is hours.
    private static let plotTrackWidth = chartWidth - axisLabelWidth
    /// Horizontal breathing room between two axis-row labels, in points:
    /// closer than this and the crossing's timestamp is crowding the tick.
    private static let xAxisLabelGap = 3.0
    /// How far right of its gridline Charts starts a time-axis label.
    private static let xAxisLabelInset = 4.0
    /// A caption2 axis label's drawn width, estimated the way `nowEclipsed`
    /// estimates the curve-tip name: that one measures an 8pt semibold label
    /// at 4.5pt per character plus 4pt of padding, i.e. 0.5625 × the point
    /// size per character. The axis row draws caption2 (10pt on macOS —
    /// caption1 measures 10pt too, so this one estimator also covers the
    /// base ticks, which take Charts' own default font). Measured against
    /// AppKit on macOS 15: "Mon 19:22" 52.3pt vs this estimate's 54.6,
    /// "Sun" 19.2 vs 20.9, "19:00" 28.7 vs 32.1 — it over-estimates by
    /// 4–12% and never under, which is the direction that keeps a
    /// near-touch silenced rather than drawn over.
    private static func captionWidth(_ text: String) -> Double {
        Double(text.count) * 5.625 + 4
    }
    // The Y domain's ceiling is dynamic — dataCeiling × 1.15, headroom
    // where the now and session-duration labels live, atop the data
    // instead of on it and inside the chart instead of crashing into the
    // stats line. The same trick the activity strip plays below 0.
    // (chartPlotStyle top padding is NOT this — it shifts the plot
    // against its own axis marks.)
    private static let weekdayTime: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE HH:mm"
        return formatter
    }()
    private static let dayName: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE"
        return formatter
    }()
    private static let monthDayTime: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d HH:mm"
        return formatter
    }()
    /// "Tue Aug 26" — which day a past page belongs to, in the stats line.
    private static let weekdayDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE MMM d"
        return formatter
    }()
    private static let monthDay: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d"
        return formatter
    }()

    /// A past page's calendar identity, the stats line's lead: "Sun Aug 23 ·
    /// 13:30–18:30" for a window inside one day, "Aug 23 13:30 – Aug 24
    /// 01:30" across midnight, "Aug 23 – Aug 30" for a week.
    private var pageRange: String {
        let (start, end) = domain
        if window > 24 * 3600 {
            return "\(Self.monthDay.string(from: start)) – \(Self.monthDay.string(from: end))"
        }
        if Calendar.current.isDate(start, inSameDayAs: end) {
            return "\(Self.weekdayDate.string(from: start)) · "
                + "\(UsageFormatting.clockTime(start))–\(UsageFormatting.clockTime(end))"
        }
        return "\(Self.monthDayTime.string(from: start)) – \(Self.monthDayTime.string(from: end))"
    }

    /// The limit window is provider data on the meter; the 7-day fallback
    /// only covers a meter whose provider didn't say (Claude always does).
    private var window: TimeInterval { meter.limitWindow ?? 7 * 86400 }
    private var orange: Color { style.accentColor }

    /// A live future reset unlocks the Current span; without one (stale data,
    /// missing reset) the picker hides and the view stays on History.
    private var liveReset: Date? {
        meter.resetsAt.flatMap { $0 > Date() ? $0 : nil }
    }

    private var effectiveSpan: Span { spanOverride ?? (liveReset == nil ? .history : span) }
    private var effectiveFrame: HistoryFrame { frameOverride ?? historyFrame }

    /// The windows this meter was seen running through before the live one,
    /// newest first — the Current span's pages. Observational only
    /// (`LimitWindows`): a stretch the app slept through is a gap, never a
    /// guessed page.
    private var pastWindows: [DateInterval] {
        LimitWindows.observed(
            label: meter.label, window: window, liveReset: liveReset,
            samples: samples, outcomes: outcomes)
    }

    /// The offset clamped to the pages that exist — a window closing while
    /// the popover is open, or a meter switch, must never strand it.
    private var pageIndex: Int { min(windowOffset, pastWindows.count) }

    /// True while the Current span shows the LIVE window — the only page
    /// with a now, a forecast, a crossing, and an open-ended session. Every
    /// past page is closed history and draws none of those.
    private var isLive: Bool { effectiveSpan == .current && pageIndex == 0 }

    private var domain: (start: Date, end: Date) {
        if effectiveSpan == .current, let reset = liveReset {
            if pageIndex > 0 {
                let page = pastWindows[pageIndex - 1]
                return (page.start, page.end)
            }
            return (reset.addingTimeInterval(-window), reset)
        }
        let now = Date()
        return (now.addingTimeInterval(-effectiveFrame.length(now: now)), now)
    }

    /// Lights the reset the opener pointed at. If the remembered span and
    /// frame already show the moment, nothing else moves; otherwise the
    /// card turns to History at the tightest frame that reaches back to it
    /// — transiently, the person's own choices stay saved.
    private func pinHighlight() {
        spanOverride = nil
        frameOverride = nil
        pinnedReset = nil
        guard let at = highlightReset else { return }
        windowOffset = 0
        let (start, end) = domain
        if start <= at, at <= end {
            pinnedReset = at
            releasePinLater(at)
            return
        }
        let now = Date()
        spanOverride = .history
        frameOverride = HistoryFrame.allCases.first {
            now.addingTimeInterval(-$0.length(now: now)) <= at
        } ?? .d30
        pinnedReset = at
        releasePinLater(at)
    }

    /// How long the highlight holds before the mark eases back to its
    /// everyday tint (v0.93.3, user-directed: a moment, not a state).
    private static let highlightHold: TimeInterval = 1.8

    /// The moment passes: the pin lifts and the color eases back. The
    /// transient span/frame stay where the click put them — the person is
    /// looking at that window, and yanking it back would be worse than
    /// the highlight lingering.
    private func releasePinLater(_ at: Date) {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.highlightHold))
            guard pinnedReset == at else { return }
            withAnimation(.easeOut(duration: 0.6)) { pinnedReset = nil }
        }
    }

    /// The measured cliff the pinned moment names, if the samples saw one
    /// near it — the halo then sits on the measurement, and the readout
    /// can say what the meter fell from.
    private var pinnedCliff: ResetCliffs.Cliff? {
        guard let pinnedReset else { return nil }
        func distance(_ cliff: ResetCliffs.Cliff) -> TimeInterval {
            abs(cliff.at.timeIntervalSince(pinnedReset))
        }
        guard let nearest = percentSeries.midWindow.min(by: { distance($0) < distance($1) }),
              distance(nearest) <= 15 * 60
        else { return nil }
        return nearest
    }

    /// Where the halo stands: the measured cliff when there is one, else
    /// the notice's own moment.
    private var pinnedMoment: Date? { pinnedCliff?.at ?? pinnedReset }

    /// What one window of this meter is called: a session, a week, or a
    /// generic window — "this session" live, "previous session" one page
    /// back, "3 sessions ago" beyond.
    private var windowNoun: String {
        meter.rank == 0 ? "session" : window >= 6 * 86400 ? "week" : "window"
    }

    private var spanLabel: String {
        switch effectiveSpan {
        case .current:
            switch pageIndex {
            case 0: "this \(windowNoun)"
            case 1: "previous \(windowNoun)"
            default: "\(pageIndex) \(windowNoun)s ago"
            }
        case .history: historyFrame.label
        }
    }

    /// One page step, shared by the arrows and the swipe: direction < 0 =
    /// an earlier window, > 0 = later (the heatmap pager's convention).
    /// No-ops at either edge. Hover state is cleared — a nub or reset from
    /// the previous page has no meaning on the new one.
    private func pageStep(_ direction: Int) {
        guard effectiveSpan == .current else { return }
        // Magnitude = how many pages; the arrows and swipes pass ±1, the
        // back-to-live button the whole distance (clamped below).
        let next = min(max(pageIndex - direction, 0), pastWindows.count)
        guard next != pageIndex else { return }
        hoverDate = nil
        focusedModel = nil
        hoveredSegment = nil
        hoveredReset = nil
        hoveredGrant = nil
        // Two transactions, deliberately. A removed view exits with the
        // transition it was RENDERED with, not the one the removing render
        // computes — so the direction must land in the view graph first
        // (this render), and the page flip follow in the next one; in one
        // transaction the outgoing chart slid by the PREVIOUS turn's
        // direction while the incoming one obeyed the new, which read as
        // the two halves moving apart.
        pageSlide = direction < 0 ? -1 : 1
        Task { @MainActor in windowOffset = next }
    }

    /// Jumps a paged-back Current span straight to the live window — the
    /// arrows walk one window at a time, and eleven sessions back is a long
    /// walk. Reserved at zero opacity on the live page so the row is stable.
    private var backToLiveButton: some View {
        let available = effectiveSpan == .current && pageIndex > 0
        return Button {
            pageStep(pastWindows.count)
        } label: {
            Image(systemName: "forward.end.circle.fill")
                .font(.system(size: 11, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.secondary)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .opacity(available ? 1 : 0)
        .disabled(!available)
        .help("Back to the current \(windowNoun)")
    }

    /// The ‹ / › page arrow flanking the domain labels. Unavailable
    /// directions — and the History span, which pages nothing — keep their
    /// slot at zero opacity so the row never reflows.
    private func pageArrow(direction: Int) -> some View {
        let available = effectiveSpan == .current
            && (direction < 0 ? pageIndex < pastWindows.count : pageIndex > 0)
        return Button {
            pageStep(direction)
        } label: {
            Image(systemName: direction < 0
                ? "chevron.left.circle.fill" : "chevron.right.circle.fill")
                .font(.system(size: 11, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.secondary)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .opacity(available ? 1 : 0)
        .disabled(!available)
        .help(direction < 0 ? "Previous \(windowNoun)" : "Next \(windowNoun)")
    }

    /// The frame dropdown: current choice + chevron, menu of the long
    /// labels. Same bare-button dressing as the panel's ⋯ menu — the
    /// default menu style wraps it in a bordered pull-down pill.
    private var framePicker: some View {
        Menu {
            Picker("Frame", selection: $historyFrame) {
                ForEach(HistoryFrame.allCases, id: \.self) { frame in
                    Text(frame.label).tag(frame)
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 2) {
                Text(historyFrame.rawValue)
                    .font(.caption2.weight(.semibold))
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 7, weight: .semibold))
            }
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private struct Point: Identifiable {
        let id: TimeInterval
        let t: Date
        let percent: Int
    }

    /// The samples the token normalization and the grant test read — NOT
    /// the drawn line (`percentSeries`, which keeps the sample before the
    /// frame so the reset cliff has a height to fall from).
    ///
    /// On the Current span the page IS one limit window, so its samples are
    /// picked by reset stamp (`WindowSamples`): the poll that lands on the
    /// boundary still reports the OLD window's percent, and taking it on
    /// time alone opened the window at that height — priced through
    /// `ModelCurves.windowPercentPerToken` it counted as spend and drew
    /// every curve a multiple too tall (user-reported 2026-09-24). The
    /// page's own end is the stamp to match: the live reset for the live
    /// page, and for a past page the observed stamp `LimitWindows` built it
    /// from — the very stamp its samples carry. A History frame straddles
    /// many windows and belongs to none, so it stays on time alone.
    private var points: [Point] {
        let (start, end) = domain
        let measuredEnd = min(end, Date())
        let own: [UsageSample] = effectiveSpan == .current
            ? WindowSamples.own(
                samples, label: meter.label, start: start, end: measuredEnd, reset: end)
            : samples.filter { $0.t >= start && $0.t <= measuredEnd }
        return own.compactMap { sample in
            sample.percents[meter.label].map {
                Point(id: sample.t.timeIntervalSince1970, t: sample.t, percent: $0)
            }
        }
    }

    private struct PercentSeries {
        let drawn: [Point]
        /// The reset moments inside the frame — where the drawn line
        /// cliffs, and where the vertical reset markers stand.
        let resets: [Date]
        /// Resets granted INSIDE a window in the frame: the line cliffs
        /// there too, but no window closed — drawn as their own mark.
        let midWindow: [ResetCliffs.Cliff]
    }

    /// The drawn percent series: the in-domain samples, the last sample
    /// before the frame (so the line enters at its true height), and a
    /// reset cliff wherever the percent dropped between neighbors — the
    /// line holds its level to the old window's end, falls to zero there,
    /// then climbs again. A limit reset is an instant, and sparse samples
    /// straddling it must not draw as a gradual decline. `points` alone
    /// keeps anchoring the token normalization: its first/last must stay
    /// in-domain.
    private var percentSeries: PercentSeries {
        let (start, end) = domain
        let measuredEnd = min(end, Date())
        var series: [ResetCliffs.Sample] = []
        var lastBefore: ResetCliffs.Sample?
        // Stamps carried across the polls that omitted them (`ResetCarry`),
        // so a grant that blanked the stamp classifies against the window
        // it happened inside instead of reading as a boundary.
        for sample in ResetCarry.fill(samples) where sample.t <= measuredEnd {
            guard let percent = sample.percents[meter.label] else { continue }
            let point = ResetCliffs.Sample(
                t: sample.t, percent: percent, resetsAt: sample.resets?[meter.label])
            if sample.t < start { lastBefore = point } else { series.append(point) }
        }
        if let lastBefore { series.insert(lastBefore, at: 0) }
        let cliffs = ResetCliffs.cliffs(
            between: series, window: window, currentReset: meter.resetsAt)
        var drawn = series.map {
            Point(id: $0.t.timeIntervalSince1970, t: $0.t, percent: $0.percent)
        }
        for cliff in cliffs {
            drawn.append(Point(
                id: cliff.at.timeIntervalSince1970 + 0.25, t: cliff.at, percent: cliff.from))
            drawn.append(Point(
                id: cliff.at.timeIntervalSince1970 + 0.75,
                t: cliff.at.addingTimeInterval(1), percent: 0))
        }
        let inFrame = cliffs.filter { $0.at >= start }
        return PercentSeries(
            drawn: drawn.sorted { $0.t < $1.t },
            resets: inFrame.filter { $0.kind == .windowEnd }.map(\.at),
            // The vendor's grants as every meter saw them — a session meter
            // already at zero when the account emptied still marks it.
            midWindow: VendorGrants.union(
                own: inFrame.filter { $0.kind == .midWindow },
                foreign: VendorGrants.observed(samples: samples, for: meter.label, through: measuredEnd)
                    .filter { $0.at >= start }))
    }

    /// This window's per-model usage, scoped for scoped meters — the rows of
    /// the shared table and the curves the chart overlays.
    private var windowRows: [ModelTokenUsage] {
        // Bounded by the page's own end: a past window's table must not
        // keep summing to now (a week page and a 5h page read identical).
        let all = WindowTokens.breakdown(
            timeline: timeline, from: domain.start, to: min(domain.end, Date()))
        return WindowTokens.scoped(all, needles: meter.countedScope)
    }

    /// The grid's rows: the whole frame normally; while an active nub is
    /// hovered, the same models re-tallied over just that session — and
    /// while a reset line is hovered, over the limit window that ended
    /// there (the true window, even the part outside the frame). The row
    /// set and order stay fixed — hover must never reflow the popover — so
    /// models silent during the slice read zero.
    private func sessionRows(base: [ModelTokenUsage]) -> [ModelTokenUsage] {
        if let reset = hoveredReset {
            return scopedRows(base: base, from: reset.addingTimeInterval(-window), to: reset)
        }
        guard let session = hoveredSegment, session.kind == .active else { return base }
        return scopedRows(base: base, from: session.sessionStart, to: session.end)
    }

    private func scopedRows(
        base: [ModelTokenUsage], from: Date, to: Date
    ) -> [ModelTokenUsage] {
        let slice = WindowTokens.breakdown(timeline: timeline, from: from, to: to)
        let byModel = Dictionary(uniqueKeysWithValues: slice.map { ($0.model, $0.tally) })
        return base.map {
            ModelTokenUsage(model: $0.model, tally: byModel[$0.model] ?? TokenTally())
        }
    }

    /// One model's cumulative curve, normalized so the busiest model's total
    /// spans the plot — magnitudes stay comparable between models while
    /// sharing the percent chart's 0...100 canvas.
    private struct ModelCurve {
        let model: String
        let color: Color
        let points: [(t: Date, normalized: Double)]
    }

    var body: some View {
        let rows = windowRows
        let colors = ModelPalette.assignment(for: rows.map(\.model), style: style)
        let scale = percentPerToken(rows: rows)
        let curves = modelCurves(rows: rows, colors: colors, percentPerToken: scale)
        // Resolved once here — see `crossingOvershoot`; the stats line and
        // the hover readout both read this one value.
        let overshootNow = crossingOvershoot
        VStack(alignment: .leading, spacing: 6) {
            if let accountTitle {
                HStack(spacing: 5) {
                    MonogramTile(monogram: accountTitle.monogram, focused: true, size: 14)
                    Text(accountTitle.label)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let standing = accountTitle.standing {
                        AccountStandingChip(label: standing, blocking: accountTitle.standingBlocks)
                    }
                }
                .frame(width: Self.chartWidth, alignment: .leading)
            }
            HStack(alignment: .firstTextBaseline) {
                Text(meter.label).font(.caption.bold())
                if let asOfCaption {
                    Text(asOfCaption)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                // The History span picks its trailing frame from a compact
                // dropdown beside the span picker; the Current span's frame
                // IS the limit window, so the dropdown hides there.
                if effectiveSpan == .history {
                    framePicker
                }
                if liveReset != nil {
                    SegmentedPicker(
                        title: "Span", selection: $span,
                        options: Span.allCases.map { ($0.rawValue, $0) })
                } else {
                    Text(spanLabel).font(.caption2).foregroundStyle(.secondary)
                }
            }
            // Fixed-size stats line: window totals normally, the focused
            // model's share while a curve/row pair is lit. Never reflows,
            // and never widens the popover — a one-line Text's ideal width
            // is its whole string, so a long line truncates at the plot's.
            // On a past page this line is the window's TITLE — "Sun Aug 23 ·
            // 13:30–18:30 · 10 sessions ago" — in primary weight, so which
            // window is on screen is the first thing read; the header above
            // stays identical to the live page's, and the height is fixed.
            HStack(spacing: 5) {
                if let focusedModel {
                    Circle()
                        .fill(colors[focusedModel] ?? .gray)
                        .frame(width: 6, height: 6)
                }
                Text(statsText(rows: rows, overshoot: overshootNow))
                    .font(.caption2.weight(isPageTitle ? .semibold : .regular))
                    .foregroundStyle(isPageTitle ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(width: Self.chartWidth, height: 14)
            if points.count < 2 && curves.isEmpty {
                Text(isLive || effectiveSpan == .history
                    ? "Collecting samples — this fills in as refreshes accumulate."
                    : "No samples retained for this \(windowNoun).")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .frame(width: Self.chartWidth, height: chartHeight)
            } else {
                // The 30s tick keeps the now-notch sliding and the sliding
                // domain honest while the popover stays open.
                // A page turn slides the chart the way the timeline reads —
                // an earlier window arrives from the left — clipped to the
                // chart's own fixed frame. Scoped to THIS subtree via the
                // value-keyed animation: the labels and the breakdown grid
                // below step discretely, so the popover resizes once,
                // natively, instead of chasing an animated height.
                ZStack {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        chart(curves: curves, now: context.date, percentPerToken: scale)
                    }
                    .id(pageIndex)
                    // Push: the incoming chart arrives from `edge` while the
                    // outgoing one leaves through the opposite edge, in
                    // lockstep — one transition for both halves, so they
                    // can't drift apart. Earlier windows arrive from the
                    // left, the way the timeline reads; a swipe to the
                    // right (fingers right = earlier) moves the chart right.
                    .transition(.push(from: pageSlide < 0 ? .leading : .trailing))
                }
                .frame(width: Self.chartWidth, height: chartHeight)
                .clipped()
                .animation(.easeInOut(duration: 0.28), value: pageIndex)
                // Two-finger horizontal swipes page windows like the arrows
                // below. Inert on History, whose frame is a trailing one.
                .background(HorizontalSwipeCatcher(enabled: effectiveSpan == .current) {
                    direction in pageStep(direction)
                })
            }
            domainLabels
            // As wide as the plot it reads, like the bounds row above: an
            // outage's readout runs past 500pt, and unbounded it would widen
            // the popover while the nub is hovered. It truncates instead.
            Text(resetReadout ?? grantReadout ?? pinnedReadout ?? segmentReadout
                ?? outageReadout
                ?? readout.map { readoutText($0, overshoot: overshootNow) } ?? hoverHint)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(readout == nil && segmentReadout == nil && resetReadout == nil
                    && grantReadout == nil && pinnedReadout == nil && outageReadout == nil
                    ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.secondary))
                .lineLimit(1)
                .frame(width: Self.chartWidth, height: 14, alignment: .leading)
            Divider()
            if rows.isEmpty {
                Text("No local token data in this window.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            } else {
                ModelBreakdownGrid(
                    rows: sessionRows(base: rows), colors: colors, pricing: pricing,
                    hoveredModel: $focusedModel)
            }
            Text("Local \(agentName) sessions on this Mac only.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        // A popover keeps the height of what can't vanish (docs/UI.md).
        .frame(minWidth: Self.chartWidth, alignment: .leading)
        .padding(10)
        // Meter switches reuse this view (single shared popover) — hover
        // state must not leak across.
        .onChange(of: meter.id) {
            hoverDate = nil
            focusedModel = nil
            hoveredSegment = nil
            hoveredReset = nil
            hoveredGrant = nil
            windowOffset = 0
            pinHighlight()
        }
        .onAppear(perform: pinHighlight)
        .onChange(of: highlightReset) { pinHighlight() }
        // Flipping to History and back lands on the live window again — and
        // a deliberate span choice ends the opener's transient one.
        .onChange(of: span) {
            windowOffset = 0
            spanOverride = nil
        }
        .onChange(of: historyFrame) { frameOverride = nil }
    }

    /// Grabbing distance is measured against this chart's pinned width —
    /// the audit chart passes its live plot width to the same helper.
    private func nearestReset(
        to date: Date, in resets: [Date], start: Date, end: Date
    ) -> Date? {
        WindowPlot.nearestReset(
            to: date, in: resets, span: end.timeIntervalSince(start),
            trackWidth: Self.chartWidth)
    }

    // MARK: - Chart

    private func chart(
        curves: [ModelCurve], now: Date, percentPerToken: Double?
    ) -> some View {
        let (start, end) = domain
        let measuredEnd = min(end, now)
        let series = percentSeries
        let spent = spentStretches(series)
        let segments = activitySegments(now: now, spent: spent)
        let drawnPercent = series.drawn
        // Y geometry scales from the tallest curve: the headroom band that
        // hosts the top labels is always 15% of the data ceiling, so the
        // Current span keeps its familiar 100→115 shape and a History frame
        // holding 2.6 limits gets 260→299 — labels never land on data.
        let ceiling = dataCeiling(curves)
        let plotTop = ceiling * 1.15
        // The stored hover re-anchored onto this render's freshly built
        // segments — see liveNub for why no direct comparison can do it.
        let hovered = hoveredSegment.flatMap { liveNub(for: $0, in: segments) }
        // The second floor: provider incidents overlapping the frame, an
        // ongoing one held open to now. Absent entirely when there are none.
        let outageNubs = WindowPlot.outageNubs(outages, start: start, end: end, now: now)
        let floorBottom = outageNubs.isEmpty ? Self.stripBottom : Self.outageBottom
        // Re-anchored by identity, not by dates: an ongoing nub's end moves
        // with now on every render.
        let hoveredOutageNub = hoveredOutage.flatMap { stored in
            outageNubs.first { $0.id == stored.id }
        }
        let focusedCurve = focusedModel.flatMap { model in curves.first { $0.model == model } }
        let nowLabelShown = hovered == nil && hoveredOutageNub == nil
            && !nowEclipsed(by: focusedCurve, now: now, start: start, end: end)
        return Chart {
            // Activity strip, iStat-style: a band under the plot floor —
            // orange where transcripts logged tokens, a faint track where
            // they didn't. Future (right of now) stays empty.
            RectangleMark(
                xStart: .value("Time", start), xEnd: .value("Time", measuredEnd),
                yStart: .value("Usage", Self.stripBottom),
                yEnd: .value("Usage", Self.stripTop))
            .foregroundStyle(Color.primary.opacity(0.08))
            ForEach(segments, id: \.start) { segment in
                RectangleMark(
                    xStart: .value("Time", segment.start), xEnd: .value("Time", segment.end),
                    yStart: .value("Usage", Self.stripBottom),
                    yEnd: .value("Usage", Self.stripTop))
                .foregroundStyle(nubColor(segment).opacity(nubOpacity(segment, hovered: hovered)))
            }
            // The outage floor under the sessions, severity-colored: a
            // vertical read answers "was I working while it was down". Its
            // own faint track so an empty stretch reads as "up".
            if !outageNubs.isEmpty {
                RectangleMark(
                    xStart: .value("Time", start), xEnd: .value("Time", measuredEnd),
                    yStart: .value("Usage", Self.outageBottom),
                    yEnd: .value("Usage", Self.outageTop))
                .foregroundStyle(Color.primary.opacity(0.08))
                ForEach(outageNubs) { nub in
                    RectangleMark(
                        xStart: .value("Time", nub.start), xEnd: .value("Time", nub.end),
                        yStart: .value("Usage", Self.outageBottom),
                        yEnd: .value("Usage", Self.outageTop))
                    .foregroundStyle(
                        WindowPlot.outageColor(nub.span)
                            .opacity(WindowPlot.outageOpacity(nub, hovered: hoveredOutageNub)))
                }
            }
            // Scaffolding under the data: a muted dashed vertical at each
            // reset that happened inside the frame, and — when the frame
            // holds more than one limit — a dashed horizontal pinning where
            // a single limit tops out. The percent line can never cross
            // that line; the token curves honestly can.
            // Conspicuous on purpose — the same lesson as the now rule:
            // anything softer vanishes against the dark material. The
            // hovered line goes full primary and its whole ended window
            // lights via the curtains below.
            WindowPlot.resets(series.resets, hovered: hoveredReset, ceiling: ceiling)
            WindowPlot.midWindowResets(
                series.midWindow.map(\.at), hovered: hoveredGrant?.at,
                highlighted: pinnedMoment, ceiling: ceiling, style: style)
            // Reset hover: curtain-dim everything outside the limit window
            // that ended at this line — the undimmed stretch IS the window
            // — with a solid twin marking where that window began. The
            // summary below re-tallies to the same window.
            if let hoveredReset {
                WindowPlot.resetCurtain(
                    hoveredReset, window: window,
                    start: start, end: end, ceiling: ceiling)
            }
            if effectiveSpan == .history,
               ceiling > 100 || end.timeIntervalSince(start) > window * 1.01 {
                RuleMark(y: .value("Usage", 100))
                    .foregroundStyle(.tertiary)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
            // Model curves underlay the percent line; the focused one draws
            // last so its full-opacity line sits on top of its dimmed peers.
            ForEach(drawOrder(curves), id: \.model) { curve in
                if focusedModel == curve.model {
                    ForEach(curve.points, id: \.t) { point in
                        AreaMark(
                            x: .value("Time", point.t),
                            yStart: .value("Usage", 0),
                            yEnd: .value("Usage", point.normalized))
                        .foregroundStyle(curve.color.opacity(0.15))
                        .interpolationMethod(.monotone)
                    }
                }
                ForEach(curve.points, id: \.t) { point in
                    LineMark(
                        x: .value("Time", point.t),
                        y: .value("Usage", point.normalized),
                        series: .value("Series", curve.model))
                    .foregroundStyle(curve.color.opacity(lineOpacity(curve.model)))
                    .interpolationMethod(.monotone)
                }
            }
            if focusedModel == nil {
                ForEach(drawnPercent) { point in
                    AreaMark(
                        x: .value("Time", point.t),
                        yStart: .value("Usage", 0),
                        yEnd: .value("Usage", Double(point.percent)))
                    .foregroundStyle(orange.opacity(0.18))
                    .interpolationMethod(.monotone)
                }
            }
            ForEach(drawnPercent) { point in
                LineMark(
                    x: .value("Time", point.t),
                    y: .value("Usage", Double(point.percent)),
                    series: .value("Series", "percent"))
                .foregroundStyle(orange.opacity(focusedModel == nil ? 1 : 0.3))
                .interpolationMethod(.monotone)
            }
            if isLive {
                // The prediction engine's trajectory: dashed, measured side
                // of the notch left alone. It speaks the risk ramp — accent
                // while the forecast is clean, yellow-to-red as the
                // projection climbs past the warning threshold.
                if let prediction, prediction.curve.count >= 2 {
                    let trajectory = riskColor(severity: prediction.severity) ?? orange
                    ForEach(prediction.curve, id: \.t) { point in
                        LineMark(
                            x: .value("Time", point.t),
                            y: .value("Usage", point.percent),
                            series: .value("Series", "prediction"))
                        .foregroundStyle(trajectory.opacity(focusedModel == nil ? 0.8 : 0.25))
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    }
                }
                // The now separator: everything left is measured, right is
                // ahead. Full primary — anything softer (.tertiary, then
                // .secondary) got lost against the chart. The rule stops at
                // 100 so its label sits in the headroom band above the data;
                // while a nub is hovered it yields the band to the
                // session-duration label.
                RuleMark(
                    x: .value("Now", now),
                    yStart: .value("Usage", floorBottom),
                    yEnd: .value("Usage", 100))
                    .foregroundStyle(.primary)
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .annotation(
                        position: .top, alignment: .center, spacing: 2,
                        overflowResolution: .init(x: .fit(to: .plot), y: .disabled)
                    ) {
                        if nowLabelShown {
                            // Frame-aware like every timestamp here: clock
                            // within a day, weekday + clock across days,
                            // date + clock past a week.
                            Text(timeLabel(now))
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundStyle(.primary)
                        }
                    }
                // Where the current pace hits the limit; the hatched region
                // beyond it is unusable. The crossing's timestamp lives in
                // the X axis row (always on), not up here — as an annotation
                // it landed on the strip's red nub and vanished into it.
                if let exhaust = exhaustDate {
                    RuleMark(
                        x: .value("Exhausted", exhaust),
                        yStart: .value("Usage", floorBottom),
                        yEnd: .value("Usage", 100))
                        .foregroundStyle(.red.opacity(0.75))
                        .lineStyle(StrokeStyle(lineWidth: 1))
                }
            }
            // Nub hover: dimming curtains cover the graph outside the
            // hovered slice — the slice keeps full strength, which IS the
            // highlight. Nubs dim via their own opacity (curtains stop at
            // the plot floor).
            if let hovered {
                WindowPlot.nubCurtain(hovered, start: start, end: end, ceiling: ceiling)
                // The session's duration, highlighted in the headroom band
                // and centered over its nub — the at-a-glance answer while
                // the readout line below spells out the range.
                PointMark(
                    x: .value("Time", hovered.start.addingTimeInterval(
                        hovered.end.timeIntervalSince(hovered.start) / 2)),
                    y: .value("Usage", ceiling))
                .symbolSize(0)
                .annotation(
                    position: .top, alignment: .center, spacing: 2,
                    overflowResolution: .init(x: .fit(to: .plot), y: .disabled)
                ) {
                    Text(UsageFormatting.duration(
                        hovered.end.timeIntervalSince(hovered.sessionStart)))
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(
                            hovered.kind == .exhausted
                                ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                }
            }
            // Outage hover: the same curtains around the incident's slice,
            // its length in the headroom band in its severity color; the
            // readout line below names it. The breakdown grid does not
            // re-tally — the outage is not this person's spend.
            if let hoveredOutageNub {
                WindowPlot.outageCurtain(hoveredOutageNub, start: start, end: end, ceiling: ceiling)
                PointMark(
                    x: .value("Time", hoveredOutageNub.start.addingTimeInterval(
                        hoveredOutageNub.end.timeIntervalSince(hoveredOutageNub.start) / 2)),
                    y: .value("Usage", ceiling))
                .symbolSize(0)
                .annotation(
                    position: .top, alignment: .center, spacing: 2,
                    overflowResolution: .init(x: .fit(to: .plot), y: .disabled)
                ) {
                    Text(UsageFormatting.duration(
                        (hoveredOutageNub.span.end ?? now)
                            .timeIntervalSince(hoveredOutageNub.span.start)))
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(WindowPlot.outageColor(hoveredOutageNub.span))
                }
            }
            // The focused model's name rides above its curve's tip — the
            // chart-side echo of the legend row. Labels are layered: this
            // outranks the now label (which yields on overlap) and the
            // strip's duration label can't coexist with a curve focus.
            if let focusedCurve, let tip = focusedCurve.points.last {
                PointMark(
                    x: .value("Time", tip.t),
                    y: .value("Usage", tip.normalized))
                .symbolSize(0)
                .annotation(
                    position: .top, alignment: .center, spacing: 2,
                    overflowResolution: .init(x: .fit(to: .plot), y: .disabled)
                ) {
                    Text(ModelNames.display(focusedCurve.model))
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(focusedCurve.color)
                }
            }
            if let readout {
                RuleMark(
                    x: .value("Time", readout.t),
                    yStart: .value("Usage", floorBottom),
                    yEnd: .value("Usage", ceiling))
                    .foregroundStyle(.quaternary)
                PointMark(
                    x: .value("Time", readout.t),
                    y: .value("Usage", Double(readout.percent)))
                .foregroundStyle(orange.opacity(readout.predicted ? 0.8 : 1))
                .symbolSize(30)
            }
        }
        .chartYScale(domain: floorBottom - 1...plotTop)
        // While a model is focused the axis speaks its language: the
        // gridlines re-labeled as tokens through the shared conversion,
        // climbing in steps of half a limit as far as the curves reach.
        // Both modes render labels at one fixed width — token strings are
        // wider than "100", and a mode flip must never resize the plot.
        .chartYAxis {
            if focusedModel != nil, let percentPerToken {
                AxisMarks(values: Array(stride(from: 0.0, through: ceiling, by: 50))) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let percent = value.as(Double.self) {
                            Text(TokenFormat.compact(Int(percent / percentPerToken)))
                                .fontWeight(.semibold)
                                .lineLimit(1)
                                .frame(width: Self.axisLabelWidth, alignment: .leading)
                        }
                    }
                }
            } else {
                // The projected-finish height gets its own labeled mark; a
                // standard label it would eclipse steps aside rather than
                // overlap (the projection is the one worth reading). Only
                // the LABEL steps aside — its gridline stays.
                let projection = axisProjection
                AxisMarks(values: [0, 50, 100]) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let percent = value.as(Double.self),
                           projection.map({ abs(Double(percent) - $0)
                               >= Self.axisLabelClearance }) ?? true {
                            Text("\(Int(percent))%")
                                .fontWeight(.semibold)
                                .lineLimit(1)
                                .frame(width: Self.axisLabelWidth, alignment: .leading)
                        }
                    }
                }
                if let projection {
                    AxisMarks(values: [projection]) { _ in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                        AxisValueLabel {
                            Text("\(Int(projection))%")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(
                                    riskColor(severity: prediction?.severity ?? 0) ?? orange)
                                .lineLimit(1)
                                .frame(width: Self.axisLabelWidth, alignment: .leading)
                        }
                    }
                }
            }
        }
        .chartXScale(domain: start...end)
        // A frame of several days labels its axis with day names at the
        // day boundaries — dates mean less than weekdays at that zoom.
        // Beyond ~a week the names would repeat, so the month scale keeps
        // the default date ticks; under two days, explicit whole-hour
        // clock ticks. When the forecast crosses the limit, the crossing's
        // timestamp joins the axis row in red — always on, never truncated
        // — and any base tick whose label its DRAWN extent would overlap
        // steps aside (the Y axis projection's eclipse idiom, applied to
        // time: labels blank, gridlines never).
        .chartXAxis {
            let length = end.timeIntervalSince(start)
            if length >= 48 * 3600, length <= 8 * 86400 {
                AxisMarks(values: dayTicks) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let day = value.as(Date.self) {
                            let label = Self.dayName.string(from: day)
                            if !tickLabelEclipsed(day, label: label) {
                                Text(label)
                                    .fontWeight(.semibold)
                                    .fixedSize()
                            }
                        }
                    }
                }
            } else if length < 48 * 3600 {
                // Always explicit at this zoom: automatic marks can't be
                // eclipsed by the crossing label, and once the window spans
                // midnight they grow date-bearing labels ("16 Aug at 00")
                // that collide. Whole-hour ticks stay clock-only.
                AxisMarks(values: hourTicks) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let date = value.as(Date.self) {
                            let label = UsageFormatting.clockTime(date)
                            if !tickLabelEclipsed(date, label: label) {
                                Text(label)
                                    .fontWeight(.semibold)
                                    .fixedSize()
                            }
                        }
                    }
                }
            } else {
                AxisMarks { _ in
                    AxisGridLine()
                    AxisValueLabel()
                        .font(.caption2.weight(.semibold))
                }
            }
            if let exhaust = exhaustDate {
                AxisMarks(values: [exhaust]) { _ in
                    // fixedSize + an edge-aware anchor: centered on its tick
                    // the label truncated against the plot edge whenever the
                    // crossing sat near the reset.
                    AxisValueLabel(anchor: exhaustLabelAnchor) {
                        Text(timeLabel(exhaust))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.red)
                            .fixedSize()
                    }
                }
            }
        }
        // Diagonal hatching over the unreachable region — the limit is spent
        // before the window ends, so everything past the crossing is dead
        // time. Drawn behind the marks so curves stay crisp over it.
        .chartBackground { proxy in
            GeometryReader { geo in
                // The forecast's dead zone and the windows that already ran
                // out hatch identically — one list, one painter.
                WindowPlot.unusableHatching(
                    unusableSpans(spent: spent), proxy: proxy, geometry: geo)
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle()
                    .fill(Color.clear)
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            guard let plotFrame = proxy.plotFrame else { return }
                            // The pointer taking the chart ends the opener's
                            // highlight; hover owns the marks from here.
                            if pinnedReset != nil { pinnedReset = nil }
                            let origin = geo[plotFrame].origin
                            let date = proxy.value(atX: location.x - origin.x, as: Date.self)
                            let yValue = proxy.value(atY: location.y - origin.y, as: Double.self)
                            hoverDate = date
                            // Below the plot floor the cursor is on the
                            // activity strip: nubs take the hover there,
                            // curves let go. Below THAT strip, on the
                            // outage floor, the incidents take it.
                            if let yValue, yValue < 0 {
                                if !outageNubs.isEmpty, yValue < Self.stripBottom - 1 {
                                    let hit = date.flatMap { d in outageNubs.first { $0.contains(d) } }
                                    if hoveredOutage != hit { hoveredOutage = hit }
                                    if hoveredSegment != nil { hoveredSegment = nil }
                                } else {
                                    let hit = date.flatMap { d in
                                        segments.first { $0.start <= d && d <= $0.end }
                                    }
                                    if hoveredSegment != hit { hoveredSegment = hit }
                                    if hoveredOutage != nil { hoveredOutage = nil }
                                }
                                if focusedModel != nil { focusedModel = nil }
                                if hoveredReset != nil { hoveredReset = nil }
                                if hoveredGrant != nil { hoveredGrant = nil }
                            } else {
                                if hoveredSegment != nil { hoveredSegment = nil }
                                if hoveredOutage != nil { hoveredOutage = nil }
                                // A reset line within reach takes the hover
                                // before curve focus — its ended window
                                // lights up instead.
                                let hit = date.flatMap { d in
                                    nearestReset(
                                        to: d, in: series.resets + series.midWindow.map(\.at),
                                        start: start, end: end)
                                }
                                let grant = hit.flatMap { h in series.midWindow.first { $0.at == h } }
                                let reset = grant == nil ? hit : nil
                                if hoveredReset != reset { hoveredReset = reset }
                                if hoveredGrant != grant { hoveredGrant = grant }
                                if hit != nil {
                                    if focusedModel != nil { focusedModel = nil }
                                } else {
                                    updateFocus(at: date, yValue: yValue, curves: curves)
                                }
                            }
                        case .ended:
                            hoverDate = nil
                            focusedModel = nil
                            hoveredSegment = nil
                            hoveredOutage = nil
                            hoveredReset = nil
                            hoveredGrant = nil
                        }
                    }
                    // An outage nub is a link to its incident report — the
                    // provider's rule, the notice row's destination.
                    .pointerStyle(hoveredOutage != nil && onOpenOutage != nil ? .link : .default)
                    .onTapGesture {
                        if let hoveredOutage, let onOpenOutage { onOpenOutage(hoveredOutage.span) }
                    }
            }
        }
        .frame(width: Self.chartWidth, height: chartHeight)
    }

    /// The activity strip's band, in chart-Y units below the plot floor.
    private static let stripBottom: Double = -7
    private static let stripTop: Double = -2
    /// The outage floor's band, below the strip with the same gap — present
    /// only while the frame holds an incident (the Y domain then reaches it).
    private static let outageBottom: Double = -14
    private static let outageTop: Double = -9

    /// The projected limit-crossing inside the Current span, if the current
    /// pace spends the meter before the window resets.
    private var exhaustDate: Date? {
        guard isLive,
              let exhaust = prediction?.exhaustsAt,
              exhaust > domain.start, exhaust < domain.end
        else { return nil }
        return exhaust
    }

    /// What covering this window's forecast crossing would cost, or nil
    /// when there is no crossing on screen to price: only the LIVE Current
    /// page has a forecast at all, and only a crossing inside it raises the
    /// question. The host's figure wins when it passed one; otherwise the
    /// card measures its own from the same inputs `ForecastOvershoot
    /// .estimate` takes — the prediction, this meter, its samples, the
    /// timeline and the rates, all of which are already on hand. Evaluate
    /// it ONCE per render (body binds it): the estimate walks the window's
    /// token breakdown, and the readout re-renders on every hover move.
    ///
    /// Nothing is drawn past 100 for it — the chart's story ends at the
    /// limit; the overshoot is a phrase, in the stats line and the readout.
    private var crossingOvershoot: ForecastOvershoot? {
        guard isLive, exhaustDate != nil, let prediction else { return nil }
        return overshoot ?? ForecastOvershoot.estimate(
            prediction: prediction, meter: meter, samples: samples,
            timeline: timeline, pricing: pricing, now: Date())
    }

    /// The Current span's projected finish height for the Y axis — only
    /// while the forecast stays within the limit (an exhausting one is the
    /// red rule's story) and the axis still speaks percent.
    private var axisProjection: Double? {
        guard isLive, focusedModel == nil,
              let prediction, prediction.exhaustsAt == nil,
              let projected = prediction.projectedAtReset, projected < 100
        else { return nil }
        return Double(projected)
    }

    /// Day-boundary X ticks, explicit (rather than `.stride(by: .day)`) so
    /// the exhaustion label can eclipse the ones it would overlap.
    private var dayTicks: [Date] {
        let (start, end) = domain
        let calendar = Calendar.current
        var day = calendar.startOfDay(for: start)
        if day < start { day = calendar.date(byAdding: .day, value: 1, to: day) ?? end }
        var ticks: [Date] = []
        while day <= end {
            ticks.append(day)
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return ticks
    }

    /// Whole-hour X ticks for sub-two-day frames, strided to land a handful
    /// of labels — clock-only, so a window spanning midnight never grows
    /// the wide date labels the automatic marks would use.
    private var hourTicks: [Date] {
        let (start, end) = domain
        let length = end.timeIntervalSince(start)
        let strideHours = length <= 6 * 3600 ? 1 : length <= 12 * 3600 ? 2 : 6
        let calendar = Calendar.current
        guard var tick = calendar.nextDate(
            after: start, matching: DateComponents(minute: 0, second: 0),
            matchingPolicy: .nextTime)
        else { return [] }
        var ticks: [Date] = []
        while tick <= end {
            ticks.append(tick)
            guard let next = calendar.date(byAdding: .hour, value: strideHours, to: tick)
            else { break }
            tick = next
        }
        return ticks
    }

    /// Near a plot edge the crossing's label hangs inward from its tick
    /// instead of centering on it — centered, the edge clipped it to "Sat…".
    private var exhaustLabelAnchor: UnitPoint {
        guard let exhaust = exhaustDate else { return .top }
        let (start, end) = domain
        let fraction = exhaust.timeIntervalSince(start) / end.timeIntervalSince(start)
        if fraction > 0.88 { return .topTrailing }
        if fraction < 0.12 { return .topLeading }
        return .top
    }

    /// The crossing's timestamp owns the stretch of the axis row it is
    /// actually DRAWN over: a base tick goes silent exactly when the red
    /// label's extent would overlap the tick's own, and never otherwise —
    /// the LABEL only, the tick's gridline stays on the chart. Both extents
    /// are computed in plot points (a domain fraction can't compare a
    /// label's width to a tick's), and the crossing's extent follows its
    /// edge-aware anchor: trailing-anchored it hangs entirely LEFT of its
    /// tick, leading-anchored entirely right, otherwise centered.
    private func tickLabelEclipsed(_ tick: Date, label: String) -> Bool {
        guard let exhaust = exhaustDate else { return false }
        let (start, end) = domain
        let span = end.timeIntervalSince(start)
        guard span > 0 else { return false }
        func x(_ date: Date) -> Double {
            date.timeIntervalSince(start) / span * Self.plotTrackWidth
        }
        let crossingX = x(exhaust)
        let crossingWidth = Self.captionWidth(timeLabel(exhaust))
        let (crossingLeft, crossingRight): (Double, Double)
        switch exhaustLabelAnchor {
        case .topTrailing: (crossingLeft, crossingRight) = (crossingX - crossingWidth, crossingX)
        case .topLeading: (crossingLeft, crossingRight) = (crossingX, crossingX + crossingWidth)
        default:
            (crossingLeft, crossingRight) =
                (crossingX - crossingWidth / 2, crossingX + crossingWidth / 2)
        }
        // A base tick's label HANGS RIGHT of its gridline — Charts' default
        // for a time axis — it is not centred on it (user-reported: centred
        // maths silenced "Wed", which was clear, and kept "Mon", which the
        // crossing's label then overprinted).
        let tickLeft = x(tick) + Self.xAxisLabelInset
        let tickRight = tickLeft + Self.captionWidth(label)
        return tickLeft < crossingRight + Self.xAxisLabelGap
            && tickRight > crossingLeft - Self.xAxisLabelGap
    }

    /// The strip's stretches are `WindowPlot.Nub` — the same type the audit
    /// chart draws — so the exhausted colouring and the hover curtains have
    /// one definition between the two charts.
    private typealias ActivitySegment = WindowPlot.Nub

    private func nubColor(_ segment: ActivitySegment) -> Color {
        WindowPlot.nubColor(segment.kind, accent: orange)
    }

    /// The stored hover re-anchored onto freshly built segments. No date
    /// field survives a rebuild — the sliding domain re-anchors at Date()
    /// every render, shifting every bucket boundary, and the trailing end /
    /// exhausted start move with time — so equality on any of them orphans
    /// the hover. The stored nub's midpoint finding the same-kind segment
    /// that contains it is drift-proof (drift is micro/30s-scale, nubs are
    /// minutes wide) — and it must be containment, not "the first
    /// exhausted": a remembered spent sliver peeping in at the domain's
    /// left edge once hijacked the forecast nub's hover, pinning a "1 min"
    /// readout to the far corner (v0.82.0). Only the exhausted hover then
    /// hunts for the nearest peer: its forecast boundary swings with every
    /// pace re-estimate (54 minutes in under a wall-clock minute,
    /// observed), far enough to orphan containment mid-hover. An orphaned
    /// active nub just drops the hover.
    private func liveNub(
        for stored: ActivitySegment, in segments: [ActivitySegment]
    ) -> ActivitySegment? {
        let mid = stored.start.addingTimeInterval(
            stored.end.timeIntervalSince(stored.start) / 2)
        let peers = segments.filter { $0.kind == stored.kind }
        if let held = peers.first(where: { $0.contains(mid) }) { return held }
        guard stored.kind == .exhausted else { return nil }
        return peers.min { gap($0, to: mid) < gap($1, to: mid) }
    }

    /// How far a moment sits outside a segment (0 inside it).
    private func gap(_ segment: ActivitySegment, to moment: Date) -> TimeInterval {
        min(abs(segment.start.timeIntervalSince(moment)),
            abs(segment.end.timeIntervalSince(moment)))
    }

    /// `hovered` is the live-resolved nub, an element of the same array being
    /// drawn, so the equality inside `WindowPlot.nubOpacity` is exact.
    private func nubOpacity(_ segment: ActivitySegment, hovered: ActivitySegment?) -> Double {
        WindowPlot.nubOpacity(segment, hovered: hovered)
    }

    /// "Wed 09:15 – Wed 14:15 · window 5 hr" while a reset line is
    /// hovered — the bounds and length of the limit window being lit.
    private var resetReadout: String? {
        hoveredReset.map { reset in
            let windowStart = reset.addingTimeInterval(-window)
            return "\(timeLabel(windowStart)) – \(timeLabel(reset)) · window "
                + UsageFormatting.duration(window)
        }
    }

    /// "Limit reset · ~Thu 21:10 · from 30%" while a mid-window reset line
    /// is hovered: the meter was emptied without its window closing. The
    /// tilde is honest — the API gives no moment for a grant, only the two
    /// polls it fell between.
    private var grantReadout: String? {
        hoveredGrant.map { grant in
            "Limit reset · ~\(timeLabel(grant.at))" + (grant.from > 0 ? " · from \(grant.from)%" : "")
        }
    }

    /// The lit reset's line, spelled like a hovered grant's — "from N%" only
    /// when the samples measured the fall.
    private var pinnedReadout: String? {
        guard let pinnedMoment else { return nil }
        let from = pinnedCliff.map(\.from) ?? 0
        return "Limit reset · ~\(timeLabel(pinnedMoment))" + (from > 0 ? " · from \(from)%" : "")
    }

    /// "Wed 09:15 – Wed 11:30 · active 2 hr 15 min" while a nub is hovered;
    /// the exhausted nub reads "unreachable" instead. A frame-clipped
    /// session reads from its true start, before the domain.
    private var segmentReadout: String? {
        hoveredSegment.map { segment in
            let verb = segment.kind == .exhausted ? "unreachable" : "active"
            return "\(timeLabel(segment.sessionStart)) – \(timeLabel(segment.end)) · \(verb) "
                + UsageFormatting.duration(
                    segment.end.timeIntervalSince(segment.sessionStart))
        }
    }

    /// "Outage · major · Wed 01:10 – Wed 03:20 · 2 hr 10 min · Claude Code"
    /// while an outage nub is hovered — the incident's true bounds.
    private var outageReadout: String? {
        hoveredOutage.map { WindowPlot.outageReadout($0, now: Date(), timeLabel: timeLabel) }
    }

    /// The scoped activity moments before `boundary`, walked backwards with
    /// the strip's grace bridging — the true start of a session whose nub
    /// the frame clips. Only computed for a first segment touching the
    /// domain's left edge.
    private func clippedSessionStart(before boundary: Date) -> Date? {
        let moments = timeline.compactMap { slot -> Date? in
            if !meter.inScope(slot.model) { return nil }
            return slot.t
        }
        return ActivityGrace.clippedStart(
            before: boundary, moments: moments, grace: graceSeconds)
    }

    /// Contiguous stretches of the measured domain where transcripts logged
    /// tokens (scoped meters count only their own model), bucketed so a week
    /// of minute slots collapses to a handful of marks.
    /// Spans in this frame the limit was already spent through, recalled
    /// from the samples by the same rule the "spent at 15:04" caption uses.
    /// Closed windows only — the live window's dead zone comes from the
    /// prediction's own crossing, drawn as the hatched region.
    ///
    /// Takes the already-built series rather than reaching for
    /// `percentSeries`: the render needs this twice (the ground region and
    /// the strip's colouring) and that property rebuilds the whole cliff
    /// walk each time it is touched.
    private func spentStretches(_ series: PercentSeries) -> [DateInterval] {
        let (start, end) = domain
        return ExhaustedStretches.build(
            resets: series.resets, grants: series.midWindow.map(\.at), window: window,
            meterLabel: meter.label, samples: samples,
            domain: DateInterval(start: start, end: end))
    }

    /// Every span in this frame nothing could land in: the windows that
    /// already ran out, plus the live window's dead zone from the projected
    /// crossing to the frame's end. One list so the hatching can't drift
    /// between a remembered exhaustion and a forecast one.
    private func unusableSpans(spent: [DateInterval]) -> [DateInterval] {
        let (_, end) = domain
        guard let exhaust = exhaustDate, exhaust < end else { return spent }
        return spent + [DateInterval(start: exhaust, end: end)]
    }

    private func activitySegments(now: Date, spent: [DateInterval]) -> [ActivitySegment] {
        // Month scale: sessions are minutes-to-hours wide — sub-pixel
        // slivers or misleading bucket-wide blobs at this zoom. The strip
        // goes quiet rather than cluttered; the heatmap owns that scale.
        if effectiveSpan == .history, historyFrame == .d30 { return [] }
        let start = domain.start
        let end = min(domain.end, now)
        let span = end.timeIntervalSince(start)
        guard span > 0 else { return [] }
        let bucket = max(60, span / 120)
        var active = Array(repeating: false, count: Int(span / bucket) + 1)
        for slot in timeline where slot.t >= start && slot.t <= end {
            if !meter.inScope(slot.model) { continue }
            let index = Int(slot.t.timeIntervalSince(start) / bucket)
            if active.indices.contains(index) { active[index] = true }
        }
        var segments: [ActivitySegment] = []
        var runStart: Int?
        for (index, isActive) in active.enumerated() {
            if isActive, runStart == nil { runStart = index }
            if !isActive, let run = runStart {
                segments.append(ActivitySegment(
                    start: start.addingTimeInterval(Double(run) * bucket),
                    end: start.addingTimeInterval(Double(index) * bucket)))
                runStart = nil
            }
        }
        if let run = runStart {
            segments.append(ActivitySegment(
                start: start.addingTimeInterval(Double(run) * bucket), end: end))
        }
        // Human-scale pauses — reading, typing a reply — are still the same
        // session: gaps within the grace period get bridged (0 = raw Claude
        // activity only), and the newest stretch is held open to now while
        // its idle time could still turn out to be such a pause; once the
        // gap outgrows the grace, the nub snaps back to the session's true
        // end. The hold caps at the exhausted boundary — a session can't
        // run into the unreachable region.
        let stitched = ActivityGrace.stitch(
            segments.map { DateInterval(start: $0.start, end: $0.end) },
            grace: graceSeconds)
        // A closed page's last session ended when it ended — only the live
        // window has a session that may still be going.
        segments = (isLive
            ? ActivityGrace.holdOpen(
                stitched, until: min(end, exhaustDate ?? end), grace: graceSeconds)
            : stitched
        ).map { ActivitySegment(start: $0.start, end: $0.end) }
        // Windows that already CLOSED spent-out: the stretch between the
        // crossing and the reset reads red, so a frame holding several
        // windows shows every one it ran out of, not just the live one.
        segments = WindowPlot.marking(segments, exhausted: spent)
        // A session the frame clips at its left edge is longer than its
        // nub: walk the timeline before the domain (same grace bridging)
        // for its true start, so hover reports the whole session.
        if let first = segments.first, first.kind == .active,
           first.start.timeIntervalSince(start) < 1 {
            segments[0].fullStart = clippedSessionStart(before: first.start)
        }
        // The dead stretch gets its own nub at the strip's end, so the
        // unreachable region reads from the strip too.
        if let exhaust = exhaustDate {
            segments.append(ActivitySegment(
                start: exhaust, end: domain.end, kind: .exhausted))
        }
        return segments
    }

    /// Unfocused curves first, the focused one last (drawn on top).
    private func drawOrder(_ curves: [ModelCurve]) -> [ModelCurve] {
        guard let focusedModel else { return curves }
        return curves.filter { $0.model != focusedModel }
            + curves.filter { $0.model == focusedModel }
    }

    private func lineOpacity(_ model: String) -> Double {
        guard let focusedModel else { return 0.55 }
        return model == focusedModel ? 1 : 0.15
    }

    /// Graph-side focus: the curve whose value at the cursor's time sits
    /// nearest the cursor's height wins, within a grab distance — otherwise
    /// the hover is about the percent line/whitespace and nothing focuses.
    private func updateFocus(at date: Date?, yValue: Double?, curves: [ModelCurve]) {
        guard let date, let yValue else { return }
        var best: (model: String, distance: Double)?
        for curve in curves {
            guard let value = interpolate(curve.points, at: date) else { continue }
            let distance = abs(value - yValue)
            if best == nil || distance < best!.distance {
                best = (curve.model, distance)
            }
        }
        let hit = (best?.distance ?? .infinity) <= 8 ? best?.model : nil
        if focusedModel != hit { focusedModel = hit }
    }

    private func interpolate(
        _ pts: [(t: Date, normalized: Double)], at date: Date
    ) -> Double? {
        guard let first = pts.first, let last = pts.last else { return nil }
        // A curve begins where its model's usage begins — before that
        // there is no line to grab, so nothing focuses.
        if date < first.t { return nil }
        if date == first.t { return first.normalized }
        if date >= last.t { return last.normalized }
        for (p0, p1) in zip(pts, pts.dropFirst()) where date <= p1.t {
            let span = p1.t.timeIntervalSince(p0.t)
            guard span > 0 else { return p1.normalized }
            let fraction = date.timeIntervalSince(p0.t) / span
            return p0.normalized + fraction * (p1.normalized - p0.normalized)
        }
        return last.normalized
    }

    /// The chart's one tokens→percent conversion: the percent the meter
    /// GAINED over the visible window (`ModelCurves.windowPercentPerToken`
    /// — the window entered at zero; drops excluded, so a vendor grant
    /// inside it counts what was bought before AND after), divided by the
    /// tokens spent in it. Under this scale the models' combined spend
    /// meets the percent curve's growth exactly, so a scoped meter's one
    /// model rides ON its percent line up to a grant — and the Y axis can
    /// speak tokens by dividing back. Nil when percent data is missing or
    /// flat — curves then fall back to busiest-model scaling and the axis
    /// stays percent.
    private func percentPerToken(rows: [ModelTokenUsage]) -> Double? {
        if effectiveSpan == .history {
            return historyPercentPerToken ?? frameGainsPercentPerToken(rows: rows)
        }
        return ModelCurves.windowPercentPerToken(
            percents: points.map(\.percent), tokens: WindowTokens.total(rows).total)
    }

    /// The History span's anchor. Its frame can straddle resets, where
    /// percent deltas lie, so one limit's worth of tokens is measured on
    /// the CURRENT live window instead: the percent that window has gained
    /// over the tokens spent since it began — the same window rule as the
    /// Current span, so a grant inside the live window prices tokens the
    /// same on both spans. Curves normalized by it read as fractions of a
    /// single limit — and may honestly exceed it across a frame longer
    /// than one window. The live window's own samples are picked by stamp
    /// (`WindowSamples`), like the Current span's: the poll on the boundary
    /// still reads the window before it.
    private var historyPercentPerToken: Double? {
        guard let reset = liveReset else { return nil }
        let now = Date()
        let windowStart = reset.addingTimeInterval(-window)
        let all = WindowTokens.breakdown(timeline: timeline, from: windowStart, to: now)
        let scoped = WindowTokens.scoped(all, needles: meter.countedScope)
        let percents = WindowSamples.percents(
            samples, label: meter.label, start: windowStart, end: now, reset: reset)
        return ModelCurves.windowPercentPerToken(
            percents: percents, tokens: WindowTokens.total(scoped).total)
    }

    /// Fallback anchor for frames the live window can't price: a young 5h
    /// window whose local tokens haven't landed yet (the activity scan is
    /// ~1/min behind the transcript), usage spent on another surface, a
    /// percent still at 0, or an expired meter with no live reset at all.
    /// The percent GAINED across the visible frame — drops at resets
    /// excluded, so a sawtooth doesn't cancel itself — over the tokens
    /// spent in it. Coarser than the live-window anchor, but it keeps the
    /// axis speaking tokens whenever the frame holds any growth at all;
    /// nil only when even that is missing.
    private func frameGainsPercentPerToken(rows: [ModelTokenUsage]) -> Double? {
        let total = WindowTokens.total(rows).total
        guard total > 0 else { return nil }
        return ModelCurves.gainsPercentPerToken(
            percents: points.map(\.percent), tokens: total)
    }

    /// Layered labels: when the focused model's name and the now label
    /// would collide, the now label (the lower layer) disappears for the
    /// moment. Extents are estimated in track space — close enough for a
    /// yield decision.
    private func nowEclipsed(
        by curve: ModelCurve?, now: Date, start: Date, end: Date
    ) -> Bool {
        guard let curve, let tip = curve.points.last else { return false }
        let span = end.timeIntervalSince(start)
        guard span > 0 else { return false }
        let xNow = now.timeIntervalSince(start) / span * Self.chartWidth
        let xLabel = tip.t.timeIntervalSince(start) / span * Self.chartWidth
        let labelWidth = Double(ModelNames.display(curve.model).count) * 4.5 + 4
        return abs(xLabel - xNow) < (labelWidth + 18) / 2
    }

    /// Colours the curves core built. The Current span is one window —
    /// nothing can honestly exceed one limit there, so the cap is a safety
    /// net; a History frame can span several windows and the overshoot IS
    /// the information. So is a vendor grant inside the window: the spend
    /// it forgave still happened, the curve climbs on past the percent
    /// that no longer contains it, and its tip stays the window's token
    /// total — capped, it would flatten at 100 and lie.
    private func modelCurves(
        rows: [ModelTokenUsage], colors: [String: Color], percentPerToken: Double?
    ) -> [ModelCurve] {
        let end = min(domain.end, Date())
        let cap = effectiveSpan == .current
            && !ModelCurves.holdsGrant(percents: points.map(\.percent))
        return ModelCurves.build(
            models: rows.map(\.model),
            moments: timeline.map {
                ModelCurves.Moment(model: $0.model, t: $0.t, amount: $0.tally.total)
            },
            start: domain.start, end: end,
            percentPerToken: percentPerToken, cap: cap
        ).map { curve in
            ModelCurve(
                model: curve.model,
                color: colors[curve.model] ?? .gray,
                points: curve.points.map { ($0.t, $0.value) })
        }
    }

    /// The tallest drawn value: 100 in the Current span (curves cap there),
    /// beyond it when a History frame — or a window the vendor granted a
    /// reset inside — holds more than one limit's worth.
    /// The plot top and the label headroom band scale from it.
    private func dataCeiling(_ curves: [ModelCurve]) -> Double {
        max(100, curves.flatMap { $0.points }.map { $0.normalized }.max() ?? 100)
    }

    // MARK: - Text lines

    /// "89.2M tokens this session", or the focused model's slice of it —
    /// and, on the live page of a window the forecast spends, what covering
    /// the overshoot would cost: "… · ~$38.40 extra (≈11% over)".
    ///
    /// The phrase joins the window's own line only while no model is
    /// focused: a focused line is that model's share, its own story, and
    /// the two together would truncate at the plot's width rather than
    /// widen the card (the v0.99.2 rule — this Text is pinned to
    /// `chartWidth` with `lineLimit(1)`).
    private func statsText(
        rows: [ModelTokenUsage], overshoot: ForecastOvershoot? = nil
    ) -> String {
        if effectiveSpan == .current, pageIndex > 0 {
            if let focusedModel, let row = rows.first(where: { $0.model == focusedModel }) {
                return "\(row.displayName) · \(TokenFormat.compact(row.tally.total)) tokens · \(pageRange)"
            }
            return "\(pageRange) · \(spanLabel)"
        }
        if let focusedModel, let row = rows.first(where: { $0.model == focusedModel }) {
            return "\(row.displayName) · \(TokenFormat.compact(row.tally.total)) tokens \(spanLabel)"
        }
        let line = "\(TokenFormat.compact(WindowTokens.total(rows).total)) tokens \(spanLabel)"
        guard let overshoot else { return line }
        return "\(line) · \(UsageFormatting.overshootCaption(overshoot))"
    }

    /// The stats line reads as the page's title — primary, semibold — on a
    /// past page while no model is focused (a focus turns it back into the
    /// model's share, in the usual secondary voice).
    private var isPageTitle: Bool {
        effectiveSpan == .current && pageIndex > 0 && focusedModel == nil
    }

    private var hoverHint: String {
        focusedModel.map { "\(ModelNames.display($0)) focused" }
            ?? "Hover the graph for point details"
    }

    /// Start and end of the visible domain under the chart — in Current span
    /// the end is the reset itself.
    private var domainLabels: some View {
        let (start, end) = domain
        // A past page's bounds carry their day (timeLabel does that for
        // every non-live page); the end repeats it only across midnight.
        let sameDay = Calendar.current.isDate(start, inSameDayAs: end)
        return HStack(spacing: 4) {
            pageArrow(direction: -1)
            Text(timeLabel(start))
            Spacer()
            Text(effectiveSpan == .history ? "now"
                : isLive ? "resets \(timeLabel(end))"
                : "reset \(sameDay ? UsageFormatting.clockTime(end) : timeLabel(end))")
            pageArrow(direction: 1)
            backToLiveButton
        }
        .font(.caption2)
        .foregroundStyle(.tertiary)
        .frame(width: Self.chartWidth)
    }

    /// Frame-aware timestamps: hours within a day, weekday + time across
    /// several days, month + day once weekday names would repeat.
    private func timeLabel(_ date: Date) -> String {
        let (start, end) = domain
        let length = end.timeIntervalSince(start)
        // A past page is some other day, or some other week — a bare clock
        // time or a weekday name can't say which. Month + day always.
        if effectiveSpan == .current, !isLive { return Self.monthDayTime.string(from: date) }
        if length > 8 * 86400 { return Self.monthDayTime.string(from: date) }
        if length > 24 * 3600 { return Self.weekdayTime.string(from: date) }
        return UsageFormatting.clockTime(date)
    }

    // MARK: - Hover readout

    /// A continuously-hoverable reading: measured percent is interpolated
    /// between the surrounding samples; right of the now-notch the value
    /// comes off the prediction curve and says so. Tokens attribute to the
    /// enclosing poll interval (measured side only).
    private struct Readout {
        let t: Date
        let percent: Int
        let from: Date?
        let to: Date?
        let predicted: Bool
    }

    private var readout: Readout? {
        // Point readouts belong to the percent/prediction lines; in focus
        // mode the stats line carries the numbers, and on the activity
        // strip the segment readout does.
        guard focusedModel == nil, hoveredSegment == nil, let hoverDate else { return nil }
        let now = Date()
        let (domainStart, domainEnd) = domain
        let t = min(max(hoverDate, domainStart), domainEnd)
        if isLive, t > now {
            guard let prediction,
                  let projected = PredictionEngine.percent(onCurve: prediction.curve, at: t)
            else { return nil }
            return Readout(
                t: t, percent: Int(projected.rounded()), from: nil, to: nil, predicted: true)
        }
        // Interpolate on the drawn series — the reset cliffs included, so
        // the readout steps where the line steps.
        let all = percentSeries.drawn
        guard let first = all.first, let last = all.last else { return nil }
        if t <= first.t {
            return Readout(t: t, percent: first.percent, from: nil, to: nil, predicted: false)
        }
        if t >= last.t {
            return Readout(t: t, percent: last.percent, from: last.t, to: t, predicted: false)
        }
        let index = all.lastIndex { $0.t <= t } ?? 0
        let p0 = all[index]
        let p1 = all[index + 1]
        let span = p1.t.timeIntervalSince(p0.t)
        let fraction = span > 0 ? t.timeIntervalSince(p0.t) / span : 0
        let percent = Double(p0.percent) + fraction * Double(p1.percent - p0.percent)
        return Readout(
            t: t, percent: Int(percent.rounded()), from: p0.t, to: p1.t, predicted: false)
    }

    /// "14:32 · 34% · 1.2M tokens · $3.40" measured; "16:05 · proj. 41%"
    /// beyond the notch — and past the forecast's crossing, what the rest
    /// of that projection would cost to cover: "20:10 · proj. 111% ·
    /// ~$38.40 extra (≈11% over)". Left of the crossing the projection is
    /// still inside the limit and there is nothing to buy.
    private func readoutText(
        _ readout: Readout, overshoot: ForecastOvershoot? = nil
    ) -> String {
        var parts = [UsageFormatting.clockTime(readout.t)]
        if readout.predicted {
            parts.append("proj. \(readout.percent)%")
            if let overshoot, let exhaust = exhaustDate, readout.t >= exhaust {
                parts.append(UsageFormatting.overshootCaption(overshoot))
            }
            return parts.joined(separator: " · ")
        }
        parts.append("\(readout.percent)%")
        if let from = readout.from, let to = readout.to {
            let rows = WindowTokens.breakdown(
                timeline: timeline, from: from.addingTimeInterval(1), to: to)
            let total = WindowTokens.total(rows)
            if total.total > 0 {
                parts.append("\(TokenFormat.compact(total.total)) tokens")
                let dollars = rows
                    .compactMap { pricing.rates(for: $0.model)?.dollars(for: $0.tally) }
                    .reduce(0, +)
                if dollars > 0 { parts.append(UsageFormatting.money(dollars)) }
            }
        }
        return parts.joined(separator: " · ")
    }
}
