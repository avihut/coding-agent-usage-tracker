//! The lines under the meters: what the account has beside its limits — its
//! saved limit resets, the paid credits, a promotional credit still running,
//! then the vendor's running promotions. None of them is a meter, so they take no click, and
//! they yield before a meter does.

use super::*;
use crate::digest::{PromoCreditStatus, PromotionStatus, SavedResetsStatus, SpendStatus};

/// The bars start here; the values line up with them.
const LABEL_WIDTH: usize = 15;

/// The lines the section always has: the paid credits.
pub(super) fn required(digest: &LiveState) -> u16 {
    u16::from(digest.engine.spend.is_some())
}

/// The lines a pane may leave out when they would cost it a whole section,
/// in a column this wide.
pub(super) fn optional(digest: &LiveState, now: OffsetDateTime, width: u16) -> u16 {
    u16::from(promo(digest, now).is_some())
        + promotions(digest, now).count() as u16
        + saved_rows(digest, now, width).len() as u16
}

fn row(label: &str, value: String) -> Line<'static> {
    Line::from(vec![
        Span::styled(format!("{label:<LABEL_WIDTH$}"), style(DIM)),
        Span::styled(value, Style::new()),
    ])
}

/// At most `rows` of them.
pub(super) fn lines(
    digest: &LiveState,
    now: OffsetDateTime,
    width: u16,
    rows: usize,
) -> Vec<Line<'static>> {
    let room = usize::from(width).saturating_sub(LABEL_WIDTH);
    let mut saved = saved_rows(digest, now, width);
    // All of them or none: a list cut short says there are no others. And
    // never in the place of the paid credits.
    if saved.len() + usize::from(required(digest)) > rows {
        saved.clear();
    }
    saved
        .into_iter()
        .chain(
            digest
                .engine
                .spend
                .iter()
                .map(|spend| row("credits", spend_text(spend))),
        )
        .chain(promo(digest, now).map(|credit| row("promo credit", promo_text(credit, room))))
        // The offer names itself, and its name matters more than when it ends.
        .chain(
            promotions(digest, now)
                .map(|offer| row(&format!("{} ", offer.caption), offer.ends_caption.clone())),
        )
        .take(rows)
        .collect()
}

/// Beside their label where every one fits. In a narrower column the label
/// has a line of its own and they have the whole width; one that is still
/// too long goes on below. When a reset ends is never cut off.
fn saved_rows(digest: &LiveState, now: OffsetDateTime, width: u16) -> Vec<Line<'static>> {
    let (resets, sep) = saved_resets(digest, now);
    let width = usize::from(width);
    let length = |text: &str| text.chars().count();
    let whole: Vec<String> = resets.iter().map(|parts| parts.join(sep)).collect();
    if whole.iter().all(|text| LABEL_WIDTH + length(text) <= width) {
        return whole
            .into_iter()
            .enumerate()
            .map(|(index, text)| row(if index == 0 { "saved resets" } else { "" }, text))
            .collect();
    }
    let mut lines = vec![row("saved resets", String::new())];
    for parts in resets {
        let mut line = String::new();
        for part in parts {
            if line.is_empty() {
                line = part;
            } else if length(&line) + length(sep) + length(&part) <= width {
                line = format!("{line}{sep}{part}");
            } else {
                lines.push(Line::from(line));
                line = format!("  {part}");
            }
        }
        lines.push(Line::from(line));
    }
    lines
}

/// The parts of one entry per kind, or that they can't be checked, and what
/// stands between the parts. "None" is said only by saying nothing, and only
/// when the vendor's list is clear: without an answer there is a line too.
fn saved_resets(digest: &LiveState, now: OffsetDateTime) -> (Vec<Vec<String>>, &'static str) {
    let sep = glyphs().sep;
    let Some(resets) = &digest.engine.saved_resets else {
        return (Vec::new(), sep);
    };
    if let Some(wait) = wait_line(resets, now) {
        return (vec![vec![wait]], sep);
    }
    let known = match (resets.state.as_str(), &resets.problem) {
        ("cantCheck", Some(problem)) => {
            let parts = vec![problem.caption.clone(), problem.short_reason.clone()];
            return (vec![parts], ": ");
        }
        ("known", _) => resets
            .groups
            .iter()
            .filter(|group| group.ends_at.is_none_or(|ends| ends > now))
            .map(|group| {
                // Without this one would look ready to use.
                let mark = match group.availability.as_str() {
                    "notNow" => " (not now)",
                    "notYet" => " (not yet)",
                    _ => "",
                };
                [
                    Some(format!("{}{mark}", group.short_caption)),
                    group.ends_caption.clone(),
                    resets.as_of_caption.clone(),
                ]
                .into_iter()
                .flatten()
                .collect::<Vec<_>>()
            })
            .collect(),
        _ => Vec::new(),
    };
    (known, sep)
}

