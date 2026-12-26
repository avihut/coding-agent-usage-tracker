//! Which notices the pane tells, whose they are and in what order: the one
//! answer for the section, the counts, the dots and the tmux line. Swift's
//! `LiveState.pendingNotices()`, with the agent each one belongs to.

use crate::digest::{LiveState, NoticeCard, NoticesCard, Rgb};

/// Whose a notice is.
#[derive(Debug, Clone, Copy)]
pub struct Agent<'a> {
    /// The agent's first word ("Codex"). Not the service, which two agents
    /// can share.
    pub name: &'a str,
    /// What the writer's titles end with ("Limit reset · ChatGPT").
    pub service: &'a str,
    pub accent: Rgb,
    /// For a face that draws the mark; the rows say the name.
    #[allow(dead_code)]
    pub glyph: &'a str,
    /// The pane shows this agent, so its running outage is in the banner.
    pub in_focus: bool,
}

#[derive(Debug, Clone, Copy)]
pub struct Notice<'a> {
    pub card: &'a NoticeCard,
    pub agent: Agent<'a>,
}

/// Every shown agent's pending notices.
#[derive(Debug)]
pub struct Pending<'a> {
    /// Some agent's card lights the dot. The writer's word, so the pane and
    /// the menu bar can't disagree.
    pub indicator: bool,
    /// The digest shows more than one agent, so a row must say whose it is.
    pub several: bool,
    /// Ongoing first, then newest first.
    pub items: Vec<Notice<'a>>,
}

/// The top level holds the focused agent's notices alone; a hidden agent's
/// are told nowhere. A writer before harnesses has only the top level.
pub fn pending(digest: &LiveState) -> Pending<'_> {
    let engine = &digest.engine;
    let (agents, cards): (usize, Vec<(Agent, &NoticesCard)>) = match &digest.harnesses {
        Some(harnesses) => {
            let shown = || harnesses.iter().filter(|harness| harness.shown);
            let cards = shown().filter_map(|harness| {
                let agent = Agent {
                    name: &harness.short_name,
                    service: &harness.service_name,
                    accent: harness.accent,
                    glyph: &harness.glyph,
                    in_focus: harness.id == engine.provider_id,
                };
                Some((agent, harness.notices.as_ref()?))
            });
            (shown().count(), cards.collect())
        }
        None => {
            let agent = Agent {
                name: &engine.service_name,
                service: &engine.service_name,
                accent: engine.accent,
                glyph: &engine.glyph,
                in_focus: true,
            };
            (1, digest.notices.iter().map(|card| (agent, card)).collect())
        }
    };
    let mut items: Vec<Notice> = cards
        .iter()
        .flat_map(|(agent, card)| {
            card.items.iter().map(|card| Notice {
                card,
                agent: *agent,
            })
        })
        .collect();
    items.sort_by_key(|item| (!item.card.ongoing, std::cmp::Reverse(item.card.occurred_at)));
    Pending {
        indicator: cards.iter().any(|(_, card)| card.indicator),
        several: agents > 1,
        items,
    }
}

/// The notices that saved resets are on, in the order the accounts have
/// everywhere: nothing is asked for a sign-in before somebody was shown its.
pub fn saved_resets(digest: &LiveState) -> Vec<Notice<'_>> {
    let place = |card: &NoticeCard| {
        let mut profiles = digest.profiles.iter().flatten();
        profiles
            .position(|profile| Some(&profile.id) == card.profile.as_ref())
            .unwrap_or(usize::MAX)
    };
    let mut found = pending(digest).items;
    found.retain(|item| item.card.is_about_saved_resets_on() && item.card.owner.is_some());
    found.sort_by_key(|item| (place(item.card), item.card.occurred_at));
    found
}

impl<'a> Pending<'a> {
    /// How many there are to tell of: the rows and, while it lights the dot,
    /// the notice that saved resets are on. A dot without a number says
    /// nothing.
    pub fn count(&self) -> usize {
        self.listed().len() + self.unshown()
    }

    /// The notices that saved resets are on which nobody was shown yet.
    pub fn unshown(&self) -> usize {
        let unshown = |item: &&Notice| item.card.is_about_saved_resets_on() && !item.card.seen;
        self.items.iter().filter(unshown).count()
    }

