//! Steam client defaults and Proton tool choice for this device.
//!
//! Everything here edits Steam's own files, so it only runs while Steam is closed, backs the file
//! up once (`config.vdf.bak-rare`), edits through `library::vdfedit` (byte-preserving, verified)
//! and swaps the file in atomically. The Proton choice lives in Steam's own
//! `CompatToolMapping` (app "0" is the global default, an app id is a per-game override), so Steam
//! and the launcher always agree.

#![cfg_attr(not(target_os = "linux"), allow(dead_code))]

use rare_library::vdfedit as vdf;
use serde::Serialize;
use sha2::{Digest, Sha256, Sha512};
use std::fs;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::time::Duration;
use rare_core::events::ProtonProgress;
use rare_core::{Ctx, Event};

const UA: &str = "RareLauncher/0.1";
const STEAM: [&str; 4] = ["InstallConfigStore", "Software", "Valve", "Steam"];
/// Settings > Downloads > "Allow background processing of Vulkan shaders". The key is the registry
/// path steamclient.so carries (`Software\Valve\Steam\ShaderCacheManager\EnableShaderBackgroundProcessing`);
/// Steam keeps its config.vdf `Software/Valve/Steam` section in the same place and already writes
/// `ShaderCacheManager` there.
const SHADER_BG: [&str; 6] = ["InstallConfigStore", "Software", "Valve", "Steam", "ShaderCacheManager", "EnableShaderBackgroundProcessing"];
const PRIORITY_GLOBAL: &str = "75";
const PRIORITY_GAME: &str = "250";
/// A per-game mapping Rare wrote because Valve tested the game with that tool (`apply_tested`):
/// between Steam's global default (75) and a choice made in Steam or on the game page (250), and
/// how Rare tells its own mappings from the player's.
const PRIORITY_TESTED: &str = "200";
/// Valve's newest stable Proton (Steam's internal name and folder name). Steam installs a mapped
/// Valve tool on its own the first time a game needs it, so the default does not wait for it to be
/// installed. Raise this when Valve ships a new stable major (its appid goes into
/// rare_library::steam::TOOL_APPIDS too).
const NEWEST_STABLE: (&str, &str, u32) = ("proton_11", "Proton 11.0", 11);

fn steam_path<'a>(extra: &[&'a str]) -> Vec<&'a str> {
    let mut v = STEAM.to_vec();
    v.extend_from_slice(extra);
    v
}

pub fn primary_root() -> Option<PathBuf> {
    let roots = rare_library::steam::find_roots();
    roots.iter().find(|r| r.primary).or(roots.first()).map(|r| r.path.clone())
}

fn config_path(root: &Path) -> PathBuf {
    root.join("config/config.vdf")
}

fn tools_dir(root: &Path) -> PathBuf {
    root.join("compatibilitytools.d")
}

/// Backs the file up once, edits, verifies the bytes on disk and swaps them in.
fn edit_config(path: &Path, still_closed: &dyn Fn() -> bool, f: &dyn Fn(&str) -> Result<String, String>) -> Result<bool, String> {
    let old = fs::read_to_string(path).map_err(|e| format!("Couldn't read {}: {e}", path.display()))?;
    let new = f(&old)?;
    if new == old {
        return Ok(false);
    }
    let bak = path.with_extension("vdf.bak-rare");
    if !bak.exists() {
        fs::copy(path, &bak).map_err(|e| format!("Couldn't back up {}: {e}", path.display()))?;
    }
    let tmp = path.with_extension("vdf.rare-tmp");
    let write = || -> std::io::Result<()> {
        let mut f = fs::File::create(&tmp)?;
        f.write_all(new.as_bytes())?;
        f.sync_all()?;
        if let Ok(m) = fs::metadata(path) {
            let _ = fs::set_permissions(&tmp, m.permissions());
        }
        Ok(())
    };
    if let Err(e) = write() {
        let _ = fs::remove_file(&tmp);
        return Err(format!("Couldn't write {}: {e}", tmp.display()));
    }
    // What is on disk is what was checked, and Steam is still closed.
    if fs::read_to_string(&tmp).ok().as_deref() != Some(new.as_str()) || !still_closed() {
        let _ = fs::remove_file(&tmp);
        return Err("Steam started while its settings were being edited; nothing was changed.".into());
    }
    fs::rename(&tmp, path).map_err(|e| {
        let _ = fs::remove_file(&tmp);
        format!("Couldn't replace {}: {e}", path.display())
    })?;
    Ok(true)
}

// ---- tools -------------------------------------------------------------------------------------

#[derive(Serialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Tool {
    /// Steam's internal name, the value stored in CompatToolMapping.
    pub name: String,
    pub label: String,
    /// "valve", "experimental", "ge", "cachyos" or "other".
    pub kind: String,
    /// An old build nothing needs (the user can remove it).
    pub stale: bool,
}

/// Highest "Proton N.M" in any Steam library, as Valve's internal name `proton_N`.
fn valve_stable(libs: &[PathBuf]) -> Option<Tool> {
    let mut best: Option<(u32, u32, String)> = None;
    for lib in libs {
        let Ok(rd) = fs::read_dir(lib.join("steamapps/common")) else { continue };
        for e in rd.flatten() {
            let n = e.file_name().to_string_lossy().into_owned();
            let Some(v) = n.strip_prefix("Proton ") else { continue };
            let Some((a, b)) = v.split_once('.') else { continue };
            let (Ok(a), Ok(b)) = (a.parse::<u32>(), b.parse::<u32>()) else { continue };
            if e.path().join("proton").is_file() && best.as_ref().is_none_or(|(x, y, _)| (a, b) > (*x, *y)) {
                best = Some((a, b, n));
            }
        }
    }
    best.map(|(a, _, n)| Tool { name: format!("proton_{a}"), label: n, kind: "valve".into(), stale: false })
}

fn valve_experimental(libs: &[PathBuf]) -> Option<Tool> {
    libs.iter().any(|l| l.join("steamapps/common/Proton - Experimental/proton").is_file()).then(|| Tool {
        name: "proton_experimental".into(),
        label: "Proton Experimental".into(),
        kind: "experimental".into(),
        stale: false,
    })
}