/// SavedResetsStatus.waitLine, ported: the words while there is no answer to
/// go by. Never a time that has passed, and a "none" is good for a day.
fn wait_line(resets: &SavedResetsStatus, now: OffsetDateTime) -> Option<String> {
    let not_checked = || Some("not checked yet".to_owned());
    match resets.state.as_str() {
        "waiting" if resets.next_check_at.is_none_or(|next| next > now) => {
            resets.wait_caption.clone().or_else(not_checked)
        }
        "waiting" => not_checked(),
        // Nothing where a person turned them off.
        "off" => resets.off_caption.clone(),
        "known" => {
            let holds_some = resets
                .groups
                .iter()
                .any(|group| group.ends_at.is_none_or(|ends| ends > now));
            let is_fresh = resets
                .checked_at
                .is_some_and(|at| (now - at).abs() < time::Duration::DAY);
            if holds_some || is_fresh {
                None
            } else {
                not_checked()
            }
        }
        _ => None,
    }
}

/// Nothing once it's over, as with a credit.
fn promotions(digest: &LiveState, now: OffsetDateTime) -> impl Iterator<Item = &PromotionStatus> {
    digest
        .engine
        .promotions
        .iter()
        .flatten()
        .filter(move |offer| offer.ends_at > now)
}

/// Nothing once it's over: the writer drops it at its next publish, and a
/// writer that has stopped never will.
fn promo(digest: &LiveState, now: OffsetDateTime) -> Option<&PromoCreditStatus> {
    let credit = digest.engine.promo_credit.as_ref()?;
    credit
        .ends_at
        .is_none_or(|ends| ends > now)
        .then_some(credit)
}

/// The writer's words; without "of $100" where the column can't hold them,
/// because when it ends matters more.
fn promo_text(credit: &PromoCreditStatus, room: usize) -> String {
    let with_end = |amount: &str| match &credit.ends_caption {
        Some(ends) => format!("{amount}{}{ends}", glyphs().sep),
        None => amount.to_owned(),
    };
    let whole = with_end(&credit.caption);
    if whole.chars().count() <= room {
        whole
    } else {
        with_end(&credit.short_caption)
    }
}