    /// What the section lists: all but the outage in the banner and the notice
    /// that saved resets are on, which has a block of its own. Whatever is
    /// about a reset comes first, because a pane may have no room for the
    /// rest and a reset can be gone before anybody looks again.
    pub fn listed(&self) -> Vec<Notice<'a>> {
        let mut listed: Vec<Notice> = self
            .items
            .iter()
            .filter(|item| !item.is_in_banner() && !item.card.is_about_saved_resets_on())
            .copied()
            .collect();
        listed.sort_by_key(|item| item.card.reset_order());
        listed
    }
}

impl Notice<'_> {
    pub fn is_in_banner(&self) -> bool {
        self.agent.in_focus && self.card.owns_menu_bar_surface
    }

    /// The title with its agent's name in front, where a cut title keeps it,
    /// in the place of the service at its end.
    pub fn named_title(&self) -> String {
        let title = self.card.title.as_str();
        if title.starts_with(self.agent.name) {
            return title.to_owned();
        }
        let service = format!(" · {}", self.agent.service);
        let title = title.strip_suffix(&service).unwrap_or(title);
        format!("{}{}{title}", self.agent.name, crate::ui::glyphs().sep)
    }
}

impl NoticeCard {
    pub fn is_about_reset(&self) -> bool {
        self.quoted_headline().is_some()
            || matches!(
                self.kind.as_str(),
                "reset" | "resetAvailable" | "resetEnding"
            )
    }

    /// The reset that ends soonest first, then those whose end the digest
    /// doesn't say: a loud announced one, those that happened, and last a
    /// quiet announced one, whose reset is told already or gone. Then
    /// everything else.
    fn reset_order(&self) -> (bool, i64, u8) {
        let rank = match (self.quoted_headline(), self.lights_dot()) {
            (Some(_), true) => 0,
            (None, _) => 1,
            (Some(_), false) => 2,
        };
        let end = self.ends_at_minute().unwrap_or(i64::MAX);
        (!self.is_about_reset(), end, rank)
    }

    /// When a saved reset ends, in minutes since 1970. The digest says it
    /// only in the notice's id, `resetEnding|<account>|<code>|<end>|<step>`
    /// (Swift's `HeldReset.id`). One that ends soon always has an end: if the
    /// id doesn't show it, it counts as the first to go.
    fn ends_at_minute(&self) -> Option<i64> {
        let end = || self.id.split('|').nth(3)?.parse().ok();
        match self.kind.as_str() {
            "resetEnding" => Some(end().unwrap_or(0)),
            "resetAvailable" => end(),
            _ => None,
        }
    }
}

#[cfg(test)]
pub mod tests {
    use super::*;
    use serde_json::{Value, json};
    use time::OffsetDateTime;
    use time::macros::datetime;

    /// The goldens' own day.
    pub const NOW: OffsetDateTime = datetime!(2026-09-19 12:00 UTC);

    pub fn golden(name: &str) -> Value {
        let path = std::path::PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("../Tests/UsageCoreTests/Fixtures/digest")
            .join(name);
        serde_json::from_slice(&std::fs::read(path).expect("golden")).expect("json")
    }

    pub fn notice(id: &str, kind: &str, title: &str, occurred_at: &str) -> Value {
        json!({ "id": id, "kind": kind, "title": title, "detail": "Some words.",
            "when": "12:00", "occurredAt": occurred_at, "ongoing": false, "dismissable": true,
            "seen": false, "ownsMenuBarSurface": false, "components": [] })
    }

    pub fn ongoing_outage(id: &str, title: &str) -> Value {
        let mut outage = notice(id, "outage", title, "2026-09-19T11:00:00Z");
        for key in ["ongoing", "ownsMenuBarSurface"] {
            outage[key] = true.into();
        }
        outage["dismissable"] = false.into();
        outage["severity"] = "major".into();
        outage
    }

    /// The notice that saved resets are on, for one sign-in.
    pub fn saved_resets_on(owner: &str, seen: bool) -> Value {
        let id = format!("savedResetsOn|{owner}");
        let at = "2026-09-19T11:50:00Z";
        let mut on = notice(&id, "savedResetsOn", "Saved resets: on", at);
        on["owner"] = owner.into();
        on["seen"] = seen.into();
        on["dismissable"] = seen.into();
        if seen {
            on["quiet"] = true.into();
        }
        on
    }