/// The Valve build a device defaults to: the newest stable Proton installed, or `NEWEST_STABLE`
/// when nothing that new is installed yet (a fresh device has no Proton at all until Steam fetches
/// one for the first Windows game, and Steam's own default then is Proton Experimental).
fn stable_default(libs: &[PathBuf]) -> Tool {
    let (name, label, major) = NEWEST_STABLE;
    match valve_stable(libs) {
        Some(t) if t.name.strip_prefix("proton_").and_then(|n| n.parse::<u32>().ok()).is_some_and(|n| n >= major) => t,
        _ => Tool { name: name.into(), label: label.into(), kind: "valve".into(), stale: false },
    }
}

/// Steam's internal tool name for the runtime Valve tested a game with on Steam Deck
/// (appinfo `recommended_runtime`, see `rare_library::appinfo::AppMeta::runtime`). None for
/// "proton-stable" (the default covers it), a native build, and anything not understood.
///   "proton-experimental" -> proton_experimental, "proton-hotfix" -> proton_hotfix,
///   "proton-11.0-beta" -> proton_11, "proton-9.0-4" -> proton_9, "proton-6.3" -> proton_63
///   (Valve names N.0 builds proton_N and older point releases proton_NM).
pub fn tested_tool(runtime: &str) -> Option<String> {
    let r = runtime.trim().to_ascii_lowercase();
    match r.as_str() {
        "proton-experimental" => return Some("proton_experimental".into()),
        "proton-hotfix" => return Some("proton_hotfix".into()),
        _ => {}
    }
    let v = r.strip_prefix("proton-")?;
    let num = v.split('-').next()?;
    let (a, b) = num.split_once('.').unwrap_or((num, "0"));
    let (a, b) = (a.parse::<u32>().ok()?, b.parse::<u32>().ok()?);
    if !(3..100).contains(&a) {
        return None;
    }
    Some(if b == 0 { format!("proton_{a}") } else { format!("proton_{a}{b}") })
}

/// How the game page names a tool that may not be installed yet.
fn tool_label(name: &str, tools: &[Tool]) -> String {
    if let Some(t) = tools.iter().find(|t| t.name == name) {
        return t.label.clone();
    }
    match name {
        "proton_experimental" => "Proton Experimental".into(),
        "proton_hotfix" => "Proton Hotfix".into(),
        n => match n.strip_prefix("proton_").and_then(|v| v.parse::<u32>().ok()) {
            Some(v) if v >= 7 => format!("Proton {v}.0"),
            _ => n.into(),
        },
    }
}

/// Installed Steam apps (appmanifest_<id>.acf in every library Steam knows).
fn installed_appids(root: &Path) -> std::collections::HashSet<u32> {
    let mut out = std::collections::HashSet::new();
    for lib in rare_library::steam::registered_libraries(root) {
        let Ok(rd) = fs::read_dir(lib.join("steamapps")) else { continue };
        for e in rd.flatten() {
            let n = e.file_name().to_string_lossy().into_owned();
            if let Some(id) = n.strip_prefix("appmanifest_").and_then(|x| x.strip_suffix(".acf")).and_then(|x| x.parse::<u32>().ok()) {
                out.insert(id);
            }
        }
    }
    out
}

/// The tool Valve tested each of `appids` with, when it is not Valve's stable build (Windows games
/// only; a game with a Linux build runs natively).
fn tested_tools(root: &Path, appids: &std::collections::HashSet<u32>) -> std::collections::HashMap<u32, String> {
    rare_library::appinfo::read(root, appids)
        .into_iter()
        .filter(|(_, m)| !m.oslist.split(',').any(|o| o.trim() == "linux"))
        .filter_map(|(id, m)| Some((id, tested_tool(&m.runtime)?)))
        .collect()
}

/// Tools in compatibilitytools.d, named by the first key of their compatibilitytool.vdf.
fn community_tools(root: &Path) -> Vec<Tool> {
    let mut out = Vec::new();
    let Ok(rd) = fs::read_dir(tools_dir(root)) else { return out };
    for e in rd.flatten() {
        let dir = e.file_name().to_string_lossy().into_owned();
        if dir.starts_with('.') {
            continue;
        }
        let Ok(text) = fs::read_to_string(e.path().join("compatibilitytool.vdf")) else { continue };
        let Ok(names) = vdf::keys(&text, &["compatibilitytools", "compat_tools"]) else { continue };
        let Some(name) = names.into_iter().next() else { continue };
        let label = vdf::get(&text, &["compatibilitytools", "compat_tools", &name, "display_name"]).ok().flatten().unwrap_or_else(|| name.clone());
        let lower = name.to_ascii_lowercase();
        let kind = if lower.starts_with("ge-proton") {
            "ge"
        } else if lower.contains("cachyos") {
            "cachyos"
        } else {
            "other"
        };
        out.push(Tool { stale: lower.starts_with("ulwgl-"), name, label, kind: kind.into() });
    }
    out.sort_by(|a, b| a.label.cmp(&b.label));
    out
}

pub fn tools(root: &Path) -> Vec<Tool> {
    let libs = rare_library::steam::registered_libraries(root);
    let mut v = Vec::new();
    v.extend(valve_stable(&libs));
    v.extend(valve_experimental(&libs));
    v.extend(community_tools(root));
    v
}

#[derive(Serialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct ProtonStatus {
    pub tools: Vec<Tool>,
    /// Steam's global default tool, if one is set.
    pub global: Option<String>,
    /// The per-game override for the asked app, if one is set (in Steam or on the game page; not
    /// the one Rare keeps for `tested`).
    pub game: Option<String>,
    /// Community kinds ("ge", "cachyos") with nothing installed yet.
    pub installable: Vec<String>,
    /// The tool Valve tested this game with on Steam Deck, when it isn't Valve's stable build: the
    /// game runs on it unless the player picks another (`apply_tested`).
    pub tested: Option<String>,
    /// `tested`'s name for people ("Proton 11.0"), also when it isn't installed yet.
    pub tested_label: Option<String>,
}

fn mapping(text: &str, id: &str) -> Option<(String, String)> {
    let name = vdf::get(text, &steam_path(&["CompatToolMapping", id, "name"])).ok().flatten().filter(|s| !s.is_empty())?;
    let prio = vdf::get(text, &steam_path(&["CompatToolMapping", id, "priority"])).ok().flatten().unwrap_or_default();
    Some((name, prio))
}

