//! The notice that saved resets are on. Nothing is asked for a sign-in before
//! a person was shown it, so it stands above everything, across the pane, and
//! only whole: a pane without the room for it says so and reports nothing.
//! That it was drawn proves nobody (dashboards run for days in the back of a
//! tmux): a key has to follow, `App::shown_by_key`.

use super::*;
use crate::digest::{NoticeCard, Rgb};
use crate::state::{ResetsDrawn, ResetsNotice};

/// The first text there is, once, and the accounts it's about.
struct Notice<'a> {
    title: &'a str,
    text: &'a str,
    accent: Rgb,
    cards: Vec<&'a NoticeCard>,
}

impl Notice<'_> {
    fn is_shown(&self) -> bool {
        self.cards.iter().all(|card| card.seen)
    }
}

fn notice(digest: &LiveState) -> Option<Notice<'_>> {
    let all = crate::notices::saved_resets(digest);
    // One still to be shown goes before one that was.
    let first = all.iter().find(|item| !item.card.seen).or(all.first())?;
    Some(Notice {
        title: &first.card.title,
        text: first.card.detail.as_deref()?,
        accent: first.agent.accent,
        cards: all
            .iter()
            .map(|item| item.card)
            .filter(|card| card.detail == first.card.detail)
            .collect(),
    })
}

