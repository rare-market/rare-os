//! The launcher's heartbeat for rare-session-client's hang watchdog (a black panel with
//! the stick rings lit and nothing coming back). `beat` runs from the event loop's about_to_wait
//! (main.rs), which also wakes the loop at least every EVERY, so a beat proves the UI thread is
//! turning, not only that the process exists. It writes `<pid> <n>` to
//! $XDG_RUNTIME_DIR/rare-launcher-alive, at most once per EVERY (one small tmpfs write, no frame
//! drawn). Only under the Rare session (RARE_SESSION_CLIENT=1), never in fixtures or a bench
//! build: a launcher without beats is never killed.
//!
//! The watchdog kills a launcher whose beat has not changed for 90 s of its own time (a suspend
//! does not count), after recording its threads' wait points in ~/.local/state/rare/events.log.

use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::OnceLock;
use std::time::{Duration, Instant};

/// The longest the event loop sleeps, and the shortest time between two beats.
pub const EVERY: Duration = Duration::from_secs(20);

static ON: AtomicBool = AtomicBool::new(false);
static N: AtomicU64 = AtomicU64::new(0);

fn epoch() -> Instant {
    static E: OnceLock<Instant> = OnceLock::new();
    *E.get_or_init(Instant::now)
}

/// Ms since `epoch` of the last beat (0: none yet).
static LAST: AtomicU64 = AtomicU64::new(0);

/// Turns the heartbeat on for this process (the session's launcher) and beats once.
pub fn start() {
    if std::env::var("RARE_SESSION_CLIENT").as_deref() != Ok("1") || std::env::var_os("RR_NO_IP").is_some() {
        return;
    }
    ON.store(true, Ordering::Relaxed);
    epoch();
    write();
}

pub fn on() -> bool {
    ON.load(Ordering::Relaxed)
}

/// From about_to_wait: a beat when the last is EVERY old.
pub fn beat() {
    if !on() {
        return;
    }
    let now = epoch().elapsed().as_millis() as u64;
    let last = LAST.load(Ordering::Relaxed);
    if last != 0 && now.saturating_sub(last) < EVERY.as_millis() as u64 {
        return;
    }
    write();
}

/// When the event loop must wake next at the latest, for the next beat.
pub fn next_wake(now: Instant) -> Option<Instant> {
    on().then(|| now + EVERY)
}

fn write() {
    LAST.store((epoch().elapsed().as_millis() as u64).max(1), Ordering::Relaxed);
    let n = N.fetch_add(1, Ordering::Relaxed) + 1;
    if let Some(p) = rare_core::paths::runtime_file("rare-launcher-alive") {
        let tmp = p.with_extension("tmp");
        if std::fs::write(&tmp, format!("{} {n}\n", std::process::id())).is_ok() {
            let _ = std::fs::rename(&tmp, &p);
        }
    }
}
