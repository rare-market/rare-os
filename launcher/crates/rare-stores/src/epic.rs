//! Epic Games through legendary: sign-in with the code Epic's own login page hands out, the owned
//! games (`legendary list --json`), installs, updates and repairs (`legendary install`), and cloud
//! saves (`legendary sync-saves`). Games start through `legendary launch --no-wine --wrapper
//! umu-run` (rare-launch), in Rare's prefix for the game.

use crate::tools::{self, LEGENDARY};
use crate::{read_json, Owned, Store};
use serde_json::Value;
use std::path::PathBuf;
use std::time::Duration;

/// Epic's login, ending on a page that shows the authorization code as JSON (legendary's own
/// client id). The login window's script turns that page into a navigation to [`DONE`].
pub const LOGIN_URL: &str = "https://www.epicgames.com/id/login?redirectUrl=https%3A%2F%2Fwww.epicgames.com%2Fid%2Fapi%2Fredirect%3FclientId%3D34a02cf8f4414e29b15921876da36f9a%26responseType%3Dcode";

/// Where the login window's script sends the code (never loads: the launcher takes it).
pub const DONE: &str = "https://rare.invalid/store-login";

/// Runs in every page of the login window: on Epic's redirect page, reads the code from the JSON
/// it shows and navigates to `DONE?store=epic&code=...`.
pub const LOGIN_SCRIPT: &str = r#"(function(){
  if (!/(^|\.)epicgames\.com$/.test(location.hostname) || location.pathname.indexOf('/id/api/redirect') !== 0) return;
  var tries = 0;
  var go = function(){
    try {
      var j = JSON.parse(document.body.innerText);
      var c = j.authorizationCode || '';
      if (!c && j.redirectUrl) { var m = /[?&]code=([^&]+)/.exec(j.redirectUrl); if (m) c = decodeURIComponent(m[1]); }
      location.href = 'https://rare.invalid/store-login?store=epic&code=' + encodeURIComponent(c);
    } catch (e) { if (++tries < 50) setTimeout(go, 200); }
  };
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', go); else go();
})();"#;

/// legendary's folder: `$LEGENDARY_CONFIG_PATH` or `~/.config/legendary`.
pub fn config_dir() -> PathBuf {
    std::env::var_os("LEGENDARY_CONFIG_PATH").map(PathBuf::from).unwrap_or_else(|| dirs::config_dir().unwrap_or_default().join("legendary"))
}

/// The signed-in account's display name.
pub fn account() -> Option<String> {
    let u = read_json(&config_dir().join("user.json"))?;
    u.get("displayName").and_then(Value::as_str).map(String::from).or_else(|| u.get("account_id").map(|_| "Signed in".to_string()))
}

const NET: Duration = Duration::from_secs(90);

/// What legendary printed on the last sign-in (`~/.cache/rare/epic/sign-in.log`; never the code).
pub fn sign_in_log() -> PathBuf {
    rare_library::umu::log_path("epic:sign-in")
}

/// The sign-in error for the player: why, in words, and where legendary's output is.
pub fn sign_in_error(tool_error: &str) -> String {
    let e = tool_error.to_lowercase();
    let why = if e.contains("corrective_action") || e.contains("continuationurl") {
        "Epic wants something from you first (new terms or a security step). Sign in at epicgames.com in the Browser, do what it asks, then sign in here again.".to_string()
    } else if e.contains("authorization_code_not_found") || e.contains("expired") || e.contains("invalid_grant") {
        "The sign-in code expired before Rare could use it. Sign in again.".to_string()
    } else if e.contains("connection") || e.contains("resolve") || e.contains("timed out") || e.contains("network") || e.contains("took too long") {
        "No connection to Epic. Check Wi-Fi and try again.".to_string()
    } else if e.contains("missing") {
        tool_error.to_string()
    } else {
        let mut t: String = tool_error.chars().take(160).collect();
        if t.is_empty() {
            t = "legendary stopped with an error".into();
        }
        format!("Epic said: {}. Try again.", t.trim_end_matches('.'))
    };
    format!("Couldn't sign in to Epic Games. {why} Details: {}", rare_library::umu::show_path(&sign_in_log()))
}

