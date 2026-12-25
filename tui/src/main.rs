//! usage-tui: a full-screen terminal face for the metering engine — reads
//! the live-state digest, computes nothing, fetches nothing, writes
//! nothing itself, holds no credential (docs/DAEMON.md). The one thing it
//! may start: finding no engine at all, it spawns the app's own
//! `usaged ensure` so the engine registers itself — the installer applies
//! the user's sticky opt-out, so policy stays in one place. Sized for a
//! tmux pane:
//! the layout re-plans itself from the pane's shape on every draw, and the
//! mouse is first-class (hover readouts, click-to-drill, wheel paging).

mod activity;
mod digest;
mod layout;
mod meter;
mod notices;
mod outline;
mod socket;
mod state;
mod status;
mod surfaces;
mod ui;

use ratatui::crossterm::event::{
    self, DisableMouseCapture, EnableMouseCapture, Event, KeyCode, KeyEventKind, MouseButton,
    MouseEventKind,
};
use ratatui::crossterm::execute;
use ratatui::{Terminal, backend::Backend};
use state::{App, FocusAnswer, FocusAsk, Freshness, Hit, Surface};
use std::path::PathBuf;
use std::sync::mpsc;
use std::time::{Duration, Instant};
use time::{OffsetDateTime, UtcOffset};

/// What a socket or installer thread hands back to the loop.
enum Echo {
    /// A line for the footer's echo.
    Notice(String),
    /// What `X` did.
    Dismissed(String),
    /// The engine's answer to the focus request on the wire: the loop sends
    /// the person's newer ask, or waits for the digest to show this one.
    Focus(FocusAnswer),
}

fn support_root() -> PathBuf {
    let home = std::env::var_os("HOME")
        .map(PathBuf::from)
        .unwrap_or_default();
    home.join("Library/Application Support/io.github.avihut.AgentUsage")
}

/// The engine installed beside this program (the command line package puts
/// all its tools in one directory), symlinks resolved: `PATH` names a link.
fn packaged_usaged(executable: Option<PathBuf>) -> Option<PathBuf> {
    let binary = executable?.canonicalize().ok()?.with_file_name("usaged");
    binary.exists().then_some(binary)
}

/// The usaged binary: the one beside this program, else the one embedded in
/// AgentUsage.app — the standard install spots first, then Spotlight's
/// LaunchServices view for unusual homes.
fn find_usaged() -> Option<PathBuf> {
    if let Some(binary) = packaged_usaged(std::env::current_exe().ok()) {
        return Some(binary);
    }
    let home = std::env::var_os("HOME")
        .map(PathBuf::from)
        .unwrap_or_default();
    let candidates = [
        home.join("Applications/AgentUsage.app"),
        PathBuf::from("/Applications/AgentUsage.app"),
    ];
    for app in candidates {
        let binary = app.join("Contents/MacOS/usaged");
        if binary.exists() {
            return Some(binary);
        }
    }
    let found = std::process::Command::new("/usr/bin/mdfind")
        .arg("kMDItemCFBundleIdentifier == 'io.github.avihut.AgentUsage'")
        .output()
        .ok()?;
    String::from_utf8_lossy(&found.stdout)
        .lines()
        .map(|line| PathBuf::from(line).join("Contents/MacOS/usaged"))
        .find(|binary| binary.exists())
}

/// No engine anywhere? Ask usaged to register itself with launchd (spec
/// §10 re-amendment: the UI entry points auto-install). The verb honors
/// the user's sticky opt-out, so this is an idempotent nudge, not a
/// policy decision — and the TUI itself still writes nothing: the
/// engine's own installer does. Once per TUI run, off-thread.
fn ensure_engine(reply_tx: &mpsc::Sender<Echo>) {
    let tx = reply_tx.clone();
    std::thread::spawn(move || {
        let reply = match find_usaged() {
            None => {
                "no engine on this Mac — install agent-usage or build the app (README: Install)"
                    .to_owned()
            }
            Some(binary) => match std::process::Command::new(&binary).arg("ensure").output() {
                Ok(output) => String::from_utf8_lossy(&output.stderr)
                    .lines()
                    .rev()
                    .find(|line| !line.trim().is_empty())
                    .unwrap_or("usaged ensure ran")
                    .trim_start_matches("[usaged] ")
                    .to_owned(),
                Err(error) => format!("usaged ensure failed: {error}"),
            },
        };
        let _ = tx.send(Echo::Notice(reply));
    });
}

/// What a run reads and which engine, if any, it may talk to.
#[derive(Debug, PartialEq, Eq)]
struct Args {
    digest: PathBuf,
    /// None: the pane dials no engine at all.
    socket: Option<PathBuf>,
    /// Whether finding no engine may run `usaged ensure`.
    may_ensure: bool,
    /// `--status`: print the tmux line and leave.
    status: bool,
}

/// An explicit `--digest` names a file no engine is known to have written —
/// a demo, a capture, a fixture — so, as `usage-cli --digest` asks no
/// engine, the pane neither runs `usaged ensure` (a demo that ages past the
/// heartbeat horizon reads as offline, and an ensure could repoint the
/// person's launch agent) nor sends a single command, the automatic
/// "seen" marks included, unless `--socket` names one deliberately.
///
/// Every option counts, wherever it stands: `--status` once ended the reading,
/// and a `--digest` after it was dropped without a word.
fn parse_args(args: impl Iterator<Item = String>) -> Result<Args, String> {
    let mut digest = None;
    let mut socket = None;
    let mut status = false;
    let mut args = args;
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--digest" => {
                digest = Some(
                    args.next()
                        .map(PathBuf::from)
                        .ok_or("--digest needs a path")?,
                );
            }
            "--socket" => {
                socket = Some(
                    args.next()
                        .map(PathBuf::from)
                        .ok_or("--socket needs a path")?,
                );
            }
            "--status" => status = true,
            "--version" | "-V" => {
                return Err(concat!("usage-tui ", env!("AGENT_USAGE_VERSION")).to_owned());
            }
            "--help" | "-h" => {
                return Err(concat!(
                    "usage-tui — terminal dashboard for the usage engine\n\n",
                    "  --digest <path>   read this live-state.json (default: app support);\n",
                    "                    talks to no engine unless --socket is given too\n",
                    "  --socket <path>   control socket for commands (default: app support)\n",
                    "  --status          print one tmux status line and exit\n",
                    "  --version         print the version and exit\n",
                    "\nkeys: q quit · r refresh · arrows move the cursor, enter opens · 1-3 meters · [ ] page\n",
                    "      v span · c cost · u agents · p pace · a/A account/auto · s/z span+zoom on a meter\n",
                    "      n/x/X notices · o saved resets off · esc back · ? help"
                )
                .to_owned());
            }
            other => return Err(format!("unknown argument '{other}' (try --help)")),
        }
    }
    let explicit = digest.is_some();
    Ok(Args {
        digest: digest.unwrap_or_else(|| support_root().join("live-state.json")),
        // One tmux-format line and out — no terminal takeover, no engine.
        socket: if status {
            None
        } else if explicit {
            socket
        } else {
            Some(socket.unwrap_or_else(|| support_root().join("control.sock")))
        },
        may_ensure: !explicit && !status,
        status,
    })
}

fn main() {
    let args = match parse_args(std::env::args().skip(1)) {
        Ok(args) => args,
        // Asked for, not a mistake: `--help` and `--version` are the answer.
        Err(message) if message.starts_with("usage-tui") => {
            println!("{message}");
            std::process::exit(0);
        }
        Err(message) => {
            eprintln!("{message}");
            std::process::exit(2);
        }
    };
    if args.status {
        println!("{}", status::render(&args.digest));
        std::process::exit(0);
    }
    // Capture the local offset while still single-threaded (the `time`
    // crate refuses afterwards, soundly); clocks fall back to UTC.
    let local_offset = UtcOffset::current_local_offset().unwrap_or(UtcOffset::UTC);

    // Restore the terminal on panic BEFORE the default hook prints, so the
    // message lands on a working screen (works under panic=abort too).
    let default_hook = std::panic::take_hook();
    std::panic::set_hook(Box::new(move |info| {
        let _ = execute!(std::io::stdout(), DisableMouseCapture);
        ratatui::restore();
        default_hook(info);
    }));

    let terminal = ratatui::init();
    let _ = execute!(std::io::stdout(), EnableMouseCapture);
    let mut app = App::new(args.digest, args.socket, local_offset);
    app.environment = std::env::vars_os()
        .map(|(name, _)| name.to_string_lossy().into_owned())
        .collect();
    let result = run(terminal, &mut app, args.may_ensure);
    let _ = execute!(std::io::stdout(), DisableMouseCapture);
    ratatui::restore();
    // The key that left the pane counts too. Told only now: an engine that
    // doesn't answer mustn't hold the terminal.
    if !app.pending_shown.is_empty() {
        let _ = socket::notices_shown(app.socket_path.as_deref(), &app.pending_shown);
    }
    if let Err(error) = result {
        eprintln!("usage-tui: {error}");
        std::process::exit(1);
    }
}