pub fn status(root: &Path, appid: Option<u64>) -> ProtonStatus {
    let text = fs::read_to_string(config_path(root)).unwrap_or_default();
    let tools = tools(root);
    let installable = ["ge", "cachyos"].iter().filter(|k| !tools.iter().any(|t| t.kind == **k)).map(|k| k.to_string()).collect();
    let game = appid.and_then(|a| mapping(&text, &a.to_string())).filter(|(_, p)| p != PRIORITY_TESTED).map(|(n, _)| n);
    let global = mapping(&text, "0").map(|(n, _)| n);
    let tested = appid
        .and_then(|a| u32::try_from(a).ok())
        .and_then(|a| tested_tools(root, &std::collections::HashSet::from([a])).remove(&a))
        .filter(|t| Some(t) != global.as_ref());
    let tested_label = tested.as_deref().map(|t| tool_label(t, &tools));
    ProtonStatus { global, game, tools, installable, tested, tested_label }
}

/// Drops one app's mapping, and the table when that was its last entry.
fn remove_mapping(text: &str, id: &str) -> Result<String, String> {
    let t = vdf::remove(text, &steam_path(&["CompatToolMapping", id]))?;
    let map = steam_path(&["CompatToolMapping"]);
    if vdf::has(&t, &map)? && vdf::keys(&t, &map)?.is_empty() {
        vdf::remove(&t, &map)
    } else {
        Ok(t)
    }
}

/// The per-game mappings for the tools Valve tested games with (`tested`), in config.vdf text:
/// added for every installed game that has one and no mapping of the player's, changed when Valve's
/// choice changes, and dropped when there is none any more or it is the global default. Mappings
/// the player made (any other priority) are never touched.
fn with_tested(text: &str, tested: &std::collections::HashMap<u32, String>, installed: &std::collections::HashSet<u32>) -> Result<String, String> {
    let mut t = text.to_string();
    let global = mapping(&t, "0").map(|(n, _)| n);
    let mut ids: Vec<u32> = installed.iter().copied().collect();
    ids.sort_unstable();
    for id in ids {
        let key = id.to_string();
        let have = mapping(&t, &key);
        if have.as_ref().is_some_and(|(_, p)| p != PRIORITY_TESTED) {
            continue;
        }
        let want = tested.get(&id).filter(|w| Some(*w) != global.as_ref());
        match (want, have) {
            (Some(w), Some((n, _))) if *w == n => {}
            (Some(w), _) => t = set_mapping(&t, &key, w, PRIORITY_TESTED)?,
            (None, Some(_)) => t = remove_mapping(&t, &key)?,
            (None, None) => {}
        }
    }
    Ok(t)
}

/// Every installed Steam game runs on the tool Valve tested it with on Steam Deck, unless the player
/// chose one. Rare starts Steam without -steamdeck (image/build/build.sh), so Steam runs as a
/// desktop client, and nothing confirms that a desktop client follows Valve's per-game choice
/// rather than the global default. A game Valve verified on another build (No Rest for the Wicked:
/// "proton-11.0-beta", 2026-07-30) then starts on whatever the default is, and ProtonDB has it
/// crashing right after Play on Bazzite until a specific Proton is forced. Written as a mapping of
/// the player's would be, so Steam honours it either way. Steam must be closed. Returns the app ids
/// whose mapping changed.
pub fn apply_tested(root: &Path, still_closed: &dyn Fn() -> bool) -> Result<Vec<u32>, String> {
    if !still_closed() || !config_path(root).is_file() {
        return Ok(Vec::new());
    }
    let installed = installed_appids(root);
    if installed.is_empty() {
        return Ok(Vec::new());
    }
    let tested = tested_tools(root, &installed);
    let changed = std::cell::RefCell::new(Vec::new());
    edit_config(&config_path(root), still_closed, &|text| {
        let t = with_tested(text, &tested, &installed)?;
        let mut c = changed.borrow_mut();
        c.clear();
        for id in &installed {
            if mapping(text, &id.to_string()) != mapping(&t, &id.to_string()) {
                c.push(*id);
            }
        }
        Ok(t)
    })?;
    let mut c = changed.into_inner();
    c.sort_unstable();
    Ok(c)
}

fn set_mapping(text: &str, id: &str, name: &str, priority: &str) -> Result<String, String> {
    let t = vdf::set(text, &steam_path(&["CompatToolMapping", id, "name"]), name)?;
    let t = vdf::set(&t, &steam_path(&["CompatToolMapping", id, "config"]), &vdf::get(&t, &steam_path(&["CompatToolMapping", id, "config"]))?.unwrap_or_default())?;
    vdf::set(&t, &steam_path(&["CompatToolMapping", id, "priority"]), priority)
}

/// A per-game choice (`None` goes back to the default). Steam must be closed.
pub fn set_game_tool(root: &Path, appid: u64, tool: Option<&str>, still_closed: &dyn Fn() -> bool) -> Result<(), String> {
    if !still_closed() {
        return Err("Steam is running.".into());
    }
    let id = appid.to_string();
    if let Some(t) = tool {
        if !tools(root).iter().any(|x| x.name == t) {
            return Err(format!("{t} is not installed."));
        }
    }
    // Back to the default: the tool Valve tested the game with when there is one, else Steam's global.
    let tested = match (tool, u32::try_from(appid)) {
        (None, Ok(a)) => tested_tools(root, &std::collections::HashSet::from([a])),
        _ => Default::default(),
    };
    edit_config(&config_path(root), still_closed, &|text| match tool {
        Some(t) => set_mapping(text, &id, t, PRIORITY_GAME),
        None => {
            let t = if mapping(text, &id).is_some() { remove_mapping(text, &id)? } else { text.to_string() };
            match u32::try_from(appid) {
                Ok(a) => with_tested(&t, &tested, &std::collections::HashSet::from([a])),
                Err(_) => Ok(t),
            }
        }
    })
    .map(|_| ())
}

/// Device defaults, once: Valve's stable Proton as the global tool when the user has not chosen one
/// (`stable_default`: named even before Steam installed it, so a fresh device never stays on Steam's
/// own default, Proton Experimental), and background Vulkan shader processing off (shader
/// pre-caching stays on). Nothing is touched while Steam runs, and nothing the user already set is
/// overridden. Returns what changed.
pub fn apply_defaults(root: &Path, marker: &Path, still_closed: &dyn Fn() -> bool) -> Result<Vec<&'static str>, String> {
    if marker.exists() || !still_closed() || !config_path(root).is_file() {
        return Ok(Vec::new());
    }
    let libs = rare_library::steam::registered_libraries(root);
    let stable = stable_default(&libs);
    let changed = std::cell::RefCell::new(Vec::new());
    edit_config(&config_path(root), still_closed, &|text| {
        let mut t = text.to_string();
        changed.borrow_mut().clear();
        if !vdf::has(&t, &steam_path(&["CompatToolMapping", "0"]))? {
            t = set_mapping(&t, "0", &stable.name, PRIORITY_GLOBAL)?;
            changed.borrow_mut().push("proton");
        }
        if !vdf::has(&t, &SHADER_BG)? {
            t = vdf::set(&t, &SHADER_BG, "0")?;
            changed.borrow_mut().push("shader-background");
        }
        Ok(t)
    })?;
    if let Some(dir) = marker.parent() {
        let _ = fs::create_dir_all(dir);
    }
    let _ = fs::write(marker, "1\n");
    Ok(changed.into_inner())
}