/// Signs in with the code from the login page. Returns the account name.
pub fn sign_in(code: &str) -> Result<String, String> {
    if code.is_empty() {
        return Err("Epic didn't send a sign-in code. Sign in again, and finish on Epic's page.".into());
    }
    let r = tools::run_logged(LEGENDARY, &["auth", "--code", code], &[], NET, &sign_in_log());
    crate::accounts_changed();
    if let Some(name) = account().filter(|_| r.is_ok()) {
        return Ok(name);
    }
    // legendary 0.21.1 exits 0 when Epic refuses the code; its last line is only "Login attempt
    // failed, please see log for details", so the reason is read from the log.
    let log = std::fs::read_to_string(sign_in_log()).unwrap_or_default();
    let why = log_reason(&log).or_else(|| r.err()).unwrap_or_else(|| "legendary kept no account".into());
    log::warn!("epic sign-in: {why}");
    Err(sign_in_error(&why))
}

/// The most telling line of legendary's log: Epic's error code when it gave one, else the last error.
pub fn log_reason(log: &str) -> Option<String> {
    let line = log.lines().find(|l| l.contains("errorCode") || l.contains("open the following URL")).or_else(|| log.lines().rev().find(|l| l.contains("ERROR:") || l.contains("CRITICAL:")))?;
    Some(tools::clean(line))
}

pub fn sign_out() -> Result<(), String> {
    let r = tools::run(LEGENDARY, &["auth", "--delete"], &[], Duration::from_secs(30)).map(|_| ());
    let _ = std::fs::remove_file(config_dir().join("user.json"));
    let _ = std::fs::remove_file(crate::owned_path(Store::Epic));
    crate::accounts_changed();
    r
}

fn image(meta: &Value, kind: &str) -> String {
    meta.pointer("/keyImages")
        .and_then(Value::as_array)
        .and_then(|a| a.iter().find(|i| i.get("type").and_then(Value::as_str) == Some(kind)))
        .and_then(|i| i.get("url").and_then(Value::as_str))
        .unwrap_or("")
        .to_string()
}

/// The owned games in `legendary list --json`'s output (DLC and Unreal content are left out).
pub fn parse_list(json: &str) -> Vec<Owned> {
    let Ok(Value::Array(list)) = serde_json::from_str::<Value>(json.trim()) else { return vec![] };
    list.iter()
        .filter_map(|g| {
            let app = g.get("app_name")?.as_str()?.to_string();
            let meta = g.get("metadata").cloned().unwrap_or(Value::Null);
            if meta.get("mainGameItem").is_some() {
                return None;
            }
            let title = g.get("app_title").and_then(Value::as_str).unwrap_or(&app).to_string();
            let cloud = meta.pointer("/customAttributes/CloudSaveFolder/value").and_then(Value::as_str).is_some_and(|s| !s.is_empty());
            let tall = image(&meta, "DieselGameBoxTall");
            let third_party = third_party_in(&meta).unwrap_or_default();
            Some(Owned {
                app_name: app,
                title,
                art_square: if tall.is_empty() { image(&meta, "Thumbnail") } else { tall },
                art_cover: image(&meta, "DieselGameBox"),
                art_logo: image(&meta, "DieselGameBoxLogo"),
                platform: "windows".into(),
                cloud,
                third_party,
            })
        })
        .collect()
}

/// Fetches the owned games and keeps them for the library. Returns how many.
pub fn refresh_owned() -> Result<usize, String> {
    let out = tools::run(LEGENDARY, &["list", "--json"], &[], Duration::from_secs(240))?;
    let list = parse_list(&out);
    let n = list.len();
    if n > 0 || out.trim() == "[]" {
        crate::save_owned(Store::Epic, list);
        crate::changed();
    }
    Ok(n)
}

/// legendary's installed.json: app name to (install path, version).
pub fn installed() -> Vec<(String, String, String)> {
    let Some(Value::Object(map)) = read_json(&config_dir().join("installed.json")) else { return vec![] };
    map.into_iter()
        .filter(|(_, g)| !g.get("is_dlc").and_then(Value::as_bool).unwrap_or(false))
        .map(|(app, g)| {
            let path = g.get("install_path").and_then(Value::as_str).unwrap_or("").to_string();
            let ver = g.get("version").and_then(Value::as_str).unwrap_or("").to_string();
            (app, path, ver)
        })
        .collect()
}

