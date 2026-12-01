//! Parts of a library game's page (games/GamePanels.tsx): ES-DE's systems for the emulator, a web
//! game's controls with "Open in <browser>", a Steam game's Proton picker, and the thin bar while
//! a Steam game starts.

use crate::act::Act;
use rare_i18n::{tr, trf, trn};
use crate::data::model::{fmt_ago, Emulation, Game, ProtonStatus};
use crate::kit::{self, s, tok, Btn as B, Ty, Ui, T};
use crate::page::{Acts, Fx};
use crate::state::{Start, State, Tone};
use rare_render::focus::{Group};
use rare_render::view::El;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

/// What the page's workers fill in; `ver` moves whenever it changes so the page rebuilds.
#[derive(Default)]
pub struct Shared {
    inner: Mutex<Inner>,
    ver: AtomicU64,
}

#[derive(Default)]
struct Inner {
    proton: Option<ProtonStatus>,
    browser: Option<String>,
    /// The Proton action in flight ("set:...", "install:ge", "rm:...").
    busy: Option<String>,
    /// The game's folder holds video (`has_videos`).
    videos: bool,
}

/// Video files, by extension: plain containers and the middleware ones (Bink, CRI, Theora).
const VIDEO_EXT: [&str; 11] = ["mp4", "m4v", "webm", "wmv", "avi", "mkv", "mov", "bk2", "bik", "usm", "ogv"];

/// Whether a game's folder holds video: a video file within a few levels, or Unity's
/// `<Game>_Data/*.resource`, where Unity keeps its video clips. Proton's own builds can't decode
/// most of these and show colour bars in their place; GE-Proton plays them. Stops after a few
/// thousand entries, so a big folder costs little.
pub fn has_videos(dir: &std::path::Path) -> bool {
    let mut left = 5000usize;
    let mut stack = vec![(dir.to_path_buf(), 0u8)];
    while let Some((d, depth)) = stack.pop() {
        let Ok(rd) = std::fs::read_dir(&d) else { continue };
        let unity_data = d.file_name().and_then(|n| n.to_str()).is_some_and(|n| n.ends_with("_Data")) && d.parent() == Some(dir);
        for e in rd.flatten() {
            if left == 0 {
                return false;
            }
            left -= 1;
            let p = e.path();
            let Ok(t) = e.file_type() else { continue };
            if t.is_dir() {
                if depth < 4 {
                    stack.push((p, depth + 1));
                }
                continue;
            }
            let ext = p.extension().and_then(|x| x.to_str()).map(|x| x.to_ascii_lowercase()).unwrap_or_default();
            if VIDEO_EXT.contains(&ext.as_str()) || (unity_data && ext == "resource") {
                return true;
            }
        }
    }
    false
}

/// The tool the game runs on is a GE-Proton build.
fn on_ge(st: &ProtonStatus) -> bool {
    st.game.as_deref().is_some_and(|g| st.tools.iter().any(|t| t.name == g && t.kind == "ge"))
}

/// The newest `proton-install` event (phase, done, total); None once it finished or failed.
static PROGRESS: Mutex<Option<(String, u64, u64)>> = Mutex::new(None);
static PROG_VER: AtomicU64 = AtomicU64::new(0);

/// Event::ProtonInstall, on the UI thread (bridge.ts onProtonInstall).
pub fn on_progress(p: &rare_core::events::ProtonProgress) {
    *PROGRESS.lock().unwrap() = if p.phase == "done" || p.phase == "failed" { None } else { Some((p.phase.clone(), p.done, p.total)) };
    PROG_VER.fetch_add(1, Ordering::Relaxed);
}

impl Shared {
    pub fn ver(&self) -> u64 {
        self.ver.load(Ordering::Relaxed) + PROG_VER.load(Ordering::Relaxed)
    }
    fn set(&self, f: impl FnOnce(&mut Inner)) {
        f(&mut self.inner.lock().unwrap());
        self.ver.fetch_add(1, Ordering::Relaxed);
    }
    fn busy(&self) -> Option<String> {
        self.inner.lock().unwrap().busy.clone()
    }
}

