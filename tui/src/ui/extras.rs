//! The lines under the meters: what the account has beside its limits — the
//! paid credits, a promotional credit still running, then the vendor's
//! running promotions. None of them is a meter, so they take no click, and
//! they yield before a meter does.

use super::*;
use crate::digest::{PromoCreditStatus, PromotionStatus, SpendStatus};

/// The bars start here; the values line up with them.
const LABEL_WIDTH: usize = 15;

/// How many lines the account has. `render` draws at most this many.
pub(super) fn count(digest: &LiveState, now: OffsetDateTime) -> u16 {
    u16::from(digest.engine.spend.is_some()) + optional(digest, now)
}

/// The lines a pane may leave out when they would cost it a whole section.
pub(super) fn optional(digest: &LiveState, now: OffsetDateTime) -> u16 {
    u16::from(promo(digest, now).is_some()) + promotions(digest, now).count() as u16
}

pub(super) fn lines(digest: &LiveState, now: OffsetDateTime, width: u16) -> Vec<Line<'static>> {
    let row = |label: &str, value: String| {
        Line::from(vec![
            Span::styled(format!("{label:<LABEL_WIDTH$}"), style(DIM)),
            Span::styled(value, Style::new()),
        ])
    };
    let room = usize::from(width).saturating_sub(LABEL_WIDTH);
    digest
        .engine
        .spend
        .iter()
        .map(|spend| row("credits", spend_text(spend)))
        .chain(promo(digest, now).map(|credit| row("promo credit", promo_text(credit, room))))
        // The offer names itself, and its name matters more than when it ends.
        .chain(
            promotions(digest, now)
                .map(|offer| row(&format!("{} ", offer.caption), offer.ends_caption.clone())),
        )
        .collect()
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

    /// The section draws four rows at most, newest first, and "dismiss all"
    /// takes every one.
    #[test]
    fn an_announced_reset_is_never_below_the_cut() {
        let mut crowded = golden();
        let items = crowded["notices"]["items"].as_array_mut().unwrap();
        items.sort_by_key(|item| item["note"].is_string());
        let other = items[0].clone();
        assert!(other["note"].is_null());
        for _ in 0..5 {
            items.insert(0, other.clone());
        }
        let text = screen(crowded, 140, 40, NOW);
        assert!(text.contains("Claude announced a reset"), "{text}");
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