fn run(
    mut terminal: ratatui::DefaultTerminal,
    app: &mut App,
    may_ensure: bool,
) -> std::io::Result<()> {
    let (reply_tx, reply_rx) = mpsc::channel::<Echo>();
    let mut last_draw = Instant::now() - Duration::from_secs(1);
    let mut last_stat = Instant::now() - Duration::from_secs(1);
    let mut seen_sent = std::collections::HashSet::<String>::new();

    if may_ensure && app.freshness(OffsetDateTime::now_utc()) == Freshness::EngineOffline {
        app.notice = Some("no engine running — asking usaged to set itself up…".into());
        ensure_engine(&reply_tx);
    }

    while !app.quit {
        let mut dirty = false;

        // The digest's mtime is the update signal (design §7).
        if last_stat.elapsed() >= Duration::from_millis(500) {
            last_stat = Instant::now();
            if app.poll_digest() {
                dirty = true;
            }
        }
        if let Some(id) = app.pending_dismiss.take() {
            dismiss_notice(app, id, &reply_tx);
            dirty = true;
        }
        if let Some(ask) = app.pending_focus.take() {
            request_focus(app, ask, &reply_tx);
            dirty = true;
        }
        let shown = std::mem::take(&mut app.pending_shown);
        if !shown.is_empty() {
            let socket_path = app.socket_path.clone();
            std::thread::spawn(move || {
                let _ = socket::notices_shown(socket_path.as_deref(), &shown);
            });
        }
        while let Ok(echo) = reply_rx.try_recv() {
            match echo {
                Echo::Notice(reply) => app.notice = Some(reply),
                Echo::Dismissed(answer) => {
                    app.notice = Some(answer);
                    app.dismissed_at = Some(Instant::now());
                }
                Echo::Focus(answer) => {
                    if let Some(next) = app.focus_answered(answer, Instant::now()) {
                        send_focus(app, next, &reply_tx);
                    }
                }
            }
            dirty = true;
        }
        if app.focus_tick(Instant::now()) {
            dirty = true;
        }
        // A 1s tick redraws clocks and countdowns even when nothing moved.
        if dirty || last_draw.elapsed() >= Duration::from_secs(1) {
            draw(&mut terminal, app, OffsetDateTime::now_utc)?;
            last_draw = Instant::now();
        }

        if !event::poll(Duration::from_millis(100))? {
            continue;
        }
        let mut redraw = true;
        let event = event::read()?;
        // Before the event changes what is on screen.
        if is_somebody(&event) {
            mark_seen(app, &mut seen_sent);
        }
        match event {
            Event::Key(key) if key.kind == KeyEventKind::Press => {
                handle_key(app, key.code, &reply_tx);
            }
            Event::Mouse(mouse) => match mouse.kind {
                MouseEventKind::Moved => redraw = point(app, mouse.column, mouse.row),
                MouseEventKind::Down(MouseButton::Left) => {
                    let hit = app.hits.at(mouse.column, mouse.row).cloned();
                    if let Some(hit) = hit {
                        activate(app, hit);
                    }
                }
                MouseEventKind::ScrollUp => scroll(app, -1),
                MouseEventKind::ScrollDown => scroll(app, 1),
                _ => redraw = false,
            },
            Event::Resize(..) => {}
            _ => redraw = false,
        }
        if redraw {
            draw(&mut terminal, app, OffsetDateTime::now_utc)?;
            last_draw = Instant::now();
        }
    }
    Ok(())
}

/// The mouse moved. Repaint only when the hover target actually changed —
/// waving it over dead space costs nothing.
fn point(app: &mut App, column: u16, row: u16) -> bool {
    app.pointer = Some((column, row));
    app.aimed();
    let was_keyboard = app.keyboard_mode;
    app.keyboard_mode = false;
    let target = app.hits.at(column, row).cloned();
    was_keyboard || target != app.hover_hit
}

/// Draws the pane. After `n` on a chart that filled it, twice: only the
/// dashboard on screen says which row is the first, if it has room for one.
fn draw<B: Backend>(
    terminal: &mut Terminal<B>,
    app: &mut App,
    clock: impl Fn() -> OffsetDateTime,
) -> Result<(), B::Error> {
    draw_frame(terminal, app, &clock)?;
    if std::mem::take(&mut app.to_first_notice) {
        // The one at the top is the first, and `x` is for it: no row gets the
        // cursor.
        if app.resets_drawn.is_some() {
            app.notice = Some(AT_THE_TOP.into());
        } else {
            first_notice(app);
        }
        // Nobody could read the frame before, so the time starts again.
        app.resets_drawn = None;
        draw_frame(terminal, app, &clock)?;
    }
    Ok(())
}

/// The notice about saved resets can be read once the frame is written, and a
/// terminal can take its time.
fn draw_frame<B: Backend>(
    terminal: &mut Terminal<B>,
    app: &mut App,
    clock: impl Fn() -> OffsetDateTime,
) -> Result<(), B::Error> {
    let begun = clock();
    terminal.draw(|frame| ui::render(frame, app, begun))?;
    if let Some(drawn) = &mut app.resets_drawn
        && drawn.since == begun
    {
        drawn.since = clock();
    }
    Ok(())
}

const AT_THE_TOP: &str = "at the top: o turn off, x OK";