const KIND_LABEL: [(&str, &str); 2] = [("ge", "GE-Proton"), ("cachyos", "Proton-CachyOS")];

fn kind_label(k: &str) -> &str {
    KIND_LABEL.iter().find(|(a, _)| *a == k).map(|(_, b)| *b).unwrap_or(k)
}

fn phase_text(phase: &str) -> &'static str {
    match phase {
        "lookup" => tr().game.phase_lookup,
        "download" => tr().common.downloading,
        "verify" => tr().game.phase_verify,
        "unpack" => tr().game.phase_unpack,
        _ => "",
    }
}

/// One choice in the Proton row.
struct Entry {
    label: String,
    /// The tool name to store; None goes back to Valve's stable build.
    name: Option<String>,
    on: bool,
}

fn entries(st: &ProtonStatus) -> Vec<Entry> {
    let current = st.game.clone().or_else(|| st.global.clone());
    let mut v = Vec::new();
    // The default: the tool Valve tested this game with on Steam Deck (Rare keeps the game on it,
    // steamcfg::apply_tested), else Valve's stable build.
    if let (Some(name), Some(label)) = (&st.tested, &st.tested_label) {
        v.push(Entry { label: label.clone(), name: None, on: st.game.is_none() || st.game.as_deref() == Some(name.as_str()) });
    } else if let Some(t) = st.tools.iter().find(|t| t.kind == "valve") {
        v.push(Entry { label: t.label.clone(), name: None, on: current.as_deref() == Some(t.name.as_str()) && st.game.is_none() });
    }
    for t in st.tools.iter().filter(|t| t.kind == "experimental" && !t.stale && st.tested.as_deref() != Some(t.name.as_str())) {
        v.push(Entry { label: tr().game.proton_experimental.into(), name: Some(t.name.clone()), on: st.game.as_deref() == Some(t.name.as_str()) });
    }
    for t in st.tools.iter().filter(|t| matches!(t.kind.as_str(), "ge" | "cachyos" | "other") && !t.stale) {
        v.push(Entry { label: t.label.clone(), name: Some(t.name.clone()), on: st.game.as_deref() == Some(t.name.as_str()) });
    }
    v
}

fn stale(st: &ProtonStatus) -> Vec<(String, String)> {
    st.tools.iter().filter(|t| t.stale).map(|t| (t.name.clone(), t.label.clone())).collect()
}

const ACT_BROWSER: u32 = 1;
const ACT_SET: u32 = 100;
const ACT_INSTALL: u32 = 200;
const ACT_REMOVE: u32 = 300;

fn proton_appid(g: &Game) -> Option<u64> {
    (g.source == "steam" && !g.foreign).then(|| g.id.strip_prefix("steam:")?.parse().ok()).flatten()
}

/// Whose Proton the row sets: Steam's per-game tool, or the one Rare hands umu-run for an Epic or
/// GOG game (rare-library umu). A GOG Linux build (start.sh) has none.
#[derive(Clone)]
enum Target {
    Steam(u64),
    Umu(String),
}

fn target(g: &Game) -> Option<Target> {
    if let Some(a) = proton_appid(g) {
        return Some(Target::Steam(a));
    }
    let umu = g.installed && (g.id.starts_with("epic:") || g.id.starts_with("gog:")) && super::stores::managed(g);
    let linux = g.install_dir.as_deref().is_some_and(|d| std::path::Path::new(d).join("start.sh").is_file());
    (umu && !linux).then(|| Target::Umu(g.id.clone()))
}

fn status_of(b: &dyn crate::data::backend::Backend, t: &Target) -> Option<ProtonStatus> {
    match t {
        Target::Steam(a) => b.proton_status(*a),
        Target::Umu(id) => b.umu_proton_status(id),
    }
}