/// v2: v1 set the global Proton only when a stable build was already installed, which on a fresh
/// device it never was by the time Steam had a config, so those devices stayed on Steam's default.
fn defaults_marker() -> PathBuf {
    dirs::data_dir().unwrap_or_default().join("rare/steam-defaults-v2")
}

/// Called right before the launcher starts Steam. Never fails the start.
pub fn prepare_start() {
    if crate::launch::steam_running() {
        return;
    }
    let Some(root) = primary_root() else { return };
    match apply_defaults(&root, &defaults_marker(), &|| !crate::launch::steam_running()) {
        Ok(c) if !c.is_empty() => eprintln!("[steamcfg] applied defaults: {}", c.join(", ")),
        Ok(_) => {}
        Err(e) => eprintln!("[steamcfg] defaults skipped: {e}"),
    }
    match apply_tested(&root, &|| !crate::launch::steam_running()) {
        Ok(c) if !c.is_empty() => eprintln!("[steamcfg] Valve-tested Proton set for {c:?}"),
        Ok(_) => {}
        Err(e) => eprintln!("[steamcfg] Valve-tested Proton skipped: {e}"),
    }
}

/// Removes a community tool the user picked (not Valve's, not anything outside compatibilitytools.d).
pub fn remove_tool(root: &Path, name: &str) -> Result<(), String> {
    for e in fs::read_dir(tools_dir(root)).map_err(|e| e.to_string())?.flatten() {
        let dir = e.file_name().to_string_lossy().into_owned();
        if dir.starts_with('.') || !e.path().is_dir() || e.path().is_symlink() {
            continue;
        }
        let one = community_tools_in(&e.path(), &dir);
        if one.as_deref() == Some(name) {
            return fs::remove_dir_all(e.path()).map_err(|e| format!("Couldn't remove {name}: {e}"));
        }
    }
    Err(format!("{name} is not installed in compatibilitytools.d."))
}

fn community_tools_in(path: &Path, _dir: &str) -> Option<String> {
    let text = fs::read_to_string(path.join("compatibilitytool.vdf")).ok()?;
    vdf::keys(&text, &["compatibilitytools", "compat_tools"]).ok()?.into_iter().next()
}

// ---- install from GitHub releases --------------------------------------------------------------

fn hex(b: &[u8]) -> String {
    b.iter().map(|x| format!("{x:02x}")).collect()
}

struct Source {
    repo: &'static str,
}

fn source(kind: &str) -> Result<Source, String> {
    match kind {
        "ge" => Ok(Source { repo: "GloriousEggroll/proton-ge-custom" }),
        "cachyos" => Ok(Source { repo: "CachyOS/proton-cachyos" }),
        _ => Err(format!("Unknown Proton build {kind:?}.")),
    }
}

/// x86-64-v3 (what Zen 4 and every AVX2 CPU since Haswell supports), from /proc/cpuinfo flags.
fn cpu_is_v3(flags: &str) -> bool {
    let has = |f: &str| flags.split_whitespace().any(|x| x == f);
    ["avx", "avx2", "bmi1", "bmi2", "f16c", "fma", "abm", "movbe", "xsave"].iter().all(|f| has(f))
}

/// The archive to download out of a release's asset names.
pub fn pick_asset<'a>(kind: &str, names: &'a [String], v3: bool) -> Option<&'a String> {
    let ok = |n: &&String| !n.contains("aarch64") && !n.contains("arm64");
    match kind {
        "ge" => names.iter().filter(ok).find(|n| n.ends_with(".tar.gz")),
        _ => {
            let want = if v3 { "-x86_64_v3.tar.xz" } else { "-x86_64.tar.xz" };
            names.iter().filter(ok).find(|n| n.ends_with(want)).or_else(|| names.iter().filter(ok).find(|n| n.ends_with("-x86_64.tar.xz")))
        }
    }
}

/// The `.sha512sum` file for archive `name` among a release's asset names: `<archive>.sha512sum`,
/// or the archive's name without its extension (GE-Proton since 11-10 publishes
/// `GE-Proton11-12-x86_64.sha512sum` beside `GE-Proton11-12-x86_64.tar.gz`, and an aarch64 pair).
pub fn sum_asset_for<'a>(name: &str, names: &'a [String]) -> Option<&'a String> {
    let stem = [".tar.gz", ".tar.xz", ".tar.zst"].iter().find_map(|e| name.strip_suffix(e)).unwrap_or(name);
    [format!("{name}.sha512sum"), format!("{stem}.sha512sum")].into_iter().find_map(|want| names.iter().find(|n| **n == want))
}

/// The hash in a `.sha512sum` file ("<hex>  <name>") for `name`.
pub fn parse_sha512sum(text: &str, name: &str) -> Option<String> {
    text.lines().find_map(|l| {
        let (h, f) = l.split_once(char::is_whitespace)?;
        let f = f.trim().trim_start_matches('*');
        (f == name && h.len() == 128 && h.bytes().all(|b| b.is_ascii_hexdigit())).then(|| h.to_ascii_lowercase())
    })
}

fn agent() -> ureq::Agent {
    ureq::AgentBuilder::new().timeout_connect(Duration::from_secs(30)).timeout_read(Duration::from_secs(60)).user_agent(UA).build()
}

fn get_text(url: &str) -> Result<String, String> {
    agent().get(url).call().map_err(|e| format!("Request to {url} failed: {e}"))?.into_string().map_err(|e| e.to_string())
}