/// SpendLine.formatted, ported: "$0.00 of $50.00" — minor units scaled by
/// the currency's exponent, "$" only for USD.
fn spend_text(spend: &SpendStatus) -> String {
    let amount = |minor: i64| -> String {
        let symbol = if spend.currency == "USD" {
            "$".to_owned()
        } else {
            format!("{} ", spend.currency)
        };
        let scaled = minor as f64 / 10f64.powi(spend.exponent);
        format!(
            "{symbol}{scaled:.precision$}",
            precision = spend.exponent.max(0) as usize
        )
    };
    match spend.limit_minor {
        Some(limit) => format!("{} of {}", amount(spend.used_minor), amount(limit)),
        None => amount(spend.used_minor),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use time::macros::datetime;

    const NOW: OffsetDateTime = datetime!(2026-12-24 20:00 UTC);

    /// Swift's credit golden, seen as the account that has one.
    fn golden() -> serde_json::Value {
        let path = std::path::PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("../Tests/UsageCoreTests/Fixtures/digest/live-state-v1-credit.json");
        let mut object: serde_json::Value =
            serde_json::from_slice(&std::fs::read(&path).expect("credit golden")).expect("json");
        assert!(object["engine"]["promoCredit"].is_null());
        object["engine"] = object["profiles"][1]["engine"].clone();
        object
    }

    fn app(object: serde_json::Value) -> App {
        let mut app = App::new("/nonexistent/live-state.json".into(), None, UtcOffset::UTC);
        app.digest = Some(serde_json::from_value(object).expect("digest decodes"));
        app
    }

    fn screen(object: serde_json::Value, width: u16, height: u16, now: OffsetDateTime) -> String {
        let backend = ratatui::backend::TestBackend::new(width, height);
        let mut terminal = ratatui::Terminal::new(backend).expect("terminal");
        let mut app = app(object);
        terminal
            .draw(|frame| render(frame, &mut app, now))
            .expect("draw");
        let buffer = terminal.backend().buffer().clone();
        (0..height)
            .map(|y| {
                (0..width)
                    .map(|x| buffer[(x, y)].symbol())
                    .collect::<String>()
                    + "\n"
            })
            .collect()
    }

    #[test]
    fn a_running_credit_has_its_line_whole_or_short() {
        let sep = glyphs().sep;
        // One column of 60 cells holds the whole phrase; the landscape
        // form's left column (46 at most) and a narrow pane don't.
        let whole = format!("promo credit   $75.00 of $100 left{sep}ends Jan 9");
        let short = format!("promo credit   $75.00 left{sep}ends Jan 9");
        for (width, height, words) in [(60, 50, &whole), (140, 40, &short), (42, 40, &short)] {
            let text = screen(golden(), width, height, NOW);
            assert!(text.contains(words), "{width}x{height}\n{text}");
        }
    }

    #[test]
    fn no_credit_and_a_credit_that_is_over_have_no_line() {
        let mut without = golden();
        without["engine"]["promoCredit"] = serde_json::Value::Null;
        assert!(!screen(without, 140, 40, NOW).contains("promo"));
        let over = datetime!(2027-01-09 07:59 UTC);
        assert!(!screen(golden(), 140, 40, over).contains("promo"));
        let mut undated = golden();
        let credit = undated["engine"]["promoCredit"].as_object_mut().unwrap();
        credit.remove("endsAt");
        credit.remove("endsCaption");
        let text = screen(undated, 60, 50, over);
        assert!(text.contains("$75.00 of $100 left "), "{text}");
    }

    #[test]
    fn a_running_promotion_names_itself_until_it_ends() {
        let line = "Up to 2x usage ends Jan 4, 00:00";
        for (width, height) in [(60, 50), (140, 40), (42, 40)] {
            let text = screen(golden(), width, height, NOW);
            assert!(text.contains(line), "{width}x{height}\n{text}");
        }
        let over = datetime!(2027-01-04 00:00 UTC);
        assert!(!screen(golden(), 140, 40, over).contains(line));
        let mut without = golden();
        without["engine"]["promotions"] = serde_json::Value::Null;
        assert!(!screen(without, 140, 40, NOW).contains(line));
    }

    /// The vendor's words: the headline is a row of its own, once as the
    /// notice's title and once as the line of an offer without a label, and
    /// in quotes where the notice's title is the writer's own. The
    /// sentence stays out, and a line without a label has no end to tell.
    #[test]
    fn an_announcement_is_its_headline() {
        let digest: LiveState = serde_json::from_value(golden()).expect("digest decodes");
        let offers = digest.engine.promotions.as_ref().expect("offers");
        let words = offers[0].words.as_ref().expect("a sentence");
        assert_eq!(words.headline, "More usage and a gift");
        assert!(words.text.as_ref().unwrap().contains("a.example/gift"));
        assert!(offers[1].ends_caption.is_empty());
        let text = screen(golden(), 140, 40, NOW);
        assert!(text.contains("More usage and a gift · Claude"), "{text}");
        assert!(!text.contains("a.example"), "{text}");
        // One that speaks of a reset says so in the writer's title.
        assert!(text.contains("Claude announced a reset"), "{text}");
        let card = digest.notices.as_ref().expect("notices");
        assert!(card.indicator);
        // Its headline follows in quotes wherever anything fits beside it.
        let roomy = screen(golden(), 60, 50, NOW);
        assert!(
            roomy.contains("Claude announced a reset  “One more thing"),
            "{roomy}"
        );
        let line = text
            .lines()
            .find(|line| line.contains("One more thing for you") && !line.contains("Claude"))
            .expect("its own line");
        assert!(!line.contains("ends"), "{line}");
    }

    /// The section draws four rows at most.
    #[test]
    fn an_announced_reset_is_never_below_the_cut() {
        let mut crowded = golden();
        let items = crowded["notices"]["items"].as_array().unwrap().iter();
        let (announced, others): (Vec<_>, Vec<_>) =
            items.cloned().partition(|item| item["note"].is_string());
        assert_eq!((announced.len(), others.len()), (1, 1));
        let mut newer = others[0].clone();
        newer["occurredAt"] = "2027-01-01T00:00:00Z".into();
        let items = [vec![newer; 5], announced].concat();
        let agent = crowded["engine"]["providerID"].as_str().unwrap().to_owned();
        crate::notices::tests::put(&mut crowded, &agent, &items);
        let text = screen(crowded, 140, 40, NOW);
        assert!(text.contains("Claude announced a reset"), "{text}");
    }

    /// One line a kind, above the credits, with the label on the first.
    #[test]
    fn saved_resets_are_listed_until_they_end() {
        let sep = glyphs().sep;
        let text = screen(golden(), 60, 50, NOW);
        let line = |needle: &str| text.lines().position(|line| line.contains(needle));
        let first = line(&format!("saved resets   1 weekly{sep}until Feb 14, 10:30"))
            .expect("the first kind");
        assert_eq!(
            line(&format!(" 2 Fable{sep}until Feb 14, 10:30")),
            Some(first + 1),
            "{text}"
        );
        assert!(
            text.contains(&format!("3 session (not now){sep}until Feb 14, 10:30")),
            "{text}"
        );
        assert!(line("promo credit").expect("credit") > first);
        // Only the one without an end is left.
        let over = datetime!(2027-02-14 10:30 UTC);
        let text = screen(golden(), 60, 50, over);
        assert!(text.contains("saved resets   1 reset "), "{text}");
        assert!(!text.contains("until Feb 14"), "{text}");
    }

    /// Whatever the pane, a listed reset has its whole end, all of them are
    /// listed or none, and the paid credits keep their line.
    #[test]
    fn a_saved_resets_end_is_never_cut_off() {
        let mut object = golden();
        object["engine"]["spend"] = serde_json::json!({
            "usedMinor": 1250, "limitMinor": 5000, "currency": "USD", "exponent": 2 });
        let (mut listed, mut left_out) = (0, 0);
        for width in 40..=140 {
            for height in [10, 12, 14, 16, 20, 26, 40, 60] {
                let text = screen(object.clone(), width, height, NOW);
                let ends = text.matches("until Feb 14, 10:30").count();
                let label = text.contains("saved resets");
                assert_eq!(ends, if label { 3 } else { 0 }, "{width}x{height}\n{text}");
                assert_eq!(label, text.contains("3 session (not now)"), "{text}");
                assert!(
                    !text.contains("LIMITS") || text.contains("credits        $12.50 of"),
                    "{width}x{height}\n{text}"
                );
                if label {
                    listed += 1;
                } else {
                    left_out += 1;
                }
            }
        }
        assert!(listed > 0 && left_out > 0, "{listed} {left_out}");
        // Beside another column: the label above, each on its own line.
        let text = screen(golden(), 85, 40, NOW);
        let line = |needle: &str| text.lines().position(|line| line.contains(needle));
        let label = line("saved resets").expect("the label");
        let first = format!("1 weekly{}until Feb 14, 10:30", glyphs().sep);
        assert_eq!(line(&first), Some(label + 1), "{text}");
    }

    #[test]
    fn saved_resets_that_cant_be_checked_say_so_and_none_says_nothing() {
        let mut refused = golden();
        refused["engine"]["savedResets"] = serde_json::json!({
            "state": "cantCheck", "groups": [], "problem": {
                "cause": "refused", "since": "2026-12-24T14:10:00Z",
                "caption": "can't check since Thu 14:10", "detail": "d", "shortReason": "refused" } });
        let text = screen(refused.clone(), 60, 50, NOW);
        assert!(
            text.contains("saved resets   can't check since Thu 14:10: refused"),
            "{text}"
        );
        let narrow = screen(refused, 85, 40, NOW);
        assert!(
            narrow.contains("can't check since Thu 14:10: refused"),
            "{narrow}"
        );
        for state in ["off", "known", "something new"] {
            let mut quiet = golden();
            quiet["engine"]["savedResets"] = serde_json::json!({
                "state": state, "groups": [], "checkedAt": "2026-12-24T19:00:00Z" });
            assert!(
                !screen(quiet, 60, 50, NOW).contains("saved resets"),
                "{state}"
            );
        }
    }

    /// A blank would say "none", so the wait has a line of its own, whoever
    /// wrote the digest and however long ago.
    #[test]
    fn saved_resets_without_an_answer_are_never_blank() {
        let line = |resets: serde_json::Value, words: &str| {
            let mut object = golden();
            object["engine"]["savedResets"] = resets;
            for (width, height) in [(60, 50), (140, 40), (85, 40)] {
                let text = screen(object.clone(), width, height, NOW);
                assert!(text.contains("saved resets"), "{width}x{height}\n{text}");
                assert!(text.contains(words), "{width}x{height}\n{text}");
            }
        };
        line(
            serde_json::json!({ "state": "waiting", "groups": [], "waitCaption": "checking…" }),
            "saved resets   checking…",
        );
        let next = |at: &str| {
            serde_json::json!({ "state": "waiting", "groups": [], "nextCheckAt": at,
                "waitCaption": "next check 20:55" })
        };
        line(
            next("2026-12-24T20:55:00Z"),
            "saved resets   next check 20:55",
        );
        let unknown = "saved resets   not checked yet";
        line(next("2026-12-24T19:55:00Z"), unknown);
        // The engine died while it was asking.
        line(
            serde_json::json!({ "state": "waiting", "groups": [], "nextCheckAt": "2026-12-24T19:55:00Z",
                "waitCaption": "checking…" }),
            unknown,
        );
        // A writer from before the words, and a "none" from two days ago.
        line(
            serde_json::json!({ "state": "waiting", "groups": [] }),
            unknown,
        );
        line(
            serde_json::json!({ "state": "known", "groups": [], "checkedAt": "2026-12-22T19:00:00Z" }),
            unknown,
        );
        // Swift's own: the golden's first account waits.
        let mut first = golden();
        first["engine"] = first["profiles"][0]["engine"].clone();
        let text = screen(first, 60, 50, NOW);
        assert!(text.contains("saved resets   next check 20:55"), "{text}");
    }

    #[test]
    fn paid_credits_and_a_promotional_one_stand_together() {
        let mut both = golden();
        both["engine"]["spend"] = serde_json::json!({
            "usedMinor": 1250, "limitMinor": 5000, "currency": "USD", "exponent": 2 });
        let text = screen(both, 140, 40, NOW);
        let line = |needle: &str| text.lines().position(|line| line.contains(needle));
        let paid = line("credits        $12.50 of $50.00").expect("paid credits");
        assert_eq!(line("promo credit"), Some(paid + 1), "{text}");
    }

    /// A pane too short for everything gives up this line before a section.
    #[test]
    fn the_line_never_costs_a_section() {
        for width in [42, 60, 90, 140] {
            for height in 9..40 {
                let area = Rect::new(0, 0, width, height);
                let landed = |object: serde_json::Value| {
                    let app = app(object);
                    let digest = app.digest.clone().expect("digest");
                    let data = Dash::build(&app, &digest, area, NOW);
                    layout::landed(&dashboard_plan(area, &digest, &data))
                };
                let mut without = golden();
                without["engine"]["promoCredit"] = serde_json::Value::Null;
                without["engine"]["promotions"] = serde_json::Value::Null;
                without["engine"]["savedResets"] = serde_json::Value::Null;
                assert_eq!(landed(golden()), landed(without), "{width}x{height}");
            }
        }
    }

    #[test]
    fn only_the_meters_take_a_click() {
        let mut app = app(golden());
        let backend = ratatui::backend::TestBackend::new(140, 40);
        let mut terminal = ratatui::Terminal::new(backend).expect("terminal");
        terminal
            .draw(|frame| render(frame, &mut app, NOW))
            .expect("draw");
        assert!(app.hits.find(|hit| matches!(hit, Hit::Meter(0))).is_some());
        assert!(app.hits.find(|hit| matches!(hit, Hit::Meter(1))).is_none());
    }
}
