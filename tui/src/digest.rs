//! Serde mirrors of the engine's `LiveState` digest (Swift:
//! `Sources/UsageCore/Digests/LiveState.swift`). The TUI renders these and
//! computes nothing.
//!
//! Contract: the schema evolves additively; unknown fields are ignored
//! (serde's default), and ABSENT ≠ ZERO — every nullable arrives as an
//! `Option`, never a defaulted 0. The tests at the bottom decode the SAME
//! golden fixtures the Swift suite pins
//! (`Tests/UsageCoreTests/Fixtures/digest/`), so cross-language drift
//! fails a test on whichever side drifted.

// Mirror completeness beats field-by-field usage: every schema field is
// declared even before a surface reads it (T2 consumes most), so the
// contract tests exercise the WHOLE wire shape.
#![allow(dead_code)]

use serde::Deserialize;
use time::OffsetDateTime;

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LiveState {
    pub schema_version: u32,
    pub engine: EngineStatus,
    pub meters: Vec<LiveMeter>,
    pub menu_bar: Vec<SegmentStatus>,
    pub models: Vec<ModelRow>,
    pub activity: ActivityRollup,
    /// Recent sessions, newest first. Default-empty so a digest from an
    /// engine that predates the section still decodes.
    #[serde(default)]
    pub sessions: Vec<SessionCard>,
    /// The provider's service health. `None` means this engine tracks no
    /// status (no feed declared, or a digest older than 0.86.0) — ABSENT IS
    /// NOT HEALTHY, so a renderer must show nothing rather than a green dot.
    #[serde(default)]
    pub service_status: Option<ServiceStatusCard>,
    /// The app's own newest published release. `None` means the updater has
    /// nothing to say (source-managed build, no releases, or a digest older
    /// than 0.87.0) — absent is never "up to date".
    #[serde(default)]
    pub app_update: Option<AppUpdateCard>,
    /// Which account is signed in and how usage splits across observed
    /// accounts. `None` means this engine tracks no accounts (no identity
    /// source declared, or a digest older than 0.89.0) — ABSENT IS NEVER
    /// "no account".
    #[serde(default)]
    pub account_presence: Option<AccountPresenceCard>,
    /// Whether `activity`, `models` and `sessions` are this run's scan, the
    /// previous run's cached one, or nothing yet (2026-11-21). `None` = a
    /// writer before the marker, or a harness with nothing to scan: read
    /// the activity as always. While `scanning`, the top level's empty
    /// rollup is NOT zero usage — draw "scanning…".
    #[serde(default)]
    pub activity_status: Option<ActivityStatus>,
    /// Pending notifications — vendor resets, outages past and present —
    /// pre-phrased by the writer. `None` means the writer emits none (a
    /// digest older than 0.93.0); an empty `items` means nothing is
    /// pending. None ≠ empty.
    #[serde(default)]
    pub notices: Option<NoticesCard>,
    /// Every provider incident within the sample retention (0.94.0) — the
    /// charts' outage floor. `None` means the writer records no outages (no
    /// status feed, or an older build); empty means none in 56 days.
    /// None ≠ empty. Mirrored for schema completeness; the TUI's meter chart
    /// does not draw the floor yet.
    #[serde(default)]
    pub outages: Option<Vec<OutageSpan>>,
    /// The profile whose section the top level mirrors (0.96.0). `None`
    /// means a writer before profiles existed, which metered one home.
    #[serde(default)]
    pub focused_profile: Option<String>,
    /// Every enrolled profile's section, in the person's order (0.96.0).
    /// `None` = a pre-profile writer: the top level is the one and only
    /// `default` profile. None ≠ a single-element list.
    #[serde(default)]
    pub profiles: Option<Vec<ProfileState>>,
    /// The menu bar cells in bar order, decided by the writer (0.96.0).
    /// `None` = a pre-profile writer; the header then draws `menu_bar`
    /// alone. Mirrored for completeness; the TUI draws one cell today.
    #[serde(default)]
    pub menu_bar_cells: Option<Vec<MenuBarCell>>,
    /// Every metered harness (0.101.0), in the roster's order. `None` = a
    /// writer before harnesses, which metered exactly one; `Some` always
    /// holds at least the bundled one.
    #[serde(default)]
    pub harnesses: Option<Vec<HarnessState>>,
    /// The account focus is PINNED to, when one is — `None` means focus
    /// follows activity.
    #[serde(default)]
    pub pinned_profile: Option<String>,
    /// Consumption summed across every account "all" counts — every agent,
    /// every model (2026-11-21). Never limits. `None` = "all" holds one
    /// account (its own section is the total) or a writer before the field.
    #[serde(default)]
    pub all_agents: Option<AllAgentsState>,
}

/// Mirror of `AllAgentsState`: the app panel's "All agents" reading. Its
/// `activity` is shaped exactly like the top level's, its model rows carry
/// `agent`, and a member still `scanning` is named and left out of every
/// sum (`partial`), never counted as zero.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AllAgentsState {
    pub members: Vec<AllAgentsMember>,
    /// "3 agents", "2 of 3 agents", "2 accounts" — phrased by the writer.
    pub count_label: String,
    pub partial: bool,
    /// `None` until at least one member is counted — every account still
    /// scanning is "no total yet", never a total of zero.
    #[serde(default)]
    pub models: Option<Vec<ModelRow>>,
    #[serde(default)]
    pub activity: Option<ActivityRollup>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AllAgentsMember {
    pub profile: String,
    #[serde(rename = "providerID")]
    pub provider_id: String,
    /// "counted" | "scanning" | "noTokens" — a string, so a later state is
    /// one a reader can skip rather than fail on.
    pub state: String,
}

/// Mirror of `HarnessState`: one metered harness — who it is, whether the
/// person shows it, how much it has been used lately, and the cards that
/// belong to the VENDOR rather than to an account. Every harness found on
/// the machine is listed, hidden ones included: hiding is a display choice.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HarnessState {
    pub id: String,
    pub service_name: String,
    pub agent_name: String,
    pub glyph: String,
    /// The agent's first word — what a face with no glyph alphabet prints
    /// where the glyph would go (ASCII mode).
    pub short_name: String,
    pub accent: Rgb,
    pub is_local_provider: bool,
    pub present: bool,
    /// Drawn in the bar and eligible for focus; a hidden harness is still
    /// metered, still forecast, still priced.
    pub shown: bool,
    #[serde(default)]
    pub recent_files: Option<u32>,
    #[serde(default)]
    pub active_days: Option<u32>,
    #[serde(with = "time::serde::rfc3339::option", default)]
    pub newest_activity_at: Option<OffsetDateTime>,
    pub account_count: u32,
    /// ABSENT IS NOT HEALTHY: `None` = this vendor publishes no status feed,
    /// or its card has not landed.
    #[serde(default)]
    pub service_status: Option<ServiceStatusCard>,
    #[serde(default)]
    pub notices: Option<NoticesCard>,
    #[serde(default)]
    pub outages: Option<Vec<OutageSpan>>,
    /// Set only for a deprecated harness: its provider's own note ("succeeded
    /// by …"). Absent from every other harness's entry.
    #[serde(default)]
    pub deprecation_note: Option<String>,
}

impl LiveState {
    /// The notices that saved resets are on, with their agent's colour,
    /// whichever agent is in focus: nothing is asked before somebody was shown
    /// them. In the order the accounts have everywhere.
    pub fn saved_resets_notices(&self) -> Vec<(Rgb, &NoticeCard)> {
        let cards: Vec<(Rgb, &NoticesCard)> = match &self.harnesses {
            Some(all) => all
                .iter()
                .filter(|harness| harness.shown)
                .filter_map(|harness| Some((harness.accent, harness.notices.as_ref()?)))
                .collect(),
            None => self
                .notices
                .iter()
                .map(|card| (self.engine.accent, card))
                .collect(),
        };
        let place = |card: &NoticeCard| {
            let mut profiles = self.profiles.iter().flatten();
            profiles
                .position(|profile| Some(&profile.id) == card.profile.as_ref())
                .unwrap_or(usize::MAX)
        };
        let mut found: Vec<(Rgb, &NoticeCard)> = cards
            .into_iter()
            .flat_map(|(accent, card)| card.items.iter().map(move |item| (accent, item)))
            .filter(|(_, item)| item.is_about_saved_resets_on() && item.owner.is_some())
            .collect();
        found.sort_by_key(|(_, item)| (place(item), item.occurred_at));
        found
    }
}

