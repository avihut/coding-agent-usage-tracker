//! The Notifications section: what is pending, a row each, and whose it is
//! where several agents are shown.

use super::*;
use crate::notices::{Notice, Pending};

/// The menu bar's dot, one cell and a space, lit by the digest's `indicator`
/// (any shown agent's) and nothing else, so the app and the pane can never
/// disagree about it.
pub fn notice_dot(pending: &Pending) -> Option<Span<'static>> {
    pending.indicator.then(|| {
        Span::styled(
            format!("{} ", glyphs().live.trim_end()),
            style(Color::Reset).add_modifier(Modifier::BOLD),
        )
    })
}

/// How many the section would list, drawn or not: "2 notices". The outage in
/// the banner isn't one.
pub fn notice_count(pending: &Pending) -> Option<String> {
    match pending.listed().len() {
        0 => None,
        count => Some(counted(count, "notice")),
    }
}

/// The rows the section asks for: a title, then one for each notice, at most
/// four, so a pile-up can't push the meters off a small pane.
pub(super) fn rows(listed: usize) -> u16 {
    if listed == 0 {
        0
    } else {
        listed.min(4) as u16 + 1
    }
}

/// How many of them a section this high draws. Where not all fit, its last
/// row says how many more there are.
fn seated(listed: usize, height: u16) -> usize {
    let rows = usize::from(height).saturating_sub(1);
    if listed <= rows {
        listed
    } else {
        rows.saturating_sub(1)
    }
}

/// Draws the section, and records what is really on screen: the rows a click
/// or `x` acts on, and what counts as seen.
pub(super) fn render_section(frame: &mut Frame, app: &mut App, pending: &Pending, rect: Rect) {
    let listed = pending.listed();
    let drawn = &listed[..seated(listed.len(), rect.height)];
    let mut lines = vec![section_title("Notifications")];
    lines.extend(
        drawn
            .iter()
            .map(|notice| line(notice, pending.several, rect.width)),
    );
    if drawn.len() < listed.len() {
        let more = more_line(listed.len() - drawn.len(), rect.width);
        lines.push(Line::from(Span::styled(more, style(DIM))));
    }
    frame.render_widget(Paragraph::new(lines), rect);
    for (index, Notice { card, .. }) in drawn.iter().enumerate() {
        app.drawn_notices.push(card.id.clone());
        let row = Rect::new(rect.x, rect.y + 1 + index as u16, rect.width, 1);
        app.hits.add(row, Hit::Notice(card.id.clone()));
        if card.dismissable && rect.width >= 2 {
            // The × is the last cell; registered after the row so it
            // wins the hit (later additions win).
            app.hits.add(
                Rect::new(rect.x + rect.width - 1, row.y, 1, 1),
                Hit::NoticeDismiss(card.id.clone()),
            );
        }
    }
}

/// How many more there are and where to read them, whole in any column.
fn more_line(count: usize, width: u16) -> String {
    let place = format!("{}agent-usage notices", glyphs().sep);
    let line = format!("  +{count} more{place}");
    if line.chars().count() <= usize::from(width) {
        line
    } else {
        format!("+{count}{place}")
    }
}

/// The rail's color. Among several agents it is the agent's. With one, the
/// vendor's own act wears the accent, a running incident its severity, an
/// ended one grey.
fn rail_color(Notice { card, agent }: &Notice, several: bool) -> Color {
    match card.kind.as_str() {
        _ if several => rgb(agent.accent),
        "reset" | "promotion" | "promotionEnding" | "resetAvailable" | "resetEnding" => {
            rgb(agent.accent)
        }
        "outage" if card.ongoing => status_color(card.severity.as_deref().unwrap_or("")),
        _ => DIM,
    }
}