fn set_tool(b: &dyn crate::data::backend::Backend, t: &Target, name: Option<&str>) -> Result<(), String> {
    match t {
        Target::Steam(a) => b.proton_set_game(*a, name),
        Target::Umu(id) => b.umu_proton_set(id, name),
    }
}

/// First look at a page: asks the backend for what its panels show.
pub fn load(sh: &Arc<Shared>, fx: &mut Fx, g: &Game) {
    let sh = sh.clone();
    let tgt = target(g);
    let web = g.source == "web";
    if tgt.is_none() && !web {
        return;
    }
    let dir = g.install_dir.clone().filter(|_| !web).map(std::path::PathBuf::from);
    fx.spawn(move |b| {
        let proton = tgt.as_ref().and_then(|t| status_of(b, t));
        let browser = if web { b.browser_name() } else { None };
        let videos = proton.is_some() && dir.as_deref().is_some_and(has_videos);
        Box::new(move |_, _| sh.set(|i| {
            i.proton = proton;
            i.browser = browser;
            i.videos = videos;
        }))
    });
}

/// A press on one of the panel buttons (`Act::Local` codes above).
pub fn act(sh: &Arc<Shared>, st: &mut State, fx: &mut Fx, g: &Game, code: u32) {
    if code == ACT_BROWSER {
        let url = g.launch.as_ref().and_then(|l| l.url.clone()).unwrap_or_default();
        let id = g.id.clone();
        fx.spawn(move |b| {
            let r = b.webgame_open_browser(&id, &url);
            Box::new(move |st: &mut State, now| match r {
                Ok(name) => st.toast(trf!(tr().game.opening_in, name = name), Tone::Info, now),
                Err(e) => {
                    log::warn!("browser: {e}");
                    st.toast(tr().game.browser_failed, Tone::Error, now)
                }
            })
        });
        return;
    }
    let Some(tgt) = target(g) else { return };
    let Some(status) = sh.inner.lock().unwrap().proton.clone() else { return };
    let now = rare_render::clock::secs();
    if sh.busy().is_some() {
        return st.toast(tr().game.proton_wait, Tone::Info, now);
    }
    if st.is_running(&g.id) {
        return st.toast(tr().game.proton_close_first, Tone::Info, now);
    }
    let ents = entries(&status);
    let (key, done, job): (String, String, Box<dyn FnOnce(&dyn crate::data::backend::Backend) -> Result<(), String> + Send>) = match code {
        c if (ACT_SET..ACT_INSTALL).contains(&c) => {
            let Some(e) = ents.get((c - ACT_SET) as usize) else { return };
            if e.on {
                return st.toast(trf!(tr().game.proton_already, name = e.label), Tone::Info, now);
            }
            let name = e.name.clone();
            let t = tgt.clone();
            (format!("set:{:?}", name), trf!(tr().game.proton_set, name = e.label), Box::new(move |b| set_tool(b, &t, name.as_deref())))
        }
        c if (ACT_INSTALL..ACT_REMOVE).contains(&c) => {
            let Some(kind) = status.installable.get((c - ACT_INSTALL) as usize).cloned() else { return };
            let t = tgt.clone();
            (format!("install:{kind}"), trf!(tr().game.proton_installed, name = kind_label(&kind)), Box::new(move |b| {
                let name = b.proton_install(&kind)?;
                set_tool(b, &t, Some(&name))
            }))
        }
        c => {
            let Some((name, label)) = stale(&status).get((c - ACT_REMOVE) as usize).cloned() else { return };
            (format!("rm:{name}"), trf!(tr().game.proton_removed, name = label), Box::new(move |b| b.proton_remove(&name)))
        }
    };
    *PROGRESS.lock().unwrap() = None;
    sh.set(|i| i.busy = Some(key));
    let sh = sh.clone();
    fx.spawn(move |b| {
        let r = job(b);
        let fresh = status_of(b, &tgt);
        Box::new(move |st: &mut State, now| {
            sh.set(|i| {
                i.busy = None;
                if fresh.is_some() {
                    i.proton = fresh;
                }
            });
            match r {
                Ok(()) => st.toast(done, Tone::Info, now),
                Err(e) => {
                    log::warn!("proton: {e}");
                    st.toast(tr().game.proton_failed, Tone::Error, now)
                }
            }
        })
    });
}