/// Mirror of `ProfileState`: one profile's (account's) section. Identity
/// facts are always present; the metering sections are `None` for a
/// profile whose engine is not running (dormant or disabled) — absent,
/// never zero.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ProfileState {
    /// The account's flat key — the bare profile id for the bundled
    /// harness, provider-qualified otherwise ("codex", "codex.ab12cd34").
    pub id: String,
    #[serde(rename = "providerID")]
    pub provider_id: String,
    /// Its STORAGE id, which several harnesses share ("default"): what
    /// names a directory, where `id` names the account on the wire.
    #[serde(rename = "accountID", default)]
    pub account_id: Option<String>,
    pub label: String,
    #[serde(default)]
    pub nickname: Option<String>,
    pub monogram: String,
    pub enabled: bool,
    pub is_focused: bool,
    pub dormant: bool,
    #[serde(with = "time::serde::rfc3339::option", default)]
    pub last_activity_at: Option<OffsetDateTime>,
    /// "~/.claude-personal" — tilde form only; the digest carries no paths.
    #[serde(default)]
    pub home_display_path: Option<String>,
    #[serde(default)]
    pub engine: Option<EngineStatus>,
    #[serde(default)]
    pub meters: Option<Vec<LiveMeter>>,
    #[serde(default)]
    pub menu_bar: Option<Vec<SegmentStatus>>,
    #[serde(default)]
    pub models: Option<Vec<ModelRow>>,
    #[serde(default)]
    pub activity: Option<ActivityRollup>,
    #[serde(default)]
    pub sessions: Option<Vec<SessionCard>>,
    #[serde(default)]
    pub account_presence: Option<AccountPresenceCard>,
    /// Where this section's activity stands; while `scanning` its
    /// activity, models and sessions are absent.
    #[serde(default)]
    pub activity_status: Option<ActivityStatus>,
}

/// Mirror of `ActivityStatus` (2026-11-21).
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ActivityStatus {
    /// "scanning" | "cached" | "scanned" — an unknown state reads as
    /// scanned (show the numbers), the forward-compatible default.
    pub state: String,
    #[serde(with = "time::serde::rfc3339::option", default)]
    pub as_of: Option<OffsetDateTime>,
}

impl ActivityStatus {
    pub fn is_scanning(&self) -> bool {
        self.state == "scanning"
    }

    /// When the shown activity is the previous run's: its scan's end.
    pub fn cached_as_of(&self) -> Option<OffsetDateTime> {
        if self.state == "cached" {
            self.as_of
        } else {
            None
        }
    }
}

/// Mirror of `MenuBarCell`: one profile's cell in the menu bar, decided by
/// the writer — its digits, staleness, and whether its own pending resets
/// light it (outages never do; they own the glyph).
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MenuBarCell {
    pub profile: String,
    #[serde(rename = "providerID")]
    pub provider_id: String,
    pub glyph: String,
    /// Its harness's brand accent, so a face tints the mark ahead of this
    /// cell without knowing any vendor (0.101.0). `None` = a one-harness
    /// writer, whose accent is the top level's.
    #[serde(default)]
    pub accent: Option<Rgb>,
    pub monogram: String,
    pub segments: Vec<SegmentStatus>,
    /// Cache-served or errored — the section's `engine.stale`.
    pub stale: bool,
    #[serde(default)]
    pub worst_severity: Option<f64>,
    pub indicator: bool,
    /// The section's `engine.as_of` / `as_of_caption` (2026-11-22,
    /// additive): present only while its limits reading is OLD.
    #[serde(with = "time::serde::rfc3339::option", default)]
    pub as_of: Option<OffsetDateTime>,
    #[serde(default)]
    pub as_of_caption: Option<String>,
}

/// Mirror of `OutageSpan`: one incident as a span. `end` is `None` while
/// `ongoing` — a renderer holds the nub open to now.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OutageSpan {
    pub id: String,
    pub title: String,
    pub severity: Option<String>,
    #[serde(with = "time::serde::rfc3339")]
    pub start: OffsetDateTime,
    #[serde(with = "time::serde::rfc3339::option", default)]
    pub end: Option<OffsetDateTime>,
    pub ongoing: bool,
    #[serde(default)]
    pub components: Vec<String>,
    #[serde(default)]
    pub url: Option<String>,
}

/// Mirror of `NoticesCard`. Consumers render, never compute: the header
/// dot follows `indicator`, the rows print `title`/`detail`/`when` verbatim.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NoticesCard {
    /// Light the pending-notice dot: some pending notice has no surface of
    /// its own. A lone ongoing outage owns the status banner and lights
    /// nothing.
    pub indicator: bool,
    pub pending_count: i64,
    /// Ongoing first, then newest first.
    pub items: Vec<NoticeCard>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NoticeCard {
    pub id: String,
    /// "reset" | "outage" | "promotion" | "promotionEnding" |
    /// "resetAvailable" | "resetEnding"; unknown kinds render by title.
    pub kind: String,
    /// Incident impact for outages; None for kinds without one.
    pub severity: Option<String>,
    pub title: String,
    pub detail: Option<String>,
    /// The time line, pre-phrased ("~21:10 yesterday", "Ongoing · 30 min").
    pub when: String,
    #[serde(with = "time::serde::rfc3339")]
    pub occurred_at: OffsetDateTime,
    #[serde(with = "time::serde::rfc3339::option", default)]
    pub ended_at: Option<OffsetDateTime>,
    pub ongoing: bool,
    pub dismissable: bool,
    pub seen: bool,
    /// Already shown elsewhere (the ongoing outage's banner/capsule): not
    /// listed in the section, and not counted by the dot.
    pub owns_menu_bar_surface: bool,
    pub url: Option<String>,
    pub components: Vec<String>,
    /// The meter a reset was read from; absent from older writers.
    #[serde(default)]
    pub meter_label: Option<String>,
    /// The profile (account) a reset belongs to (0.96.0); absent for
    /// account-wide notices, legacy rows, and older writers.
    #[serde(default)]
    pub profile: Option<String>,
    /// Listed, but never counted by the dot; absent means it is.
    #[serde(default)]
    pub quiet: Option<bool>,
    /// The vendor's own sentence behind the title, which is its headline
    /// unless there is a `note`.
    #[serde(default)]
    pub words: Option<VendorWords>,
    /// The writer's own remark under an announced reset, whose title is the
    /// writer's too.
    #[serde(default)]
    pub note: Option<String>,
    /// The sign-in a "savedResetsOn" is about; there is one for each.
    #[serde(default)]
    pub owner: Option<String>,
    /// Whose it is, never an email; absent with one account.
    #[serde(default)]
    pub account: Option<String>,
    /// Set in the shell of an agent or a CI run: with one of them here there
    /// is nobody to show the notice to.
    #[serde(default)]
    pub agent_variables: Option<Vec<String>>,
}

impl NoticeCard {
    /// Nothing is asked before a person was shown this one, so it has a block
    /// of its own (`ui::saved_resets`) and never a row among the others.
    pub fn is_about_saved_resets_on(&self) -> bool {
        self.kind == "savedResetsOn"
    }
}

/// Mirror of VendorWords — a vendor's sentence, word for word. The terminal
/// shows the headline alone; nothing reads a date or a promise out of it.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VendorWords {
    pub headline: String,
    #[serde(default)]
    pub text: Option<String>,
    pub source: String,
}

impl NoticeCard {
    /// The headline, where the title doesn't say it already.
    pub fn quoted_headline(&self) -> Option<&str> {
        self.note.as_ref()?;
        self.words.as_ref().map(|words| words.headline.as_str())
    }

    /// Swift's `lightsMenuBarDot`.
    pub fn lights_dot(&self) -> bool {
        !self.owns_menu_bar_surface && self.quiet != Some(true)
    }
}