/// Installs the latest GE-Proton or Proton-CachyOS into compatibilitytools.d. The archive's
/// SHA-512 must match the release's own `.sha512sum` file (and SHA-256 the GitHub asset digest when
/// the API gives one) before anything is unpacked. Returns the tool's internal name.
pub fn install(ctx: &Ctx, root: &Path, kind: &str) -> Result<String, String> {
    let src = source(kind)?;
    let emit = |phase: &str, done: u64, total: u64| {
        ctx.send(Event::ProtonInstall(ProtonProgress { kind: kind.to_string(), phase: phase.to_string(), done, total }));
    };
    emit("lookup", 0, 0);
    let rel: serde_json::Value = serde_json::from_str(&get_text(&format!("https://api.github.com/repos/{}/releases/latest", src.repo))?).map_err(|e| e.to_string())?;
    let assets = rel["assets"].as_array().ok_or("The release has no files.")?;
    let names: Vec<String> = assets.iter().filter_map(|a| a["name"].as_str().map(String::from)).collect();
    let v3 = fs::read_to_string("/proc/cpuinfo").map(|t| t.lines().find(|l| l.starts_with("flags")).is_some_and(|l| cpu_is_v3(l) || cpu_is_v3(&l.replace("lzcnt", "abm")))).unwrap_or(false);
    let name = pick_asset(kind, &names, v3).ok_or("No x86-64 build in the latest release.")?.clone();
    let asset = assets.iter().find(|a| a["name"].as_str() == Some(&name)).ok_or("Asset vanished.")?;
    let size = asset["size"].as_u64().ok_or("The release gives no size.")?;
    let url = asset["browser_download_url"].as_str().ok_or("The release gives no link.")?.to_string();
    let sum_name = sum_asset_for(&name, &names).ok_or("This release publishes no checksum, so it is not installed.")?;
    let sum_asset = assets.iter().find(|a| a["name"].as_str() == Some(sum_name.as_str())).ok_or("Asset vanished.")?;
    let sum_url = sum_asset["browser_download_url"].as_str().ok_or("The release gives no checksum link.")?;
    let want512 = parse_sha512sum(&get_text(sum_url)?, &name).ok_or("The checksum file does not list the archive.")?;
    let want256 = asset["digest"].as_str().and_then(|d| d.strip_prefix("sha256:")).map(str::to_string);

    let dir = tools_dir(root);
    fs::create_dir_all(&dir).map_err(|e| format!("Couldn't create {}: {e}", dir.display()))?;
    let work = dir.join(format!(".rare-dl-{}", std::process::id()));
    let _ = fs::remove_dir_all(&work);
    fs::create_dir_all(&work).map_err(|e| e.to_string())?;
    let r = (|| -> Result<String, String> {
        let archive = work.join(&name);
        let resp = agent().get(&url).call().map_err(|e| format!("The download failed: {e}"))?;
        let mut body = resp.into_reader().take(size + 1);
        let mut f = fs::File::create(&archive).map_err(|e| e.to_string())?;
        let (mut h512, mut h256) = (Sha512::new(), Sha256::new());
        let mut buf = vec![0u8; 256 * 1024];
        let (mut done, mut last) = (0u64, std::time::Instant::now());
        emit("download", 0, size);
        loop {
            let n = match body.read(&mut buf) {
                Ok(0) => break,
                Ok(n) => n,
                Err(e) if e.kind() == std::io::ErrorKind::Interrupted => continue,
                Err(e) => return Err(format!("The download stopped: {e}")),
            };
            done += n as u64;
            if done > size {
                return Err("The download is larger than the release says.".into());
            }
            h512.update(&buf[..n]);
            h256.update(&buf[..n]);
            f.write_all(&buf[..n]).map_err(|e| e.to_string())?;
            if last.elapsed() > Duration::from_millis(400) {
                emit("download", done, size);
                last = std::time::Instant::now();
            }
        }
        f.sync_all().map_err(|e| e.to_string())?;
        emit("verify", done, size);
        if done != size || hex(&h512.finalize()) != want512 || want256.as_ref().is_some_and(|w| !w.eq_ignore_ascii_case(&hex(&h256.finalize()))) {
            return Err("The download did not match its checksum, so it was thrown away.".into());
        }
        emit("unpack", done, size);
        let out = work.join("out");
        fs::create_dir_all(&out).map_err(|e| e.to_string())?;
        let st = std::process::Command::new("tar").arg("-xf").arg(&archive).arg("-C").arg(&out).status().map_err(|e| format!("tar failed to start: {e}"))?;
        if !st.success() {
            return Err("The archive could not be unpacked.".into());
        }
        let tops: Vec<_> = fs::read_dir(&out).map_err(|e| e.to_string())?.flatten().collect();
        let [top] = tops.as_slice() else { return Err("The archive has an unexpected layout.".into()) };
        let dname = top.file_name().to_string_lossy().into_owned();
        if !top.path().is_dir() || dname.is_empty() || !dname.bytes().all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'_' | b'-')) || dname.starts_with('.') {
            return Err("The archive has an unexpected layout.".into());
        }
        let tool = community_tools_in(&top.path(), &dname).ok_or("The archive is not a Proton build (no compatibilitytool.vdf).")?;
        let dest = dir.join(&dname);
        if dest.exists() {
            return Ok(tool);
        }
        fs::rename(top.path(), &dest).map_err(|e| format!("Couldn't install into {}: {e}", dest.display()))?;
        Ok(tool)
    })();
    let _ = fs::remove_dir_all(&work);
    emit(if r.is_ok() { "done" } else { "failed" }, 0, 0);
    r
}


// ---- launch options ----------------------------------------------------------------------------

const LOCAL_APPS: [&str; 5] = ["UserLocalConfigStore", "Software", "Valve", "Steam", "apps"];

/// Every Steam user's localconfig.vdf, the most recently changed first.
fn local_configs(root: &Path) -> Vec<PathBuf> {
    let mut v: Vec<(std::time::SystemTime, PathBuf)> = fs::read_dir(root.join("userdata"))
        .into_iter()
        .flatten()
        .flatten()
        .filter(|u| u.file_name().to_str().is_some_and(|n| n != "0" && n.chars().all(|c| c.is_ascii_digit())))
        .map(|u| u.path().join("config/localconfig.vdf"))
        .filter_map(|p| Some((fs::metadata(&p).ok()?.modified().ok()?, p)))
        .collect();
    v.sort_by(|a, b| b.0.cmp(&a.0));
    v.into_iter().map(|(_, p)| p).collect()
}