    /// Puts notices in one agent's card, and at the top level if it is the
    /// one in focus, as the engine does.
    pub fn put(digest: &mut Value, agent: &str, items: &[Value]) {
        let loud = |item: &Value| item["ownsMenuBarSurface"] == false && item["quiet"] != true;
        let card = json!({ "indicator": items.iter().any(loud),
            "pendingCount": items.len(), "items": items });
        if digest["engine"]["providerID"] == agent {
            digest["notices"] = card.clone();
        }
        let harnesses = digest["harnesses"].as_array_mut().expect("harnesses");
        let harness = harnesses.iter_mut().find(|harness| harness["id"] == agent);
        harness.expect("the agent")["notices"] = card;
    }

    /// Codex in focus with nothing to tell, a reset of Claude's behind it,
    /// and one of an agent that is hidden.
    pub fn codex_in_focus() -> Value {
        let mut digest = golden("live-state-v1-harnesses.json");
        assert_eq!(digest["engine"]["providerID"], "codex");
        let at = "2026-09-19T10:00:00Z";
        put(&mut digest, "codex", &[]);
        let ours = notice("reset|1", "reset", "Limit reset · Claude", at);
        put(&mut digest, "claude", &[ours]);
        let hidden = notice("gemini:reset|1", "reset", "Limit reset · Google AI", at);
        put(&mut digest, "gemini", &[hidden]);
        digest
    }

    pub fn state(digest: &Value) -> LiveState {
        serde_json::from_value(digest.clone()).expect("digest decodes")
    }