pub fn install_dir(app: &str) -> Option<String> {
    installed().into_iter().find(|(a, _, _)| a == app).map(|(_, p, _)| p).filter(|p| !p.is_empty())
}

/// Installed games with a newer build (asks Epic first; `legendary list-installed --check-updates`).
pub fn updates() -> Result<Vec<String>, String> {
    if account().is_none() {
        return Ok(vec![]);
    }
    let have = installed();
    if have.is_empty() {
        return Ok(vec![]);
    }
    tools::run(LEGENDARY, &["list-installed", "--check-updates", "--json"], &[], Duration::from_secs(120))?;
    let assets = read_json(&config_dir().join("assets.json")).unwrap_or(Value::Null);
    let latest = |app: &str| -> Option<String> {
        let list = assets.get("Windows").and_then(Value::as_array).or_else(|| assets.as_array())?;
        list.iter().find(|a| a.get("app_name").and_then(Value::as_str) == Some(app)).and_then(|a| a.get("build_version").and_then(Value::as_str)).map(String::from)
    };
    Ok(have.into_iter().filter(|(app, _, ver)| latest(app).is_some_and(|l| !ver.is_empty() && &l != ver)).map(|(a, _, _)| a).collect())
}

/// Download and install size (bytes) before installing (`legendary info --json`).
pub fn size(app: &str) -> Option<(u64, u64)> {
    let out = tools::run(LEGENDARY, &["info", app, "--json"], &[], Duration::from_secs(60)).ok()?;
    let v: Value = serde_json::from_str(out.trim()).ok()?;
    let m = v.get("manifest")?;
    Some((m.get("download_size")?.as_u64()?, m.get("disk_size")?.as_u64()?))
}

/// True when the game keeps saves in Epic's cloud (its metadata's CloudSaveFolder).
pub fn has_cloud_saves(app: &str) -> bool {
    if let Some(m) = read_json(&config_dir().join("metadata").join(format!("{app}.json"))) {
        return m.pointer("/metadata/customAttributes/CloudSaveFolder/value").and_then(Value::as_str).is_some_and(|s| !s.is_empty());
    }
    crate::load_owned(Store::Epic).iter().any(|o| o.app_name == app && o.cloud)
}

/// The store that installs a game Epic sells but does not download itself, as Epic writes it
/// ("UbisoftConnect", "Origin", "The EA App"): legendary's `third_party_store`, the metadata's
/// customAttributes ThirdPartyManagedApp, else ThirdPartyManagedProvider. None for an Epic game.
pub fn third_party_in(meta: &Value) -> Option<String> {
    attribute(meta, "ThirdPartyManagedApp").or_else(|| attribute(meta, "ThirdPartyManagedProvider"))
}

/// The partner account the game is redeemed on (customAttributes partnerLinkType: "ubisoft" for the
/// games `legendary activate --uplay` adds to a linked Ubisoft account).
pub fn partner_link_in(meta: &Value) -> Option<String> {
    attribute(meta, "partnerLinkType")
}

fn attribute(meta: &Value, key: &str) -> Option<String> {
    meta.pointer(&format!("/customAttributes/{key}/value")).and_then(Value::as_str).map(str::trim).filter(|s| !s.is_empty()).map(String::from)
}

/// The store that installs this game instead of Epic (`third_party_in`), from legendary's metadata
/// for it, else the owned list.
pub fn third_party(app: &str) -> Option<String> {
    if let Some(m) = read_json(&config_dir().join("metadata").join(format!("{app}.json"))) {
        return m.get("metadata").and_then(third_party_in);
    }
    crate::load_owned(Store::Epic).into_iter().find(|o| o.app_name == app).map(|o| o.third_party).filter(|s| !s.is_empty())
}

/// A third-party store by the name players know it by: "Ubisoft Connect", "EA app", else as Epic
/// wrote it.
pub fn store_name(raw: &str) -> String {
    let key: String = raw.chars().filter(|c| c.is_ascii_alphanumeric()).collect::<String>().to_ascii_lowercase();
    match key.as_str() {
        "ubisoftconnect" | "ubisoft" | "uplay" => "Ubisoft Connect".into(),
        "origin" | "theeaapp" | "eaapp" | "ea" => "EA app".into(),
        _ => raw.trim().to_string(),
    }
}

