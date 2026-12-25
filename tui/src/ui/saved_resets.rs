//! The notice that saved resets are on. Nothing is asked for a sign-in before
//! a person was shown it, so it stands above everything, across the pane, and
//! only whole: a pane without the room for it says so and reports nothing.
//! That it was drawn proves nobody (dashboards run for days in the back of a
//! tmux): a key has to follow, `App::shown_by_key`.

use super::*;
use crate::digest::NoticeCard;
use crate::state::{ResetsDrawn, ResetsNotice};

/// The first text there is, once, and the accounts it's about.
struct Notice<'a> {
    title: &'a str,
    text: &'a str,
    cards: Vec<&'a NoticeCard>,
}

fn notice(digest: &LiveState) -> Option<Notice<'_>> {
    let cards = || {
        let items = digest.notices.iter().flat_map(|card| &card.items);
        items.filter(|item| item.is_about_saved_resets_on() && item.owner.is_some())
    };
    // One still to be shown goes before one that was.
    let first = cards().find(|item| !item.seen).or(cards().next())?;
    let mut same: Vec<&NoticeCard> = cards().filter(|item| item.detail == first.detail).collect();
    same.sort_by_key(|item| item.occurred_at);
    Some(Notice {
        title: &first.title,
        text: first.detail.as_deref()?,
        cards: same,
    })
}

/// The whole block in a pane this wide.
fn lines(notice: &Notice, accent: Color, width: u16) -> Vec<Line<'static>> {
    let rail = if crate::state::look().ascii {
        "| "
    } else {
        "▍ "
    };
    let room = usize::from(width).saturating_sub(rail.chars().count());
    let bold = Style::new().add_modifier(Modifier::BOLD);
    let mut rows: Vec<Vec<Span>> = wrap_words(notice.title, room)
        .into_iter()
        .map(|line| vec![Span::styled(line, bold)])
        .collect();
    let names: Vec<&str> = notice
        .cards
        .iter()
        .filter_map(|card| card.account.as_deref())
        .collect();
    if !names.is_empty() {
        rows.extend(
            wrap_words(&format!("For {}.", names.join(", ")), room)
                .into_iter()
                .map(|line| vec![Span::raw(line)]),
        );
    }
    rows.extend(
        wrap_words(notice.text, room)
            .into_iter()
            .map(|line| vec![Span::raw(line)]),
    );
    rows.push(vec![
        Span::styled("o", bold),
        Span::raw(" turn off   "),
        Span::styled("x", bold),
        Span::raw(" OK"),
    ]);
    rows.into_iter()
        .map(|spans| {
            let mut line = vec![Span::styled(rail.to_owned(), style(accent))];
            line.extend(spans);
            Line::from(line)
        })
        .collect()
}

/// Draws it and returns what the dashboard has left. The block takes room
/// from every section but the limits.
pub(super) fn render(
    frame: &mut Frame,
    app: &mut App,
    digest: &LiveState,
    area: Rect,
    now: OffsetDateTime,
) -> Rect {
    let before = app.resets_drawn.take();
    app.resets_in_footer = false;
    let Some(notice) = notice(digest).filter(|_| app.surface == Surface::Dashboard) else {
        return area;
    };
    let accent = rgb(digest.engine.accent);
    let block = lines(&notice, accent, area.width);
    let below = |rows: u16| {
        let taken = (rows + 1).min(area.height);
        Rect::new(area.x, area.y + taken, area.width, area.height - taken)
    };
    let rows = block.len() as u16;
    let rest = below(rows);
    let is_whole = block
        .iter()
        .all(|line| line.width() <= usize::from(area.width))
        && layout::shape(rest) != Shape::Strip
        && dashboard_plan(rest, digest, &Dash::build(app, digest, rest, now))
            .meters
            .is_some();
    if !is_whole {
        let lines = no_room(&notice, accent, area.width);
        let rows = lines.len() as u16;
        let rest = below(rows);
        if rows == 0 || layout::shape(rest) == Shape::Strip {
            app.resets_in_footer = rows > 0;
            return area;
        }
        frame.render_widget(
            Paragraph::new(lines),
            Rect {
                height: rows,
                ..area
            },
        );
        return rest;
    }
    frame.render_widget(
        Paragraph::new(block),
        Rect {
            height: rows,
            ..area
        },
    );
    // Help lies over it.
    if !app.show_help {
        let notices: Vec<ResetsNotice> = notice
            .cards
            .iter()
            .map(|card| ResetsNotice {
                id: card.id.clone(),
                owner: card.owner.clone().unwrap_or_default(),
                seen: card.seen,
            })
            .collect();
        let ids = |notices: &[ResetsNotice]| -> Vec<String> {
            notices.iter().map(|notice| notice.id.clone()).collect()
        };
        let since = before
            .filter(|drawn| ids(&drawn.notices) == ids(&notices))
            .map_or(now, |drawn| drawn.since);
        app.resets_drawn = Some(ResetsDrawn { notices, since });
    }
    rest
}