/// Mirror of `AppUpdateCard` — the newest GitHub release the engine host
/// knows about. The TUI renders none of it today; the mirror exists because
/// mirror completeness IS the schema freeze.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AppUpdateCard {
    /// The release tag with its leading "v" stripped — "0.87.0".
    pub latest_version: String,
    /// The release page for humans.
    pub url: String,
    #[serde(with = "time::serde::rfc3339::option", default)]
    pub published_at: Option<OffsetDateTime>,
    #[serde(default)]
    pub asset_name: Option<String>,
    /// Swift spells the property `assetURL` — the same acronym trap
    /// `pageURL` below sidesteps.
    #[serde(rename = "assetURL", default)]
    pub asset_url: Option<String>,
    #[serde(default)]
    pub asset_bytes: Option<i64>,
    #[serde(with = "time::serde::rfc3339")]
    pub checked_at: OffsetDateTime,
    /// Precomputed by the WRITER against its own version.
    pub update_available: bool,
}

/// Mirror of `AccountPresenceCard` — who is signed in, since when, and the
/// usage split across observed accounts (spec §10 amendment 2026-08-25).
/// Inside the card absence keeps its meaning: a `None` cost is unpriceable,
/// a `None` bucket held no usage, and `attribution_since` bounds what can
/// ever be labeled.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AccountPresenceCard {
    /// The signed-in account; `None` while signed out.
    #[serde(default)]
    pub current: Option<AccountRef>,
    #[serde(with = "time::serde::rfc3339::option", default)]
    pub since: Option<OffsetDateTime>,
    #[serde(with = "time::serde::rfc3339")]
    pub observed_at: OffsetDateTime,
    #[serde(with = "time::serde::rfc3339::option", default)]
    pub attribution_since: Option<OffsetDateTime>,
    /// Surfaces auto-show account chrome only from 2 up.
    pub distinct_accounts: i64,
    /// Current account first, then heaviest today.
    #[serde(default)]
    pub accounts: Vec<AccountUsage>,
    /// Usage inside unobserved gaps whose edges disagree — its own bucket,
    /// never split by guesswork.
    #[serde(default)]
    pub ambiguous: Option<AccountUsage>,
    /// Usage from before the first observation ever.
    #[serde(default)]
    pub unattributed: Option<AccountUsage>,
    /// Oldest first, bounded to the newest 50.
    #[serde(default)]
    pub epochs: Vec<AccountEpochCard>,
}

/// Mirror of `AccountRef`. `label` arrives resolved (email, org suffix only
/// on collision) — a renderer never re-derives it.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AccountRef {
    pub label: String,
    pub account_uuid: String,
    #[serde(default)]
    pub organization_uuid: Option<String>,
    #[serde(default)]
    pub email: Option<String>,
    #[serde(default)]
    pub display_name: Option<String>,
    #[serde(default)]
    pub organization_name: Option<String>,
    #[serde(default)]
    pub tier: Option<String>,
}

/// Mirror of `AccountUsage` — one row of the split. `ref` is `None` exactly
/// for the reserved ambiguous/unattributed buckets.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AccountUsage {
    #[serde(default)]
    pub r#ref: Option<AccountRef>,
    pub today_tokens: i64,
    /// None = nothing priceable — absent, never 0.
    #[serde(default)]
    pub today_cost: Option<f64>,
    /// None when no current limit window is known.
    #[serde(default)]
    pub window_tokens: Option<i64>,
    #[serde(default)]
    pub window_cost: Option<f64>,
}

/// Mirror of `AccountEpochCard`. `closed` distinguishes an OBSERVED ending
/// (sign-out, switch) from observation simply stopping.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AccountEpochCard {
    pub label: String,
    #[serde(default)]
    pub organization_name: Option<String>,
    #[serde(with = "time::serde::rfc3339")]
    pub first_observed_at: OffsetDateTime,
    #[serde(with = "time::serde::rfc3339")]
    pub last_observed_at: OffsetDateTime,
    pub closed: bool,
}

/// Mirror of `ServiceStatusCard` — what the provider's own status page says,
/// normalized by the engine. The TUI renders this and polls nothing.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ServiceStatusCard {
    #[serde(rename = "providerID")]
    pub provider_id: String,
    pub page_name: String,
    /// Swift spells the property `pageURL`, and camelCase would look for
    /// `pageUrl` — the same acronym trap `providerID` above sidesteps.
    #[serde(rename = "pageURL")]
    pub page_url: String,
    /// "none" | "minor" | "major" | "critical" | "maintenance" | "unknown".
    /// A String, not an enum: an indicator this build has never heard of must
    /// decode and render quietly rather than fail the whole digest.
    pub indicator: String,
    /// The page's own words ("All Systems Operational").
    pub description_text: String,
    #[serde(with = "time::serde::rfc3339")]
    pub checked_at: OffsetDateTime,
    #[serde(with = "time::serde::rfc3339::option", default)]
    pub ok_at: Option<OffsetDateTime>,
    pub stale: bool,
    #[serde(default)]
    pub components: Vec<StatusComponent>,
    /// Unresolved, worst impact first.
    #[serde(default)]
    pub incidents: Vec<StatusIncident>,
    /// Resolved within the last hour — the quiet "all clear".
    #[serde(default)]
    pub recently_resolved: Vec<StatusIncident>,
    #[serde(default)]
    pub maintenances: Vec<StatusMaintenance>,
}

impl ServiceStatusCard {
    /// The incident driving the loud surfaces; maintenance is never one.
    pub fn active_incident(&self) -> Option<&StatusIncident> {
        self.incidents.first()
    }