/// Why an install, update or repair did nothing although legendary may have exited 0. legendary
/// 0.21.1 (cli.py install_game) ends these with exit code 0: a game another store installs, another
/// legendary holding the install lock, a download that broke off part way, a repair of a game it
/// doesn't have.
#[derive(Debug, PartialEq)]
pub enum Refusal {
    /// The store's name as Epic wrote it ("UbisoftConnect").
    ThirdParty(String),
    /// legendary's line, cleaned.
    Other(String),
}

/// The refusal in legendary's output lines, if there is one.
pub fn refusal(lines: &[String]) -> Option<Refusal> {
    const THIRD_PARTY: &str = "has to be installed via a third-party store:";
    const OTHER: [&str; 5] = ["Failed to acquire installed data lock", "Installation failed after", "exception occurred while waiting for the downloader", "is not installed!", "To repair a game with a missing manifest"];
    if let Some(store) = lines.iter().find_map(|l| l.split_once(THIRD_PARTY).map(|(_, s)| s.trim().to_string())) {
        return Some(Refusal::ThirdParty(store));
    }
    lines.iter().find(|l| l.contains("CRITICAL:") || OTHER.iter().any(|k| l.contains(k))).map(|l| Refusal::Other(tools::clean(l)))
}

/// The arguments for an install, update or repair job.
pub fn job_args(kind: &crate::jobs::Kind, app: &str) -> Vec<String> {
    use crate::jobs::Kind;
    let mut a: Vec<String> = vec!["-y".into()];
    match kind {
        Kind::Install { base } => {
            a.extend(["install".into(), app.into(), "--base-path".into(), base.to_string_lossy().into_owned()]);
        }
        Kind::Update => a.extend(["install".into(), app.into(), "--update-only".into()]),
        Kind::Repair => a.extend(["repair".into(), app.into(), "--repair-and-update".into()]),
        Kind::Saves | Kind::Setup => {}
    }
    a.extend(["--skip-sdl".into(), "--skip-dlcs".into()]);
    if matches!(kind, Kind::Install { .. } | Kind::Update | Kind::Repair) {
        // legendary runs min(2 x CPUs, 16) download processes, 16 on an 8-core handheld, each
        // with its own connections and lookups: on a SuiPlay0X1's Wi-Fi that kept systemd-resolved
        // near a whole core during a big download and DNS fell over after a reconnect. As many as
        // gogdl gets (gog.rs) fill the link just the same.
        a.extend(["--max-workers".into(), workers()]);
    }
    a
}

/// Download processes for legendary: the CPUs, at most 8.
fn workers() -> String {
    std::thread::available_parallelism().map(|n| n.get().min(8)).unwrap_or(4).to_string()
}

/// Syncs one game's cloud saves in its Rare prefix (`down`: only fetch, `up`: only send).
pub fn sync_saves(app: &str, down: bool, up: bool) -> Result<(), String> {
    let pfx = crate::prefix(&format!("epic:{app}"));
    if !pfx.join("drive_c").is_dir() {
        // Never played here yet: legendary can't place the saves before the game makes its prefix.
        return Ok(());
    }
    let mut args = vec!["-y", "sync-saves", app, "--accept-path"];
    if !up {
        args.push("--skip-upload");
    }
    if !down {
        args.push("--skip-download");
    }
    let env = [("WINEPREFIX".to_string(), pfx.to_string_lossy().into_owned())];
    tools::run(LEGENDARY, &args, &env, Duration::from_secs(120)).map(|_| ())
}

/// legendary's answer when a game's download needs more shared memory than its 2 GiB default
/// ("Current shared memory cache is smaller than required: 2048.0 MiB < 3216.0 MiB"): the arguments
/// for one more run, `--enable-reordering` (which needs far less) and room for what it asked, at
/// most a quarter of the device's memory. None for any other error.
pub fn more_memory_args(error: &str, total_mib: u64) -> Option<Vec<String>> {
    let i = error.find("shared memory cache is smaller than required")?;
    let need = error[i..].split('<').nth(1)?.split_whitespace().next()?.parse::<f64>().ok()?;
    let cap = (total_mib / 4).max(2048);
    let size = ((need.ceil() as u64) + 64).min(cap);
    Some(vec!["--enable-reordering".into(), "--max-shared-memory".into(), size.to_string()])
}