/// What a pane too small for the notice says, while it still has to be shown.
fn no_room(notice: &Notice, accent: Color, width: u16) -> Vec<Line<'static>> {
    const NAME: &str = "saved resets";
    if notice.cards.iter().all(|card| card.seen) {
        return Vec::new();
    }
    let text = format!("{NAME} not asked yet. Make this window taller, or run: agent-usage resets");
    let mut lines: Vec<Line> = wrap_words(&text, usize::from(width))
        .into_iter()
        .map(Line::from)
        .collect();
    if let Some(first) = lines.first_mut() {
        let rest = first.to_string();
        if let Some(rest) = rest.strip_prefix(NAME) {
            *first = Line::from(vec![
                Span::styled(NAME, style(accent)),
                Span::raw(rest.to_owned()),
            ]);
        }
    }
    lines
}

/// Under the strip's one line, as far as there is room.
pub(super) fn render_strip(frame: &mut Frame, app: &mut App, digest: &LiveState, area: Rect) {
    app.resets_drawn = None;
    let Some(notice) = notice(digest).filter(|_| area.height > 1) else {
        return;
    };
    let rect = Rect::new(area.x, area.y + 1, area.width, area.height - 1);
    let lines = no_room(&notice, rgb(digest.engine.accent), area.width);
    frame.render_widget(Paragraph::new(lines), rect);
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::PathBuf;
    use time::macros::datetime;

    const NOW: OffsetDateTime = datetime!(2026-09-19 12:00 UTC);
    const TEXT: &str = "A vendor could close the account for this. Once an hour, this asks which \
                        limit resets are saved for it. The first request goes out 10 minutes after \
                        you first see this, at the earliest.";

    fn card(owner: &str, account: Option<&str>, seen: bool, minute: u8) -> serde_json::Value {
        serde_json::json!({
            "id": format!("savedResetsOn|{owner}"), "kind": "savedResetsOn", "severity": null,
            "title": "Saved resets: on", "detail": TEXT, "when": "12:00",
            "occurredAt": format!("2026-09-19T11:{minute:02}:00Z"), "endedAt": null,
            "ongoing": false, "dismissable": seen, "seen": seen, "ownsMenuBarSurface": false,
            "url": null, "components": [], "owner": owner, "account": account,
            "agentVariables": ["AN_AGENT"],
        })
    }

    fn app_with(cards: Vec<serde_json::Value>) -> App {
        let path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("../Tests/UsageCoreTests/Fixtures/digest/live-state-v1-harnesses.json");
        let bytes = std::fs::read(path).expect("golden");
        let mut digest: serde_json::Value = serde_json::from_slice(&bytes).expect("json");
        digest["notices"] =
            serde_json::json!({ "indicator": true, "pendingCount": cards.len(), "items": cards });
        let socket = Some(PathBuf::from("/nonexistent/control.sock"));
        let mut app = App::new(
            PathBuf::from("/nonexistent/live-state.json"),
            socket,
            UtcOffset::UTC,
        );
        app.digest = Some(serde_json::from_value(digest).expect("digest"));
        app
    }

    fn screen(app: &mut App, width: u16, height: u16, after: i64) -> Vec<String> {
        let backend = ratatui::backend::TestBackend::new(width, height);
        let mut terminal = ratatui::Terminal::new(backend).expect("terminal");
        let now = NOW + Duration::seconds(after);
        terminal
            .draw(|frame| super::super::render(frame, app, now))
            .expect("draw");
        let buffer = terminal.backend().buffer().clone();
        (0..height)
            .map(|y| (0..width).map(|x| buffer[(x, y)].symbol()).collect())
            .collect()
    }

    /// What a key pressed so long after the first drawing reports.
    fn key(app: &mut App, after: i64) -> Vec<String> {
        app.shown_by_key(NOW + Duration::seconds(after));
        std::mem::take(&mut app.pending_shown)
    }

    #[test]
    fn a_standard_terminal_shows_all_of_it_and_the_limits() {
        for (width, height) in [(80, 24), (100, 60), (200, 50), (44, 60)] {
            let mut app = app_with(vec![card("a", None, false, 0)]);
            let shown = screen(&mut app, width, height, 0);
            let text = shown.join(" ").replace('▍', " ");
            let words: Vec<&str> = text.split_whitespace().collect();
            let wanted: Vec<&str> = TEXT.split_whitespace().collect();
            let is_whole = words.windows(wanted.len()).any(|found| found == wanted);
            assert!(is_whole, "{width}x{height}: {shown:#?}");
            assert!(shown[0].contains("Saved resets: on") && text.contains("LIMITS"));
            assert!(app.resets_drawn.is_some());
        }
    }

    #[test]
    fn it_counts_two_seconds_after_it_was_drawn_and_only_with_a_key() {
        let mut app = app_with(vec![card("a", None, false, 0)]);
        screen(&mut app, 80, 24, 0);
        assert!(key(&mut app, 1).is_empty());
        screen(&mut app, 80, 24, 600);
        assert!(
            app.pending_shown.is_empty(),
            "drawn for ten minutes, no key"
        );
        assert_eq!(key(&mut app, 600), ["savedResetsOn|a"]);
    }

    #[test]
    fn a_pane_without_the_room_says_so_and_reports_nothing() {
        // 80x14 has a line above the dashboard, 60x10 only the footer, 40x4
        // the strip and what follows it.
        for (width, height) in [(80, 14), (72, 10), (56, 4)] {
            let mut app = app_with(vec![card("a", None, false, 0)]);
            let shown = screen(&mut app, width, height, 0).join("\n");
            assert!(shown.contains("saved resets not asked yet"), "{shown}");
            assert!(shown.contains("taller") && !shown.contains("Once an hour"));
            assert!(app.resets_drawn.is_none() && key(&mut app, 60).is_empty());
        }
    }

    #[test]
    fn help_over_it_or_another_surface_starts_the_clock_again() {
        let mut app = app_with(vec![card("a", None, false, 0)]);
        screen(&mut app, 80, 30, 0);
        app.show_help = true;
        screen(&mut app, 80, 30, 5);
        assert!(key(&mut app, 60).is_empty());
        app.show_help = false;
        screen(&mut app, 80, 30, 61);
        assert!(key(&mut app, 62).is_empty());
        app.open_meter(0);
        screen(&mut app, 80, 30, 70);
        assert!(app.resets_drawn.is_none() && key(&mut app, 80).is_empty());
    }

    #[test]
    fn an_agent_that_drives_the_pane_is_nobody() {
        let mut app = app_with(vec![card("a", None, false, 0)]);
        app.environment.insert("AN_AGENT".into());
        screen(&mut app, 80, 24, 0);
        assert!(app.resets_drawn.is_some() && key(&mut app, 60).is_empty());
    }

    #[test]
    fn the_text_once_for_two_accounts_and_only_the_new_one_reported() {
        let mut app = app_with(vec![
            card("b", Some("personal"), false, 9),
            card("a", Some("Client work"), true, 1),
        ]);
        let shown = screen(&mut app, 100, 40, 0).join("\n");
        assert!(shown.contains("For Client work, personal."), "{shown}");
        assert_eq!(shown.matches("Once an hour").count(), 1);
        assert_eq!(key(&mut app, 3), ["savedResetsOn|b"]);
        let owners = app.resets_drawn.expect("drawn").notices;
        assert_eq!(
            owners.iter().map(|n| n.owner.as_str()).collect::<Vec<_>>(),
            ["a", "b"]
        );
    }

    #[test]
    fn it_is_no_row_among_the_notices() {
        let app = app_with(vec![card("a", None, false, 0)]);
        let digest = app.digest.as_ref().expect("digest");
        assert_eq!(pending(digest).items.len(), 1);
        assert!(pending(digest).listed().is_empty());
    }
}
