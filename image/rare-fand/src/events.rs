//! The device's own record of power and display events, kept on the device so Settings > System >
//! Support can say what state a black screen was in without anyone asking for logs.
//!
//! /var/lib/rare/events.log, one event a line: `<unix seconds> <kind> <detail...>`. Writers:
//! rare-fand (boot, screen-off, screen-on), /usr/libexec/rare/rare-power (suspend, resume,
//! backlight, gpu-reset; the same format, as root). The session's events (launcher exits, a lost
//! compositor, a hung launcher) go to ~/.local/state/rare/events.log, written as the user.
//! The launcher reads both (rare-system events.rs). The file stays small: past MAX_BYTES it keeps
//! the newest KEEP lines.

use std::fs;
use std::io::Write as _;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

pub const FILE: &str = "/var/lib/rare/events.log";
const MAX_BYTES: u64 = 32 * 1024;
const KEEP: usize = 200;

pub struct Events {
    path: PathBuf,
}

impl Events {
    pub fn new(path: &Path) -> Events {
        Events { path: path.to_path_buf() }
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    /// Appends one event now. Never fails the caller: the record is a help, not a duty.
    pub fn record(&self, kind: &str, detail: &str) {
        let t = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs());
        self.record_at(t, kind, detail);
    }

    pub fn record_at(&self, unix: u64, kind: &str, detail: &str) {
        let line = line(unix, kind, detail);
        if let Some(d) = self.path.parent() {
            let _ = fs::create_dir_all(d);
        }
        if fs::metadata(&self.path).is_ok_and(|m| m.len() > MAX_BYTES) {
            trim(&self.path);
        }
        if let Ok(mut f) = fs::OpenOptions::new().create(true).append(true).open(&self.path) {
            let _ = f.write_all(line.as_bytes());
        }
    }

    /// A "boot" event the first time rare-fand runs in a boot (rare-fand restarts within one).
    /// The boot id seen last is kept next to the log.
    pub fn boot(&self, boot_id: &str, detail: &str) {
        let seen = self.path.with_extension("boot");
        if fs::read_to_string(&seen).is_ok_and(|s| s.trim() == boot_id.trim()) {
            return;
        }
        self.record("boot", detail);
        let _ = fs::write(&seen, format!("{}\n", boot_id.trim()));
    }
}

/// One line: no newline or control character from `detail` gets in.
pub fn line(unix: u64, kind: &str, detail: &str) -> String {
    let clean = |s: &str| s.chars().map(|c| if c.is_control() { ' ' } else { c }).collect::<String>();
    let detail = clean(detail);
    let detail = detail.trim();
    if detail.is_empty() {
        format!("{unix} {}\n", clean(kind))
    } else {
        format!("{unix} {} {detail}\n", clean(kind))
    }
}

fn trim(path: &Path) {
    let Ok(s) = fs::read_to_string(path) else { return };
    let lines: Vec<&str> = s.lines().collect();
    let keep = &lines[lines.len().saturating_sub(KEEP)..];
    let tmp = path.with_extension("tmp");
    if fs::write(&tmp, keep.join("\n") + "\n").is_ok() {
        let _ = fs::rename(&tmp, path);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn dir(name: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("rare-fand-events-{}-{name}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        d
    }

    #[test]
    fn lines_are_one_line() {
        assert_eq!(line(5, "screen-off", ""), "5 screen-off\n");
        assert_eq!(line(5, "resume", "a\nb\tc "), "5 resume a b c\n");
    }

    #[test]
    fn appends_and_trims() {
        let d = dir("trim");
        let e = Events::new(&d.join("events.log"));
        for i in 0..3000u64 {
            e.record_at(i, "screen-on", "some detail to make the line longer than a few bytes");
        }
        let s = fs::read_to_string(e.path()).unwrap();
        assert!(s.len() as u64 <= MAX_BYTES + 200, "{} bytes", s.len());
        assert!(s.ends_with("2999 screen-on some detail to make the line longer than a few bytes\n"));
        assert!(s.lines().count() > KEEP / 2);
        let _ = fs::remove_dir_all(d);
    }

    #[test]
    fn boot_once_per_boot_id() {
        let d = dir("boot");
        let e = Events::new(&d.join("events.log"));
        e.boot("aaa", "kernel 1");
        e.boot("aaa", "kernel 1");
        e.boot("bbb", "kernel 2");
        let s = fs::read_to_string(e.path()).unwrap();
        assert_eq!(s.lines().count(), 2);
        assert!(s.lines().nth(1).unwrap().ends_with(" boot kernel 2"));
        let _ = fs::remove_dir_all(d);
    }
}