#[cfg(test)]
mod tests {
    #[test]
    fn downloads_run_at_most_eight_workers() {
        use crate::jobs::Kind;
        for kind in [Kind::Install { base: "/g".into() }, Kind::Update, Kind::Repair] {
            let a = super::job_args(&kind, "abc");
            let i = a.iter().position(|x| x == "--max-workers").expect("--max-workers");
            let n: usize = a[i + 1].parse().unwrap();
            assert!((1..=8).contains(&n), "{n}");
        }
        assert!(!super::job_args(&Kind::Saves, "abc").contains(&"--max-workers".to_string()));
    }

    #[test]
    fn sign_in_errors_say_why() {
        // legendary 0.21.1 against Epic (2026-11-15) with a used or made-up code.
        let e = super::sign_in_error("Login to EGS API failed with errorCode: errors.com.epicgames.account.oauth.authorization_code_not_found");
        assert!(e.starts_with("Couldn't sign in to Epic Games. The sign-in code expired"), "{e}");
        assert!(e.ends_with("rare/epic/sign-in.log"), "{e}");
        let e = super::sign_in_error("Login to EGS API failed with errorCode: errors.com.epicgames.oauth.corrective_action_required");
        assert!(e.contains("Sign in at epicgames.com in the Browser"), "{e}");
        let log = "Rare: legendary auth --code <code>\n[cli] INFO: Testing existing login data if present...\n[EPCAPI] ERROR: Login to EGS API failed with errorCode: errors.com.epicgames.account.oauth.authorization_code_not_found\n[Core] ERROR: Logging in failed with InvalidCredentialsError('errors.com.epicgames.account.oauth.authorization_code_not_found'), please try again.\n[cli] ERROR: Login attempt failed, please see log for details.\n";
        assert_eq!(super::log_reason(log).as_deref(), Some("Login to EGS API failed with errorCode: errors.com.epicgames.account.oauth.authorization_code_not_found"));
        assert_eq!(super::log_reason("[cli] ERROR: Login attempt failed, please see log for details.\n").as_deref(), Some("Login attempt failed, please see log for details."));
        let e = super::sign_in_error("Something new.");
        assert!(e.contains("Epic said: Something new. Try again."), "{e}");
    }