fn handle_key(app: &mut App, code: KeyCode, reply_tx: &mpsc::Sender<Echo>) {
    app.shown_by_key(OffsetDateTime::now_utc());
    match code {
        KeyCode::Char('q') => app.quit = true,
        KeyCode::Esc | KeyCode::Backspace => {
            if app.show_help {
                app.show_help = false;
            } else if app.keyboard_mode && app.focus_hit.is_some() {
                // Dismiss the visible keyboard cursor before anything else.
                app.focus_hit = None;
            } else if app.scrub.is_some() {
                app.scrub = None;
            } else if app.surface != Surface::Dashboard {
                app.surface = Surface::Dashboard;
            } else {
                app.quit = true;
            }
        }
        KeyCode::Enter | KeyCode::Char(' ') => {
            if let Some(hit) = app.hover_hit.clone() {
                activate(app, hit);
            }
        }
        KeyCode::Char('?') => app.show_help = !app.show_help,
        KeyCode::Char('r')
        | KeyCode::Char('p')
        | KeyCode::Char('a')
        | KeyCode::Char('A')
        | KeyCode::Char('X')
            if no_engine(app) => {}
        KeyCode::Char('r') => {
            let socket_path = app.socket_path.clone();
            let tx = reply_tx.clone();
            app.notice = Some("refreshing…".into());
            std::thread::spawn(move || {
                let reply = match socket::refresh(socket_path.as_deref()) {
                    Some(reply) => reply.message.unwrap_or_else(|| {
                        if reply.ok {
                            "ok".into()
                        } else {
                            "refused".into()
                        }
                    }),
                    None => "engine socket not listening".into(),
                };
                let _ = tx.send(Echo::Notice(reply));
            });
        }
        // The panel's quick pace picks, as one cycling key. The engine
        // persists the choice exactly as the ⋯ menu's does — a pane and a
        // menu asking for the same thing must mean the same thing.
        KeyCode::Char('p') => {
            let Some(seconds) = app
                .digest
                .as_ref()
                .map(|digest| state::next_pace(digest.engine.active_interval_seconds))
            else {
                return;
            };
            let socket_path = app.socket_path.clone();
            let tx = reply_tx.clone();
            app.notice = Some(format!("pace → {}m…", seconds / 60));
            std::thread::spawn(move || {
                let reply = match socket::set_interval(socket_path.as_deref(), seconds) {
                    Some(reply) => reply.message.unwrap_or_else(|| {
                        if reply.ok {
                            "ok".into()
                        } else {
                            "refused".into()
                        }
                    }),
                    None => "engine socket not listening".into(),
                };
                let _ = tx.send(Echo::Notice(reply));
            });
        }
        // The panel's account strip, as two keys: `a` pins focus on the
        // next account, `A` hands it back to activity (the strip's Auto).
        // Focus is the engine's, shared with the menu bar. Auto is its own
        // key because what activity picks is often the account just left,
        // and inside one cycle that would read as a press that did nothing.
        KeyCode::Char('a') => match app.next_focus() {
            Some(key) => request_focus(app, FocusAsk::Pin(key), reply_tx),
            None => app.notice = Some("no other account to focus".into()),
        },
        KeyCode::Char('A') => request_focus(app, FocusAsk::Auto, reply_tx),
        KeyCode::Char(digit @ '1'..='4') => {
            if let Some(digest) = &app.digest
                && let Some(index) = surfaces::meter_index_matching(&digest.meters, digit)
            {
                app.open_meter(index);
            }
        }
        KeyCode::Tab => {
            if let (Surface::Meter(name), Some(digest)) = (&app.surface, &app.digest)
                && !digest.meters.is_empty()
            {
                let next = name.place(&digest.meters).map_or(0, |place| place + 1);
                app.open_meter(next % digest.meters.len());
            }
        }
        KeyCode::Char('[') => page_heatmap(app, 1),
        KeyCode::Char(']') => page_heatmap(app, -1),
        // Notifications: `n` parks the cursor on the first row, `x`
        // dismisses the focused one, `X` every one on screen. The engine owns
        // the ledger — the pane only asks, and the next digest shows.
        KeyCode::Char('n') if notices_are_behind(app) => {
            app.surface = Surface::Dashboard;
            app.scrub = None;
            app.to_first_notice = true;
        }
        KeyCode::Char('n') => first_notice(app),
        KeyCode::Char('o') if app.resets_drawn.is_some() => resets_off(app, reply_tx),
        // As long as the notice says "x OK", that is what `x` does, wherever
        // the pointer or the cursor rests.
        KeyCode::Char('x') if app.resets_drawn.is_some() => resets_ok(app, reply_tx),
        KeyCode::Char('x') => match app.hover_hit.clone() {
            Some(Hit::Notice(id) | Hit::NoticeDismiss(id)) if !app.x_needs_aim => {
                dismiss_notice(app, id, reply_tx)
            }
            _ => app.notice = Some("focus a notification first (n)".into()),
        },
        KeyCode::Char('X') => dismiss_drawn(app, reply_tx),
        // The app's activity pills and Tokens/Cost picker, as keys. Pages
        // don't translate between window sizes, so a period switch lands
        // on the current window — the app resets its pager the same way.
        KeyCode::Char('v') => {
            app.period = app.period.next();
            app.heat_page = 0;
        }
        KeyCode::Char('c') => app.dimension = app.dimension.toggled(),
        KeyCode::Char('u') => app.toggle_scope(),
        // The meter popover's span picker and its frame dropdown, as two
        // keys. Both are meter-surface grammar: on the dashboard they say
        // so rather than silently doing nothing.
        KeyCode::Char('s') => meter_span(app, false),
        KeyCode::Char('z') => meter_span(app, true),
        // Horizontal arrows keep each detail surface's own grammar
        // (scrub samples, step days); everywhere else all four arrows
        // drive the keyboard cursor across the hit map.
        KeyCode::Left => match app.surface {
            Surface::Dashboard => focus_move(app, -1, 0),
            _ => step(app, 1),
        },
        KeyCode::Right => match app.surface {
            Surface::Dashboard => focus_move(app, 1, 0),
            _ => step(app, -1),
        },
        KeyCode::Up => focus_move(app, 0, -1),
        KeyCode::Down => focus_move(app, 0, 1),
        _ => {}
    }
}

/// Move the keyboard cursor spatially over LAST frame's hit map — the
/// same geometry mouse hover resolves against. At an edge the cursor
/// stays put rather than wrapping.
fn focus_move(app: &mut App, dx: i32, dy: i32) {
    app.keyboard_mode = true;
    let origin = app.focus_hit.as_ref().and_then(|hit| app.hits.rect_of(hit));
    if let Some(next) = app.hits.spatial_next(origin, dx, dy) {
        app.focus_hit = Some(next);
        app.aimed();
    }
}

/// `s` swaps the open meter's span (history ↔ its limit window); `z` zooms
/// the history frame in. Zooming out of the Current span means leaving it,
/// so `z` there drops to history first — every press changes the view.
fn meter_span(app: &mut App, zoom: bool) {
    let Surface::Meter(name) = &app.surface else {
        app.notice = Some("open a meter first (1-3 or click one)".into());
        return;
    };
    let Some(meter) = app.digest.as_ref().and_then(|d| name.find(&d.meters)) else {
        return;
    };
    let (span, rung) = app.meter_view(meter);
    let now = OffsetDateTime::now_utc();
    let rungs = meter::ladder(meter);
    let next = if zoom {
        match span {
            meter::Span::Current => (meter::Span::History, rung.min(rungs.len() - 1)),
            // Zoom IN: each press tightens the frame, wrapping back out at
            // the end. Stepping the other way would make the first press on
            // every meter jump to the tightest rung — the least useful one,
            // and on a coarsely-sampled weekly meter a near-empty plot.
            meter::Span::History => (
                span,
                rung.min(rungs.len() - 1)
                    .checked_sub(1)
                    .unwrap_or(rungs.len() - 1),
            ),
        }
    } else if span == meter::Span::History && !meter::window_available(meter, now) {
        // No live reset means no window to show — the app hides the
        // picker in exactly this case, so say why instead of no-op'ing.
        app.notice = Some("no live reset — this meter has only a history span".into());
        return;
    } else {
        (span.toggled(), rung)
    };
    app.meter_span.insert(meter.label.clone(), next);
    app.notice = Some(format!(
        "span {}",
        meter::view(meter, next.0, next.1, now).label
    ));
    app.scrub = None;
}

/// ←/→ mean "one step into the past/future" for whichever surface is open:
/// scrub samples on a meter chart, calendar days on a day drill.
fn step(app: &mut App, direction: i64) {
    match &app.surface {
        Surface::Meter(name) => {
            // Bound by the VISIBLE points, not the whole published series:
            // the cursor must never sit on a sample the span isn't drawing.
            let len = app
                .digest
                .as_ref()
                .and_then(|d| name.find(&d.meters))
                .map(|m| {
                    let (span, rung) = app.meter_view(m);
                    meter::view(m, span, rung, OffsetDateTime::now_utc())
                        .points
                        .len()
                })
                .unwrap_or(0);
            if len == 0 {
                return;
            }
            let current = app.scrub.unwrap_or(0) as i64;
            let moved = (current + direction).clamp(0, len as i64 - 1);
            app.scrub = Some(moved as usize);
        }
        Surface::Day(day_key) => {
            if let Some(moved) = surfaces::neighbor_day(day_key, -direction) {
                app.surface = Surface::Day(moved);
            }
        }
        Surface::Dashboard => {}
    }
}

/// The reply's one word for the pane's echo line.
fn reply_word(reply: Option<socket::Reply>) -> String {
    match reply {
        Some(reply) => reply.message.unwrap_or_else(|| {
            if reply.ok {
                "ok".into()
            } else {
                "refused".into()
            }
        }),
        None => "engine socket not listening".into(),
    }
}

/// A pane reading a `--digest` file has no engine to ask: a key that would
/// send a command says so instead of pretending it was sent.
fn no_engine(app: &mut App) -> bool {
    if app.socket_path.is_some() {
        return false;
    }
    app.notice = Some("no engine — this pane reads a --digest file".into());
    true
}