/// ProtonPanel: Valve's stable build by default, others on request.
pub fn proton(ui: &mut Ui, sh: &Shared, acts: &mut Acts, g: &Game) -> Option<El> {
    let steam = matches!(target(g)?, Target::Steam(_));
    let (status, busy, videos) = {
        let i = sh.inner.lock().unwrap();
        (i.proton.clone()?, i.busy.clone(), i.videos)
    };
    if status.tools.is_empty() {
        return None;
    }
    let off = busy.is_some();
    let mut kids = vec![ui.text_s(s().mr(0.4), "Proton", T::new(Ty::Small).w(600))];
    for (i, e) in entries(&status).iter().enumerate() {
        let b = B::new(e.label.clone(), acts.tag(Act::Local(ACT_SET + i as u32))).disabled(off);
        kids.push(kit::button(ui, if e.on { b.primary() } else { b.ghost() }));
    }
    for (i, k) in status.installable.iter().enumerate() {
        kids.push(kit::button(ui, B::new(trf!(tr().game.proton_install, name = kind_label(k)), acts.tag(Act::Local(ACT_INSTALL + i as u32))).ghost().disabled(off)));
    }
    for (i, (_, label)) in stale(&status).into_iter().enumerate() {
        kids.push(kit::button(ui, B::new(trf!(tr().game.proton_remove_old, name = label), acts.tag(Act::Local(ACT_REMOVE + i as u32))).ghost().disabled(off)));
    }
    if off {
        let text = match PROGRESS.lock().unwrap().as_ref() {
            Some((phase, done, total)) => {
                let pct = if phase == "download" && *total > 0 { format!(" {}%", (*done as f64 / *total as f64 * 100.0).round()) } else { String::new() };
                format!("{}{pct}", phase_text(phase))
            }
            None if steam => tr().game.restarting_steam.into(),
            None => tr().game.saving.into(),
        };
        kids.push(ui.text(text, T::new(Ty::Meta).c(tok::MUTED)));
    }
    let row = ui.bx(s().row().wrap().items_center().gap(0.5).max_w(75.0)).group(Group::new("proton", [0.0; 4])).kids(kids);
    let mut notes = Vec::new();
    // The game is on the tool Valve tested it with, which isn't the stable build: say why.
    if let (true, Some(label)) = (status.game.is_none() && !off, &status.tested_label) {
        notes.push(trf!(tr().game.proton_tested, name = label));
    }
    // A game with video, on a Proton that can't play it: say what helps before the player sees
    // colour bars where its videos should be.
    if videos && !on_ge(&status) && !off {
        let hint = if status.installable.iter().any(|k| k == "ge") { tr().game.proton_video_install } else { tr().game.proton_video_pick };
        notes.push(hint.to_string());
    }
    if notes.is_empty() {
        return Some(row);
    }
    let mut col = ui.bx(s().col().gap(0.4)).child(row);
    for n in notes {
        col = col.child(ui.text(n, T::new(Ty::Meta).c(tok::MUTED).wrap()));
    }
    Some(col)
}

/// "12 min" or "1.5 h" (GamePanels.tsx fmtHours).
fn fmt_hours(secs: u64) -> String {
    if secs < 3600 {
        trf!(tr().game.min, n = ((secs as f64 / 60.0).round() as u64).max(1))
    } else {
        trf!(tr().game.h, n = rare_i18n::fmt::decimal(&((secs as f64 / 360.0).round() / 10.0).to_string()))
    }
}

