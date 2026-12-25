//! `usage-tui --status`: one tmux-format line from the digest's menu bar
//! segments — drop it into `status-right` and the meters ride tmux's own
//! chrome. Prints nothing but the line; exit 0 even when the engine is
//! offline (a status bar must never flash an error).

use crate::digest::{LiveState, Rgb};
use crate::notices::pending;
use crate::state::look;
use std::path::Path;

fn hex(color: Rgb) -> String {
    format!(
        "#{:02x}{:02x}{:02x}",
        (color.red * 255.0).round() as u8,
        (color.green * 255.0).round() as u8,
        (color.blue * 255.0).round() as u8
    )
}

/// Risk markers when color can't carry it (NO_COLOR): `!` from halfway
/// severity, `!!` at red verdicts (design §5's monochrome dialect).
fn marker(severity: Option<f64>, level: &str) -> &'static str {
    match (severity, level) {
        (_, "critical") => "!!",
        (Some(s), _) if s >= 0.75 => "!!",
        (Some(s), _) if s >= 0.35 => "!",
        (_, "warning") => "!",
        _ => "",
    }
}

pub fn render(digest_path: &Path) -> String {
    let Ok(bytes) = std::fs::read(digest_path) else {
        return "usage: engine offline".into();
    };
    let Ok(state) = LiveState::parse(&bytes) else {
        return "usage: digest unreadable".into();
    };
    let color = !look().no_color;
    let mut out = String::new();
    // One block per SHOWN harness, each led by its own mark in its own
    // colour (0.101.0) — the same reading as the app's bar. A writer that
    // meters one publishes no roster, and then this is exactly the line it
    // always was: the top level's mark and its own segments.
    let blocks = blocks(&state);
    for (index, block) in blocks.iter().enumerate() {
        if index > 0 {
            out.push_str("  ");
        }
        if color {
            out.push_str(&format!("#[fg={}]", hex(block.accent)));
            out.push_str(&block.glyph);
            out.push_str("#[default] ");
        } else {
            // No colour to tell vendors apart, so the name does it.
            out.push_str(&block.short_name);
            out.push(' ');
        }
        for (index, (segment, old, caption)) in block.segments.iter().enumerate() {
            if index > 0 {
                out.push('·');
            }
            out.push_str(&segment.tag);
            let text = segment
                .percent
                .map(|p| p.to_string())
                .unwrap_or_else(|| "—".into());
            if *old {
                // An OLD reading's digits, the bar's stale way: no colour,
                // no marker — a level from days ago is no alarm now.
                out.push_str(&text);
            } else if color {
                let paint = segment.risk.map(hex).or(match segment.level.as_str() {
                    "warning" => Some("#ff9f0a".into()),
                    "critical" => Some("#ff453a".into()),
                    _ => None,
                });
                match paint {
                    Some(paint) => out.push_str(&format!("#[fg={paint}]{text}#[default]")),
                    None => out.push_str(&text),
                }
            } else {
                out.push_str(&text);
                out.push_str(marker(segment.severity, &segment.level));
            }
            // An old account's stamp right after its own last digit, so
            // with several accounts in a block it names whose it is.
            if let Some(caption) = caption {
                out.push_str(&if color {
                    format!(" #[dim]{caption}#[default]")
                } else {
                    format!(" {caption}")
                });
            }
        }
    }
    if state.engine.stale {
        out.push_str(if color {
            " #[dim]stale#[default]"
        } else {
            " stale"
        });
    }
    // Every shown agent's pending notices: one dot cell and the count, only
    // while the digest's indicator is lit (a lone ongoing outage lights
    // nothing here either).
    let pending = pending(&state);
    if pending.indicator {
        let dot = if look().ascii { "*" } else { "●" };
        let loud = pending.items.iter().filter(|item| item.card.lights_dot());
        let count = loud.count();
        out.push_str(&format!(" {dot}{count}"));
    }
    out
}

/// One harness's piece of the line: its mark, its colour, the name a
/// colourless terminal prints instead, and its accounts' segments in bar
/// order.
struct Block {
    glyph: String,
    short_name: String,
    accent: Rgb,
    /// Each segment; whether its account's reading is OLD; and, on that
    /// account's LAST segment only, the writer's "as of …".
    segments: Vec<(crate::digest::SegmentStatus, bool, Option<String>)>,
}