fn dismiss_notice(app: &mut App, id: String, reply_tx: &mpsc::Sender<Echo>) {
    if no_engine(app) {
        return;
    }
    // The cursor can stand on the last frame's row, under a chart opened since.
    if !app.drawn_notices.contains(&id) {
        app.notice = Some("focus a notification first (n)".into());
        return;
    }
    let socket_path = app.socket_path.clone();
    let tx = reply_tx.clone();
    app.notice = Some("dismissing…".into());
    // The cursor's target is about to vanish; drop it rather than ghost it.
    app.focus_hit = None;
    std::thread::spawn(move || {
        let _ = tx.send(Echo::Notice(reply_word(socket::dismiss_notice(
            socket_path.as_deref(),
            &id,
        ))));
    });
}

/// `X`: every notice on screen that can go, one by one. The engine's own
/// "dismiss all" would also take those this pane had no room for.
fn dismiss_drawn(app: &mut App, reply_tx: &mpsc::Sender<Echo>) {
    // A held key repeats, and would take the next rows as they come up.
    let last = app.dismissed_at.replace(Instant::now());
    if last.is_some_and(|at| at.elapsed() < Duration::from_secs(1)) {
        return;
    }
    let Some(digest) = &app.digest else { return };
    let all = notices::pending(digest);
    let (listed, pending) = (all.listed(), all.count());
    let drawn: Vec<_> = listed
        .iter()
        .filter(|notice| app.drawn_notices.contains(&notice.card.id))
        .collect();
    let ids: Vec<String> = drawn
        .iter()
        .filter(|notice| notice.card.dismissable)
        .map(|notice| notice.card.id.clone())
        .collect();
    if ids.is_empty() {
        app.notice = Some(if drawn.is_empty() {
            none_drawn(app)
        } else {
            "can't be dismissed yet".into()
        });
        return;
    }
    let socket_path = app.socket_path.clone();
    let tx = reply_tx.clone();
    app.notice = Some("dismissing…".into());
    app.focus_hit = None;
    std::thread::spawn(move || {
        let mut gone = 0;
        let mut last = None;
        for id in &ids {
            last = socket::dismiss_notice(socket_path.as_deref(), id);
            match &last {
                Some(reply) => gone += usize::from(reply.ok),
                None => break,
            }
        }
        let word = match pending - gone {
            _ if gone == 0 => reply_word(last),
            0 => format!("dismissed {gone}"),
            left => format!("dismissed {gone}, {left} still pending"),
        };
        let _ = tx.send(Echo::Dismissed(word));
    });
}

/// A chart fills the pane, so there is no dashboard beside it.
fn fills_pane(app: &App) -> bool {
    app.hits.find(|hit| matches!(hit, Hit::Back)).is_some()
}

/// Whether `n` leaves the chart. Beside one the list is on screen, but never
/// the notice that saved resets are on. Once that was shown the rows go first.
fn notices_are_behind(app: &App) -> bool {
    let Some(digest) = &app.digest else {
        return false;
    };
    let pending = notices::pending(digest);
    let rows = pending.listed().len();
    let is_behind = pending.unshown() > 0
        || rows > 0 && fills_pane(app)
        || rows == 0 && !notices::saved_resets(digest).is_empty();
    app.surface != Surface::Dashboard && is_behind
}

/// The cursor to the first notice on screen, or a word on where they are.
fn first_notice(app: &mut App) {
    if let Some(first) = app.hits.find(|hit| matches!(hit, Hit::Notice(_))) {
        app.keyboard_mode = true;
        app.focus_hit = Some(first);
        app.aimed();
        // The row is chosen, and `x` is still the notice's.
        if app.resets_drawn.is_some() {
            app.notice = Some(AT_THE_TOP.into());
        }
    } else {
        app.notice = Some(none_drawn(app));
    }
}

/// Why a screen lists no notice to go to or to dismiss, short enough for the
/// narrowest footer. A chart that fills the pane has no footer: its answer is
/// read back on the dashboard, which may list them all.
fn none_drawn(app: &App) -> String {
    let Some(digest) = &app.digest else {
        return "no notifications pending".into();
    };
    let pending = notices::pending(digest);
    let all = pending.count();
    match pending.listed().len() {
        _ if all > 0 && fills_pane(app) => {
            format!("{}, none on the chart", ui::counted(all, "notice"))
        }
        // The notice that saved resets are on is no row to go to.
        0 if app.resets_drawn.is_some() => AT_THE_TOP.into(),
        0 if !notices::saved_resets(digest).is_empty() => "read it: agent-usage resets".into(),
        0 => "no notifications pending".into(),
        listed => format!("{listed} more: agent-usage notices"),
    }
}

/// `o`: off for every account the notice is about. Without an engine the
/// command can still do it.
fn resets_off(app: &mut App, reply_tx: &mpsc::Sender<Echo>) {
    if no_engine(app) {
        return;
    }
    let Some(drawn) = app.resets_drawn.clone() else {
        return;
    };
    app.x_needs_aim = true;
    app.pending_shown.clear();
    app.notice = Some("turning off…".into());
    let socket_path = app.socket_path.clone();
    let tx = reply_tx.clone();
    std::thread::spawn(move || {
        let is_off = |notice: &state::ResetsNotice| {
            socket::saved_resets_off(socket_path.as_deref(), &notice.owner)
                .is_some_and(|reply| reply.ok)
        };
        // Every one of them is asked, whatever became of the one before.
        let failed = drawn
            .notices
            .iter()
            .filter(|notice| !is_off(notice))
            .count();
        let said = match failed {
            0 => "saved resets are off",
            _ if failed < drawn.notices.len() => {
                "not turned off for all. Run: agent-usage resets off"
            }
            _ => "not turned off. Run: agent-usage resets off",
        };
        let _ = tx.send(Echo::Notice(said.into()));
    });
}

/// `x`: read and gone, if there was time to read it.
fn resets_ok(app: &mut App, reply_tx: &mpsc::Sender<Echo>) {
    if no_engine(app) {
        return;
    }
    let Some(drawn) = app.resets_drawn.clone() else {
        return;
    };
    let is_seen = drawn.notices.iter().all(|notice| notice.seen);
    if !is_seen && !app.may_answer_resets(OffsetDateTime::now_utc()) {
        let why = if app.is_agents_shell() {
            "an agent started this shell. In your own, run: agent-usage resets"
        } else {
            "read the notice first, then x"
        };
        app.notice = Some(why.into());
        return;
    }
    app.x_needs_aim = true;
    // Sent here instead: it can't be dismissed before it was shown.
    let shown = std::mem::take(&mut app.pending_shown);
    let socket_path = app.socket_path.clone();
    let tx = reply_tx.clone();
    std::thread::spawn(move || {
        let path = socket_path.as_deref();
        if !shown.is_empty() {
            let _ = socket::notices_shown(path, &shown);
        }
        let mut reply = None;
        for notice in &drawn.notices {
            reply = socket::dismiss_notice(path, &notice.id);
        }
        let _ = tx.send(Echo::Notice(reply_word(reply)));
    });
}

/// Ask for a focus switch; the request goes out now unless one already is.
fn request_focus(app: &mut App, ask: FocusAsk, reply_tx: &mpsc::Sender<Echo>) {
    if no_engine(app) {
        return;
    }
    if let Some(send) = app.ask_focus(ask) {
        send_focus(app, send, reply_tx);
    }
}

fn send_focus(app: &App, ask: FocusAsk, reply_tx: &mpsc::Sender<Echo>) {
    let socket_path = app.socket_path.clone();
    let tx = reply_tx.clone();
    std::thread::spawn(move || {
        let answer = match socket::focus_profile(socket_path.as_deref(), ask.key()) {
            Ok(reply) if reply.ok => FocusAnswer::Accepted,
            Ok(reply) => FocusAnswer::Refused(reply_word(Some(reply))),
            Err(socket::Silence::NotListening) => FocusAnswer::Refused(reply_word(None)),
            Err(socket::Silence::NoAnswer) => FocusAnswer::Unanswered,
        };
        let _ = tx.send(Echo::Focus(answer));
    });
}

/// Somebody is at the pane. It can run for days with nobody there, so
/// drawing a notice alone doesn't make it seen.
fn is_somebody(event: &Event) -> bool {
    matches!(event, Event::Key(_) | Event::Mouse(_))
}