/// EmulationPanel: ES-DE's systems with game counts, and the ROMs played last.
pub fn emulation(ui: &mut Ui, acts: &mut Acts, e: &Emulation) -> El {
    let total: u32 = e.systems.iter().map(|x| x.count).sum();
    let sys_name = |id: &str| e.systems.iter().find(|x| x.id == id).map(|x| x.name.clone()).unwrap_or_else(|| id.to_uppercase());
    let head = ui.bx(s().row().items_end().gap(0.6).mb(0.6)).child(ui.text(tr().game.systems, T::new(Ty::Small).w(600))).child(ui.text(trn!(tr().common.games_n, total), T::new(Ty::Meta).c(tok::MUTED).tab()));
    let mut rows = Vec::new();
    for chunk in e.systems.iter().take(12).collect::<Vec<_>>().chunks(3) {
        let mut cells: Vec<El> = chunk
            .iter()
            .map(|x| {
                ui.bx(s().row().items_end().justify_between().gap(0.5).flex(1.0).min0())
                    .child(ui.text_s(s().min0(), x.name.clone(), T::new(Ty::Small).trunc()))
                    .child(ui.text_s(s().shrink(), x.count.to_string(), T::new(Ty::Small).c(tok::MUTED).tab()))
            })
            .collect();
        // A short last row keeps the columns of the rows above (grid-cols-3).
        while cells.len() < 3 {
            cells.push(ui.bx(s().flex(1.0).min0()));
        }
        rows.push(ui.bx(s().row().gap(1.2)).kids(cells));
    }
    let left = ui.bx(s().col().flex(3.0).min0().px(1.25).py(1.0).gap(0.35)).bg(tok::L1).radius(ui.r(1.0)).child(head).kids(rows);
    let mut row = ui.bx(s().row().gap(1.0).max_w(75.0)).child(left);
    if !e.recent.is_empty() {
        let mut col = vec![ui.text_s(s().mb(0.25), tr().game.played_last, T::new(Ty::Small).w(600))];
        for g in e.recent.iter().take(4) {
            let name = g.name.split(['[', '(']).next().unwrap_or(&g.name).trim_end();
            let name = if name.is_empty() { g.name.as_str() } else { name };
            let when = if g.playtime > 0 { fmt_hours(g.playtime) } else { fmt_ago(g.last_played) };
            let mut line = ui
                .bx(s().row().items_center().gap(0.6))
                .child(ui.text_s(s().flex(1.0).min0(), name.to_string(), T::new(Ty::Small).trunc()))
                .child(ui.text_s(s().shrink(), format!("{} \u{b7} {when}", sys_name(&g.system)), T::new(Ty::Meta).c(tok::MUTED).trunc()));
            // Delete: the ROM file leaves the system's folder (features/uninstall.rs).
            if let Some(id) = g.uninstall_id() {
                line = line.child(kit::button(ui, B::new(tr().common.delete, acts.tag(Act::Uninstall(id))).sm().ghost().hint(tr().common.delete)));
            }
            col.push(line);
        }
        row = row.child(ui.bx(s().col().flex(2.0).min0().px(1.25).py(1.0).gap(0.35)).bg(tok::L1).radius(ui.r(1.0)).group(Group::new("roms", [0.0; 4])).kids(col));
    }
    row
}

/// WebGameInfo: how the game takes the controller, and Open in <browser> for pages WebKit can't run.
pub fn web_info(ui: &mut Ui, sh: &Shared, acts: &mut Acts, g: &Game) -> El {
    let url = g.launch.as_ref().and_then(|l| l.url.as_deref());
    let (label, text) = crate::screens::sui::catalog::web_controls(&g.id, url);
    let col = ui.bx(s().col().flex(1.0).min0().gap(0.25)).child(ui.text(label, T::new(Ty::Label).w(500).c(tok::fg(0.6)))).child(ui.text(text, T::new(Ty::Small).c(tok::fg(0.8)).wrap()));
    let mut row = ui.bx(s().row().items_end().gap(1.5).max_w(60.0)).child(col);
    let browser = sh.inner.lock().unwrap().browser.clone();
    if let (Some(_), Some(name)) = (url, browser) {
        row = row.child(kit::button(ui, B::new(trf!(tr().game.open_in, name = name), acts.tag(Act::Local(ACT_BROWSER))).sm().ghost().hint(trf!(tr().game.open_in, name = name))));
    }
    row
}