/// The shown harnesses and their cells. A writer before harnesses (or one
/// that publishes no cells) gives exactly one block — the top level's — so
/// a one-harness line is unchanged.
fn blocks(state: &LiveState) -> Vec<Block> {
    let single = || {
        let standing = state
            .engine
            .error
            .as_ref()
            .filter(|error| crate::digest::blocks_account(&error.code))
            .and_then(|error| crate::digest::account_label(&error.code));
        vec![Block {
            glyph: state.engine.glyph.clone(),
            short_name: state.engine.service_name.clone(),
            accent: state.engine.accent,
            segments: account_segments(
                &state.menu_bar,
                standing,
                state.engine.as_of.is_some(),
                state.engine.as_of_caption.as_ref(),
            ),
        }]
    };
    let (Some(harnesses), Some(cells)) = (state.harnesses.as_ref(), state.menu_bar_cells.as_ref())
    else {
        return single();
    };
    let mut blocks: Vec<Block> = Vec::new();
    for harness in harnesses.iter().filter(|harness| harness.shown) {
        let segments: Vec<_> = cells
            .iter()
            .filter(|cell| cell.provider_id == harness.id)
            .flat_map(|cell| {
                account_segments(
                    &cell.segments,
                    state.account_standing(&cell.profile),
                    cell.as_of.is_some(),
                    cell.as_of_caption.as_ref(),
                )
            })
            .collect();
        if segments.is_empty() {
            continue;
        }
        blocks.push(Block {
            glyph: harness.glyph.clone(),
            short_name: harness.short_name.clone(),
            accent: harness.accent,
            segments,
        });
    }
    if blocks.is_empty() {
        return single();
    }
    blocks
}

/// One account's segments as the bar draws them. An account that can't be
/// used (no sign-in, a refused plan) shows its last levels SPENT — the
/// critical red, no forecast — with its label where an old reading's stamp
/// would ride; otherwise `tagged`.
fn account_segments(
    segments: &[crate::digest::SegmentStatus],
    standing: Option<&'static str>,
    old: bool,
    caption: Option<&String>,
) -> Vec<(crate::digest::SegmentStatus, bool, Option<String>)> {
    let Some(label) = standing else {
        return tagged(segments, old, caption);
    };
    let blocked: Vec<_> = segments.iter().map(|segment| segment.blocked()).collect();
    tagged(&blocked, true, Some(&label.to_owned()))
        .into_iter()
        .map(|(segment, _, caption)| (segment, false, caption))
        .collect()
}