/// Every notice on screen gets marked seen ONCE per run — the app's panel
/// does the same on open. Seen is not dismissed.
fn mark_seen(app: &App, sent: &mut std::collections::HashSet<String>) {
    let Some(digest) = &app.digest else { return };
    let ids: Vec<String> = notices::pending(digest)
        .items
        .iter()
        .map(|notice| notice.card)
        .filter(|card| {
            !card.seen && app.drawn_notices.contains(&card.id) && !sent.contains(&card.id)
        })
        .map(|card| card.id.clone())
        .collect();
    if ids.is_empty() {
        return;
    }
    sent.extend(ids.iter().cloned());
    let socket_path = app.socket_path.clone();
    std::thread::spawn(move || {
        let _ = socket::mark_notices_seen(socket_path.as_deref(), &ids);
    });
}

fn page_heatmap(app: &mut App, direction: i64) {
    let moved = app.heat_page as i64 + direction;
    app.heat_page = moved.max(0) as usize;
}

fn scroll(app: &mut App, direction: i64) {
    match &app.surface {
        // Wheel over an open meter scrubs; over the dashboard it pages the
        // heatmap (design §7's wheel grammar).
        Surface::Meter(_) => step(app, direction),
        _ => page_heatmap(app, direction),
    }
}

fn activate(app: &mut App, hit: Hit) {
    match hit {
        Hit::Meter(index) => app.open_meter(index),
        Hit::HeatDay(day_key) => app.surface = Surface::Day(day_key),
        Hit::PageEarlier => page_heatmap(app, 1),
        Hit::PageLater => page_heatmap(app, -1),
        Hit::Back => {
            app.surface = Surface::Dashboard;
            app.scrub = None;
        }
        Hit::ModelRow(_) => {}
        // The row itself is a focus target for `x`; the × cell acts.
        Hit::Notice(_) => {}
        Hit::NoticeDismiss(id) => {
            // Enter/click on × — routed through the same path as `x`, but
            // activate() has no reply channel, so the request rides a
            // deferred flag the loop drains.
            app.pending_dismiss = Some(id);
        }
        // Another harness's mark in the header: the menu bar's click on a
        // mark, deferred the same way.
        Hit::Account(key) => app.pending_focus = Some(FocusAsk::Pin(key)),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn parsed(args: &[&str]) -> Args {
        parse_args(args.iter().map(|arg| (*arg).to_owned())).unwrap()
    }

    /// A pane on a `--digest` file has no engine: a key that would send
    /// a command says so; one with a socket named dials it as asked.
    #[test]
    fn engine_keys_in_a_digest_pane_say_there_is_no_engine() {
        let mut app = App::new(
            std::path::PathBuf::from("/nonexistent/live-state.json"),
            None,
            time::UtcOffset::UTC,
        );
        assert!(no_engine(&mut app));
        assert_eq!(
            app.notice.as_deref(),
            Some("no engine — this pane reads a --digest file")
        );
        app.socket_path = Some(std::path::PathBuf::from("/nonexistent/control.sock"));
        app.notice = None;
        assert!(!no_engine(&mut app));
        assert!(app.notice.is_none());
    }

    /// The screen's rows after a redraw as the loop does it.
    fn draw_in(app: &mut App, width: u16, height: u16) -> Vec<String> {
        let backend = ratatui::backend::TestBackend::new(width, height);
        let mut terminal = Terminal::new(backend).unwrap();
        draw(&mut terminal, app, || notices::tests::NOW).unwrap();
        let buffer = terminal.backend().buffer();
        let row = |y| (0..width).map(|x| buffer[(x, y)].symbol()).collect();
        (0..height).map(row).collect()
    }

    /// In a pane too narrow for a chart beside the dashboard.
    fn redraw(app: &mut App) -> Vec<String> {
        draw_in(app, 100, 50)
    }

    /// A pane on this digest, drawn once, with an engine that says yes to
    /// everything and records what it was asked.
    fn asked(digest: &serde_json::Value, act: impl FnOnce(&mut App)) -> Vec<serde_json::Value> {
        use std::io::{BufRead, BufReader, Write};
        static PANE: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);
        let pane = PANE.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        let path = std::env::temp_dir().join(format!("usage-n{}-{pane}.sock", std::process::id()));
        let _ = std::fs::remove_file(&path);
        let listener = std::os::unix::net::UnixListener::bind(&path).unwrap();
        let (told, asked) = mpsc::channel();
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let mut stream = stream.unwrap();
                let mut line = String::new();
                BufReader::new(&stream).read_line(&mut line).unwrap();
                told.send(serde_json::from_str(&line).unwrap()).unwrap();
                stream.write_all(b"{\"ok\":true}\n").unwrap();
            }
        });
        let mut app = App::new(
            std::path::PathBuf::from("/nonexistent/live-state.json"),
            Some(path.clone()),
            time::UtcOffset::UTC,
        );
        app.digest = Some(notices::tests::state(digest));
        redraw(&mut app);
        act(&mut app);
        let mut lines = Vec::new();
        while let Ok(line) = asked.recv_timeout(Duration::from_millis(500)) {
            lines.push(line);
        }
        let _ = std::fs::remove_file(&path);
        lines
    }

    /// Six resets of Claude's behind Codex, of which a pane draws three.
    fn six_resets() -> serde_json::Value {
        let mut digest = notices::tests::codex_in_focus();
        let reset = |n| {
            let id = format!("resetEnding|default|r{n}|{}|24h", 29_680_000 + n);
            notices::tests::notice(&id, "resetEnding", "Ends soon", "2026-09-19T10:00:00Z")
        };
        let resets: Vec<_> = (0..6).map(reset).collect();
        notices::tests::put(&mut digest, "claude", &resets);
        digest
    }

    #[test]
    fn dismissing_all_asks_for_the_drawn_ones_alone() {
        let (tx, rx) = mpsc::channel();
        // The key is held: once is enough.
        let sent = asked(&six_resets(), |app| {
            for _ in 0..3 {
                handle_key(app, KeyCode::Char('X'), &tx);
            }
        });
        let expected: Vec<_> = (0..3)
            .map(|n| {
                let id = format!("resetEnding|default|r{n}|{}|24h", 29_680_000 + n);
                serde_json::json!({ "dismissNotice": { "id": id } })
            })
            .collect();
        assert_eq!(sent, expected);
        let Ok(Echo::Dismissed(said)) = rx.try_recv() else {
            panic!("no answer");
        };
        assert_eq!(said, "dismissed 3, 3 still pending");

        // Nothing drawn can go, so nothing is asked.
        let mut digest = notices::tests::codex_in_focus();
        let outage = notices::tests::ongoing_outage("outage|1", "Slow");
        notices::tests::put(&mut digest, "claude", &[outage]);
        let sent = asked(&digest, |app| {
            handle_key(app, KeyCode::Char('X'), &tx);
            assert_eq!(app.notice.as_deref(), Some("can't be dismissed yet"));
        });
        assert!(sent.is_empty(), "{sent:?}");
    }

    /// Drawn is not seen until somebody is there, and what had no row isn't
    /// seen then either.
    #[test]
    fn only_a_person_makes_a_drawn_notice_seen() {
        use ratatui::crossterm::event::{KeyEvent, KeyModifiers, MouseEvent, MouseEventKind};
        let moved = MouseEvent {
            kind: MouseEventKind::Moved,
            column: 1,
            row: 1,
            modifiers: KeyModifiers::NONE,
        };
        assert!(is_somebody(&Event::Mouse(moved)));
        assert!(is_somebody(&Event::Key(KeyEvent::from(KeyCode::Down))));
        assert!(!is_somebody(&Event::Resize(80, 24)));
        assert!(!is_somebody(&Event::FocusGained));

        let mut sent = std::collections::HashSet::new();
        let lines = asked(&six_resets(), |app| {
            mark_seen(app, &mut sent);
            mark_seen(app, &mut sent);
        });
        assert_eq!(lines.len(), 1, "once a run: {lines:?}");
        let ids = lines[0]["markNoticesSeen"]["ids"].as_array().unwrap();
        assert_eq!(ids.len(), 3);
        assert!(asked(&six_resets(), |_| ()).is_empty());
    }

    #[test]
    fn the_cursors_row_is_dismissed_alone() {
        let (tx, _rx) = mpsc::channel();
        let sent = asked(&six_resets(), |app| {
            handle_key(app, KeyCode::Char('n'), &tx);
            redraw(app);
            handle_key(app, KeyCode::Char('x'), &tx);
        });
        let id = "resetEnding|default|r0|29680000|24h";
        let expected = serde_json::json!({ "dismissNotice": { "id": id } });
        assert_eq!(sent, [expected]);
    }

    /// A chart that fills the pane only counts them. It has no footer either:
    /// the answer is read on the dashboard, beside the rows themselves.
    #[test]
    fn a_chart_marks_none_as_seen_and_dismisses_none() {
        let (tx, _rx) = mpsc::channel();
        for open in CHARTS {
            let sent = asked(&six_resets(), |app| {
                // The cursor is on the first row when the chart opens.
                handle_key(app, KeyCode::Char('n'), &tx);
                redraw(app);
                open(app);
                redraw(app);
                assert!(matches!(app.hover_hit, Some(Hit::Notice(_))));
                handle_key(app, KeyCode::Char('x'), &tx);
                mark_seen(app, &mut std::collections::HashSet::new());
                app.notice = None;
                handle_key(app, KeyCode::Char('X'), &tx);
                let said = app.notice.as_deref();
                assert_eq!(said, Some("6 notices, none on the chart"));
            });
            assert!(sent.is_empty(), "{sent:?}");
        }
        // A dashboard that lists none says where they are.
        let mut app = App::new("/nonexistent/live-state.json".into(), None, UtcOffset::UTC);
        app.digest = Some(notices::tests::state(&six_resets()));
        handle_key(&mut app, KeyCode::Char('n'), &tx);
        let said = app.notice.as_deref();
        assert_eq!(said, Some("6 more: agent-usage notices"));
    }

    const CHARTS: [fn(&mut App); 2] = [
        |app| app.open_meter(0),
        |app| app.surface = Surface::Day("2026-09-19".into()),
    ];

    /// One press: the dashboard is back and the cursor on its first row, so
    /// that `x` right after it takes that one.
    #[test]
    fn n_on_a_chart_goes_to_the_first_notice() {
        let (tx, _rx) = mpsc::channel();
        let first = "resetEnding|default|r0|29680000|24h";
        for open in CHARTS {
            let sent = asked(&six_resets(), |app| {
                open(app);
                app.scrub = Some(1);
                assert!(redraw(app)[0].ends_with("6 notices"));
                handle_key(app, KeyCode::Char('n'), &tx);
                let rows = redraw(app);
                assert!(rows.iter().any(|row| row.starts_with("Notifications")));
                assert_eq!((&app.surface, app.scrub), (&Surface::Dashboard, None));
                assert_eq!(app.hover_hit, Some(Hit::Notice(first.into())));
                assert_eq!(app.notice, None);
                handle_key(app, KeyCode::Char('x'), &tx);
            });
            let expected = serde_json::json!({ "dismissNotice": { "id": first } });
            assert_eq!(sent, [expected]);

            // A dashboard without room for the list says where they are.
            let mut crowded = six_resets();
            crowded["meters"] = vec![crowded["meters"][0].clone(); 5].into();
            let mut app = App::new("/nonexistent/live-state.json".into(), None, UtcOffset::UTC);
            app.digest = Some(notices::tests::state(&crowded));
            open(&mut app);
            draw_in(&mut app, 40, 10);
            handle_key(&mut app, KeyCode::Char('n'), &tx);
            let rows = draw_in(&mut app, 40, 10);
            assert_eq!(app.surface, Surface::Dashboard);
            assert!(app.drawn_notices.is_empty());
            let said = "6 more: agent-usage notices";
            assert!(rows[9].contains(said), "{}", rows[9]);

            // Nothing to go to: the chart stays, an outage or not.
            let mut quiet = notices::tests::codex_in_focus();
            notices::tests::put(&mut quiet, "claude", &[]);
            let mut outage = quiet.clone();
            let own = notices::tests::ongoing_outage("codex:outage|1", "Slow");
            notices::tests::put(&mut outage, "codex", &[own]);
            for digest in [quiet, outage] {
                app.digest = Some(notices::tests::state(&digest));
                open(&mut app);
                let before = redraw(&mut app);
                handle_key(&mut app, KeyCode::Char('n'), &tx);
                assert_eq!(redraw(&mut app), before);
                assert_ne!(app.surface, Surface::Dashboard);
            }
        }
    }

    /// That saved resets are on, unshown, and `count` resets of Claude's.
    fn unshown_beside(count: i64) -> serde_json::Value {
        let mut digest = six_resets();
        let resets = digest["harnesses"][0]["notices"]["items"].take();
        let mut items = resets.as_array().unwrap()[..count as usize].to_vec();
        items.push(notices::tests::saved_resets_on("a", false));
        notices::tests::put(&mut digest, "claude", &items);
        digest
    }

    fn dismissed(id: &str) -> serde_json::Value {
        serde_json::json!({ "dismissNotice": { "id": id } })
    }

    const ROWS: [&str; 2] = [
        "resetEnding|default|r0|29680000|24h",
        "resetEnding|default|r1|29680001|24h",
    ];

    /// The mouse goes to where this is on the screen.
    fn point_at(app: &mut App, hit: &Hit) {
        let rect = app.hits.rect_of(hit).expect("on screen");
        point(app, rect.x, rect.y);
        assert_eq!(app.hits.at(rect.x, rect.y), Some(hit));
        redraw(app);
        assert_eq!(app.hover_hit.as_ref(), Some(hit));
    }

    /// Every way to be on the first row: the mouse on it, the mouse on its
    /// own ×, and the cursor.
    const ON_A_ROW: [fn(&mut App); 3] = [
        |app| point_at(app, &Hit::Notice(ROWS[0].into())),
        |app| point_at(app, &Hit::NoticeDismiss(ROWS[0].into())),
        |app| {
            handle_key(app, KeyCode::Char('n'), &mpsc::channel().0);
            redraw(app);
            assert_eq!(app.hover_hit, Some(Hit::Notice(ROWS[0].into())));
        },
    ];

    fn ok_to_saved_resets() -> [serde_json::Value; 2] {
        let shown = serde_json::json!({ "noticesShown": { "ids": ["savedResetsOn|a"] } });
        [shown, dismissed("savedResetsOn|a")]
    }

    /// Whoever reads "x OK" and presses it gets that, and never loses the
    /// reset under the pointer. Before there was time to read, nothing goes.
    #[test]
    fn x_is_ok_wherever_the_pointer_rests() {
        let (tx, _rx) = mpsc::channel();
        for go in ON_A_ROW {
            let sent = asked(&unshown_beside(2), |app| {
                go(app);
                let drawn = app.resets_drawn.as_mut().unwrap();
                let long_ago = std::mem::replace(&mut drawn.since, OffsetDateTime::now_utc());
                handle_key(app, KeyCode::Char('x'), &tx);
                let said = app.notice.as_deref();
                assert_eq!(said, Some("read the notice first, then x"));
                app.resets_drawn.as_mut().unwrap().since = long_ago;
                handle_key(app, KeyCode::Char('x'), &tx);
            });
            assert_eq!(sent, ok_to_saved_resets());
        }
        // After `n` the pane says so too, and only the row's own × takes it.
        let sent = asked(&unshown_beside(2), |app| {
            ON_A_ROW[2](app);
            assert_eq!(app.notice.as_deref(), Some(AT_THE_TOP));
            activate(app, Hit::NoticeDismiss(ROWS[0].into()));
            let clicked = app.pending_dismiss.take().unwrap();
            dismiss_notice(app, clicked, &tx);
        });
        assert_eq!(sent, [dismissed(ROWS[0])]);
    }

    /// The engine takes a moment, and then the rows move up under a pointer
    /// that rests: pressed again, `x` takes none until something moved.
    #[test]
    fn a_second_x_after_the_answer_takes_no_row() {
        let off = serde_json::json!({ "savedResetsOff": { "owner": "a" } });
        for (key, answer) in [('x', ok_to_saved_resets().to_vec()), ('o', vec![off])] {
            for go in ON_A_ROW {
                let (tx, rx) = mpsc::channel();
                let sent = asked(&unshown_beside(2), |app| {
                    handle_key(app, KeyCode::Char(key), &tx);
                    rx.recv().unwrap();
                    // While it is still there a move changes nothing.
                    go(app);
                    let mut rows = six_resets();
                    let two = rows["harnesses"][0]["notices"]["items"].take();
                    let two = &two.as_array().unwrap()[..2];
                    notices::tests::put(&mut rows, "claude", two);
                    app.digest = Some(notices::tests::state(&rows));
                    redraw(app);
                    assert!(app.resets_drawn.is_none());
                    let row = app.hits.rect_of(&Hit::Notice(ROWS[0].into())).unwrap();
                    app.pointer = Some((row.x, row.y));
                    redraw(app);
                    assert!(matches!(app.hover_hit, Some(Hit::Notice(_))));
                    for _ in 0..2 {
                        handle_key(app, KeyCode::Char('x'), &tx);
                        let said = app.notice.as_deref();
                        assert_eq!(said, Some("focus a notification first (n)"));
                    }
                    go(app);
                    handle_key(app, KeyCode::Char('x'), &tx);
                });
                let (last, first) = sent.split_last().unwrap();
                assert_eq!((first, last), (&answer[..], &dismissed(ROWS[0])));
            }
        }
    }

    /// Where "x OK" is not on the screen, `x` takes the row as ever.
    #[test]
    fn x_takes_a_row_where_the_notice_has_no_room() {
        let (tx, _rx) = mpsc::channel();
        let on_the_row = |app: &mut App, width, height| {
            let row = app.hits.rect_of(&Hit::Notice(ROWS[0].into())).unwrap();
            point(app, row.x, row.y);
            draw_in(app, width, height);
            handle_key(app, KeyCode::Char('x'), &tx);
        };
        let sent = asked(&unshown_beside(2), |app| {
            let has_one_line = |height: &u16| {
                let all = draw_in(app, 100, *height).join(" ");
                app.resets_drawn.is_none()
                    && !app.drawn_notices.is_empty()
                    && all.contains("saved resets not asked yet")
            };
            let height = (10..50).rev().find(has_one_line).expect("a small window");
            on_the_row(app, 100, height);
        });
        assert_eq!(sent, [dismissed(ROWS[0])]);
        let sent = asked(&unshown_beside(2), |app| {
            app.open_meter(0);
            draw_in(app, 160, 40);
            on_the_row(app, 160, 40);
        });
        assert_eq!(sent, [dismissed(ROWS[0])]);
    }

    /// `X` on the rows never answers it, its `x` never takes a row, and the
    /// ordinary "seen" leaves it out.
    #[test]
    fn rows_and_the_notice_on_saved_resets_are_answered_apart() {
        let (tx, rx) = mpsc::channel();
        let on_screen = |app: &App| {
            assert_eq!(app.drawn_notices, ROWS);
            assert_eq!(app.resets_drawn.as_ref().unwrap().notices.len(), 1);
        };
        let digest = unshown_beside(2);

        let sent = asked(&digest, |app| {
            on_screen(app);
            handle_key(app, KeyCode::Char('X'), &tx);
        });
        assert_eq!(sent, ROWS.map(dismissed));
        let Ok(Echo::Dismissed(said)) = rx.try_recv() else {
            panic!("no answer");
        };
        assert_eq!(said, "dismissed 2, 1 still pending");

        let sent = asked(&digest, |app| {
            mark_seen(app, &mut std::collections::HashSet::new());
        });
        let seen = serde_json::json!({ "markNoticesSeen": { "ids": ROWS } });
        assert_eq!(sent, [seen]);

        let sent = asked(&digest, |app| {
            handle_key(app, KeyCode::Char('n'), &tx);
            redraw(app);
            on_screen(app);
            handle_key(app, KeyCode::Char('x'), &tx);
        });
        assert_eq!(sent, ok_to_saved_resets());

        let sent = asked(&digest, |app| handle_key(app, KeyCode::Char('x'), &tx));
        assert_eq!(sent, ok_to_saved_resets());
    }

    /// No chart has it, so there no key counts for it: it is only counted.
    /// `n` goes where it can be read, from beside the dashboard too.
    #[test]
    fn a_chart_only_counts_the_notice_on_saved_resets() {
        let (tx, _rx) = mpsc::channel();
        for open in CHARTS {
            for (width, height, rows) in [(100, 50, 0), (100, 50, 2), (160, 40, 0), (160, 40, 2)] {
                let sent = asked(&unshown_beside(rows), |app| {
                    open(app);
                    let chart = app.surface.clone();
                    let top = draw_in(app, width, height)[..2].concat();
                    let said = ui::counted(rows + 1, "notice");
                    let dot = ["back  ● ", "⬡ ● "].iter().any(|dot| top.contains(dot));
                    assert!(dot && top.contains(&said), "{top}");
                    let keys = [' ', 'x', 'o', 's', 'v'].map(KeyCode::Char);
                    for key in keys.into_iter().chain([KeyCode::Left, KeyCode::Down]) {
                        app.focus_hit = None;
                        handle_key(app, key, &tx);
                        draw_in(app, width, height);
                        assert!(app.resets_drawn.is_none() && app.pending_shown.is_empty());
                    }
                    (app.surface, app.notice) = (chart, None);
                    draw_in(app, width, height);
                    handle_key(app, KeyCode::Char('n'), &tx);
                    let all = draw_in(app, width, height).join(" ");
                    assert_eq!(app.surface, Surface::Dashboard);
                    assert!(all.contains("Saved resets: on") && app.pending_shown.is_empty());
                    assert_eq!(app.notice.as_deref(), Some(AT_THE_TOP));
                    // The next `x` is for the notice. Only another `n` goes to a row.
                    assert!(!matches!(app.hover_hit, Some(Hit::Notice(_))));
                    handle_key(app, KeyCode::Char('n'), &tx);
                    draw_in(app, width, height);
                    let first = matches!(app.hover_hit, Some(Hit::Notice(_)));
                    assert_eq!(first, rows > 0);
                });
                assert!(sent.is_empty(), "{sent:?}");
                // Shown and not answered yet: `n` goes there unless rows are
                // on screen beside the chart.
                let mut digest = unshown_beside(rows);
                let last = digest["harnesses"][0]["notices"]["items"]
                    .as_array()
                    .unwrap();
                let mut items = last[..rows as usize].to_vec();
                items.push(notices::tests::saved_resets_on("a", true));
                notices::tests::put(&mut digest, "claude", &items);
                asked(&digest, |app| {
                    open(app);
                    draw_in(app, width, height);
                    handle_key(app, KeyCode::Char('n'), &tx);
                    draw_in(app, width, height);
                    let stays = width == 160 && rows > 0;
                    assert_eq!(app.surface != Surface::Dashboard, stays);
                    assert_ne!(app.notice.as_deref(), Some("no notifications pending"));
                });
            }
        }
        // Where the dashboard has no room for it either, a word on where it is.
        let mut app = App::new("/nonexistent/live-state.json".into(), None, UtcOffset::UTC);
        app.digest = Some(notices::tests::state(&unshown_beside(0)));
        app.open_meter(0);
        draw_in(&mut app, 60, 10);
        handle_key(&mut app, KeyCode::Char('n'), &tx);
        let rows = draw_in(&mut app, 60, 10);
        assert!(app.resets_drawn.is_none());
        assert!(rows[9].contains("read it: agent-usage resets"), "{rows:#?}");
    }

    /// After `n` the pane is drawn twice, and nobody can read the first one.
    #[test]
    fn the_time_to_read_starts_with_the_frame_that_stays() {
        let (tx, _rx) = mpsc::channel();
        let after = |seconds| notices::tests::NOW + time::Duration::seconds(seconds);
        let socket = Some("/nonexistent/control.sock".into());
        let mut app = App::new(
            "/nonexistent/live-state.json".into(),
            socket,
            UtcOffset::UTC,
        );
        app.digest = Some(notices::tests::state(&unshown_beside(2)));
        app.open_meter(0);
        redraw(&mut app);
        handle_key(&mut app, KeyCode::Char('n'), &tx);
        let backend = ratatui::backend::TestBackend::new(100, 50);
        let mut terminal = Terminal::new(backend).unwrap();
        // Each of them takes five seconds to write.
        let seconds = std::cell::Cell::new(0);
        let clock = || after(seconds.replace(seconds.get() + 5));
        draw(&mut terminal, &mut app, clock).unwrap();
        assert_eq!(seconds.get(), 20, "two frames");
        app.shown_by_key(after(16));
        assert!(app.pending_shown.is_empty());
        // Drawing it again doesn't start the time again.
        draw(&mut terminal, &mut app, || after(16)).unwrap();
        app.shown_by_key(after(17));
        assert_eq!(app.pending_shown, ["savedResetsOn|a"]);
    }

    /// Beside the dashboard the list is on screen, and the chart stays.
    #[test]
    fn n_beside_a_chart_leaves_it_open() {
        let (tx, _rx) = mpsc::channel();
        let mut app = App::new("/nonexistent/live-state.json".into(), None, UtcOffset::UTC);
        app.digest = Some(notices::tests::state(&six_resets()));
        for open in CHARTS {
            open(&mut app);
            draw_in(&mut app, 160, 40);
            handle_key(&mut app, KeyCode::Char('n'), &tx);
            draw_in(&mut app, 160, 40);
            assert_ne!(app.surface, Surface::Dashboard);
            assert!(matches!(app.hover_hit, Some(Hit::Notice(_))));
        }
    }

    /// From a limit that is gone the keys go on, or do nothing.
    #[test]
    fn a_chart_without_its_limit_takes_the_keys() {
        let (tx, _rx) = mpsc::channel();
        let mut digest = notices::tests::codex_in_focus();
        let mut limits = vec![digest["meters"][0].clone(); 3];
        for (limit, label) in limits.iter_mut().zip(["A", "B", "C"]) {
            limit["label"] = label.into();
        }
        let mut app = App::new("/nonexistent/live-state.json".into(), None, UtcOffset::UTC);
        let mut on = |app: &mut App, limits: &[serde_json::Value]| {
            digest["meters"] = limits.into();
            app.digest = Some(notices::tests::state(&digest));
            redraw(app)[0].clone()
        };
        on(&mut app, &limits);
        for (key, title) in [('1', " A  "), ('2', " B  "), ('3', " C  ")] {
            // Picked on the limit before it.
            app.scrub = Some(1);
            handle_key(&mut app, KeyCode::Char(key), &tx);
            assert_eq!(app.scrub, None);
            assert!(redraw(&mut app)[0].contains(title), "{title}");
        }
        handle_key(&mut app, KeyCode::Tab, &tx);
        handle_key(&mut app, KeyCode::Tab, &tx);
        let second = app.surface.clone();
        assert!(redraw(&mut app)[0].contains(" B  "));
        // B moves up, and its zoom with it. The next one is still C.
        handle_key(&mut app, KeyCode::Char('z'), &tx);
        assert!(redraw(&mut app)[0].contains("last 2h"));
        for (place, limit) in limits.iter_mut().skip(1).enumerate() {
            limit["id"] = format!("{place}-limit").into();
        }
        let line = on(&mut app, &limits[1..]);
        assert!(line.contains(" B  ") && line.contains("last 2h"), "{line}");
        handle_key(&mut app, KeyCode::Tab, &tx);
        let line = &redraw(&mut app)[0];
        assert!(line.contains(" C  ") && line.contains("last 5h"), "{line}");

        app.surface = second.clone();
        let gone = [limits[0].clone(), limits[2].clone()];
        on(&mut app, &gone);
        for key in [
            KeyCode::Char('s'),
            KeyCode::Char('z'),
            KeyCode::Left,
            KeyCode::Right,
        ] {
            handle_key(&mut app, key, &tx);
            assert_eq!((&app.surface, app.scrub), (&second, None));
        }
        handle_key(&mut app, KeyCode::Tab, &tx);
        assert!(redraw(&mut app)[0].contains(" A  "));
        app.surface = second;
        handle_key(&mut app, KeyCode::Esc, &tx);
        assert_eq!((&app.surface, app.quit), (&Surface::Dashboard, false));
    }

    #[test]
    fn the_version_is_the_repositorys() {
        let said = parse_args(["--version".to_owned()].into_iter()).unwrap_err();
        assert_eq!(said, format!("usage-tui {}", env!("AGENT_USAGE_VERSION")));
        assert_ne!(env!("AGENT_USAGE_VERSION"), env!("CARGO_PKG_VERSION"));
    }

    #[test]
    fn a_packaged_dashboard_finds_the_engine_beside_the_real_program() {
        let root = std::env::temp_dir().join(format!("usage-tui-package-{}", std::process::id()));
        let (libexec, bin) = (root.join("libexec"), root.join("bin"));
        std::fs::create_dir_all(&libexec).unwrap();
        std::fs::create_dir_all(&bin).unwrap();
        let program = libexec.join("usage-tui");
        std::fs::write(&program, "").unwrap();
        let link = bin.join("usage-tui");
        let _ = std::fs::remove_file(&link);
        std::os::unix::fs::symlink(&program, &link).unwrap();
        assert_eq!(packaged_usaged(Some(link.clone())), None);
        let engine = libexec.join("usaged");
        std::fs::write(&engine, "").unwrap();
        assert_eq!(
            packaged_usaged(Some(link)),
            Some(engine.canonicalize().unwrap())
        );
        std::fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn the_live_digest_may_ensure_and_dials_the_live_socket() {
        let args = parsed(&[]);
        assert!(args.may_ensure);
        assert_eq!(args.socket, Some(support_root().join("control.sock")));
    }

    #[test]
    fn an_explicit_digest_never_ensures_and_dials_nothing() {
        let args = parsed(&["--digest", "/tmp/demo.json"]);
        assert_eq!(args.digest, PathBuf::from("/tmp/demo.json"));
        assert!(!args.may_ensure);
        assert_eq!(args.socket, None);
        // Even when the file named IS the live one: nobody said which
        // engine wrote it.
        let live = support_root().join("live-state.json");
        let args = parsed(&["--digest", live.to_str().unwrap()]);
        assert!(!args.may_ensure && args.socket.is_none());
    }

    /// The fault: `--status` ended the reading, so whatever came after it was
    /// dropped. The line itself is in tests/status_line.rs.
    #[test]
    fn every_option_counts_wherever_status_stands() {
        let demo = ["--digest", "/tmp/demo.json"];
        for args in [
            [demo[0], demo[1], "--status"],
            ["--status", demo[0], demo[1]],
        ] {
            let args = parsed(&args);
            assert_eq!(args.digest, PathBuf::from("/tmp/demo.json"));
            assert!(args.status && !args.may_ensure && args.socket.is_none());
        }
        // The line needs no engine, named or not.
        let args = parsed(&["--status", "--socket", "/tmp/s.sock"]);
        assert!(args.status && !args.may_ensure && args.socket.is_none());
        assert_eq!(args.digest, support_root().join("live-state.json"));
        for (args, said) in [
            (["--status", "--digets"], "unknown argument '--digets'"),
            (["--status", "--digest"], "--digest needs a path"),
            (["--status", "--socket"], "--socket needs a path"),
            (["--status", "--help"], "usage-tui — terminal dashboard"),
        ] {
            let error = parse_args(args.iter().map(|arg| (*arg).to_owned())).unwrap_err();
            assert!(error.starts_with(said), "{error}");
        }
    }

    #[test]
    fn a_named_socket_is_dialled_but_still_never_ensured() {
        let args = parsed(&["--digest", "/tmp/demo.json", "--socket", "/tmp/s.sock"]);
        assert_eq!(args.socket, Some(PathBuf::from("/tmp/s.sock")));
        assert!(!args.may_ensure);
    }

    #[test]
    fn no_socket_path_is_not_listening_without_dialling() {
        assert_eq!(
            socket::ask(None, &serde_json::json!({ "refresh": {} })).unwrap_err(),
            socket::Silence::NotListening
        );
    }
}