/// Cut to so many columns: one long name must not keep the notice from ever
/// being whole.
fn fitted(name: &str, room: usize) -> String {
    let columns = |text: &str| Span::raw(text).width();
    if columns(name) <= room {
        return name.to_owned();
    }
    let mut cut = String::new();
    for letter in name.chars() {
        if columns(&cut) + columns(letter.encode_utf8(&mut [0; 4])) >= room {
            break;
        }
        cut.push(letter);
    }
    format!("{cut}{}", glyphs().ellipsis)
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
    let names: Vec<String> = notice
        .cards
        .iter()
        .filter_map(|card| card.account.as_deref())
        // "For " before it and a comma or a full stop after it.
        .map(|name| fitted(name, room.saturating_sub(5).min(24)))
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
    app.resets_in_footer = None;
    let Some(notice) = notice(digest).filter(|_| app.surface == Surface::Dashboard) else {
        return area;
    };
    let accent = rgb(notice.accent);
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
        if layout::shape(rest) == Shape::Strip {
            app.resets_in_footer = Some(if notice.is_shown() {
                "saved resets on, with a risk: enlarge this window / q quit / ? help"
            } else {
                "saved resets not asked yet: enlarge this window / q quit / ? help"
            });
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

/// What a pane too small for the notice says until it is answered: that it
/// counts as shown proves nobody either.
fn no_room(notice: &Notice, accent: Color, width: u16) -> Vec<Line<'static>> {
    const NAME: &str = "saved resets";
    let text = if notice.is_shown() {
        format!("{NAME} are on, and that has a risk. Make this window larger to read about it.")
    } else {
        format!("{NAME} not asked yet. Make this window larger, or run: agent-usage resets")
    };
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
    let lines = no_room(&notice, rgb(notice.accent), area.width);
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
            "ongoing": false, "dismissable": seen, "seen": seen, "quiet": seen, "ownsMenuBarSurface": false,
            "url": null, "components": [], "owner": owner, "account": account,
            "agentVariables": ["AN_AGENT"],
        })
    }

    /// Claude's notices, with Codex in front and nothing of its own.
    fn app_with(cards: Vec<serde_json::Value>) -> App {
        let mut digest = crate::notices::tests::codex_in_focus();
        crate::notices::tests::put(&mut digest, "claude", &cards);
        let socket = Some(PathBuf::from("/nonexistent/control.sock"));
        let mut app = App::new(
            PathBuf::from("/nonexistent/live-state.json"),
            socket,
            UtcOffset::UTC,
        );
        app.digest = Some(crate::notices::tests::state(&digest));
        app
    }

    fn drawn(app: &mut App, width: u16, height: u16, after: i64) -> ratatui::buffer::Buffer {
        let backend = ratatui::backend::TestBackend::new(width, height);
        let mut terminal = ratatui::Terminal::new(backend).expect("terminal");
        let now = NOW + Duration::seconds(after);
        terminal
            .draw(|frame| super::super::render(frame, app, now))
            .expect("draw");
        terminal.backend().buffer().clone()
    }

    fn screen(app: &mut App, width: u16, height: u16, after: i64) -> Vec<String> {
        let buffer = drawn(app, width, height, after);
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
    fn a_pane_without_the_room_says_so_until_it_is_answered_and_reports_nothing() {
        // 80x14 has a line above the dashboard, 72x10 only the footer, 56x4
        // the strip and what follows it.
        for (width, height) in [(80, 14), (72, 10), (56, 4)] {
            for seen in [false, true] {
                let mut app = app_with(vec![card("a", None, seen, 0)]);
                let shown = screen(&mut app, width, height, 0).join("\n");
                // Shown, as far as anybody can tell: it is asked for by then.
                let said = [
                    "saved resets not asked yet",
                    "saved resets are on, and that has a risk",
                    "saved resets on, with a risk",
                ];
                let found: Vec<bool> = said.iter().map(|text| shown.contains(text)).collect();
                assert_eq!(found[0], !seen, "{shown}");
                assert_eq!(found[1] || found[2], seen, "{shown}");
                assert!(
                    shown.contains("larger") || shown.contains("enlarge"),
                    "{shown}"
                );
                assert!(!shown.contains("Once an hour"));
                assert!(app.resets_drawn.is_none() && key(&mut app, 60).is_empty());
            }
            let mut app = app_with(Vec::new());
            let shown = screen(&mut app, width, height, 0).join("\n");
            assert!(!shown.contains("saved resets"), "{shown}");
        }
    }

    #[test]
    fn the_line_in_the_footer_is_whole_at_72_columns_and_only_its_keys_are_faint() {
        let healthy = serde_json::json!({
            "providerID": "claude", "pageName": "Status", "pageURL": "",
            "indicator": "none", "descriptionText": "", "checkedAt": "2026-09-19T11:59:00Z",
            "stale": false,
        });
        for seen in [false, true] {
            for status in [None, Some(&healthy)] {
                let mut app = app_with(vec![card("a", None, seen, 0)]);
                app.digest.as_mut().expect("digest").service_status =
                    status.map(|card| serde_json::from_value(card.clone()).expect("status"));
                let shown = screen(&mut app, 72, 10, 0);
                let footer = shown.last().expect("footer").trim_end_matches(['●', ' ']);
                assert!(app.resets_in_footer.is_some() && footer.starts_with("saved resets "));
                // Nothing cut stands after it either.
                assert!(
                    footer.ends_with(": enlarge this window / q quit / ? help"),
                    "{footer}"
                );
                let cells = drawn(&mut app, 72, 10, 0);
                let words = footer.find(" / ").expect("keys");
                for (x, _) in footer.char_indices().filter(|(_, letter)| *letter != ' ') {
                    let wanted = if x < words {
                        Color::Reset
                    } else {
                        super::super::FAINT
                    };
                    assert_eq!(cells[(x as u16, 9)].fg, wanted, "column {x} of {footer}");
                }
            }
        }
    }

    #[test]
    fn a_long_name_is_cut_and_the_notice_is_whole_all_the_same() {
        for name in ["a".repeat(200), "名前".repeat(60), "two words ".repeat(20)] {
            let mut app = app_with(vec![
                card("a", Some(&name), false, 0),
                card("b", Some("personal"), false, 1),
            ]);
            let shown = screen(&mut app, 80, 24, 0).join("\n");
            assert!(app.resets_drawn.is_some(), "{shown}");
            assert!(
                shown.contains('…') && shown.contains("personal."),
                "{shown}"
            );
            assert_eq!(key(&mut app, 3).len(), 2);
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
        // The variables stand beside the notice, whichever agent is in focus.
        app.digest.as_mut().expect("digest").notices = None;
        assert!(app.is_agents_shell() && key(&mut app, 90).is_empty());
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
    fn the_accounts_stand_in_the_digests_order_not_as_they_came() {
        let mut cards = vec![
            card("a", Some("Client work"), false, 1),
            card("b", Some("personal"), false, 9),
        ];
        cards[0]["profile"] = "codex".into();
        cards[1]["profile"] = "default".into();
        let mut app = app_with(cards);
        let shown = screen(&mut app, 100, 40, 0).join("\n");
        assert!(shown.contains("For personal, Client work."), "{shown}");
    }

    #[test]
    fn another_agent_in_focus_doesnt_hide_it_but_a_hidden_agent_does() {
        let mut app = app_with(vec![card("a", None, false, 0)]);
        let digest = app.digest.as_mut().expect("digest");
        digest.notices = None;
        screen(&mut app, 80, 24, 0);
        assert_eq!(key(&mut app, 3), ["savedResetsOn|a"]);
        let digest = app.digest.as_mut().expect("digest");
        digest.harnesses.as_mut().expect("harnesses")[0].shown = false;
        screen(&mut app, 80, 24, 4);
        assert!(app.resets_drawn.is_none());
    }

    #[test]
    fn it_is_no_row_among_the_notices() {
        let app = app_with(vec![card("a", None, false, 0)]);
        let digest = app.digest.as_ref().expect("digest");
        assert!(!crate::notices::saved_resets(digest).is_empty());
        assert!(pending(digest).listed().is_empty());
    }

    /// The notice lights the dot until it was shown, and a dot alone says
    /// nothing. In any pane but a single row, on the dashboard or on a chart,
    /// words go with it, also when the engine is offline or has an error.
    #[test]
    fn the_dot_never_stands_without_words() {
        let error = serde_json::json!({ "code": "network", "hint": "It tries again soon",
            "text": "The network connection was lost while asking" });
        let panes = [40, 60, 72, 84, 100, 160]
            .into_iter()
            .flat_map(|width| (2..50).step_by(3).map(move |height| (width, height)));
        for (width, height) in panes {
            for (is_stale, after) in [(false, 0), (true, 0), (false, 86400)] {
                for seen in [false, true] {
                    let mut app = app_with(vec![card("a", None, seen, 0)]);
                    let engine = &mut app.digest.as_mut().expect("digest").engine;
                    if is_stale {
                        engine.stale = true;
                        engine.error = serde_json::from_value(error.clone()).expect("error");
                    }
                    let is_offline = after > 0;
                    let freshness = app.freshness(NOW + Duration::seconds(after));
                    assert_eq!(freshness == Freshness::EngineOffline, is_offline);
                    let day = Surface::Day("2026-09-19".into());
                    app.open_meter(0);
                    for surface in [Surface::Dashboard, app.surface.clone(), day] {
                        app.surface = surface;
                        let shown = screen(&mut app, width, height, after).join("\n");
                        let dot = shown.contains("back  ● ") || shown.contains("⬡ ● ");
                        assert_eq!(dot, !seen, "{width}x{height}\n{shown}");
                        let is_strip =
                            layout::shape(Rect::new(0, 0, width, height)) == Shape::Strip;
                        // The narrowest header cuts the word, not the number.
                        // An offline engine's has none beside the notice itself
                        // or the line in its place.
                        let words = match app.surface {
                            _ if is_strip => &["not asked"][..],
                            Surface::Dashboard if is_offline => &["not asked", "Saved resets: on"],
                            _ => &["1 noti"],
                        };
                        let said = words.iter().any(|words| shown.contains(words));
                        assert!(said || seen, "{width}x{height}\n{shown}");
                    }
                }
            }
        }
    }
}