/// StartProgress: a thin bar while a Steam game starts, Steam first and then the game; what Steam
/// asks the player when it waits for an answer.
pub fn start_progress(ui: &mut Ui, start: &Start, now: f64) -> Option<El> {
    let (steam, asked) = match start.phase {
        crate::state::Phase::Steam => (true, None),
        crate::state::Phase::Game => (false, None),
        crate::state::Phase::Answer(q) => (false, Some(q)),
        _ => return None,
    };
    let secs = now - start.since;
    let text = match asked {
        Some(q) => q.to_string(),
        None if steam && secs >= 15.0 => tr().game.starting_steam_updating.to_string(),
        None if steam => tr().game.starting_steam.to_string(),
        None => tr().game.starting_game.to_string(),
    };
    let name = ui.loop_name(&rare_render::anim::BREATHE, 1.3);
    let seg = ui.bx(s().wp(0.35).h_px(3.0)).bg(tok::fg(0.8)).radius(ui.r(0.15)).name(name);
    let track = ui.bx(s().wp(1.0).h_px(3.0)).bg(tok::fg(0.15)).radius(ui.r(0.15)).clip().child(seg);
    Some(ui.bx(s().col().w(26.0)).child(track).child(ui.text_s(s().mt(0.35), text, T::new(Ty::Small).c(tok::MUTED))))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tool(name: &str, label: &str, kind: &str) -> crate::data::model::ProtonTool {
        crate::data::model::ProtonTool { name: name.into(), label: label.into(), kind: kind.into(), stale: false }
    }

    #[test]
    fn the_default_is_the_build_valve_tested_the_game_with() {
        let mut st = ProtonStatus {
            tools: vec![tool("proton_11", "Proton 11.0", "valve"), tool("proton_experimental", "Proton Experimental", "experimental"), tool("GE-Proton11-16", "GE-Proton11-16", "ge")],
            global: Some("proton_11".into()),
            ..Default::default()
        };
        let row = |st: &ProtonStatus| entries(st).into_iter().map(|e| (e.label, e.name, e.on)).collect::<Vec<_>>();
        assert_eq!(row(&st)[0], ("Proton 11.0".into(), None, true));
        // Valve tested it on Experimental: that is the default, listed once.
        st.tested = Some("proton_experimental".into());
        st.tested_label = Some("Proton Experimental".into());
        assert_eq!(row(&st), [("Proton Experimental".into(), None, true), ("GE-Proton11-16".into(), Some("GE-Proton11-16".into()), false)]);
        // The player's own choice is on, the default off.
        st.game = Some("GE-Proton11-16".into());
        assert_eq!(row(&st), [("Proton Experimental".into(), None, false), ("GE-Proton11-16".into(), Some("GE-Proton11-16".into()), true)]);
    }

    #[test]
    fn finds_video_files_and_unity_clips() {
        let d = std::env::temp_dir().join(format!("rare-videos-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(d.join("Game_Data/StreamingAssets")).unwrap();
        std::fs::write(d.join("Game.exe"), "").unwrap();
        assert!(!has_videos(&d));
        std::fs::write(d.join("Game_Data/resources.resource"), "").unwrap();
        assert!(has_videos(&d), "Unity's clips");
        std::fs::remove_file(d.join("Game_Data/resources.resource")).unwrap();
        std::fs::write(d.join("Game_Data/StreamingAssets/Intro.MP4"), "").unwrap();
        assert!(has_videos(&d), "a video file, any case");
        std::fs::remove_dir_all(&d).unwrap();
    }
}