    fn ids<'a>(notices: &[Notice<'a>]) -> Vec<&'a str> {
        notices.iter().map(|item| item.card.id.as_str()).collect()
    }

    #[test]
    fn every_shown_agents_notices_ongoing_first_then_newest() {
        let mut digest = codex_in_focus();
        let older = notice("codex:a", "promotion", "Older", "2026-09-19T08:00:00Z");
        let newer = notice("codex:b", "promotion", "Newer", "2026-09-19T11:30:00Z");
        put(&mut digest, "codex", &[newer, older]);
        let outage = ongoing_outage("outage|1", "Slow answers");
        let reset = digest["harnesses"][0]["notices"]["items"][0].clone();
        put(&mut digest, "claude", &[reset, outage]);
        let state = state(&digest);
        let all = pending(&state);
        assert_eq!(
            ids(&all.items),
            ["outage|1", "codex:b", "reset|1", "codex:a"]
        );
        assert!(all.indicator && all.several);
        let agents: Vec<_> = all.items.iter().map(|item| item.agent.name).collect();
        assert_eq!(agents, ["Claude", "Codex", "Claude", "Codex"]);
        let harnesses = state.harnesses.as_ref().unwrap();
        let (outage, codex) = (all.items[0].agent, all.items[1].agent);
        assert_eq!(outage.accent, harnesses[0].accent);
        assert_eq!(outage.glyph, harnesses[0].glyph);
        assert!(codex.in_focus && !outage.in_focus);
    }

    #[test]
    fn a_hidden_agent_tells_nothing() {
        let mut digest = codex_in_focus();
        put(&mut digest, "claude", &[]);
        let state = state(&digest);
        let all = pending(&state);
        assert!(!all.indicator && all.items.is_empty());
    }

    /// A writer before harnesses has the top level alone, and one agent
    /// needs no name on its rows.
    #[test]
    fn an_older_digest_gives_the_top_level() {
        let mut digest = codex_in_focus();
        let own = notice(
            "codex:reset|2",
            "reset",
            "Limit reset · ChatGPT",
            "2026-09-19T09:00:00Z",
        );
        put(&mut digest, "codex", &[own]);
        digest.as_object_mut().unwrap().remove("harnesses");
        let state = state(&digest);
        let all = pending(&state);
        assert_eq!(ids(&all.items), ["codex:reset|2"]);
        assert!(all.indicator && !all.several);
        assert!(all.items[0].agent.in_focus);
    }

    /// It has a block of its own, and is counted until somebody was shown it.
    #[test]
    fn saved_resets_being_on_is_never_a_row() {
        let mut digest = codex_in_focus();
        let reset = digest["harnesses"][0]["notices"]["items"][0].clone();
        for (seen, count) in [(false, 2), (true, 1)] {
            put(
                &mut digest,
                "claude",
                &[saved_resets_on("a", seen), reset.clone()],
            );
            let state = state(&digest);
            let all = pending(&state);
            assert_eq!(ids(&all.listed()), ["reset|1"]);
            assert_eq!((all.count(), all.unshown()), (count, count - 1));
            // Claude's colour, with Codex in front.
            let own = saved_resets(&state);
            assert_eq!(ids(&own), ["savedResetsOn|a"]);
            assert_eq!(
                (own[0].agent.name, own[0].agent.in_focus),
                ("Claude", false)
            );
        }
    }

    /// Only the outage in the banner is left out: another agent's stands
    /// nowhere else.
    #[test]
    fn an_outage_is_listed_unless_the_banner_says_it() {
        let mut digest = codex_in_focus();
        put(
            &mut digest,
            "codex",
            &[ongoing_outage("codex:outage|1", "Down")],
        );
        put(&mut digest, "claude", &[ongoing_outage("outage|1", "Slow")]);
        let state = state(&digest);
        let all = pending(&state);
        assert_eq!(all.items.len(), 2);
        assert_eq!(ids(&all.listed()), ["outage|1"]);
        assert!(!all.indicator, "an outage alone lights no dot");
    }

    #[test]
    fn resets_come_first_and_the_one_that_ends_soonest_at_the_top() {
        let at = |hour: u8| format!("2026-09-19T{hour:02}:00:00Z");
        let row = |id: &str, kind: &str, hour| notice(id, kind, "Title", &at(hour));
        let mut announced = row("promotion|default|0", "promotion", 1);
        announced["words"] = json!({ "headline": "A gift", "source": "Theirs" });
        announced["note"] = "Look there.".into();
        let mut settled = announced.clone();
        settled["id"] = "promotion|default|1".into();
        settled["quiet"] = true.into();
        let mut digest = codex_in_focus();
        put(
            &mut digest,
            "codex",
            &[
                row("codex:profileFound|x", "profileFound", 11),
                row("codex:reset|9", "reset", 10),
                row("codex:reset|8", "reset", 9),
            ],
        );
        put(
            &mut digest,
            "claude",
            &[
                ongoing_outage("outage|1", "Slow"),
                row("resetAvailable|default|a|-", "resetAvailable", 8),
                row("resetAvailable|default|b|29700000", "resetAvailable", 7),
                row("resetEnding|default|c|29690000|24h", "resetEnding", 6),
                row("resetEnding|default|d|29680000|3h", "resetEnding", 5),
                // Ends soon, whatever its id looks like.
                row("resetEnding|default|e", "resetEnding", 4),
                settled,
                announced,
            ],
        );
        let state = state(&digest);
        assert_eq!(
            ids(&pending(&state).listed()),
            [
                "resetEnding|default|e",
                "resetEnding|default|d|29680000|3h",
                "resetEnding|default|c|29690000|24h",
                "resetAvailable|default|b|29700000",
                "promotion|default|0",
                "codex:reset|9",
                "codex:reset|8",
                "resetAvailable|default|a|-",
                "promotion|default|1",
                "outage|1",
                "codex:profileFound|x",
            ]
        );
    }

    #[test]
    fn the_agents_name_leads_and_is_said_once() {
        let mut digest = codex_in_focus();
        let at = "2026-09-19T10:00:00Z";
        let row = |title| notice(title, "promotion", title, at);
        let titles = ["Limit reset · ChatGPT", "Codex has an offer", "An offer"];
        put(&mut digest, "codex", &titles.map(row));
        let state = state(&digest);
        let sep = crate::ui::glyphs().sep;
        let mut named: Vec<String> = pending(&state)
            .items
            .iter()
            .filter(|item| item.agent.in_focus)
            .map(Notice::named_title)
            .collect();
        named.sort();
        assert_eq!(
            named,
            [
                "Codex has an offer".to_owned(),
                format!("Codex{sep}An offer"),
                format!("Codex{sep}Limit reset"),
            ]
        );
    }
}
