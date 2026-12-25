//! Detail surfaces (design §3): a meter's window chart and a day's drill.
//! In landscape they sit beside the dashboard; in portrait they replace it
//! behind a `← back` header. Readouts are fixed lines — hover and scrub
//! swap text in place, never reflowing the layout under the cursor.

use crate::activity::ModelTotal;
use crate::digest::{DayRollup, LiveMeter, LiveState};
use crate::meter::MeterName;
use crate::state::{App, Dimension, Hit};
use crate::ui::{
    CRITICAL, DIM, FAINT, HATCH, WARNING, activity_scanning, compact, counted, glyphs, money,
    notice_count, notice_dot, outage_word, ramp, rgb, truncate_label, wrap_words,
};
use ratatui::Frame;
use ratatui::layout::Rect;
use ratatui::style::{Modifier, Style};
use ratatui::symbols;
use ratatui::text::{Line, Span};
use ratatui::widgets::{Axis, Chart, Dataset, GraphType, Paragraph};
use time::format_description::BorrowedFormatItem;
use time::macros::format_description;
use time::{Date, OffsetDateTime};

pub const DAY_KEY: &[BorrowedFormatItem<'static>] = format_description!("[year]-[month]-[day]");
const AXIS_TIME: &[BorrowedFormatItem<'static>] = format_description!("[hour]:[minute]");
const AXIS_DAY: &[BorrowedFormatItem<'static>] =
    format_description!("[day padding:none].[month padding:none]");

/// A chart's title, in the parts a narrow line gives up from its end.
struct Title {
    name: String,
    /// A limit's percent, with its gap. The name is cut before it goes.
    percent: String,
    /// The rest, each with its gap. They go whole: half a figure would read
    /// as another one.
    rest: Vec<String>,
}

impl Title {
    fn whole(&self) -> String {
        format!("{}{}{}", self.name, self.percent, self.rest.concat())
    }

    /// In cells, not characters: some take two.
    fn cut(&self, room: usize) -> String {
        let mut title = (0..=room)
            .rev()
            .map(|left| truncate_label(&self.name, left) + &self.percent)
            .find(|title| width(title) <= room)
            .unwrap_or_default();
        for part in &self.rest {
            if width(&title) + width(part) > room {
                break;
            }
            title.push_str(part);
        }
        title
    }
}

fn width(text: &str) -> usize {
    Span::raw(text).width()
}

/// A chart's top line: its title alone beside the dashboard, `back_line` in a
/// pane of its own.
fn top_line(
    app: &mut App,
    digest: &LiveState,
    rect: Rect,
    title: &Title,
    pushed: bool,
) -> Line<'static> {
    if pushed {
        return back_line(app, digest, rect, title);
    }
    let bold = Style::new().add_modifier(Modifier::BOLD);
    Line::from(Span::styled(title.whole(), bold))
}

/// The top line of a chart that has the whole pane: the way back, the title
/// and, because no dashboard stands beside it, what that would say: the
/// header's dot and count of notices, and that there is an outage. The words
/// are at the right end and whole; the title makes room.
fn back_line(app: &mut App, digest: &LiveState, rect: Rect, title: &Title) -> Line<'static> {
    app.hits.add(Rect::new(rect.x, rect.y, 7, 1), Hit::Back);
    let bold = Style::new().add_modifier(Modifier::BOLD);
    let mut spans = vec![
        Span::styled(
            glyphs().back,
            crate::ui::style(DIM).add_modifier(Modifier::BOLD),
        ),
        Span::styled("  ", bold),
    ];
    let pending = crate::notices::pending(digest);
    spans.extend(notice_dot(&pending));
    let dim = crate::ui::style(DIM);
    let mut told: Vec<Span> = outage_word(digest).into_iter().collect();
    if let Some(count) = notice_count(&pending) {
        if !told.is_empty() {
            told.push(Span::styled(glyphs().sep, dim));
        }
        told.push(Span::styled(count, dim));
    }
    if told.is_empty() {
        spans.push(Span::styled(title.whole(), bold));
        return Line::from(spans);
    }
    let used: usize = spans.iter().chain(&told).map(Span::width).sum();
    let room = usize::from(rect.width).saturating_sub(used);
    let title = title.cut(room.saturating_sub(2));
    let gap = room.saturating_sub(width(&title));
    spans.push(Span::styled(title, bold));
    spans.push(Span::raw(" ".repeat(gap)));
    spans.extend(told);
    Line::from(spans)
}

// MARK: - Meter surface

pub fn render_meter(
    frame: &mut Frame,
    app: &mut App,
    digest: &LiveState,
    name: &MeterName,
    rect: Rect,
    pushed: bool,
    now: OffsetDateTime,
) {
    let Some(meter) = name.find(&digest.meters) else {
        render_gone(frame, app, digest, name, rect, pushed);
        return;
    };
    let accent = rgb(digest.engine.accent);
    let risk = meter.risk.map(rgb);
    let line_color = risk.unwrap_or(accent);

    // One answer to "what is on screen": the chart, the track, the readout
    // and the ←→ scrub all read this slice (see meter.rs).
    let (span, rung) = app.meter_view(meter);
    let view = crate::meter::view(meter, span, rung, now);

    let percent = meter.percent.map(|p| format!("{p}%"));
    let title = Title {
        name: format!("{} {}", meter.tag, meter.label),
        percent: format!("  {}", percent.unwrap_or_else(|| "—".into())),
        rest: vec![format!("{}{}", glyphs().sep, view.label)],
    };
    let mut lines = vec![top_line(app, digest, rect, &title, pushed)];
    let mut caption: Vec<Span> = Vec::new();
    if let Some(reset) = &meter.reset_caption {
        caption.push(Span::styled(reset.clone(), crate::ui::style(DIM)));
    }
    if let Some(forecast) = &meter.forecast {
        if let Some(projected) = forecast.projected_at_reset {
            caption.push(Span::styled(
                format!("  proj. {projected}%"),
                crate::ui::style(line_color),
            ));
        }
        if let Some(text) = &forecast.caption {
            caption.push(Span::styled(
                format!("  {text}"),
                crate::ui::style(risk.unwrap_or(WARNING)),
            ));
        }
    }
    lines.push(Line::from(caption));
    let header_rows = lines.len() as u16;
    frame.render_widget(Paragraph::new(lines), rect);

    // Chart body: measured series in braille, the forecast's trajectory in
    // dots, over the meter's own window.
    // The track and readout always cost 2 rows; the breakdown legend costs a
    // third, RESERVED here rather than claimed after the readout — the
    // readout already sits on the last usable row, so a legend appended
    // below it would never have anywhere to land.
    let wants_legend = !meter.model_series.is_empty() && rect.height >= header_rows + 9;
    let chart_area = Rect::new(
        rect.x,
        rect.y + header_rows,
        rect.width,
        rect.height
            .saturating_sub(header_rows + if wants_legend { 3 } else { 2 }),
    );
    if chart_area.height < 3 || meter.series.is_empty() {
        return;
    }
    let base = view.start;
    let x_end = view.minutes();
    let measured: Vec<(f64, f64)> = view
        .points
        .iter()
        .map(|p| (view.at(p.t), p.percent))
        .collect();
    // The trajectory is clipped to the domain too — a sliding frame must
    // not stretch the axis out to a reset it isn't showing.
    let trajectory: Vec<(f64, f64)> = meter
        .forecast
        .iter()
        .flat_map(|f| f.curve.iter())
        .filter(|p| view.holds(p.t))
        .map(|p| (view.at(p.t), p.percent))
        .collect();
    let now_x = view.at(now);
    let now_marker = if view.holds(now) {
        vec![
            (now_x, 0.0),
            (now_x, 25.0),
            (now_x, 50.0),
            (now_x, 75.0),
            (now_x, 100.0),
        ]
    } else {
        Vec::new()
    };

    // The unreachable region, drawn FIRST so the curves sit crisply over
    // it: past the crossing the limit is already spent, so the rest of the
    // window is dead time (the app hatches the same region — and yes, a
    // crossing already in the past hatches over measured time, which is
    // exactly what it means: from there on, you were out).
    let hatch: Vec<(f64, f64)> = meter
        .forecast
        .as_ref()
        .and_then(|forecast| forecast.exhausts_at)
        .filter(|crossing| *crossing < view.end)
        .map(|crossing| {
            crate::meter::hatch(
                view.at(crossing),
                x_end,
                100.0,
                x_end,
                chart_area.width,
                chart_area.height,
                // Wider apart without color, where the texture competes
                // with the curve's own braille instead of sitting behind it.
                if crate::state::look().no_color { 5 } else { 3 },
            )
        })
        .unwrap_or_default();

    // Item 20: the popover's per-model curves. Clipped through the same
    // view the percent trace uses, so a spanned/zoomed frame can't show a
    // curve running past the plot's own domain. Colours come from the
    // digest's ledger — the TUI never derives a model colour.
    /// One model's curve: its name, its ledger colour, its points.
    type ModelCurve = (String, crate::digest::Rgb, Vec<(f64, f64)>);
    let model_curves: Vec<ModelCurve> = meter
        .model_series
        .iter()
        .map(|curve| {
            let points: Vec<(f64, f64)> = curve
                .points
                .iter()
                .filter(|point| view.holds(point.t))
                .map(|point| (view.at(point.t), point.percent))
                .collect();
            (curve.display_name.clone(), curve.color, points)
        })
        .filter(|(_, _, points)| points.len() > 1)
        .collect();

    let mut datasets = Vec::new();
    // Behind the percent trace: they are context for it, not rivals.
    for (_, color, points) in &model_curves {
        datasets.push(
            Dataset::default()
                .marker(symbols::Marker::Braille)
                .graph_type(GraphType::Line)
                .style(crate::ui::ramp(*color, 0.55))
                .data(points),
        );
    }
    if !hatch.is_empty() {
        datasets.push(
            Dataset::default()
                .marker(symbols::Marker::Braille)
                .graph_type(GraphType::Scatter)
                .style(crate::ui::style(HATCH))
                .data(&hatch),
        );
    }
    datasets.push(
        Dataset::default()
            .marker(symbols::Marker::Braille)
            .graph_type(GraphType::Line)
            .style(crate::ui::style(line_color))
            .data(&measured),
    );
    if !trajectory.is_empty() {
        datasets.push(
            Dataset::default()
                .marker(symbols::Marker::Dot)
                .graph_type(GraphType::Scatter)
                .style(crate::ui::style(risk.unwrap_or(DIM)))
                .data(&trajectory),
        );
    }
    if !now_marker.is_empty() {
        datasets.push(
            Dataset::default()
                .marker(symbols::Marker::Dot)
                .graph_type(GraphType::Scatter)
                .style(crate::ui::style(FAINT))
                .data(&now_marker),
        );
    }
    // Axis labels arrive with size: a roomy pane earns time marks along
    // the bottom and a finer percent ladder; a tight one keeps every row
    // for the plot. ratatui spreads labels EVENLY across the bounds, so
    // honesty is arithmetic: the y top is 112.5 (overshoot headroom) and
    // ten 12.5-steps put real values under "50" and "100", blanks between.
    let x_labeled = chart_area.width >= 44 && chart_area.height >= 9;
    let mut x_axis = Axis::default().bounds([0.0, x_end]);
    if x_labeled {
        let marks: usize = if chart_area.width >= 76 { 5 } else { 3 };
        let format = if x_end <= 36.0 * 60.0 {
            AXIS_TIME
        } else {
            AXIS_DAY
        };
        let labels: Vec<Span> = (0..marks)
            .map(|mark| {
                let minutes_in = x_end * mark as f64 / (marks - 1) as f64;
                let at = base + time::Duration::seconds((minutes_in * 60.0) as i64);
                Span::styled(
                    at.to_offset(app.local_offset)
                        .format(format)
                        .unwrap_or_default(),
                    crate::ui::style(FAINT),
                )
            })
            .collect();
        x_axis = x_axis.labels(labels).style(crate::ui::style(FAINT));
    }
    let y_labels: Vec<&str> = if chart_area.height >= 14 {
        vec!["0", "", "25", "", "50", "", "75", "", "100", ""]
    } else {
        vec!["0", "", "", "", "50", "", "", "", "100", ""]
    };
    let chart = Chart::new(datasets).x_axis(x_axis).y_axis(
        Axis::default()
            .bounds([0.0, 112.5])
            .labels(y_labels)
            .labels_alignment(ratatui::layout::Alignment::Right)
            .style(crate::ui::style(FAINT)),
    );
    frame.render_widget(chart, chart_area);

    // The session-stretch track under the plot, exhausted tail in red.
    let track_y = chart_area.y + chart_area.height;
    if track_y < rect.y + rect.height {
        let width = chart_area.width.saturating_sub(4) as usize;
        let mut cells = vec![Span::styled(
            glyphs().nub_idle.repeat(width),
            crate::ui::style(FAINT),
        )];
        if width > 0 && x_end > 0.0 {
            let mut painted = vec![None::<bool>; width];
            for stretch in &meter.stretches {
                // Stretches outside the visible span paint nothing; one
                // that straddles an edge paints the part that shows.
                if stretch.end < view.start || stretch.start > view.end {
                    continue;
                }
                let from = ((view.at(stretch.start) / x_end) * width as f64).floor() as usize;
                let to = ((view.at(stretch.end) / x_end) * width as f64).ceil() as usize;
                for cell in painted.iter_mut().take(to.min(width)).skip(from.min(width)) {
                    *cell = Some(stretch.exhausted);
                }
            }
            cells = painted
                .iter()
                .map(|cell| match cell {
                    Some(true) => Span::styled(glyphs().nub_active, crate::ui::style(CRITICAL)),
                    Some(false) => Span::styled(glyphs().nub_active, crate::ui::style(line_color)),
                    None => Span::styled(glyphs().nub_idle, crate::ui::style(FAINT)),
                })
                .collect();
        }
        frame.render_widget(
            Paragraph::new(Line::from(cells)),
            Rect::new(
                chart_area.x + 4,
                track_y,
                chart_area.width.saturating_sub(4),
                1,
            ),
        );
    }

    // Fixed readout line: the scrub cursor's sample, else the freshest one.
    let readout_y = track_y + 1;
    if readout_y < rect.y + rect.height {
        let picked = app
            .scrub
            .and_then(|back| view.points.iter().rev().nth(back))
            .or(view.points.last());
        let text = picked
            .map(|point| {
                let local = point.t.to_offset(app.local_offset);
                let mut text = format!(
                    "{:02}:{:02}{}{:.0}%",
                    local.hour(),
                    local.minute(),
                    glyphs().sep,
                    point.percent,
                );
                if app.scrub.is_some() {
                    text.push_str("  (arrows scrub, esc back)");
                } else if !hatch.is_empty() {
                    // What the shaded region means, in words — so the fill
                    // never has to carry the meaning by itself.
                    if let Some(crossing) = meter.forecast.as_ref().and_then(|f| f.exhausts_at) {
                        let local = crossing.to_offset(app.local_offset);
                        text.push_str(&format!(
                            "{}unreachable past {:02}:{:02}",
                            glyphs().sep,
                            local.hour(),
                            local.minute()
                        ));
                    }
                }
                text
            })
            .unwrap_or_else(|| "no samples in this span".to_owned());
        frame.render_widget(
            Paragraph::new(Line::from(Span::styled(text, crate::ui::style(DIM)))),
            Rect::new(rect.x, readout_y, rect.width, 1),
        );
    }

    // Item 20's breakdown legend: which curve is which, in the curves' own
    // ledger colours. Only when a row is free below the readout — the
    // readout is load-bearing and never yields its line.
    let legend_y = readout_y + 1;
    if legend_y < rect.y + rect.height && !model_curves.is_empty() {
        let mut cells: Vec<Span> = Vec::new();
        for (name, color, points) in &model_curves {
            let peak = points.last().map(|point| point.1).unwrap_or(0.0);
            if !cells.is_empty() {
                cells.push(Span::styled("  ", crate::ui::style(DIM)));
            }
            cells.push(Span::styled(
                format!("{} {name} {peak:.0}%", glyphs().dot),
                crate::ui::style(crate::ui::ramp(*color, 1.0)),
            ));
        }
        frame.render_widget(
            Paragraph::new(Line::from(cells)),
            Rect::new(rect.x, legend_y, rect.width, 1),
        );
    }
}

/// The chart of a limit that is no longer in the digest. It stays, because
/// the limit can come back.
fn render_gone(
    frame: &mut Frame,
    app: &mut App,
    digest: &LiveState,
    name: &MeterName,
    rect: Rect,
    pushed: bool,
) {
    let title = Title {
        name: name.label.clone(),
        percent: String::new(),
        rest: Vec::new(),
    };
    let mut lines = vec![top_line(app, digest, rect, &title, pushed)];
    let said = "This limit is no longer reported. Press Esc to go back.";
    for row in wrap_words(said, usize::from(rect.width)) {
        lines.push(Line::from(Span::styled(row, crate::ui::style(DIM))));
    }
    frame.render_widget(Paragraph::new(lines), rect);
}

// MARK: - Day surface

pub fn render_day(
    frame: &mut Frame,
    app: &mut App,
    digest: &LiveState,
    day_key: &str,
    rect: Rect,
    pushed: bool,
) {
    // The drill reads what the dashboard reads: all agents or the account.
    let reading = app.reading(digest);
    let day: Option<&DayRollup> = reading.days.iter().find(|d| d.day_key == day_key);
    let all = app.all_agents(digest);
    let accent = if all.is_some_and(crate::state::spans_agents) {
        rgb(crate::ui::NEUTRAL)
    } else {
        rgb(digest.engine.accent)
    };
    let pretty = Date::parse(day_key, DAY_KEY)
        .map(|d| format!("{} {} {}", d.weekday(), d.day(), d.month()))
        .unwrap_or_else(|_| day_key.to_owned());
    let mut facts: Vec<String> = Vec::new();
    // Whose day this is — the drill reads what the dashboard reads — said
    // before the figures, so a narrow title clips those first.
    if let Some(all) = all {
        facts.push(all.count_label.clone());
    }
    if let Some(day) = day {
        facts.push(format!("{} tok", compact(day.tokens)));
        facts.extend(day.cost.map(money));
        if day.prompts > 0 {
            facts.push(counted(day.prompts, "prompt"));
        }
    }
    let title = Title {
        name: pretty,
        percent: String::new(),
        rest: facts
            .iter()
            .map(|fact| format!("{}{fact}", glyphs().sep))
            .collect(),
    };
    let mut lines = vec![top_line(app, digest, rect, &title, pushed), Line::default()];

    // The app's non-ring day drill, terminal-idiomized: the day drawn as a
    // chart with real height, then the same breakdown grid underneath —
    // per-model composition plus the four token classes and the priced
    // rollup. (A donut is a GUI idiom; bars carry the same composition
    // where cells are the only ink.)
    let mut models: Vec<ModelTotal> = reading
        .model_days
        .iter()
        .find(|entry| entry.day_key == day_key)
        .map(|entry| entry.models.iter().map(ModelTotal::from).collect())
        .unwrap_or_default();
    // Two agents' same-named models ("Other") would print as twin rows: a
    // name more than one agent uses carries its agent's short name.
    let twins: Vec<String> = models
        .iter()
        .filter(|m| {
            models
                .iter()
                .filter(|other| other.display_name == m.display_name)
                .count()
                > 1
        })
        .map(|m| m.display_name.clone())
        .collect();
    for model in models.iter_mut() {
        if twins.contains(&model.display_name)
            && let Some(agent) = model.agent.as_deref()
        {
            let short = digest
                .harnesses
                .as_deref()
                .and_then(|list| list.iter().find(|h| h.id == agent))
                .map_or(agent, |h| h.short_name.as_str());
            model.display_name = format!("{} ({short})", model.display_name);
        }
    }

    let wide = rect.width >= 46;
    let name_width = (rect.width as usize)
        .saturating_sub(if wide { 36 } else { 20 })
        .clamp(8, 22);
    // Rows the table and its chrome will claim, so the chart takes only
    // what is genuinely spare.
    let table_rows = if models.is_empty() {
        2
    } else {
        3 + models.len().min(6) + 1
    };
    let spare = (rect.height as usize)
        .saturating_sub(lines.len() + table_rows + 2)
        .min(8);

    let hours = reading
        .hour_days
        .iter()
        .find(|entry| entry.day_key == day_key);
    match hours {
        Some(hours) => {
            let mut buckets = [0.0f64; 24];
            for bucket in &hours.hours {
                if (bucket.hour as usize) < 24 {
                    buckets[bucket.hour as usize] = match app.dimension {
                        Dimension::Tokens => bucket.tokens as f64,
                        Dimension::Cost => bucket.cost.unwrap_or(0.0),
                    };
                }
            }
            let max = buckets.iter().copied().fold(0.0_f64, f64::max);
            let cell = ((rect.width as usize) / 24).clamp(1, 3);
            if spare >= 2 && max > 0.0 {
                // A real plot: 24 hour columns, height carrying magnitude.
                for row in 0..spare {
                    let from_bottom = spare - 1 - row;
                    let mut spans: Vec<Span> = Vec::new();
                    for value in buckets {
                        let filled = if value > 0.0 {
                            (((value / max) * spare as f64).round() as usize).max(1)
                        } else {
                            0
                        };
                        spans.push(if from_bottom < filled {
                            Span::styled(glyphs().bar_fill.repeat(cell), crate::ui::style(accent))
                        } else {
                            Span::raw(" ".repeat(cell))
                        });
                    }
                    lines.push(Line::from(spans));
                }
            } else {
                // Too short for a plot — the one-line spark still speaks.
                let spark_glyphs = glyphs().spark;
                let mut spark: Vec<Span> = Vec::new();
                for value in buckets {
                    spark.push(if value <= 0.0 {
                        Span::styled(glyphs().dot.repeat(cell), crate::ui::style(FAINT))
                    } else {
                        let step = ((value / max.max(f64::MIN_POSITIVE) * 7.0).ceil() as usize)
                            .clamp(0, 7);
                        Span::styled(
                            spark_glyphs[step].to_string().repeat(cell),
                            crate::ui::style(accent),
                        )
                    });
                }
                lines.push(Line::from(spark));
            }
            lines.push(Line::from(Span::styled(
                format!("{:<width$}12{:>width$}", "0", "23", width = cell * 12 - 1),
                crate::ui::style(FAINT),
            )));
        }
        None if day.is_some() => {
            // The all-agents total keeps fewer days of hours than an account
            // (a size cap); an account's reach is its scanner's retention.
            let text = if all.is_some() {
                "all agents keep hours for 8 days — totals only for this day (u: this account)"
            } else {
                "no hourly detail kept for this day — totals only"
            };
            lines.push(Line::from(Span::styled(text, crate::ui::style(FAINT))));
        }
        None if app.no_total_yet(digest) => {
            lines.push(Line::from(Span::styled(
                "no all-agents total yet — every account is still being scanned",
                crate::ui::style(FAINT),
            )));
        }
        // The day can be in what isn't read yet: the account's own, or that
        // of an agent the total leaves out until then.
        None if all.map_or_else(|| activity_scanning(digest), |all| all.partial) => {
            lines.push(Line::from(Span::styled(
                "scanning…",
                crate::ui::style(FAINT),
            )));
        }
        None => {
            lines.push(Line::from(Span::styled(
                "no recorded activity on this day",
                crate::ui::style(FAINT),
            )));
        }
    }
    lines.push(Line::default());

    // Per-model table inside the 35-day drill horizon; labeled beyond.
    if !models.is_empty() {
        lines.push(Line::from(Span::styled(
            "MODELS".to_owned(),
            crate::ui::style(DIM).add_modifier(Modifier::BOLD),
        )));
        lines.push(crate::ui::model_columns(name_width, wide));
        for model in models.iter().take(6) {
            lines.push(crate::ui::model_row(model, name_width, wide, false));
        }
        lines.push(crate::ui::cost_rollup(&models, 6));
    } else if day.is_some() {
        lines.push(Line::from(Span::styled(
            "per-model detail is kept ~35 days — totals only",
            crate::ui::style(FAINT),
        )));
    }

    frame.render_widget(Paragraph::new(lines), rect);
    let _ = ramp; // shared palette helper reserved for the hover halo pass
}

/// The next/previous calendar day key — the drill's ←→ stepping.
pub fn neighbor_day(day_key: &str, step: i64) -> Option<String> {
    let date = Date::parse(day_key, DAY_KEY).ok()?;
    let moved = date.checked_add(time::Duration::days(step))?;
    moved.format(DAY_KEY).ok()
}

/// Landscape opens a surface beside the dashboard when the split leaves
/// both regions viable; anything narrower pushes (design §3).
pub fn split_viable(area: Rect) -> bool {
    area.width >= 84 && crate::layout::shape(area) == crate::layout::Shape::Landscape
}

pub fn meter_index_matching(meters: &[LiveMeter], digit: char) -> Option<usize> {
    let index = (digit as usize).checked_sub('1' as usize)?;
    (index < meters.len()).then_some(index)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::layout::STRIP_MIN_COLS;
    use crate::notices::tests::{NOW, codex_in_focus, golden, notice, ongoing_outage, put, state};
    use crate::state::Surface;
    use ratatui::buffer::Buffer;
    use serde_json::Value;

    fn limit(digest: &Value, place: usize) -> Surface {
        Surface::Meter(MeterName::at(&state(digest).meters, place).expect("a limit"))
    }

    fn charts() -> [Surface; 2] {
        [
            limit(&codex_in_focus(), 0),
            Surface::Day("2026-09-19".into()),
        ]
    }

    fn draw(digest: &Value, chart: &Surface, width: u16, height: u16) -> (App, Buffer) {
        let path = std::path::PathBuf::from("/nonexistent/live-state.json");
        let mut app = App::new(path, None, time::UtcOffset::UTC);
        app.digest = Some(state(digest));
        app.surface = chart.clone();
        let backend = ratatui::backend::TestBackend::new(width, height);
        let mut terminal = ratatui::Terminal::new(backend).expect("terminal");
        terminal
            .draw(|frame| crate::ui::render(frame, &mut app, NOW))
            .expect("draw");
        let buffer = terminal.backend().buffer().clone();
        (app, buffer)
    }

    fn row(buffer: &Buffer, y: u16, from: u16) -> String {
        let cells = from..buffer.area.width;
        cells.map(|x| buffer[(x, y)].symbol()).collect()
    }

    fn top(buffer: &Buffer) -> String {
        row(buffer, 0, 0)
    }

    /// The panes a chart is tried in, and where it starts there: alone, in the
    /// smallest one and in a big one, and beside the dashboard.
    const PANES: [(u16, u16, u16); 4] = [(40, 10, 0), (100, 60, 0), (84, 30, 43), (160, 40, 61)];

    /// The chart's own rows, as words.
    fn chart_text(buffer: &Buffer, from: u16) -> String {
        let rows = (0..buffer.area.height).map(|y| row(buffer, y, from));
        let words: Vec<String> = rows.map(|row| row.trim().to_owned()).collect();
        words.join(" ")
    }

    fn dot() -> &'static str {
        glyphs().live.trim_end()
    }

    /// Codex in front, `count` resets of Claude's, and one of a hidden agent.
    fn with_resets(count: usize) -> Value {
        let mut digest = codex_in_focus();
        let at = "2026-09-19T10:00:00Z";
        let reset = |n| notice(&format!("reset|{n}"), "reset", "Limit reset · Claude", at);
        let resets: Vec<Value> = (0..count).map(reset).collect();
        put(&mut digest, "claude", &resets);
        digest
    }

    /// The titles as they stand without a notice, part by part.
    fn titles() -> [Vec<String>; 2] {
        let sep = glyphs().sep;
        let after = |part: &str| format!("{sep}{part}");
        [
            vec!["S Session".into(), "  13%".into(), after("last 5h")],
            vec![
                "Saturday 19 September".into(),
                after("2 agents"),
                after("83.5K tok"),
                after("$0.04"),
                after("9 prompts"),
            ],
        ]
    }

    /// The fault: a pane left on a chart said nothing of a new reset.
    #[test]
    fn a_chart_alone_in_the_pane_counts_the_notices() {
        for (chart, title) in charts().iter().zip(titles()) {
            for (count, said) in [(1, "1 notice"), (2, "2 notices")] {
                let (app, buffer) = draw(&with_resets(count), chart, 100, 60);
                let start = format!("{}  {} {}", glyphs().back, dot(), title.concat());
                let gap = 100 - start.chars().count() - said.len();
                assert_eq!(top(&buffer), format!("{start}{}{said}", " ".repeat(gap)));
                assert_eq!(
                    buffer[(99, 0)].fg,
                    crate::ui::style(DIM).fg.unwrap_or_default()
                );
                // Told, not shown.
                assert!(app.drawn_notices.is_empty());
            }
        }
    }

    /// Cell for cell the line it was before it could tell anything. Service
    /// news without an outage are none, here as in the footer.
    #[test]
    fn without_a_notice_the_line_is_as_it_was() {
        let quiet = with_resets(0);
        let with = |indicator, impact| {
            let mut digest = quiet.clone();
            digest["serviceStatus"] = service_status(indicator, impact);
            digest
        };
        // A post without an impact is no outage: nothing is down.
        let news = [
            with("maintenance", None),
            with("none", Some("none")),
            with("maintenance", Some("none")),
        ];
        for (digest, (chart, title)) in [&[quiet.clone()][..], &news]
            .concat()
            .iter()
            .flat_map(|digest| charts().into_iter().zip(titles()).map(move |c| (digest, c)))
        {
            for width in STRIP_MIN_COLS..=125 {
                let (_, buffer) = draw(digest, &chart, width, 60);
                let bold = Modifier::BOLD;
                let line = Line::from(vec![
                    Span::styled(glyphs().back, crate::ui::style(DIM).add_modifier(bold)),
                    Span::styled(
                        format!("  {}", title.concat()),
                        Style::new().add_modifier(bold),
                    ),
                ]);
                let area = Rect::new(0, 0, width, 1);
                let mut before = Buffer::empty(area);
                ratatui::widgets::Widget::render(Paragraph::new(line), area, &mut before);
                let cells = |buffer: &Buffer| -> Vec<_> {
                    (0..width).map(|x| buffer[(x, 0)].clone()).collect()
                };
                assert!(cells(&buffer) == cells(&before), "{}", top(&buffer));
            }
        }
    }

    /// Codex's service card, with an incident of this impact.
    fn service_status(indicator: &str, impact: Option<&str>) -> Value {
        let mut card = golden("live-state-v1.json")["serviceStatus"].clone();
        card["indicator"] = indicator.into();
        match impact {
            Some(impact) => card["incidents"][0]["impact"] = impact.into(),
            None => card["incidents"] = serde_json::json!([]),
        }
        card
    }

    /// The same digest with an outage of the agent in front.
    fn with_outage(mut digest: Value, indicator: &str, impact: &str) -> Value {
        digest["serviceStatus"] = service_status(indicator, Some(impact));
        let mut outage = ongoing_outage("codex:outage|q7txxvbsftgq", "Slow");
        outage["severity"] = impact.into();
        put(&mut digest, "codex", &[outage]);
        digest
    }

    /// The word is there whenever the dashboard's banner or footer tells the
    /// outage, and in the color it has there. The dot is the notices' alone.
    #[test]
    fn an_outage_of_the_agent_in_front_is_said() {
        let sep = glyphs().sep;
        // The page's own word can be another one than the outage's.
        for (indicator, impact) in [
            ("minor", "minor"),
            ("major", "minor"),
            ("minor", "major"),
            ("major", "critical"),
        ] {
            for count in [0, 2] {
                let digest = with_outage(with_resets(count), indicator, impact);
                // The banner's rail has the color, and the footer's last words.
                let (_, buffer) = draw(&digest, &Surface::Dashboard, 100, 60);
                let tells = |y: &u16| row(&buffer, *y, 0).contains("Degraded performance");
                let y = (0..60).find(tells).expect("on the dashboard");
                assert_eq!(y == 59, impact == "minor");
                let there = buffer[(if y == 59 { 99 } else { 0 }, y)].fg;
                for chart in charts() {
                    let (app, buffer) = draw(&digest, &chart, 100, 60);
                    let line = top(&buffer);
                    let said = match count {
                        0 => "  outage".to_owned(),
                        _ => format!("  outage{sep}2 notices"),
                    };
                    assert!(line.ends_with(&said), "{line}");
                    assert_eq!(line.contains(dot()), count > 0, "{line}");
                    let start = 100 - said.chars().count() as u16 + 2;
                    for x in start..start + 6 {
                        assert_eq!(buffer[(x, 0)].fg, there, "{impact}");
                    }
                    if count > 0 {
                        let dim = crate::ui::style(DIM).fg.unwrap_or_default();
                        assert_eq!(buffer[(99, 0)].fg, dim);
                    }
                    assert!(app.drawn_notices.is_empty());
                }
            }
        }
        // Another agent's is a notice.
        let mut other = with_resets(0);
        put(&mut other, "claude", &[ongoing_outage("outage|1", "Slow")]);
        for chart in charts() {
            let line = top(&draw(&other, &chart, 100, 60).1);
            assert!(!line.contains("outage"), "{line}");
            assert!(line.ends_with("  1 notice"), "{line}");
        }
        // Beside the dashboard, that says it.
        let digest = with_outage(with_resets(2), "major", "major");
        for (chart, title) in charts().iter().zip(titles()) {
            let line = row(&draw(&digest, chart, 160, 40).1, 0, 61);
            assert_eq!(line.trim_end(), title.concat());
        }
    }

    /// From the narrowest pane with a chart to the first with a split: the
    /// way back and the words at the end whole, and no half of a figure
    /// between them.
    #[test]
    fn the_title_makes_room_for_the_count() {
        let mut cut = 0;
        for (chart, title) in charts().iter().zip(titles()) {
            for (count, outage) in [(1, false), (2, false), (12, false), (1, true), (12, true)] {
                let mut digest = with_resets(count);
                let mut said = counted(count as i64, "notice");
                if outage {
                    digest = with_outage(digest, "major", "major");
                    said = format!("outage{}{said}", glyphs().sep);
                }
                for height in [crate::layout::STRIP_MIN_ROWS, 60] {
                    for width in STRIP_MIN_COLS..=140 {
                        if split_viable(Rect::new(0, 0, width, height)) {
                            break;
                        }
                        let (app, buffer) = draw(&digest, chart, width, height);
                        let line = top(&buffer);
                        let start = format!("{}  {} ", glyphs().back, dot());
                        let inside = line
                            .strip_prefix(&start)
                            .and_then(|line| line.strip_suffix(&format!("  {said}")))
                            .unwrap_or_else(|| panic!("{width}x{height}: {line}"))
                            .trim_end();
                        let whole =
                            (1..=title.len()).any(|parts| inside == title[..parts].concat());
                        // Only the name can end in the middle, and says so.
                        let name = inside.strip_suffix(&title[1]).unwrap_or(inside);
                        let name = name.strip_suffix(glyphs().ellipsis);
                        assert!(
                            whole || name.is_some_and(|name| title[0].starts_with(name)),
                            "{width}x{height}: {line}"
                        );
                        cut += usize::from(inside != title.concat());
                        let back = app.hits.rect_of(&Hit::Back);
                        assert_eq!(back, Some(Rect::new(0, 0, 7, 1)));
                    }
                }
            }
        }
        assert!(cut > 0);
    }

    /// A limit with a long name gives up the name before its percent, and
    /// keeps the window that tells it from the pool's other one.
    #[test]
    fn the_percent_outlasts_a_long_name() {
        let mut digest = with_resets(12);
        digest["meters"][0]["label"] = "Everything but the smallest (5h)".into();
        for width in STRIP_MIN_COLS..=83 {
            let line = top(&draw(&digest, &limit(&digest, 0), width, 60).1);
            assert!(line.contains("(5h)  13%"), "{width}: {line}");
            assert!(line.ends_with("  12 notices"), "{width}: {line}");
        }
        // Characters two cells wide, in a short name and in one to cut.
        for label in ["週間", &"週間の上限".repeat(8)] {
            digest["meters"][0]["label"] = label.into();
            for width in STRIP_MIN_COLS..=83 {
                let line = top(&draw(&digest, &limit(&digest, 0), width, 60).1);
                assert!(line.contains("  13%"), "{width}: {line}");
                assert!(line.ends_with("  12 notices"), "{width}: {line}");
            }
        }
    }

    /// Three limits, or those of them asked for: each with its own percent and
    /// its own points, and the place in its id.
    fn limits(labels: &[&str]) -> Value {
        let mut digest = with_resets(2);
        let first = digest["meters"][0].clone();
        let one = |(place, label): (usize, &&str)| {
            let percent = 10 * (1 + "SWCN".find(&label[..1]).expect("a known one"));
            let point = |minute: usize| {
                serde_json::json!({ "t": format!("2026-09-19T11:{minute:02}:00Z"),
                    "percent": percent - 1 + minute / 30 })
            };
            let mut limit = first.clone();
            limit["id"] = format!("{place}-limit").into();
            limit["label"] = (*label).into();
            limit["tag"] = label[..1].into();
            limit["percent"] = percent.into();
            limit["series"] = [0, 10, 20, 30].map(point).to_vec().into();
            limit
        };
        digest["meters"] = labels.iter().enumerate().map(one).collect();
        digest
    }

    const GONE: &str = "This limit is no longer reported. Press Esc to go back.";

    /// The fault: a chart was remembered by its place, so it showed another
    /// limit, or nothing at all, once the list was another one.
    #[test]
    fn an_open_chart_stays_with_its_limit() {
        let whole = limits(&["Session", "Weekly", "Claude + GPT"]);
        let chart = limit(&whole, 1);
        for (width, height, from) in PANES {
            let (_, first) = draw(&whole, &chart, width, height);
            for labels in [
                &["Session", "Weekly", "Claude + GPT"][..],
                &["Weekly", "Claude + GPT"],
                &["Session", "Weekly"],
                &["New", "Session", "Weekly", "Claude + GPT"],
            ] {
                let (_, buffer) = draw(&limits(labels), &chart, width, height);
                assert!(chart_text(&buffer, from).contains("Weekly  20%"));
                for y in 0..height {
                    for x in from..width {
                        assert_eq!(buffer[(x, y)], first[(x, y)], "{labels:?} {x},{y}");
                    }
                }
            }
            for labels in [&["Session", "Claude + GPT"][..], &["Session"], &[]] {
                let (app, buffer) = draw(&limits(labels), &chart, width, height);
                let said = chart_text(&buffer, from);
                assert!(said.contains(GONE), "{width}x{height}: {said}");
                assert!(row(&buffer, 0, from).contains("Weekly"), "{said}");
                assert!(!said.contains('%'), "{width}x{height}: {said}");
                let alone = app.hits.rect_of(&Hit::Back).is_some();
                assert_eq!(alone, from == 0);
                // The rest of the line is that of any chart.
                assert_eq!(top(&buffer).ends_with("  2 notices"), alone);
            }
        }
    }

    /// A day the digest no longer has says so, whoever's days are read, but
    /// not that it had no work while some of that isn't read yet.
    #[test]
    fn a_day_that_is_gone_says_so() {
        let [_, chart] = charts();
        let mut digest = with_resets(0);
        for part in ["days", "modelDays", "hourDays"] {
            digest["activity"][part] = serde_json::json!([]);
            digest["allAgents"]["activity"][part] = serde_json::json!([]);
        }
        let mut alone = digest.clone();
        alone.as_object_mut().unwrap().remove("allAgents");
        let mut scanned = alone.clone();
        scanned["activityStatus"] = serde_json::json!({ "state": "scanning" });
        let mut partial = digest.clone();
        partial["allAgents"]["partial"] = true.into();
        let mut no_total = partial.clone();
        no_total["allAgents"]["activity"] = Value::Null;
        // The account's own scan is not the total's.
        let mut counted = digest.clone();
        counted["activityStatus"] = scanned["activityStatus"].clone();
        let none = "no recorded activity on this day";
        for (digest, words) in [
            (scanned, "scanning…"),
            (partial, "scanning…"),
            (no_total, "no all-agents total yet"),
            (counted, none),
            (alone, none),
            (digest, none),
        ] {
            for (width, height, from) in PANES {
                let (_, buffer) = draw(&digest, &chart, width, height);
                let said = chart_text(&buffer, from);
                assert!(said.contains("Saturday"), "{said}");
                assert!(said.contains(words), "{width}x{height}: {said}");
                assert_eq!(said.contains(none), words == none, "{said}");
            }
        }
    }

    /// Beside the dashboard, whose header says it, the chart stays cell for
    /// cell what it is without a notice.
    #[test]
    fn beside_the_dashboard_a_chart_counts_nothing() {
        for (chart, title) in charts().iter().zip(titles()) {
            for (width, left) in [(84, 42), (160, 60)] {
                let (app, buffer) = draw(&with_resets(2), chart, width, 40);
                let (_, quiet) = draw(&with_resets(0), chart, width, 40);
                assert!(app.hits.rect_of(&Hit::Back).is_none());
                let right = left + 1..width;
                let line: String = right.clone().map(|x| buffer[(x, 0)].symbol()).collect();
                assert!(line.starts_with(&title[0]), "{line}");
                for y in 0..40 {
                    for x in right.clone() {
                        assert_eq!(buffer[(x, y)], quiet[(x, y)], "{x},{y}");
                    }
                }
                let header: String = (0..left).map(|x| buffer[(x, 1)].symbol()).collect();
                assert!(header.contains("2 notices"), "{header}");
            }
        }
    }

    /// The look is chosen once a run, so these tests run once more in ASCII.
    #[test]
    fn the_ascii_look_says_the_same() {
        if std::env::var_os("USAGE_TUI_ASCII").is_some() {
            let line = top(&draw(&with_resets(1), &charts()[0], 60, 60).1);
            assert!(line.starts_with("<- back  * S Session  13% - "), "{line}");
            return;
        }
        let run = std::process::Command::new(std::env::current_exe().unwrap())
            .env("USAGE_TUI_ASCII", "1")
            .arg("surfaces::tests::")
            .output()
            .unwrap();
        let said = String::from_utf8_lossy(&run.stdout);
        assert!(run.status.success(), "{said}");
        assert!(!said.contains("running 0 tests"), "{said}");
    }
}
