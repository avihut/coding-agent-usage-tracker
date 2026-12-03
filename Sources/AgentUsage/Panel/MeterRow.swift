import SwiftUI
import UsageCore

struct MeterRow: View {
    let meter: Meter
    let stale: Bool
    /// "as of Wed 20:13" while the reading is OLD (`ReadingAge`): the row
    /// says what it shows is the last thing known. Nil while current.
    var asOfCaption: String?
    /// "Can't be used · last read 12:47" while the account can't be used
    /// (`UsageStore.isBlocked`): the bar keeps its last level in the
    /// spent-limit red and this caption replaces the reset and forecast.
    /// Nil (the default) keeps the row exactly what it was.
    var blockedCaption: String?
    let prediction: UsagePrediction?
    /// How far past the limit this window is forecast to land, and what
    /// covering it would cost at list prices — appended to the caption's
    /// "runs out …" half. Nil (the default) keeps the caption exactly what
    /// it was; the panel passes `owner.forecastOvershoots[meter.label]`.
    var overshoot: ForecastOvershoot?
    /// What the panel's popover authority calls this row. Defaults to the
    /// meter's own id — the pre-0.96 spelling, and still what a
    /// one-account panel uses; the stacked account form passes
    /// "<profile>|<meter>" so two accounts' rows can't collide.
    var key: String?

    /// Panel-wide single-popover authority and hover tracker, owned by
    /// UsagePanelView — which also hosts the one shared popover.
    @Binding var openMeter: String?
    @Binding var hoveredMeter: String?
    /// Panel-owned leave grace (cursor on neither a row nor the popover).
    let onLeave: () -> Void

    /// This row's identity in `openMeter`/`hoveredMeter`.
    private var rowKey: String { key ?? meter.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(meter.label).font(.callout)
                Spacer()
                Text(meter.percent.map { "\($0)%" } ?? "—")
                    .font(.callout.monospacedDigit().bold())
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    if let percent = meter.percent, percent > 0 {
                        Capsule()
                            .fill(barColor)
                            .frame(width: max(4, geo.size.width * CGFloat(percent) / 100))
                    }
                }
            }
            .frame(height: 5)
            captionLine.font(.caption2)
        }
        // The highlight bleeds a little past the content into the panel
        // padding, menu-item style; the negative padding hands the space
        // back so the panel layout doesn't shift.
        .padding(.vertical, 5)
        .padding(.horizontal, 7)
        .contentShape(Rectangle())
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.primary.opacity(lit ? 0.07 : 0)))
        .background(GeometryReader { geo in
            Color.clear.preference(
                key: MeterFramePreference.self,
                value: [rowKey: geo.frame(in: .named(UsagePanelView.panelSpace))])
        })
        .padding(.vertical, -5)
        .padding(.horizontal, -7)
        // Menu-style lifecycle: the first open waits out a brief dwell so a
        // cursor merely passing through never pops anything (a click skips
        // the dwell), but while any popover is up, hovering a sibling row
        // switches to it instantly. Hiding is the panel's leave grace.
        .onHover { inside in
            let key = rowKey
            if inside {
                hoveredMeter = key
                if openMeter != nil {
                    openMeter = key
                } else {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(120))
                        if hoveredMeter == key && openMeter == nil {
                            openMeter = key
                        }
                    }
                }
            } else {
                if hoveredMeter == key { hoveredMeter = nil }
                onLeave()
            }
        }
        .onTapGesture { openMeter = rowKey }
    }

    /// Hover indicator — also stays lit while this row's popover is up, so
    /// the open popover visibly belongs to its row.
    private var lit: Bool {
        hoveredMeter == rowKey || openMeter == rowKey
    }

    /// "resets in 3h 20m" — joined by "runs out in 1h 05m · ~$38 extra
    /// (≈11% over)" ONLY when the forecast actually crosses the limit, in
    /// resetText's own tiers; the overshoot half appears only where one was
    /// measured (absent token data prices nothing — never $0). An
    /// on-track forecast stays silent; the bar's tint carries the risk.
    /// No placeholder while the rate is still forming — measuring is the
    /// permanent background state, not news.
    private var captionLine: Text {
        if let blockedCaption {
            return Text(blockedCaption).foregroundStyle(.red)
        }
        var parts: [Text] = []
        if let resetsAt = meter.resetsAt {
            parts.append(
                Text(UsageFormatting.resetText(resetsAt, now: Date()))
                    .foregroundStyle(.secondary))
        }
        if let asOfCaption {
            parts.append(Text(asOfCaption).foregroundStyle(.secondary))
        }
        if let prediction,
           let caption = UsageFormatting.forecastCaption(
               percent: meter.percent, exhaustsAt: prediction.exhaustsAt,
               overshoot: overshoot, now: Date())
        {
            parts.append(
                Text(caption)
                    .foregroundStyle(riskColor(severity: prediction.severity) ?? .orange))
        }
        guard var line = parts.first else { return Text("") }
        for part in parts.dropFirst() {
            line = line + Text(" · ").foregroundStyle(.secondary) + part
        }
        return line
    }

    /// Exhaustion risk first — regular accent while the forecast is clean,
    /// the severity blend otherwise. Percent thresholds only stand in
    /// until a rate exists.
    private var barColor: Color {
        if blockedCaption != nil { return .red }
        if stale { return Color(nsColor: .secondaryLabelColor) }
        if let prediction {
            return riskColor(severity: prediction.severity)
                ?? Color(nsColor: .controlAccentColor)
        }
        switch meter.level {
        case .normal: return Color(nsColor: .controlAccentColor)
        case .warning: return .orange
        case .critical: return .red
        }
    }
}