    pub fn has_incident(&self) -> bool {
        !self.incidents.is_empty()
    }
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StatusComponent {
    pub name: String,
    /// The feed's own vocabulary: operational, degraded_performance,
    /// partial_outage, major_outage, under_maintenance.
    pub status: String,
}

impl StatusComponent {
    pub fn is_operational(&self) -> bool {
        self.status == "operational"
    }
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StatusIncident {
    pub id: String,
    pub name: String,
    /// "none" | "minor" | "major" | "critical".
    pub impact: String,
    /// "investigating" | "identified" | "monitoring" | "resolved".
    pub phase: String,
    #[serde(with = "time::serde::rfc3339")]
    pub started_at: OffsetDateTime,
    #[serde(with = "time::serde::rfc3339::option", default)]
    pub last_update_at: Option<OffsetDateTime>,
    pub last_message: Option<String>,
    pub url: Option<String>,
    #[serde(default)]
    pub component_names: Vec<String>,
    #[serde(with = "time::serde::rfc3339::option", default)]
    pub resolved_at: Option<OffsetDateTime>,
}

impl StatusIncident {
    /// Seconds since it started — to resolution if it got there, else to
    /// `now`. The banner's "going 1h 12m".
    pub fn duration_seconds(&self, now: OffsetDateTime) -> f64 {
        let end = self.resolved_at.unwrap_or(now);
        (end - self.started_at).as_seconds_f64().max(0.0)
    }
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StatusMaintenance {
    pub id: String,
    pub name: String,
    /// "scheduled" | "in_progress" | "verifying" | "completed".
    pub phase: String,
    #[serde(with = "time::serde::rfc3339::option", default)]
    pub window_start: Option<OffsetDateTime>,
    #[serde(with = "time::serde::rfc3339::option", default)]
    pub window_end: Option<OffsetDateTime>,
}

impl StatusMaintenance {
    pub fn is_active(&self) -> bool {
        self.phase == "in_progress" || self.phase == "verifying"
    }
}

/// One recent session, render-ready. Titles and a basename-only project
/// label are permitted by the digest's dated 2026-08-17 §10 re-amendment;
/// no field here may carry a path, and the TUI never derives one.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SessionCard {
    pub id: String,
    pub title: String,
    pub project: Option<String>,
    pub branch: Option<String>,
    #[serde(with = "time::serde::rfc3339")]
    pub started_at: OffsetDateTime,
    pub active_seconds: f64,
    /// None = nothing priceable — absent, never 0.
    pub cost: Option<f64>,
    pub tokens: i64,
    pub prompts: i64,
    pub api_calls: i64,
    pub model_colors: Vec<Rgb>,
    /// Chronological account labels (usually one; both when the session
    /// crossed a `/login` switch). `None` = the writer doesn't attribute
    /// (digest older than 0.89.0); `Some(vec![])` = attribution ran and
    /// named nobody. None ≠ empty.
    #[serde(default)]
    pub accounts: Option<Vec<String>>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct EngineStatus {
    #[serde(rename = "providerID")]
    pub provider_id: String,
    pub service_name: String,
    pub agent_name: String,
    pub glyph: String,
    pub accent: Rgb,
    /// The host Mac's control accent (dark-appearance sRGB); absent from
    /// engines that predate the field — fall back to the provider accent.
    #[serde(default)]
    pub system_accent: Option<Rgb>,
    pub plan_label: Option<String>,
    pub app_version: String,
    pub pid: i64,
    /// "app" | "daemon".
    pub host: String,
    #[serde(with = "time::serde::rfc3339")]
    pub generated_at: OffsetDateTime,
    #[serde(with = "time::serde::rfc3339::option", default)]
    pub fetched_at: Option<OffsetDateTime>,
    #[serde(with = "time::serde::rfc3339::option", default)]
    pub next_poll_at: Option<OffsetDateTime>,
    #[serde(with = "time::serde::rfc3339::option", default)]
    pub backoff_until: Option<OffsetDateTime>,
    pub stale: bool,
    /// Present only while the limits reading is OLD — past the writer's age
    /// horizon (2026-11-22, additive) — and equal to `fetched_at`. While it
    /// is set no meter carries a forecast. Absent from older writers, read
    /// as current. Independent of `stale`.
    #[serde(with = "time::serde::rfc3339::option", default)]
    pub as_of: Option<OffsetDateTime>,
    /// "as of Wed 20:13" — pre-phrased by the writer; printed, never
    /// re-derived. Present exactly when `as_of` is.
    #[serde(default)]
    pub as_of_caption: Option<String>,
    pub is_local_provider: bool,
    pub active_interval_seconds: f64,
    pub pace_multiplier: i32,
    pub api_budget_used: Option<i64>,
    pub api_budget_ceiling: Option<i64>,
    pub api_budget_fraction: Option<f64>,
    pub error: Option<ErrorStatus>,
    /// The provider's extra-usage credits line, when one was sent.
    #[serde(default)]
    pub spend: Option<SpendStatus>,
    /// How far along the learned weekly rhythm is. Absent only from
    /// engines that predate the field — a machine with no profile yet
    /// still publishes one carrying the full countdown.
    #[serde(default)]
    pub forecast_profile: Option<ForecastProfile>,
    /// A promotional credit still running; absent when there is none and
    /// from writers that predate it (2026-12-24).
    #[serde(default)]
    pub promo_credit: Option<PromoCreditStatus>,
    /// The vendor's offers running for this account; absent when there are
    /// none and from writers that predate them (2026-12-24).
    #[serde(default)]
    pub promotions: Option<Vec<PromotionStatus>>,
    /// The limit resets this account has saved; absent where the vendor has
    /// no such list and from writers that predate it (2026-12-25).
    #[serde(default)]
    pub saved_resets: Option<SavedResetsStatus>,
}

/// Mirror of SavedResetsStatus, without what only alerts and scripts read.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SavedResetsStatus {
    /// "off" | "waiting" | "known" | "cantCheck"
    pub state: String,
    #[serde(default)]
    pub groups: Vec<SavedResetGroup>,
    #[serde(default)]
    pub as_of_caption: Option<String>,
    #[serde(default)]
    pub problem: Option<SavedResetsProblem>,
    /// The last clear answer.
    #[serde(with = "time::serde::rfc3339::option", default)]
    pub checked_at: Option<OffsetDateTime>,
    /// Only in "waiting"; while the app is asking, how long that is to be
    /// believed.
    #[serde(with = "time::serde::rfc3339::option", default)]
    pub next_check_at: Option<OffsetDateTime>,
    /// "checking…" or "next check 20:55"; absent from older writers.
    #[serde(default)]
    pub wait_caption: Option<String>,
    /// "not asked yet: read the notice first", while that is why it's "off".
    #[serde(default)]
    pub off_caption: Option<String>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SavedResetGroup {
    #[serde(with = "time::serde::rfc3339::option", default)]
    pub ends_at: Option<OffsetDateTime>,
    /// "now" | "whenLimitFull" | "notNow" | "notYet"
    pub availability: String,
    /// "2 Fable"
    pub short_caption: String,
    /// "until Feb 14, 10:30"
    #[serde(default)]
    pub ends_caption: Option<String>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SavedResetsProblem {
    /// "can't check since Thu 14:10"
    pub caption: String,
    /// "refused"
    pub short_reason: String,
}

/// Mirror of PromotionStatus — the writer's words, and the end this terminal
/// hides it at.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PromotionStatus {
    #[serde(with = "time::serde::rfc3339")]
    pub ends_at: OffsetDateTime,
    /// "Up to 2x usage", or the headline of an offer without a label
    pub caption: String,
    /// "ends Jan 4, 13:00"; empty when the end isn't the caption's
    pub ends_caption: String,
    #[serde(default)]
    pub words: Option<VendorWords>,
}

/// Mirror of PromoCreditStatus — the writer's words; printed, never
/// re-derived.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PromoCreditStatus {
    #[serde(with = "time::serde::rfc3339::option", default)]
    pub ends_at: Option<OffsetDateTime>,
    /// "$75.00 of $100 left"
    pub caption: String,
    /// "$75.00 left"
    pub short_caption: String,
    /// "ends Jan 9"
    #[serde(default)]
    pub ends_caption: Option<String>,
}

/// Mirror of ForecastProfile — the maturity of the weekly rhythm behind
/// the personalized forecast. The caption is pre-phrased by the engine and
/// goes silent once ready; we render it, we never count days ourselves.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ForecastProfile {
    pub is_ready: bool,
    pub history_span_seconds: f64,
    /// None once ready — absent, not zero.
    pub remaining_seconds: Option<f64>,
    pub caption: Option<String>,
}

/// Mirror of SpendStatus — minor units + currency; formatting is ours.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SpendStatus {
    pub used_minor: i64,
    pub limit_minor: Option<i64>,
    pub currency: String,
    pub exponent: i32,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ErrorStatus {
    pub text: String,
    pub hint: Option<String>,
    pub code: String,
}

/// Whether a lapse makes the account unusable — no sign-in, or a refused
/// plan — and so drawn exhausted: the app's `UsageError.blocksAccount`. A
/// stale token (`signInExpired`) is labelled but not blocked: the agent
/// refreshes it on its next run.
pub fn blocks_account(code: &str) -> bool {
    matches!(code, "noCredentials" | "paymentLapsed")
}

/// The label an account wears while its sign-in or plan has lapsed, keyed
/// by the digest's error code: the app's `UsageError.accountLabel`, word
/// for word (2026-12-03). Every other code is one reading that failed, not
/// the account.
pub fn account_label(code: &str) -> Option<&'static str> {
    match code {
        "signInExpired" => Some("Sign-in expired"),
        "noCredentials" => Some("Signed out"),
        "paymentLapsed" => Some("Payment due"),
        _ => None,
    }
}

impl LiveState {
    /// One account's error code, by its flat key.
    fn error_code(&self, profile: &str) -> Option<&str> {
        let engine = self
            .profiles
            .as_ref()?
            .iter()
            .find(|candidate| candidate.id == profile)?
            .engine
            .as_ref()?;
        Some(engine.error.as_ref()?.code.as_str())
    }

    /// The label of one account of this digest that can't be used (its
    /// `blocks_account` lapse), by its flat key — nil for any other.
    pub fn account_standing(&self, profile: &str) -> Option<&'static str> {
        let code = self.error_code(profile)?;
        if blocks_account(code) {
            account_label(code)
        } else {
            None
        }
    }
}