/// One account's segments, marked old or not, its caption riding on the
/// last one.
fn tagged(
    segments: &[crate::digest::SegmentStatus],
    old: bool,
    caption: Option<&String>,
) -> Vec<(crate::digest::SegmentStatus, bool, Option<String>)> {
    let last = segments.len().saturating_sub(1);
    segments
        .iter()
        .enumerate()
        .map(|(index, segment)| {
            let caption = if old && index == last {
                caption.cloned()
            } else {
                None
            };
            (segment.clone(), old, caption)
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The line spans harnesses (0.101.0), and a writer that meters one
    /// still produces exactly the line it always did.
    #[test]
    fn blocks_span_shown_harnesses() {
        let bytes = std::fs::read(
            std::path::PathBuf::from(env!("CARGO_MANIFEST_DIR"))
                .join("../Tests/UsageCoreTests/Fixtures/digest/live-state-v1-harnesses.json"),
        )
        .expect("harness golden");
        let state = LiveState::parse(&bytes).expect("decodes");
        let spanning = blocks(&state);
        assert!(spanning.len() >= 2, "the golden's bar spans harnesses");
        assert!(spanning.iter().all(|block| !block.segments.is_empty()));
        // A hidden harness contributes no block — hiding is display, and
        // this line is display.
        let hidden: Vec<_> = state
            .harnesses
            .as_ref()
            .expect("roster")
            .iter()
            .filter(|harness| !harness.shown)
            .map(|harness| harness.glyph.clone())
            .collect();
        for glyph in hidden {
            assert!(spanning.iter().all(|block| block.glyph != glyph));
        }

        let one = std::fs::read(
            std::path::PathBuf::from(env!("CARGO_MANIFEST_DIR"))
                .join("../Tests/UsageCoreTests/Fixtures/digest/live-state-v1.json"),
        )
        .expect("golden");
        let one = LiveState::parse(&one).expect("decodes");
        let single = blocks(&one);
        assert_eq!(single.len(), 1);
        assert_eq!(single[0].glyph, one.engine.glyph);
        assert_eq!(single[0].segments.len(), one.menu_bar.len());
    }

    #[test]
    fn markers_speak_risk_without_color() {
        assert_eq!(marker(Some(0.9), "normal"), "!!");
        assert_eq!(marker(Some(0.5), "normal"), "!");
        assert_eq!(marker(None, "critical"), "!!");
        assert_eq!(marker(None, "warning"), "!");
        assert_eq!(marker(Some(0.1), "normal"), "");
        assert_eq!(marker(None, "normal"), "");
    }

    /// An OLD account's block: unpainted digits, no markers, the writer's
    /// "as of …" after it — and the fresh block beside it untouched.
    #[test]
    fn an_old_block_reads_as_of() {
        let path = std::path::PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("../Tests/UsageCoreTests/Fixtures/digest/live-state-v1-old-reading.json");
        let state = LiveState::parse(&std::fs::read(&path).expect("golden")).expect("decodes");
        let blocks = blocks(&state);
        assert_eq!(blocks.len(), 2);
        assert!(
            blocks[0]
                .segments
                .iter()
                .all(|(_, old, caption)| !old && caption.is_none())
        );
        assert!(blocks[1].segments.iter().all(|(_, old, _)| *old));
        // The caption rides on the account's last segment only.
        let captions: Vec<_> = blocks[1]
            .segments
            .iter()
            .map(|(_, _, caption)| caption.as_deref())
            .collect();
        assert_eq!(captions, vec![None, Some("as of Wed 20:13")]);
        // Split on whichever lead the terminal's look draws for Codex: its
        // mark in colour, its name under NO_COLOR.
        let line = render(&path);
        let lead = if look().no_color {
            blocks[1].short_name.clone()
        } else {
            blocks[1].glyph.clone()
        };
        let codex = line.split(lead.as_str()).nth(1).expect("the Codex block");
        assert!(codex.contains("as of Wed 20:13"), "{line}");
        assert!(!codex.contains("#[fg=#ff"), "{line}");
        assert!(!line.contains("stale"), "{line}");
    }

    /// An account that can't be used (2026-12-03): its segments are its
    /// last levels SPENT — critical, nothing forecast, never "old" — and
    /// its label rides on its last segment; the other accounts untouched.
    #[test]
    fn a_blocked_account_reads_spent_with_its_label() {
        let path = std::path::PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("../Tests/UsageCoreTests/Fixtures/digest/live-state-v1-harnesses.json");
        let mut object: serde_json::Value =
            serde_json::from_slice(&std::fs::read(&path).expect("golden")).expect("json");
        let profile = object["menuBarCells"][0]["profile"]
            .as_str()
            .expect("a cell")
            .to_owned();
        for candidate in object["profiles"].as_array_mut().expect("profiles") {
            if candidate["id"] == profile.as_str() {
                candidate["engine"]["error"] = serde_json::json!({
                    "code": "paymentLapsed", "text": "Payment due",
                });
            }
        }
        let state: LiveState = serde_json::from_value(object).expect("decodes");
        assert_eq!(state.account_standing(&profile), Some("Payment due"));
        let blocks = blocks(&state);
        let labelled: Vec<_> = blocks
            .iter()
            .flat_map(|block| block.segments.iter())
            .filter(|(_, _, caption)| caption.as_deref() == Some("Payment due"))
            .collect();
        assert_eq!(
            labelled.len(),
            1,
            "the label rides once, on the last segment"
        );
        let cell_segments = state.menu_bar_cells.as_ref().expect("cells")[0]
            .segments
            .len();
        let spent: Vec<_> = blocks
            .iter()
            .flat_map(|block| block.segments.iter())
            .filter(|(segment, old, _)| {
                segment.level == "critical" && segment.risk.is_none() && !old
            })
            .collect();
        assert!(spent.len() >= cell_segments, "{spent:?}");
    }

    /// The dot and its number count every shown agent's, whoever is in
    /// focus, and a hidden agent's never.
    #[test]
    fn the_dot_counts_every_shown_agents_notices() {
        use crate::notices::tests::{codex_in_focus, put};
        let file = std::env::temp_dir().join(format!("usage-line-{}.json", std::process::id()));
        let line = |digest: &serde_json::Value| {
            std::fs::write(&file, digest.to_string()).unwrap();
            render(&file)
        };
        let mut digest = codex_in_focus();
        assert!(line(&digest).ends_with(" ●1"), "{}", line(&digest));
        put(&mut digest, "claude", &[]);
        assert!(!line(&digest).contains('●'), "{}", line(&digest));
        let _ = std::fs::remove_file(&file);
    }
}
