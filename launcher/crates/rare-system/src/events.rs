//! The device's power and display record (a black panel with the stick rings lit, in an
//! unknown state), read for Settings > System > Support and the log bundle. Nobody is asked for logs:
//! the device says what happened before a black screen.
//!
//! Two files, one event a line, `<unix seconds> <kind> <detail...>`:
//! - /var/lib/rare/events.log, written as root: rare-fand (boot, screen-off, screen-on) and
//!   /usr/libexec/rare/rare-power (suspend, resume, backlight, gpu-reset);
//! - ~/.local/state/rare/events.log, written as the user: rare-session-client and
//!   rare-launcher-exit (session-start, session-restart, launcher-hung, launcher-crash,
//!   launcher-exit).

use std::path::{Path, PathBuf};

pub const SYSTEM_FILE: &str = "/var/lib/rare/events.log";

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Event {
    /// Unix seconds.
    pub at: u64,
    pub kind: String,
    pub detail: String,
}

pub fn user_file() -> PathBuf {
    let state = std::env::var_os("XDG_STATE_HOME").map(PathBuf::from).unwrap_or_else(|| rare_core::paths::home().join(".local/state"));
    state.join("rare/events.log")
}

/// Both files, `RARE_EVENTS_SYSTEM` moves the system one (tests, dev).
pub fn files() -> Vec<PathBuf> {
    let sys = std::env::var_os("RARE_EVENTS_SYSTEM").map(PathBuf::from).unwrap_or_else(|| PathBuf::from(SYSTEM_FILE));
    vec![sys, user_file()]
}

pub fn parse_line(l: &str) -> Option<Event> {
    let mut it = l.trim().splitn(3, ' ');
    let at = it.next()?.parse().ok()?;
    let kind = it.next().filter(|k| !k.is_empty())?.to_string();
    Some(Event { at, kind, detail: it.next().unwrap_or("").trim().to_string() })
}

/// The events of every text, newest first, at most `max`. Same second: the later line first.
pub fn merge(texts: &[String], max: usize) -> Vec<Event> {
    let mut v: Vec<(u64, usize, Event)> = Vec::new();
    let mut seq = 0usize;
    for t in texts {
        for l in t.lines() {
            if let Some(e) = parse_line(l) {
                seq += 1;
                v.push((e.at, seq, e));
            }
        }
    }
    v.sort_by(|a, b| (b.0, b.1).cmp(&(a.0, a.1)));
    v.into_iter().take(max).map(|(.., e)| e).collect()
}

fn read(p: &Path) -> String {
    std::fs::read_to_string(p).unwrap_or_default()
}

/// The newest `max` events of both files.
pub fn recent(max: usize) -> Vec<Event> {
    let texts: Vec<String> = files().iter().map(|p| read(p)).collect();
    merge(&texts, max)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_and_merges_newest_first() {
        assert_eq!(parse_line("12 resume after 40 s, suspend"), Some(Event { at: 12, kind: "resume".into(), detail: "after 40 s, suspend".into() }));
        assert_eq!(parse_line("12 boot"), Some(Event { at: 12, kind: "boot".into(), detail: String::new() }));
        assert_eq!(parse_line("x boot"), None);
        assert_eq!(parse_line(""), None);
        let sys = "10 boot kernel 7\n20 suspend screen eDP-1 On enabled\n30 resume after 10 s\n".to_string();
        let user = "15 session-start gamescope 812\n30 launcher-hung pid 9\n".to_string();
        let v = merge(&[sys, user], 4);
        let kinds: Vec<&str> = v.iter().map(|e| e.kind.as_str()).collect();
        assert_eq!(kinds, ["launcher-hung", "resume", "suspend", "session-start"]);
    }
}