impl SegmentStatus {
    /// Drawn as a blocked account's (the app's `MenuBarSegment.blocked`):
    /// its last percent at the critical level — the spent-limit red — with
    /// nothing a forecast or a reset says.
    pub fn blocked(&self) -> SegmentStatus {
        SegmentStatus {
            tag: self.tag.clone(),
            percent: self.percent,
            level: "critical".to_owned(),
            severity: None,
            risk: None,
            exhausts_at: None,
            resets_at: None,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Deserialize)]
pub struct Rgb {
    pub red: f64,
    pub green: f64,
    pub blue: f64,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LiveMeter {
    pub id: String,
    pub label: String,
    pub tag: String,
    pub percent: Option<i64>,
    /// "normal" | "warning" | "critical".
    pub level: String,
    pub rank: i32,
    pub risk: Option<Rgb>,
    #[serde(with = "time::serde::rfc3339::option", default)]
    pub resets_at: Option<OffsetDateTime>,
    pub limit_window: Option<f64>,
    pub scoped_model_name: Option<String>,
    /// The models this meter counts, as lowercase needles — present only
    /// when the provider stated several families or an independent pool
    /// (2026-11-21); otherwise derive it from `scoped_model_name`.
    #[serde(default)]
    pub model_scope: Option<Vec<String>>,
    pub reset_caption: Option<String>,
    pub forecast: Option<MeterForecast>,
    pub series: Vec<SeriesPoint>,
    pub stretches: Vec<Stretch>,
    /// Per-model cumulative curves over this window, on `series`' own
    /// percent axis, coloured by the engine's ledger — never re-derived
    /// here. Default-empty for engines that predate the field.
    #[serde(default)]
    pub model_series: Vec<ModelSeries>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ModelSeries {
    pub model: String,
    pub display_name: String,
    pub color: Rgb,
    pub points: Vec<SeriesPoint>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MeterForecast {
    pub projected_at_reset: Option<i64>,
    #[serde(with = "time::serde::rfc3339::option", default)]
    pub exhausts_at: Option<OffsetDateTime>,
    /// "green" | "yellow" | "red".
    pub verdict: String,
    pub severity: f64,
    pub caption: Option<String>,
    pub curve: Vec<SeriesPoint>,
    /// What the window would reach at its reset if the limit did not bind
    /// (0.100.0) — `projected_at_reset` before the clamp. Absent for an
    /// engine that predates the field, and on the spent path.
    #[serde(default)]
    pub projected_unclamped: Option<f64>,
    /// What covering the forecast crossing would cost (0.100.0). Absent
    /// whenever the forecast lands inside the limit — never "$0 extra".
    #[serde(default)]
    pub overshoot: Option<ForecastOvershoot>,
}

/// How far past its limit a window is forecast to land, and what buying
/// that much extra usage would cost at API list prices. Mirror only — the
/// caption already carries the phrasing the engine decided.
#[derive(Debug, Clone, Copy, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ForecastOvershoot {
    /// Percentage points over the limit at the reset, always > 0.
    pub percent: f64,
    /// Tokens that overshoot is worth; absent when the window has no
    /// attributable token data — never 0.
    #[serde(default)]
    pub tokens: Option<i64>,
    /// USD at list prices; absent when no model in the window is priced —
    /// never $0.
    #[serde(default)]
    pub cost: Option<f64>,
}

#[derive(Debug, Clone, Copy, Deserialize)]
pub struct SeriesPoint {
    #[serde(with = "time::serde::rfc3339")]
    pub t: OffsetDateTime,
    pub percent: f64,
}

#[derive(Debug, Clone, Copy, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Stretch {
    #[serde(with = "time::serde::rfc3339")]
    pub start: OffsetDateTime,
    #[serde(with = "time::serde::rfc3339")]
    pub end: OffsetDateTime,
    pub exhausted: bool,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SegmentStatus {
    pub tag: String,
    pub percent: Option<i64>,
    pub level: String,
    pub severity: Option<f64>,
    pub risk: Option<Rgb>,
    /// When the displayed forecast crosses the limit before its reset
    /// (0.98.0) — what the app's "Runs out" element counts down to.
    /// Absent while the forecast is clean or yellow.
    #[serde(default, with = "time::serde::rfc3339::option")]
    pub exhausts_at: Option<OffsetDateTime>,
    /// The meter's reset (0.98.0): the countdown once the limit is spent.
    #[serde(default, with = "time::serde::rfc3339::option")]
    pub resets_at: Option<OffsetDateTime>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ModelRow {
    pub id: String,
    pub display_name: String,
    pub color: Rgb,
    pub tally: Tally,
    /// None = unpriced. Never 0 for "unknown".
    pub cost: Option<f64>,
    /// The harness the row's model ran under — set on all-agents rows only,
    /// where two agents' same id ("unknown") must stay two rows.
    #[serde(default)]
    pub agent: Option<String>,
}

#[derive(Debug, Clone, Copy, Default, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Tally {
    pub input: i64,
    pub output: i64,
    pub cache_creation: i64,
    pub cache_read: i64,
    #[serde(default)]
    pub cache_creation1h: i64,
}

impl Tally {
    pub fn total(&self) -> i64 {
        self.input + self.cache_creation + self.cache_read + self.output
    }

    /// Input the model processed anew — fresh prompt plus cache writes.
    /// The app's tables show this apart from cache re-reads, which dwarf
    /// it in an agentic loop and would misread as typed prompt volume.
    pub fn uncached_input(&self) -> i64 {
        self.input + self.cache_creation
    }

    /// `cacheCreation1h` is a SLICE of cacheCreation (a costlier TTL), not
    /// a fifth class — summing it here would double-count.
    pub fn add(&mut self, other: Tally) {
        self.input += other.input;
        self.output += other.output;
        self.cache_creation += other.cache_creation;
        self.cache_read += other.cache_read;
        self.cache_creation1h += other.cache_creation1h;
    }
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ActivityRollup {
    pub time_zone: String,
    pub today_hours: Vec<HourBucket>,
    pub today_tokens: i64,
    pub today_prompts: i64,
    pub today_cost: Option<f64>,
    pub days: Vec<DayRollup>,
    pub model_days: Vec<ModelDayRollup>,
    pub hour_days: Vec<DayHours>,
}

#[derive(Debug, Clone, Copy, Deserialize)]
pub struct HourBucket {
    pub hour: u8,
    pub tokens: i64,
    pub cost: Option<f64>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DayRollup {
    pub day_key: String,
    pub tokens: i64,
    pub prompts: i64,
    pub cost: Option<f64>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ModelDayRollup {
    pub day_key: String,
    pub models: Vec<ModelRow>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DayHours {
    pub day_key: String,
    pub hours: Vec<HourBucket>,
}

impl LiveState {
    pub fn parse(bytes: &[u8]) -> Result<Self, serde_json::Error> {
        serde_json::from_slice(bytes)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::PathBuf;

    /// The Swift suite's golden — one file, two decoders, zero drift.
    fn golden() -> Vec<u8> {
        let path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("../Tests/UsageCoreTests/Fixtures/digest/live-state-v1.json");
        std::fs::read(&path)
            .unwrap_or_else(|e| panic!("missing golden fixture {}: {e}", path.display()))
    }

    /// The merge gate's half of the schema freeze: the TUI built from this
    /// tree must still read the digests the TARGET branch's engine writes.
    /// The golden is regenerated in place, so only the other side of a
    /// merge still holds the old one — scripts/digest-baseline.sh exports
    /// it and names the directory here. No baseline, nothing to hold.
    #[test]
    fn baseline_goldens_decode() {
        let Some(dir) = std::env::var_os("DIGEST_BASELINE_DIR").filter(|d| !d.is_empty()) else {
            return;
        };
        let entries = std::fs::read_dir(&dir)
            .unwrap_or_else(|e| panic!("unreadable DIGEST_BASELINE_DIR {dir:?}: {e}"));
        for entry in entries {
            let path = entry.expect("baseline directory entry").path();
            if path.extension().is_some_and(|ext| ext == "json") {
                let bytes = std::fs::read(&path).expect("baseline golden");
                LiveState::parse(&bytes).unwrap_or_else(|e| {
                    panic!("baseline golden {} no longer decodes: {e}", path.display())
                });
            }
        }
    }

    /// Every golden in the fixtures directory decodes, not just the one this
    /// file names — the multi-harness fixture (v0.101.0) rides the same
    /// contract, and so will the next one added.
    #[test]
    fn every_golden_decodes() {
        let dir = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("../Tests/UsageCoreTests/Fixtures/digest");
        let mut seen = 0;
        for entry in std::fs::read_dir(&dir).expect("goldens directory") {
            let path = entry.expect("goldens directory entry").path();
            if path.extension().is_some_and(|ext| ext == "json") {
                let bytes = std::fs::read(&path).expect("golden fixture");
                LiveState::parse(&bytes)
                    .unwrap_or_else(|e| panic!("golden {} no longer decodes: {e}", path.display()));
                seen += 1;
            }
        }
        assert!(seen >= 2, "expected the harness golden beside the base one");
    }

    /// The all-agents section (2026-11-21): two agents' `unknown` stay two
    /// rows by their `agent`, and a per-account row carries none.
    #[test]
    fn all_agents_section_decodes() {
        let path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("../Tests/UsageCoreTests/Fixtures/digest/live-state-v1-harnesses.json");
        let state = LiveState::parse(&std::fs::read(path).unwrap()).unwrap();
        let all = state
            .all_agents
            .expect("the harness golden totals two agents");
        assert_eq!(all.count_label, "2 agents");
        assert!(!all.partial);
        let members: Vec<(&str, &str, &str)> = all
            .members
            .iter()
            .map(|m| (m.profile.as_str(), m.provider_id.as_str(), m.state.as_str()))
            .collect();
        assert_eq!(
            members,
            [
                ("default", "claude", "counted"),
                ("codex", "codex", "counted")
            ]
        );
        let unknown: Vec<Option<&str>> = all
            .models
            .as_deref()
            .unwrap_or_default()
            .iter()
            .filter(|row| row.id == "unknown")
            .map(|row| row.agent.as_deref())
            .collect();
        assert_eq!(unknown, [Some("codex"), Some("claude")]);
        let activity = all.activity.as_ref().expect("two counted members: a total");
        assert!(
            activity
                .model_days
                .iter()
                .all(|day| day.models.iter().all(|m| m.agent.is_some()))
        );
        assert!(state.models.iter().all(|row| row.agent.is_none()));
        // The base golden meters one account: nothing to total.
        assert!(LiveState::parse(&golden()).unwrap().all_agents.is_none());
    }

    #[test]
    fn golden_fixture_decodes() {
        let state = LiveState::parse(&golden()).expect("golden must decode");
        assert_eq!(state.schema_version, 1);
        assert_eq!(state.engine.provider_id, "claude");
        assert_eq!(state.engine.host, "app");
        assert_eq!(state.meters.len(), 2);
        // One segment per limit the account HAS (0.101.0): two meters, two
        // segments — never a third dash for a scoped limit that isn't there.
        assert_eq!(state.menu_bar.len(), 2);
        let accent = state
            .engine
            .system_accent
            .expect("golden carries systemAccent");
        assert!((accent.blue - 1.0).abs() < 1e-9);
        // The maturity countdown, phrased once by the engine: three days
        // of the fourteen collected, so the note is still owed.
        let profile = state
            .engine
            .forecast_profile
            .as_ref()
            .expect("golden carries forecastProfile");
        assert!(!profile.is_ready);
        assert_eq!(profile.remaining_seconds, Some(11.0 * 86400.0));
        assert_eq!(
            profile.caption.as_deref(),
            Some("Personalized forecast activates in 11 days — learning your weekly rhythm.")
        );
    }

    #[test]
    fn absent_is_none_never_zero() {
        let state = LiveState::parse(&golden()).unwrap();
        let weekly = state
            .meters
            .iter()
            .find(|m| m.id == "weekly_all")
            .expect("weekly meter in golden");
        assert!(weekly.percent.is_none(), "unreported percent must be None");
        assert!(weekly.forecast.is_none());
        let mystery = state
            .models
            .iter()
            .find(|m| m.id == "mystery-model")
            .expect("unpriced model in golden");
        assert!(mystery.cost.is_none(), "unpriced cost must be None");
        let priced = state
            .models
            .iter()
            .find(|m| m.id == "claude-fable-5")
            .unwrap();
        assert!(priced.cost.is_some());
        // The prompt-only day has no cost key at all.
        let prompt_only = state
            .activity
            .days
            .iter()
            .find(|d| d.day_key == "2026-08-14")
            .unwrap();
        assert!(prompt_only.cost.is_none());
        assert_eq!(prompt_only.prompts, 4);
    }

    #[test]
    fn meter_vocabulary_and_series_arrive() {
        let state = LiveState::parse(&golden()).unwrap();
        let session = state.meters.iter().find(|m| m.id == "session").unwrap();
        assert_eq!(session.tag, "S");
        assert_eq!(session.level, "normal");
        assert_eq!(session.rank, 0);
        assert_eq!(session.reset_caption.as_deref(), Some("resets in 2h"));
        assert!(session.risk.is_some());
        assert!(!session.series.is_empty());
        assert_eq!(session.stretches.len(), 3);
        let forecast = session.forecast.as_ref().unwrap();
        assert_eq!(forecast.verdict, "green");
        assert_eq!(forecast.projected_at_reset, Some(78));
    }

    /// The account-presence card, whole: identity, current-first rollups,
    /// both reserved buckets, the epoch table, and both session-label arms.
    #[test]
    fn account_presence_arrives_bucketed() {
        let state = LiveState::parse(&golden()).unwrap();
        let card = state
            .account_presence
            .as_ref()
            .expect("golden carries accountPresence");
        assert_eq!(
            card.current.as_ref().map(|c| c.label.as_str()),
            Some("work@example.com")
        );
        assert_eq!(card.distinct_accounts, 2);
        assert!(card.since.is_some());
        assert!(card.attribution_since.is_some());
        let labels: Vec<_> = card
            .accounts
            .iter()
            .map(|a| a.r#ref.as_ref().map(|r| r.label.as_str()))
            .collect();
        assert_eq!(
            labels,
            vec![Some("work@example.com"), Some("primary@example.com")]
        );
        // The current account's only model is unpriced: tokens with no cost.
        assert_eq!(card.accounts[0].today_tokens, 55);
        assert!(card.accounts[0].today_cost.is_none());
        assert!(card.accounts[1].today_cost.is_some());
        // Reserved buckets carry no ref — and honest zeros where known.
        let ambiguous = card.ambiguous.as_ref().expect("ambiguous bucket");
        assert!(ambiguous.r#ref.is_none());
        assert_eq!(ambiguous.today_tokens, 48);
        let unattributed = card.unattributed.as_ref().expect("unattributed bucket");
        assert_eq!(unattributed.today_tokens, 12);
        assert_eq!(unattributed.window_tokens, Some(0));
        assert_eq!(card.epochs.len(), 2);
        assert!(card.epochs.iter().all(|e| !e.closed));
        // session-a crossed the switch; session-b predates tracking —
        // Some(empty), which is NOT the same as None.
        assert_eq!(
            state.sessions[0].accounts.as_deref(),
            Some(
                [
                    "primary@example.com".to_string(),
                    "work@example.com".to_string()
                ]
                .as_slice()
            )
        );
        assert_eq!(state.sessions[1].accounts.as_deref(), Some([].as_slice()));
    }

    /// Additive evolution: a reader must survive fields it has never heard
    /// of, at every level.
    #[test]
    fn unknown_fields_are_ignored() {
        let mut value: serde_json::Value = serde_json::from_slice(&golden()).unwrap();
        value["someFutureField"] = serde_json::json!({"deep": [1, 2, 3]});
        value["engine"]["futureEngineFact"] = serde_json::json!(42);
        value["meters"][0]["futureMeterFact"] = serde_json::json!("yes");
        let bytes = serde_json::to_vec(&value).unwrap();
        LiveState::parse(&bytes).expect("unknown fields must not break decode");
    }
}

#[cfg(test)]
mod wave4_tests {
    use super::*;
    use std::path::PathBuf;

    fn golden_bytes() -> Vec<u8> {
        std::fs::read(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../Tests/UsageCoreTests/Fixtures/digest/live-state-v1.json"
        ))
        .expect("golden fixture")
    }

    fn golden() -> LiveState {
        serde_json::from_slice(&golden_bytes()).expect("golden decodes")
    }

    /// One named golden beside the default one — the harness golden is a
    /// SECOND fixture, decoded by this suite and by Swift's alike.
    fn named_golden(name: &str) -> LiveState {
        serde_json::from_slice(&named_golden_bytes(name)).expect("golden decodes")
    }

    fn named_golden_bytes(name: &str) -> Vec<u8> {
        let path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("../Tests/UsageCoreTests/Fixtures/digest")
            .join(name);
        std::fs::read(&path).unwrap_or_else(|_| panic!("golden fixture {name}"))
    }

    fn golden_object(name: &str) -> serde_json::Map<String, serde_json::Value> {
        match serde_json::from_slice(&named_golden_bytes(name)).expect("golden is json") {
            serde_json::Value::Object(object) => object,
            _ => panic!("golden {name} is not an object"),
        }
    }

    /// Item 20: the per-model curves arrive with the engine's ledger colour
    /// attached, so the TUI paints the app's colours instead of guessing.
    #[test]
    fn per_model_series_arrive_coloured() {
        let state = golden();
        let meter = state
            .meters
            .iter()
            .find(|m| m.id == "session")
            .expect("session meter");

        assert!(!meter.model_series.is_empty());
        let curve = meter
            .model_series
            .iter()
            .find(|c| c.model == "claude-fable-5")
            .expect("fable curve");
        assert!(!curve.display_name.is_empty());
        assert!(!curve.points.is_empty());
        // Cumulative and inside one limit — the engine caps a meter window.
        let values: Vec<f64> = curve.points.iter().map(|p| p.percent).collect();
        assert!(values.windows(2).all(|w| w[0] <= w[1]));
        assert!(values.iter().all(|v| *v <= 100.0));
        // The same colour the models table publishes.
        let row = state
            .models
            .iter()
            .find(|m| m.id == "claude-fable-5")
            .expect("fable row");
        assert_eq!(curve.color, row.color);
    }

    /// Item 25: sessions decode, and the §10 promise holds on the wire —
    /// the project is a basename and nothing carries a path.
    #[test]
    fn sessions_decode_without_paths() {
        let state = golden();
        assert_eq!(state.sessions.len(), 2);

        let first = &state.sessions[0];
        assert_eq!(first.id, "session-a");
        assert_eq!(first.project.as_deref(), Some("main"));
        assert_eq!(first.tokens, 9535);
        assert_eq!(first.prompts, 12);
        assert!(!first.model_colors.is_empty());

        for card in &state.sessions {
            for field in [
                Some(card.title.clone()),
                card.project.clone(),
                card.branch.clone(),
            ]
            .into_iter()
            .flatten()
            {
                assert!(!field.contains('/'), "path leaked: {field}");
                assert!(!field.contains('~'), "home leaked: {field}");
            }
        }
    }

    /// The status card crosses the language boundary whole — every arm the
    /// Swift golden exercises has to arrive here too.
    #[test]
    fn service_status_decodes_with_every_arm() {
        let state = golden();
        let card = state
            .service_status
            .as_ref()
            .expect("golden carries serviceStatus");

        assert_eq!(card.indicator, "minor");
        assert_eq!(card.description_text, "Partially Degraded Service");
        assert_eq!(card.page_url, "https://status.claude.com");
        assert!(!card.stale);
        assert!(card.has_incident());

        let incident = card.active_incident().expect("active incident");
        assert_eq!(incident.name, "Degraded performance for multiple models");
        assert_eq!(incident.phase, "monitoring");
        assert!(
            incident
                .last_message
                .as_deref()
                .unwrap()
                .starts_with("A fix has been implemented")
        );
        assert_eq!(incident.component_names, vec!["claude.ai"]);
        assert!(incident.resolved_at.is_none());
        // Going 1h 12m at the digest's own `now`.
        let now = OffsetDateTime::parse(
            "2026-08-16T12:01:00Z",
            &time::format_description::well_known::Rfc3339,
        )
        .unwrap();
        assert_eq!(incident.duration_seconds(now), 4320.0);

        // A degraded component and an operational one both arrive.
        assert_eq!(card.components.len(), 3);
        assert!(!card.components[0].is_operational());
        assert!(card.components[1].is_operational());

        // The hour-long resolved memory is separate from the active list.
        assert_eq!(card.recently_resolved.len(), 1);
        assert!(card.recently_resolved[0].resolved_at.is_some());

        // A scheduled (not in-progress) maintenance is not active.
        assert_eq!(card.maintenances.len(), 1);
        assert!(!card.maintenances[0].is_active());
    }

    /// A digest from before the feature must decode with no card at all —
    /// and a missing card is NOT a healthy one.
    #[test]
    fn an_absent_status_card_is_none_not_healthy() {
        let mut value: serde_json::Value = serde_json::from_slice(&golden_bytes()).unwrap();
        value
            .as_object_mut()
            .unwrap()
            .remove("serviceStatus")
            .expect("golden had one to remove");
        let bytes = serde_json::to_vec(&value).unwrap();
        let state = LiveState::parse(&bytes).expect("older digests still decode");
        assert!(state.service_status.is_none());
    }

    /// The update card crosses the language boundary whole — including the
    /// `assetURL` spelling, which camelCase alone would miss.
    #[test]
    fn app_update_decodes_with_the_asset() {
        let state = golden();
        let card = state.app_update.as_ref().expect("golden carries appUpdate");

        assert_eq!(card.latest_version, "0.99.0");
        assert!(card.update_available);
        assert_eq!(card.asset_name.as_deref(), Some("ClaudeUsage-0.99.0.zip"));
        assert!(card.asset_url.as_deref().unwrap().ends_with(".zip"));
        assert_eq!(card.asset_bytes, Some(6_234_881));
        assert!(card.published_at.is_some());
    }

    /// A pre-0.87.0 digest has no update card — None, never "up to date".
    #[test]
    fn an_absent_update_card_is_none_not_current() {
        let mut value: serde_json::Value = serde_json::from_slice(&golden_bytes()).unwrap();
        value
            .as_object_mut()
            .unwrap()
            .remove("appUpdate")
            .expect("golden had one to remove");
        let bytes = serde_json::to_vec(&value).unwrap();
        let state = LiveState::parse(&bytes).expect("older digests still decode");
        assert!(state.app_update.is_none());
    }

    /// Absent is None, never 0 — an unpriced session reports no cost.
    #[test]
    fn an_unpriced_session_has_no_cost() {
        let state = golden();
        let background = state
            .sessions
            .iter()
            .find(|s| s.id == "session-b")
            .expect("background session");

        assert!(background.cost.is_none());
        assert!(background.project.is_none());
    }

    /// The notices card, both lifecycles: the ongoing outage that owns the
    /// banner (no dot of its own) and the dismissable reset that lights it.
    #[test]
    fn notices_arrive_with_the_indicator_decided() {
        let state = golden();
        let card = state.notices.as_ref().expect("notices card in golden");
        assert!(card.indicator);
        assert_eq!(card.pending_count, 2);
        assert_eq!(card.items.len(), 2);
        let outage = &card.items[0];
        assert_eq!(outage.kind, "outage");
        assert!(outage.ongoing && !outage.dismissable && outage.owns_menu_bar_surface);
        assert_eq!(outage.severity.as_deref(), Some("minor"));
        let reset = &card.items[1];
        assert_eq!(reset.kind, "reset");
        assert!(reset.dismissable && !reset.owns_menu_bar_surface);
        assert_eq!(reset.title, "Limit reset · Claude");
        assert_eq!(reset.meter_label.as_deref(), Some("Weekly (all)"));
        assert!(reset.when.starts_with('~'));
    }

    /// The outage floor's spans: the golden carries a resolved incident and
    /// the ongoing one (no end), oldest first.
    #[test]
    fn outages_arrive_as_spans_oldest_first() {
        let state = golden();
        let outages = state.outages.as_ref().expect("outages in golden");
        assert_eq!(outages.len(), 2);
        let ended = &outages[0];
        assert!(!ended.ongoing && ended.end.is_some());
        assert_eq!(ended.severity.as_deref(), Some("major"));
        assert_eq!(ended.components, vec!["Claude Code".to_string()]);
        let live = &outages[1];
        assert!(live.ongoing && live.end.is_none());
        assert_eq!(live.id, "q7txxvbsftgq");
        assert!(live.url.is_some());
    }

    /// 0.101.0: the harness roster rides beside the accounts, and each
    /// account's section names the harness it belongs to. This pair of
    /// suites — this one and Swift's LiveStateTests — IS the schema freeze,
    /// so every field added there is mirrored and decoded here.
    #[test]
    fn harnesses_ride_beside_the_accounts() {
        let state = named_golden("live-state-v1-harnesses.json");
        let harnesses = state.harnesses.as_ref().expect("harnesses in golden");
        assert!(harnesses.len() >= 2, "the golden meters several harnesses");

        let bundled = &harnesses[0];
        assert!(bundled.present && bundled.shown);
        assert!(!bundled.glyph.is_empty() && !bundled.short_name.is_empty());
        assert!(bundled.account_count >= 1);

        // A hidden harness is still LISTED — hiding is a display choice, and
        // a face that dropped it would stop being able to say so.
        assert!(
            harnesses.iter().any(|harness| !harness.shown),
            "the golden carries a hidden harness"
        );
        // Every account names a harness the roster lists, and carries the
        // storage id beside its flat key.
        let profiles = state.profiles.as_ref().expect("profiles in golden");
        for profile in profiles {
            assert!(
                harnesses
                    .iter()
                    .any(|harness| harness.id == profile.provider_id),
                "profile {} names an unlisted harness",
                profile.id
            );
            assert!(
                profile.account_id.is_some(),
                "profile {} has no storage id",
                profile.id
            );
        }
        // A cell carries its own harness's mark and accent, so a face tints
        // it without knowing any vendor.
        let cells = state.menu_bar_cells.as_ref().expect("cells in golden");
        assert!(cells.iter().any(|cell| cell.accent.is_some()));
        assert!(
            cells
                .iter()
                .any(|cell| cell.provider_id != cells[0].provider_id),
            "the golden's bar spans harnesses"
        );
        // A deprecated harness carries its provider's note; every other
        // entry omits the key, and decodes to None.
        assert!(
            harnesses
                .iter()
                .any(|harness| harness.deprecation_note.is_some()),
            "the golden carries a deprecated harness"
        );
        assert!(bundled.deprecation_note.is_none());
    }

    /// A pre-0.101 writer publishes none of it, and the mirrors read that as
    /// absent rather than failing the whole decode.
    #[test]
    fn a_writer_without_harnesses_still_decodes() {
        let mut object = golden_object("live-state-v1.json");
        object.remove("harnesses");
        object.remove("pinnedProfile");
        let state: LiveState =
            serde_json::from_value(serde_json::Value::Object(object)).expect("decodes");
        assert!(state.harnesses.is_none());
        assert!(state.pinned_profile.is_none());
    }

    /// 0.96.0: profiles ride beside the focused top level — the focused
    /// section carries what the top level carries, the dormant one carries
    /// identity facts and NO numbers, and only the awake profile has a cell.
    #[test]
    fn profiles_ride_beside_the_focused_top_level() {
        let state = golden();
        assert_eq!(state.focused_profile.as_deref(), Some("default"));
        let profiles = state.profiles.as_ref().expect("profiles in golden");
        assert_eq!(profiles.len(), 2);
        let focused = &profiles[0];
        assert_eq!(focused.id, "default");
        assert!(focused.is_focused && !focused.dormant && focused.enabled);
        assert_eq!(focused.label, "work@example.com");
        assert_eq!(focused.monogram, "W");
        assert_eq!(focused.home_display_path.as_deref(), Some("~/.claude"));
        let engine = focused.engine.as_ref().expect("focused engine");
        assert_eq!(engine.fetched_at, state.engine.fetched_at);
        assert_eq!(
            focused.meters.as_ref().map(|m| m.len()),
            Some(state.meters.len())
        );
        let dormant = &profiles[1];
        assert_eq!(dormant.id, "c982130e");
        assert!(dormant.dormant && !dormant.is_focused);
        assert_eq!(dormant.nickname.as_deref(), Some("Personal"));
        assert!(dormant.engine.is_none(), "a dormant profile has no engine");
        assert!(dormant.meters.is_none(), "nil numbers, never zeros");
        assert!(dormant.last_activity_at.is_some());

        let cells = state.menu_bar_cells.as_ref().expect("cells in golden");
        assert_eq!(cells.len(), 1);
        assert_eq!(cells[0].profile, "default");
        assert_eq!(cells[0].monogram, "W");
        assert_eq!(cells[0].segments.len(), state.menu_bar.len());
        assert!(cells[0].indicator && !cells[0].stale);
        assert_eq!(cells[0].worst_severity, Some(0.4));
    }

    /// A pre-0.96 digest has none of the three keys — `None`, never a
    /// synthesized single-profile list.
    #[test]
    fn an_absent_profile_list_is_none_not_single() {
        let mut value: serde_json::Value = serde_json::from_slice(&golden_bytes()).unwrap();
        let object = value.as_object_mut().unwrap();
        object.remove("focusedProfile");
        object.remove("profiles");
        object.remove("menuBarCells");
        let state = LiveState::parse(&serde_json::to_vec(&value).unwrap()).unwrap();
        assert!(state.focused_profile.is_none());
        assert!(state.profiles.is_none());
        assert!(state.menu_bar_cells.is_none());
        // The card's profile is absent for legacy and account-wide rows.
        let notices = state.notices.as_ref().unwrap();
        assert!(notices.items.iter().all(|n| n.profile.is_none()));
    }

    #[test]
    fn activity_status_decodes_in_every_state() {
        let state = named_golden("live-state-v1-harnesses.json");
        let top = state.activity_status.as_ref().expect("top-level marker");
        assert_eq!(top.state, "cached");
        assert!(top.cached_as_of().is_some());
        let sections = state.profiles.as_ref().expect("profiles");
        let by_id = |id: &str| sections.iter().find(|p| p.id == id).expect("section");
        assert_eq!(
            by_id("default")
                .activity_status
                .as_ref()
                .map(|s| s.state.as_str()),
            Some("scanned")
        );
        // A scanning section carries no activity at all — absent, not zero.
        let gemini = by_id("gemini");
        assert!(
            gemini
                .activity_status
                .as_ref()
                .is_some_and(|s| s.is_scanning())
        );
        assert!(gemini.activity.is_none() && gemini.models.is_none() && gemini.sessions.is_none());
        // The base golden carries it on its top level too.
        assert!(named_golden("live-state-v1.json").activity_status.is_some());
    }

    /// The third golden (2026-11-22): an OLD Codex reading beside a fresh
    /// Claude one. Both new fields decode; the fresh section has neither.
    #[test]
    fn old_reading_golden_decodes() {
        let state = named_golden("live-state-v1-old-reading.json");
        assert!(state.engine.as_of.is_none());
        assert!(state.engine.as_of_caption.is_none());
        let codex = state
            .profiles
            .as_ref()
            .expect("profiles")
            .iter()
            .find(|section| section.id == "codex")
            .expect("the Codex section");
        let engine = codex.engine.as_ref().expect("its engine");
        assert_eq!(engine.as_of, engine.fetched_at);
        assert!(engine.as_of.is_some());
        assert_eq!(engine.as_of_caption.as_deref(), Some("as of Wed 20:13"));
        assert_eq!(engine.plan_label.as_deref(), Some("Pro Lite plan"));
        assert!(!engine.stale);
        let meters = codex.meters.as_ref().expect("meters");
        assert!(meters.iter().all(|meter| meter.forecast.is_none()));
        // The cell carries the reading's age beside `stale`, which keeps its
        // meaning (cache-served or errored).
        let cells = state.menu_bar_cells.as_ref().expect("cells");
        let read: Vec<_> = cells
            .iter()
            .map(|cell| {
                (
                    cell.profile.as_str(),
                    cell.stale,
                    cell.as_of_caption.as_deref(),
                )
            })
            .collect();
        assert_eq!(
            read,
            vec![
                ("default", false, None),
                ("codex", false, Some("as of Wed 20:13"))
            ]
        );
        assert_eq!(cells[1].as_of, engine.as_of);
    }

    /// The app's `UsageError.accountLabel`, word for word (2026-12-03):
    /// only a lapsed sign-in or plan labels the account.
    #[test]
    fn account_labels_match_the_app() {
        assert_eq!(account_label("paymentLapsed"), Some("Payment due"));
        assert_eq!(account_label("signInExpired"), Some("Sign-in expired"));
        assert_eq!(account_label("noCredentials"), Some("Signed out"));
        for passing in [
            "network",
            "http",
            "rateLimited",
            "agentTimedOut",
            "fromTheFuture",
        ] {
            assert_eq!(account_label(passing), None, "{passing}");
            assert!(!blocks_account(passing), "{passing}");
        }
        assert!(blocks_account("paymentLapsed") && blocks_account("noCredentials"));
        assert!(!blocks_account("signInExpired"));
        let segment = SegmentStatus {
            tag: "W".to_owned(),
            percent: Some(82),
            level: "warning".to_owned(),
            severity: Some(0.8),
            risk: None,
            exhausts_at: None,
            resets_at: None,
        };
        let blocked = segment.blocked();
        assert_eq!(blocked.percent, Some(82));
        assert_eq!(blocked.level, "critical");
        assert_eq!(blocked.severity, None);
    }
}