    #[test]
    fn reads_the_owned_list() {
        let json = r#"[{"app_name":"Fortnite","app_title":"Fortnite","metadata":{"keyImages":[{"type":"DieselGameBoxTall","url":"https://e/t.jpg"},{"type":"DieselGameBox","url":"https://e/w.jpg"}],"customAttributes":{"CloudSaveFolder":{"type":"STRING","value":"{AppData}/x"}}}},
            {"app_name":"dlc","app_title":"A DLC","metadata":{"mainGameItem":{}}}]"#;
        let l = super::parse_list(json);
        assert_eq!(l.len(), 1);
        assert_eq!((l[0].art_square.as_str(), l[0].art_cover.as_str(), l[0].cloud), ("https://e/t.jpg", "https://e/w.jpg", true));
    }

    /// SKULL AND BONES as `legendary list --json` lists it (legendary 0.21.1, metadata trimmed).
    const SKULL: &str = r#"[{"app_name":"f9b5d1f1a85e4a63acd3a4471cafed29","app_title":"SKULL AND BONES","metadata":{"keyImages":[{"type":"DieselGameBoxTall","url":"https://e/s.jpg"}],"customAttributes":{"ThirdPartyManagedProvider":{"type":"STRING","value":"UbisoftConnect"},"partnerLinkType":{"type":"STRING","value":"ubisoft"},"partnerLinkId":{"type":"STRING","value":"x"}}}}]"#;

    #[test]
    fn a_game_another_store_installs_is_known() {
        let l = super::parse_list(SKULL);
        assert_eq!(l[0].third_party, "UbisoftConnect");
        let meta: serde_json::Value = serde_json::from_str::<serde_json::Value>(SKULL).unwrap()[0]["metadata"].clone();
        assert_eq!(super::third_party_in(&meta).as_deref(), Some("UbisoftConnect"));
        assert_eq!(super::partner_link_in(&meta).as_deref(), Some("ubisoft"));
        // ThirdPartyManagedApp comes first (legendary's `or`); empty values count as none.
        let both = serde_json::json!({"customAttributes":{"ThirdPartyManagedApp":{"value":"The EA App"},"ThirdPartyManagedProvider":{"value":"Origin"}}});
        assert_eq!(super::third_party_in(&both).as_deref(), Some("The EA App"));
        let empty = serde_json::json!({"customAttributes":{"ThirdPartyManagedApp":{"value":""},"ThirdPartyManagedProvider":{"value":" "}}});
        assert_eq!(super::third_party_in(&empty), None);
        // A normal Epic game.
        let fort = super::parse_list(r#"[{"app_name":"Fortnite","app_title":"Fortnite","metadata":{"customAttributes":{"CloudSaveFolder":{"value":"x"}}}}]"#);
        assert_eq!(fort[0].third_party, "");
        assert_eq!(super::partner_link_in(&serde_json::json!({})), None);
    }

    #[test]
    fn third_party_stores_have_their_own_names() {
        assert_eq!(super::store_name("UbisoftConnect"), "Ubisoft Connect");
        assert_eq!(super::store_name("Origin"), "EA app");
        assert_eq!(super::store_name("The EA App"), "EA app");
        assert_eq!(super::store_name("Some Launcher "), "Some Launcher");
    }

    #[test]
    fn refusals_that_exit_zero_are_found() {
        use super::Refusal;
        let lines = |v: &[&str]| v.iter().map(|s| s.to_string()).collect::<Vec<_>>();
        // `legendary -y install f9b5d1f1a85e4a63acd3a4471cafed29 ...` on a SuiPlay0X1 (Rare OS 0.1.6): exit 0.
        let skull = lines(&["[cli] INFO: Logging in...", "[Core] INFO: Trying to re-use existing login session...", "[cli] ERROR: The selected title has to be installed via a third-party store: UbisoftConnect"]);
        assert_eq!(super::refusal(&skull), Some(Refusal::ThirdParty("UbisoftConnect".into())));
        let origin = lines(&["[cli] ERROR: The selected title has to be installed via a third-party store: Origin", "[cli] INFO: For Origin games use \"legendary launch --origin x\" to activate and/or run the game."]);
        assert_eq!(super::refusal(&origin), Some(Refusal::ThirdParty("Origin".into())));
        let lock = lines(&["[cli] CRITICAL: Failed to acquire installed data lock, only one instance of Legendary may install/import/move applications at a time."]);
        assert!(matches!(super::refusal(&lock), Some(Refusal::Other(l)) if l.starts_with("Failed to acquire installed data lock")));
        let broke = lines(&["[cli] INFO: Installation failed after 12.30 seconds.", "[cli] WARNING: The following exception occurred while waiting for the downloader to finish: OSError(28, 'No space left on device')."]);
        assert_eq!(super::refusal(&broke), Some(Refusal::Other("Installation failed after 12.30 seconds.".into())));
        assert!(super::refusal(&lines(&["[cli] ERROR: Game \"X\" (x) is not installed!"])).is_some());
        // A finished install says none of these.
        let done = lines(&["[DLManager] INFO: All done! Download manager quitting...", "[cli] INFO: Finished installation process in 812.20 seconds."]);
        assert_eq!(super::refusal(&done), None);
    }

    #[test]
    fn a_big_game_gets_more_shared_memory() {
        // legendary 0.21.1 on a big game (BioShock Infinite) with its default 2 GiB.
        let e = "MemoryError: Current shared memory cache is smaller than required: 2048.0 MiB < 3216.0 MiB. Try running legendary with \"--enable-reordering\" to reduce memory usage, or use \"--max-shared-memory 3248\" to increase the limit.";
        assert_eq!(super::more_memory_args(e, 15249).unwrap(), ["--enable-reordering", "--max-shared-memory", "3280"]);
        // Never more than a quarter of the memory; reordering does the rest.
        assert_eq!(super::more_memory_args(e, 8000).unwrap()[2], "2048");
        assert!(super::more_memory_args("Log in failed!", 15249).is_none());
    }
}