/// A game's launch options as Steam has them (the newest user's), empty when none.
pub fn launch_options(root: &Path, appid: u64) -> Option<String> {
    let id = appid.to_string();
    let mut path = LOCAL_APPS.to_vec();
    path.extend([id.as_str(), "LaunchOptions"]);
    let p = local_configs(root).into_iter().next()?;
    let text = fs::read_to_string(p).ok()?;
    Some(vdf::get(&text, &path).ok().flatten().unwrap_or_default())
}

/// Sets (empty: clears) a game's launch options for every Steam user. Steam must be closed.
pub fn set_launch_options(root: &Path, appid: u64, opts: &str, still_closed: &dyn Fn() -> bool) -> Result<(), String> {
    if !still_closed() {
        return Err("Steam is running.".into());
    }
    let files = local_configs(root);
    if files.is_empty() {
        return Err("Sign in to Steam first.".into());
    }
    let id = appid.to_string();
    let mut path = LOCAL_APPS.to_vec();
    path.extend([id.as_str(), "LaunchOptions"]);
    let opts = opts.trim();
    for f in files {
        edit_config(&f, still_closed, &|text| if opts.is_empty() { vdf::remove(text, &path) } else { vdf::set(text, &path, opts) })?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicU32, Ordering};

    static N: AtomicU32 = AtomicU32::new(0);

    /// A fake Steam root with Proton 10.0 and 11.0, a stale community tool and a config.vdf.
    fn fixture(config: &str) -> PathBuf {
        let root = std::env::temp_dir().join(format!("rare-steamcfg-{}-{}", std::process::id(), N.fetch_add(1, Ordering::SeqCst)));
        let _ = fs::remove_dir_all(&root);
        for p in ["Proton 10.0", "Proton 11.0", "Proton - Experimental"] {
            fs::create_dir_all(root.join("steamapps/common").join(p)).unwrap();
            fs::write(root.join("steamapps/common").join(p).join("proton"), "#!/bin/sh\n").unwrap();
        }
        fs::create_dir_all(root.join("compatibilitytools.d/ULWGL-Proton-8.0-5-3")).unwrap();
        fs::write(
            root.join("compatibilitytools.d/ULWGL-Proton-8.0-5-3/compatibilitytool.vdf"),
            "\"compatibilitytools\"\n{\n  \"compat_tools\"\n  {\n    \"ULWGL-Proton-8.0-5-3\" // Internal name\n    {\n      \"install_path\" \".\"\n      \"display_name\" \"ULWGL-Proton-8.0-5-3\"\n    }\n  }\n}\n",
        )
        .unwrap();
        fs::create_dir_all(root.join("config")).unwrap();
        fs::write(config_path(&root), config).unwrap();
        root
    }

    const CFG: &str = "\"InstallConfigStore\"\n{\n\t\"Software\"\n\t{\n\t\t\"Valve\"\n\t\t{\n\t\t\t\"Steam\"\n\t\t\t{\n\t\t\t\t\"AutoUpdateWindowEnabled\"\t\t\"0\"\n\t\t\t\t\"ShaderCacheManager\"\n\t\t\t\t{\n\t\t\t\t\t\"HasCurrentBucket\"\t\t\"1\"\n\t\t\t\t}\n\t\t\t}\n\t\t}\n\t}\n}\n";
    const OPEN: &dyn Fn() -> bool = &|| true;

    #[test]
    fn lists_tools_and_flags_the_stale_one() {
        let root = fixture(CFG);
        let t = tools(&root);
        assert_eq!(t[0].name, "proton_11");
        assert_eq!(t[0].label, "Proton 11.0");
        assert_eq!(t[1].name, "proton_experimental");
        let old = t.iter().find(|x| x.stale).unwrap();
        assert_eq!((old.name.as_str(), old.kind.as_str()), ("ULWGL-Proton-8.0-5-3", "other"));
        assert_eq!(status(&root, None).installable, ["ge", "cachyos"]);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn defaults_apply_once_back_up_and_roundtrip() {
        let root = fixture(CFG);
        let marker = root.join("marker");
        let c = apply_defaults(&root, &marker, OPEN).unwrap();
        assert_eq!(c, ["proton", "shader-background"]);
        let after = fs::read_to_string(config_path(&root)).unwrap();
        assert_eq!(fs::read_to_string(root.join("config/config.vdf.bak-rare")).unwrap(), CFG);
        assert_eq!(status(&root, None).global.as_deref(), Some("proton_11"));
        assert_eq!(vdf::get(&after, &SHADER_BG).unwrap().as_deref(), Some("0"));
        assert_eq!(vdf::get(&after, &steam_path(&["CompatToolMapping", "0", "priority"])).unwrap().as_deref(), Some("75"));
        assert!(after.contains("\"AutoUpdateWindowEnabled\"\t\t\"0\""));
        // Second run: marker present, file untouched.
        assert!(apply_defaults(&root, &marker, OPEN).unwrap().is_empty());
        assert_eq!(fs::read_to_string(config_path(&root)).unwrap(), after);
        assert!(!root.join("config/config.vdf.rare-tmp").exists());
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn defaults_never_override_a_user_choice() {
        let cfg = CFG.replace("\t\t\t\t\"ShaderCacheManager\"", "\t\t\t\t\"CompatToolMapping\"\n\t\t\t\t{\n\t\t\t\t\t\"0\"\n\t\t\t\t\t{\n\t\t\t\t\t\t\"name\"\t\t\"proton_experimental\"\n\t\t\t\t\t}\n\t\t\t\t}\n\t\t\t\t\"ShaderCacheManager\"").replace("\"HasCurrentBucket\"\t\t\"1\"", "\"HasCurrentBucket\"\t\t\"1\"\n\t\t\t\t\t\"EnableShaderBackgroundProcessing\"\t\t\"1\"");
        let root = fixture(&cfg);
        let c = apply_defaults(&root, &root.join("marker"), OPEN).unwrap();
        assert!(c.is_empty());
        assert_eq!(fs::read_to_string(config_path(&root)).unwrap(), cfg);
        assert_eq!(status(&root, None).global.as_deref(), Some("proton_experimental"));
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn nothing_changes_while_steam_runs_or_on_a_broken_file() {
        let root = fixture(CFG);
        assert!(apply_defaults(&root, &root.join("marker"), &|| false).unwrap().is_empty());
        assert_eq!(fs::read_to_string(config_path(&root)).unwrap(), CFG);
        assert!(set_game_tool(&root, 1145360, Some("proton_11"), &|| false).is_err());
        let broken = "\"InstallConfigStore\"\n{\n\t\"Software\"\n";
        fs::write(config_path(&root), broken).unwrap();
        assert!(apply_defaults(&root, &root.join("marker"), OPEN).is_err());
        assert_eq!(fs::read_to_string(config_path(&root)).unwrap(), broken);
        assert!(!root.join("marker").exists());
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn per_game_choice_set_and_clear() {
        let root = fixture(CFG);
        assert!(set_game_tool(&root, 1145360, Some("GE-Proton99"), OPEN).is_err(), "unknown tool refused");
        set_game_tool(&root, 1145360, Some("proton_experimental"), OPEN).unwrap();
        assert_eq!(status(&root, Some(1145360)).game.as_deref(), Some("proton_experimental"));
        assert_eq!(status(&root, Some(1)).game, None);
        set_game_tool(&root, 1145360, None, OPEN).unwrap();
        assert_eq!(fs::read_to_string(config_path(&root)).unwrap(), CFG);
        fs::remove_dir_all(root).unwrap();
    }

    /// appcache/appinfo.vdf (format 0x28, keys inline) with (appid, oslist, recommended_runtime).
    fn appinfo(apps: &[(u32, &str, &str)]) -> Vec<u8> {
        let mut b = Vec::new();
        b.extend(0x0756_4428u32.to_le_bytes());
        b.extend(1u32.to_le_bytes());
        for (id, os, rt) in apps {
            let mut kv = Vec::new();
            let open = |kv: &mut Vec<u8>, k: &str| {
                kv.push(0);
                kv.extend(k.as_bytes());
                kv.push(0);
            };
            let put = |kv: &mut Vec<u8>, k: &str, v: &str| {
                kv.push(1);
                kv.extend(k.as_bytes());
                kv.push(0);
                kv.extend(v.as_bytes());
                kv.push(0);
            };
            open(&mut kv, "appinfo");
            open(&mut kv, "common");
            put(&mut kv, "name", &format!("Game {id}"));
            put(&mut kv, "type", "Game");
            put(&mut kv, "oslist", os);
            open(&mut kv, "steam_deck_compatibility");
            put(&mut kv, "category", "3");
            open(&mut kv, "configuration");
            put(&mut kv, "recommended_runtime", rt);
            kv.extend([8, 8, 8, 8, 8]);
            let mut entry = vec![0u8; 4 + 4 + 8 + 20 + 4 + 20];
            entry.extend(kv);
            b.extend(id.to_le_bytes());
            b.extend((entry.len() as u32).to_le_bytes());
            b.extend(entry);
        }
        b.extend(0u32.to_le_bytes());
        b
    }

    /// `fixture` plus installed games (appmanifests in the root's own library) and their app info.
    fn with_games(config: &str, apps: &[(u32, &str, &str)]) -> PathBuf {
        let root = fixture(config);
        fs::create_dir_all(root.join("appcache")).unwrap();
        fs::write(root.join("appcache/appinfo.vdf"), appinfo(apps)).unwrap();
        for (id, _, _) in apps {
            fs::write(root.join(format!("steamapps/appmanifest_{id}.acf")), format!("\"AppState\"\n{{\n\t\"appid\"\t\t\"{id}\"\n}}\n")).unwrap();
        }
        root
    }

    fn mapping_of(root: &Path, id: &str) -> Option<(String, String)> {
        mapping(&fs::read_to_string(config_path(root)).unwrap(), id)
    }

    #[test]
    fn tested_runtimes_name_steams_tools() {
        assert_eq!(tested_tool("proton-11.0-beta").as_deref(), Some("proton_11"));
        assert_eq!(tested_tool("proton-9.0-4").as_deref(), Some("proton_9"));
        assert_eq!(tested_tool("Proton-Experimental").as_deref(), Some("proton_experimental"));
        assert_eq!(tested_tool("proton-hotfix").as_deref(), Some("proton_hotfix"));
        assert_eq!(tested_tool("proton-6.3").as_deref(), Some("proton_63"));
        assert_eq!(tested_tool("proton-8").as_deref(), Some("proton_8"));
        for none in ["proton-stable", "native", "", "proton-", "proton-x.y", "steamlinuxruntime"] {
            assert_eq!(tested_tool(none), None, "{none}");
        }
        assert_eq!(tool_label("proton_9", &[]), "Proton 9.0");
        assert_eq!(tool_label("proton_experimental", &[]), "Proton Experimental");
    }

    #[test]
    fn a_fresh_device_defaults_to_valves_newest_stable_before_it_is_installed() {
        let root = fixture(CFG);
        for p in ["Proton 10.0", "Proton 11.0", "Proton - Experimental"] {
            fs::remove_dir_all(root.join("steamapps/common").join(p)).unwrap();
        }
        // Steam's own default on a fresh client is Proton Experimental (its compat_log: "Mapping
        // AppID 0 to tool "proton_experimental" with priority 75"); Rare names the stable build.
        assert_eq!(apply_defaults(&root, &root.join("marker"), OPEN).unwrap(), ["proton", "shader-background"]);
        assert_eq!(status(&root, None).global.as_deref(), Some(NEWEST_STABLE.0));
        fs::remove_dir_all(&root).unwrap();
        // An older stable build installed is not enough; a newer one is kept.
        let root = fixture(CFG);
        fs::remove_dir_all(root.join("steamapps/common/Proton 11.0")).unwrap();
        assert_eq!(stable_default(&[root.clone()]).name, "proton_11");
        fs::create_dir_all(root.join("steamapps/common/Proton 12.0")).unwrap();
        fs::write(root.join("steamapps/common/Proton 12.0/proton"), "").unwrap();
        assert_eq!(stable_default(&[root.clone()]).name, "proton_12");
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn games_run_on_what_valve_tested_them_with_unless_the_player_chose() {
        let cfg = CFG.replace("\t\t\t\t\"ShaderCacheManager\"", "\t\t\t\t\"CompatToolMapping\"\n\t\t\t\t{\n\t\t\t\t\t\"0\"\n\t\t\t\t\t{\n\t\t\t\t\t\t\"name\"\t\t\"proton_10\"\n\t\t\t\t\t\t\"config\"\t\t\"\"\n\t\t\t\t\t\t\"priority\"\t\t\"75\"\n\t\t\t\t\t}\n\t\t\t\t\t\"600\"\n\t\t\t\t\t{\n\t\t\t\t\t\t\"name\"\t\t\"GE-Proton11-16\"\n\t\t\t\t\t\t\"config\"\t\t\"\"\n\t\t\t\t\t\t\"priority\"\t\t\"250\"\n\t\t\t\t\t}\n\t\t\t\t}\n\t\t\t\t\"ShaderCacheManager\"");
        let root = with_games(
            &cfg,
            &[
                (1371980, "windows", "proton-11.0-beta"), // No Rest for the Wicked
                (291550, "windows,macos", "proton-stable"), // Brawlhalla
                (400, "windows", "proton-experimental"),
                (500, "windows,linux", "proton-9.0"),     // has a Linux build: native
                (600, "windows", "proton-experimental"),  // the player chose GE-Proton
            ],
        );
        assert_eq!(apply_tested(&root, OPEN).unwrap(), [400, 1371980]);
        assert_eq!(mapping_of(&root, "1371980"), Some(("proton_11".into(), "200".into())));
        assert_eq!(mapping_of(&root, "400"), Some(("proton_experimental".into(), "200".into())));
        assert_eq!(mapping_of(&root, "291550"), None, "stable: the global default covers it");
        assert_eq!(mapping_of(&root, "500"), None);
        assert_eq!(mapping_of(&root, "600"), Some(("GE-Proton11-16".into(), "250".into())));
        assert_eq!(mapping_of(&root, "0"), Some(("proton_10".into(), "75".into())));
        // Applying again changes nothing.
        let once = fs::read_to_string(config_path(&root)).unwrap();
        assert!(apply_tested(&root, OPEN).unwrap().is_empty());
        assert_eq!(fs::read_to_string(config_path(&root)).unwrap(), once);
        // The game page: the tested tool is the default, not the player's choice.
        let st = status(&root, Some(1371980));
        assert_eq!((st.game, st.tested.as_deref(), st.tested_label.as_deref()), (None, Some("proton_11"), Some("Proton 11.0")));
        assert_eq!(status(&root, Some(600)).game.as_deref(), Some("GE-Proton11-16"));
        assert_eq!(status(&root, Some(291550)).tested, None);
        // The player picks a tool, then goes back to the default: Valve's choice again.
        set_game_tool(&root, 400, Some("proton_11"), OPEN).unwrap();
        assert_eq!(mapping_of(&root, "400"), Some(("proton_11".into(), "250".into())));
        assert!(apply_tested(&root, OPEN).unwrap().is_empty(), "the player's choice stays");
        set_game_tool(&root, 400, None, OPEN).unwrap();
        assert_eq!(mapping_of(&root, "400"), Some(("proton_experimental".into(), "200".into())));
        // Nothing is written while Steam runs.
        fs::write(root.join("appcache/appinfo.vdf"), appinfo(&[(1371980, "windows", "proton-stable")])).unwrap();
        assert!(apply_tested(&root, &|| false).unwrap().is_empty());
        // Valve's choice is now the stable build: Rare's mapping goes, the player's stays.
        assert_eq!(apply_tested(&root, OPEN).unwrap(), [400, 1371980]);
        assert_eq!(mapping_of(&root, "1371980"), None);
        assert_eq!(mapping_of(&root, "600"), Some(("GE-Proton11-16".into(), "250".into())));
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn a_tested_tool_equal_to_the_global_default_needs_no_mapping() {
        let root = with_games(CFG, &[(1371980, "windows", "proton-11.0-beta")]);
        apply_defaults(&root, &root.join("marker"), OPEN).unwrap();
        assert!(apply_tested(&root, OPEN).unwrap().is_empty());
        assert_eq!(mapping_of(&root, "1371980"), None);
        assert_eq!(status(&root, Some(1371980)).tested, None);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn removes_only_the_named_community_tool() {
        let root = fixture(CFG);
        assert!(remove_tool(&root, "proton_11").is_err());
        remove_tool(&root, "ULWGL-Proton-8.0-5-3").unwrap();
        assert!(!root.join("compatibilitytools.d/ULWGL-Proton-8.0-5-3").exists());
        assert!(root.join("steamapps/common/Proton 11.0/proton").exists());
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn picks_assets_and_parses_checksums() {
        let ge: Vec<String> = ["GE-Proton11-11-aarch64.sha512sum", "GE-Proton11-11-aarch64.tar.gz", "GE-Proton11-11-x86_64.sha512sum", "GE-Proton11-11-x86_64.tar.gz"].map(String::from).to_vec();
        assert_eq!(pick_asset("ge", &ge, true).unwrap(), "GE-Proton11-11-x86_64.tar.gz");
        // The checksum beside it is named without .tar.gz, and never the aarch64 one.
        assert_eq!(sum_asset_for("GE-Proton11-11-x86_64.tar.gz", &ge).unwrap(), "GE-Proton11-11-x86_64.sha512sum");
        // The older naming: the archive's whole name plus .sha512sum.
        let old: Vec<String> = ["GE-Proton10-25.tar.gz", "GE-Proton10-25.tar.gz.sha512sum"].map(String::from).to_vec();
        assert_eq!(sum_asset_for("GE-Proton10-25.tar.gz", &old).unwrap(), "GE-Proton10-25.tar.gz.sha512sum");
        assert!(sum_asset_for("GE-Proton11-11-x86_64.tar.gz", &old).is_none());
        let cy: Vec<String> = ["proton-cachyos-11.0-20261015-slr-arm64.tar.xz", "proton-cachyos-11.0-20261015-slr-x86_64.tar.xz", "proton-cachyos-11.0-20261015-slr-x86_64_v3.tar.xz"].map(String::from).to_vec();
        assert_eq!(pick_asset("cachyos", &cy, true).unwrap(), "proton-cachyos-11.0-20261015-slr-x86_64_v3.tar.xz");
        assert_eq!(pick_asset("cachyos", &cy, false).unwrap(), "proton-cachyos-11.0-20261015-slr-x86_64.tar.xz");
        let h = "a".repeat(128);
        assert_eq!(parse_sha512sum(&format!("{h}  GE-Proton11-11-x86_64.tar.gz\n"), "GE-Proton11-11-x86_64.tar.gz").as_deref(), Some(h.as_str()));
        assert!(parse_sha512sum(&format!("{h}  other.tar.gz\n"), "GE-Proton11-11-x86_64.tar.gz").is_none());
        assert!(parse_sha512sum("short  x\n", "x").is_none());
        assert!(cpu_is_v3("flags : fpu avx avx2 bmi1 bmi2 f16c fma abm movbe xsave"));
        assert!(!cpu_is_v3("flags : fpu avx"));
    }
}