/// A rail, the title (with the impact for outages), the detail as room
/// allows, the time line and, for a dismissable notice, a × at the row's
/// end. The words are the digest's; only the agent's name moves to the front.
fn line(notice: &Notice, several: bool, width: u16) -> Line<'static> {
    let item = notice.card;
    let (rail, cross) = if crate::state::look().ascii {
        ("| ", "x")
    } else {
        ("▍ ", "×")
    };
    let mut head = if several {
        notice.named_title()
    } else {
        item.title.clone()
    };
    if let Some(severity) = &item.severity {
        head.push_str(&format!("{}{}", glyphs().sep, severity));
    }
    let dismiss = if item.dismissable {
        format!("  {cross}")
    } else {
        String::new()
    };
    let mut tail = format!("  {}{dismiss}", item.when);
    let room = |tail: &str| {
        let fixed = rail.chars().count() + tail.chars().count();
        (width as usize).saturating_sub(fixed)
    };
    // The name takes room: rather than cut what the title says, a narrow
    // row leaves out when it was told.
    if several && room(&tail) < head.chars().count() {
        tail = dismiss;
    }
    let room = room(&tail);
    let mut spans = vec![Span::styled(
        rail.to_owned(),
        style(rail_color(notice, several)),
    )];
    let title_len = head.chars().count().min(room);
    spans.push(Span::styled(
        truncate(&head, title_len.max(4)),
        Style::new().add_modifier(Modifier::BOLD),
    ));
    // The detail fills whatever the title left, never cramping it; the
    // time line and × are then padded out to the row's right edge, so
    // the × always sits in the last cell (where the hit map expects it).
    let left = room.saturating_sub(title_len);
    let mut used = title_len;
    if let Some(detail) = &item.detail
        && left > 8
    {
        // Under a title of the writer's, whose words means the headline.
        let detail = match item.quoted_headline() {
            Some(headline) => format!("“{headline}” {detail}"),
            None => detail.clone(),
        };
        let shown = truncate(&detail, left - 2);
        used += 2 + shown.chars().count();
        spans.push(Span::styled(format!("  {shown}"), style(DIM)));
    }
    spans.push(Span::raw(" ".repeat(room.saturating_sub(used))));
    spans.push(Span::styled(tail, style(DIM)));
    Line::from(spans)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::notices::tests::{NOW, codex_in_focus, golden, notice, ongoing_outage, put, state};
    use ratatui::buffer::Buffer;
    use serde_json::Value;

    fn draw(digest: &Value, width: u16, height: u16) -> (App, Buffer) {
        // The digest's own moment, or it reads as a stopped engine's.
        let now = state(digest).engine.fetched_at.expect("a reading");
        let path = std::path::PathBuf::from("/nonexistent/live-state.json");
        let mut app = App::new(path, None, UtcOffset::UTC);
        app.digest = Some(state(digest));
        let backend = ratatui::backend::TestBackend::new(width, height);
        let mut terminal = ratatui::Terminal::new(backend).expect("terminal");
        terminal
            .draw(|frame| render(frame, &mut app, now))
            .expect("draw");
        let buffer = terminal.backend().buffer().clone();
        (app, buffer)
    }

    fn text(buffer: &Buffer) -> Vec<String> {
        let area = buffer.area;
        (0..area.height)
            .map(|y| (0..area.width).map(|x| buffer[(x, y)].symbol()).collect())
            .collect()
    }

    /// The section's rows, its title left out.
    fn section(rows: &[String], count: usize) -> &[String] {
        let title = rows.iter().position(|row| row.starts_with("Notifications"));
        let first = title.expect("the section") + 1;
        &rows[first..first + count]
    }

    /// Five limits, which a short pane keeps rather than the section.
    fn with_five_limits(mut digest: Value) -> Value {
        let limit = digest["meters"][0].clone();
        assert!(limit.is_object());
        digest["meters"] = vec![limit; 5].into();
        digest
    }

    /// `count` resets of Claude's, the first the one that ends soonest.
    fn resets(count: i64) -> Vec<Value> {
        (0..count)
            .map(|n| {
                let id = format!("resetEnding|default|r{n}|{}|24h", 29_680_000 + n);
                let title = format!("Reset {n} ends soon · Claude");
                let mut reset = notice(&id, "resetEnding", &title, "2026-09-19T10:00:00Z");
                reset["when"] = "~18:10 yesterday".into();
                reset
            })
            .collect()
    }

    /// The fault this section had: with Codex in front, a reset of Claude's
    /// stood nowhere.
    #[test]
    fn a_reset_shows_whoever_is_in_focus() {
        let (app, buffer) = draw(&codex_in_focus(), 100, 50);
        let rows = text(&buffer);
        let (sep, dot) = (glyphs().sep, "●");
        let row = &section(&rows, 1)[0];
        assert!(row.contains(&format!("Claude{sep}Limit reset  ")), "{row}");
        assert!(rows[0].contains(dot), "{}", rows[0]);
        assert!(rows[1].contains(&format!("{sep}1 notice")), "{}", rows[1]);
        assert!(!rows.join("\n").contains("Google AI"));
        assert_eq!(app.drawn_notices, ["reset|1"]);
        // The rail is Claude's color, not that of the agent in focus.
        let y = rows.iter().position(|other| other == row).unwrap() as u16;
        let harnesses = app.digest.as_ref().unwrap().harnesses.as_ref().unwrap();
        assert_eq!(buffer[(0, y)].fg, rgb(harnesses[0].accent));

        let (_, strip) = draw(&codex_in_focus(), 60, 3);
        assert!(text(&strip).join("\n").contains(dot));
        let mut none = codex_in_focus();
        put(&mut none, "claude", &[]);
        let (_, strip) = draw(&none, 60, 3);
        assert!(!text(&strip).join("\n").contains(dot));
    }

    /// One agent's row, cell for cell what it was before the names.
    #[test]
    fn one_agent_needs_no_name() {
        let (_, buffer) = draw(&golden("live-state-v1.json"), 80, 50);
        let rows = text(&buffer);
        let said = "▍ Limit reset · Claude  Weekly (all) fell from 71% ahead o…";
        assert_eq!(section(&rows, 1)[0], format!("{said}  ~18:10 yesterday  ×"));
        assert!(rows[1].contains("1 notice"), "{}", rows[1]);
    }

    /// In a narrow column the row still says that it is a reset.
    #[test]
    fn a_narrow_row_keeps_its_title() {
        let (_, buffer) = draw(&codex_in_focus(), 45, 50);
        let rows = text(&buffer);
        let sep = glyphs().sep;
        let row = &section(&rows, 1)[0];
        assert!(row.contains(&format!("Claude{sep}Limit reset  ")), "{row}");
        assert!(row.contains("12:00"), "{row}");
        let mut digest = codex_in_focus();
        put(&mut digest, "claude", &resets(1));
        let (_, buffer) = draw(&digest, 40, 50);
        let rows = text(&buffer);
        let row = &section(&rows, 1)[0];
        let said = format!("▍ Claude{sep}Reset 0 ends soon");
        assert!(row.starts_with(&said) && row.ends_with('×'), "{row}");
    }

    /// What doesn't fit is counted on the last row, and the header's number
    /// is always the whole one.
    #[test]
    fn more_than_fit_are_counted_never_dropped() {
        let mut digest = codex_in_focus();
        let mut items = resets(6);
        items.reverse();
        put(&mut digest, "claude", &items);
        let sep = glyphs().sep;
        let (app, buffer) = draw(&digest, 100, 60);
        let rows = text(&buffer);
        let listed = section(&rows, 5);
        for (n, row) in listed[..3].iter().enumerate() {
            assert!(row.contains(&format!("Claude{sep}Reset {n} ends")), "{row}");
        }
        let more = format!("  +3 more{sep}agent-usage notices ");
        assert!(listed[3].starts_with(&more), "{}", listed[3]);
        assert!(!listed[4].contains("Reset"), "{}", listed[4]);
        assert!(rows[1].contains("6 notices"), "{}", rows[1]);
        assert_eq!(app.drawn_notices.len(), 3);
        // Four fit without that row.
        put(&mut digest, "claude", &resets(4));
        let (app, buffer) = draw(&digest, 100, 60);
        assert!(!text(&buffer).join("\n").contains("more"));
        assert_eq!(app.drawn_notices.len(), 4);
    }

    /// Whatever the pane's size: the rows and the last one add up to all of
    /// them, or there is no section and the header or the dot says it.
    #[test]
    fn no_size_hides_a_reset_without_a_word() {
        let mut digest = with_five_limits(codex_in_focus());
        put(&mut digest, "claude", &resets(6));
        let mut quiet = with_five_limits(codex_in_focus());
        put(&mut quiet, "claude", &[]);
        let sep = glyphs().sep;
        let (mut whole, mut cut, mut none) = (0, 0, 0);
        for width in [30, 40, 60, 90, 140] {
            for height in 1..60 {
                let (app, buffer) = draw(&digest, width, height);
                let rows = text(&buffer);
                let at = format!("{width}x{height}\n{}", rows.join("\n"));
                let title = rows.iter().any(|row| row.starts_with("Notifications"));
                let drawn = app.drawn_notices.len();
                assert_eq!(title, drawn > 0, "{at}");
                if title {
                    let more = |line: &str| at.contains(&format!("{line}{sep}agent-usage notices"));
                    let count = 6 - drawn;
                    assert!(
                        more(&format!("+{count} more")) || more(&format!("+{count}")),
                        "{at}"
                    );
                    assert!(at.contains(&format!("Claude{sep}Reset 0")), "{at}");
                    if drawn == 3 { whole += 1 } else { cut += 1 }
                } else {
                    if layout::shape(buffer.area) == Shape::Strip {
                        assert_ne!(rows, text(&draw(&quiet, width, height).1), "{at}");
                    } else {
                        assert!(rows[1].contains("6 noti"), "{at}");
                    }
                    none += 1;
                }
            }
        }
        assert!(whole > 0 && cut > 0 && none > 0, "{whole} {cut} {none}");
    }

    /// Between the notices and the lines under the limits (saved resets,
    /// credits, offers), the limits are never what goes.
    #[test]
    fn the_section_never_costs_the_limits() {
        let mut digest = golden("live-state-v1-credit.json");
        let account = digest["engine"]["providerID"].as_str().unwrap().to_owned();
        let limit = digest["meters"][0].clone();
        for (limits, count) in [(1, 6), (2, 1), (3, 0), (3, 2), (3, 3), (4, 3), (5, 6)] {
            digest["meters"] = vec![limit.clone(); limits].into();
            put(&mut digest, &account, &resets(count));
            for width in [40, 60, 100] {
                for height in layout::STRIP_MIN_ROWS..26 {
                    let screen = text(&draw(&digest, width, height).1).join("\n");
                    let at = format!("{width}x{height}, {limits} limits, {count}\n{screen}");
                    assert!(screen.contains("LIMITS"), "{at}");
                }
            }
        }
    }

    /// The lines under the limits give way to a reset's row, and to nothing
    /// else: one of them says until when the saved resets are there.
    #[test]
    fn only_a_reset_takes_the_room_of_the_extra_lines() {
        let mut digest = golden("live-state-v1-credit.json");
        let account = digest["engine"]["providerID"].as_str().unwrap().to_owned();
        let limit = digest["meters"][0].clone();
        digest["meters"] = vec![limit; 3].into();
        let mut extra_instead_of = |notices: &[Value]| {
            put(&mut digest, &account, notices);
            (layout::STRIP_MIN_ROWS..26).any(|height| {
                let (app, buffer) = draw(&digest, 40, height);
                let extra = text(&buffer).join("\n").contains("saved resets");
                extra && app.drawn_notices.is_empty()
            })
        };
        assert!(!extra_instead_of(&resets(2)));
        let found = |n| notice(n, "profileFound", "New account", "2026-09-19T10:00:00Z");
        assert!(extra_instead_of(&["a", "b"].map(found)));
    }

    /// Where the section has no room, neither an error as long as the pane nor
    /// an old reading's day pushes the count off its edge.
    #[test]
    fn a_long_header_leaves_the_count() {
        let mut digest = with_five_limits(codex_in_focus());
        put(&mut digest, "claude", &resets(2));
        let mut old = digest.clone();
        old["engine"]["asOf"] = "2026-09-12T22:15:00Z".into();
        old["engine"]["asOfCaption"] = "as of Sep 12 22:15".into();
        let said = format!("Sep 12 22:15{}2 notices", glyphs().sep);
        let lean = (layout::STRIP_MIN_ROWS..50)
            .map(|height| draw(&old, 40, height))
            .find(|(app, _)| app.drawn_notices.is_empty());
        let header = &text(&lean.expect("a pane without room").1)[1];
        assert!(header.contains(&said), "{header}");
        digest["engine"]["stale"] = true.into();
        digest["engine"]["error"] = serde_json::json!({ "code": "network",
            "text": "The network connection was lost while asking", "hint": "It tries again soon" });
        let mut unlisted = 0;
        for (width, height) in [44, 60, 200]
            .into_iter()
            .flat_map(|width| (layout::STRIP_MIN_ROWS..50).map(move |height| (width, height)))
        {
            let (app, buffer) = draw(&digest, width, height);
            let header = &text(&buffer)[1];
            if app.drawn_notices.is_empty() {
                unlisted += 1;
                assert_eq!(header.matches("2 notices").count(), 1, "{header}");
            } else {
                assert!(header.contains("The network conn"), "{header}");
            }
        }
        assert!(unlisted > 0);
    }

    /// The outage in the banner is on screen without a row; another agent's
    /// has a row. Under the help, nothing is.
    #[test]
    fn what_counts_as_on_screen() {
        let mut digest = codex_in_focus();
        put(&mut digest, "claude", &[ongoing_outage("outage|1", "Slow")]);
        let (mut app, buffer) = draw(&digest, 100, 50);
        let row = section(&text(&buffer), 1)[0].clone();
        let sep = glyphs().sep;
        assert!(row.contains(&format!("Claude{sep}Slow{sep}major")), "{row}");
        assert_eq!(app.drawn_notices, ["outage|1"]);
        app.show_help = true;
        let backend = ratatui::backend::TestBackend::new(100, 50);
        let mut terminal = ratatui::Terminal::new(backend).expect("terminal");
        terminal
            .draw(|frame| render(frame, &mut app, NOW))
            .expect("draw");
        assert!(app.drawn_notices.is_empty());

        let mut own = golden("live-state-v1.json");
        assert_eq!(own["notices"]["items"][0]["ongoing"], true);
        let (app, _) = draw(&own, 80, 50);
        assert_eq!(app.drawn_notices.len(), 2);
        // A second one running isn't in the banner.
        let mut two = own.clone();
        let mut items = two["notices"]["items"].as_array().unwrap().clone();
        items.push(ongoing_outage("outage|other", "Another"));
        put(&mut two, "claude", &items);
        assert_eq!(draw(&two, 80, 50).0.drawn_notices.len(), 2);
        own.as_object_mut().unwrap().remove("serviceStatus");
        let (app, _) = draw(&own, 80, 50);
        assert_eq!(app.drawn_notices.len(), 1);
    }
}
