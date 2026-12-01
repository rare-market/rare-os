//! Rare's keyboard over a game or app: Rare + X, LC or RC set to Keyboard, Quick settings'
//! Keyboard, Y in an app the pad drives as a mouse. It types into the window that has focus
//! (Steam's sign-in and Steam Guard, a game's name field, Chrome), live, key by key.
//!
//! How it stays on screen and types into the app, under gamescope:
//! - It is drawn in the HUD's window (rare_system::hud), an override-redirect window on gamescope's
//!   first Xwayland that carries `STEAM_OVERLAY`: gamescope paints it on the overlay plane over the
//!   focused app, as it paints Steam's own keyboard, and it never becomes the focus or input window
//!   (no `STEAM_INPUT_FOCUS`). So the app keeps keyboard focus. The launcher's own keyboard
//!   (screens/osk.rs) is part of the launcher's window, which is behind the app: it never showed
//!   over Steam or a game, and its text only ever went to Rare's own fields.
//! - The keys go out on a virtual keyboard of Rare's own on /dev/uinput (US layout, as the phone's
//!   Type): gamescope sends them to the window that has keyboard focus, the app.
//! - While it is up, InputPlumber intercepts the pad (rare_input::ip::capture), so the app gets no
//!   pad input and every press comes to the launcher's pad thread, which hands it here first
//!   (`pad`). Rare and Quick still do what they always do; the keyboard goes first.
//!
//! The layout and the pad are the launcher keyboard's (features/kblayout.rs): letters, ?123 and
//! #+= (LT, Y; here its page has F1 to F12, Esc, Home, End, PgUp, PgDn, Del, Up and
//! Down, sent as those keys: `named`), A types, X deletes (held, again and again), Menu is Enter, plus View is Tab, LB and
//! RB move the cursor, B closes. A browser's address bar opens it with web address keys (. / :
//! and .com, `open_for`).

use super::kblayout::{self, Field, Host, Out as KOut};
use rare_input::Pad;
use std::sync::mpsc::{channel, Sender};
use std::sync::{Mutex, OnceLock};
use std::time::Duration;
use rare_i18n::tr;

// Linux input key codes.
const KEY_BACKSPACE: u16 = 14;
const KEY_TAB: u16 = 15;
const KEY_ENTER: u16 = 28;
const KEY_LEFTSHIFT: u16 = 42;
const KEY_LEFT: u16 = 105;
const KEY_RIGHT: u16 = 106;

/// The #+= page's named keys over an app (kblayout::OVER_MORE) and the key each one is.
const NAMED: [(&str, u16); 20] = [
    ("F1", 59), ("F2", 60), ("F3", 61), ("F4", 62), ("F5", 63), ("F6", 64), ("F7", 65), ("F8", 66), ("F9", 67), ("F10", 68),
    ("F11", 87), ("F12", 88), ("Esc", 1), ("Home", 102), ("End", 107), ("PgUp", 104), ("PgDn", 109), ("Del", 111),
    ("Up", 103), ("Down", 108),
];

/// The key a named key (F1, Esc, PgUp...) is, None for text.
pub fn named(label: &str) -> Option<u16> {
    NAMED.iter().find(|(n, _)| *n == label).map(|(_, k)| *k)
}

/// What a press does to the app (sent to the typist thread).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Tap {
    /// A key, with Shift held.
    Key(u16, bool),
}

/// What a button press asks of the keyboard (pure: tests drive it).
#[derive(Clone, Debug, PartialEq)]
pub enum Out {
    /// Draw it again.
    Redraw,
    /// Type these, then draw it again.
    Type(Vec<Tap>),
    /// Take it down.
    Close,
    /// Nothing changed.
    Nothing,
}

/// The keyboard over an app: the shared layout, with the app's own keys around it.
#[derive(Clone, Debug, PartialEq)]
pub struct Kb(pub kblayout::Kb);

impl Default for Kb {
    fn default() -> Self {
        Kb::new(Field::Text)
    }
}

fn taps(text: &str) -> Vec<Tap> {
    if let Some(k) = named(text) {
        return vec![Tap::Key(k, false)];
    }
    text.chars().filter_map(key_of).map(|(k, s)| Tap::Key(k, s)).collect()
}

fn out(o: KOut) -> Out {
    match o {
        KOut::Nothing => Out::Nothing,
        KOut::Redraw => Out::Redraw,
        KOut::Type(t) => Out::Type(taps(t)),
        KOut::Delete => Out::Type(vec![Tap::Key(KEY_BACKSPACE, false)]),
        KOut::Done => Out::Type(vec![Tap::Key(KEY_ENTER, false)]),
        // No clipboard over an app: the app's own paste (Ctrl+V) stays the app's.
        KOut::Paste => Out::Nothing,
        KOut::Close => Out::Close,
    }
}

impl Kb {
    pub const fn new(field: Field) -> Kb {
        Kb(kblayout::Kb::new(field, Host::Over))
    }

    /// A button press (or a held button's repeat).
    pub fn press(&mut self, p: Pad, repeat: bool) -> Out {
        match p {
            // The app's keys: Tab, the cursor, Close.
            Pad::Select | Pad::Lb | Pad::Rb | Pad::B if repeat => Out::Nothing,
            Pad::Select => Out::Type(vec![Tap::Key(KEY_TAB, false)]),
            Pad::Lb => Out::Type(vec![Tap::Key(KEY_LEFT, false)]),
            Pad::Rb => Out::Type(vec![Tap::Key(KEY_RIGHT, false)]),
            Pad::B => Out::Close,
            _ => out(self.0.press(p, repeat)),
        }
    }

    /// What the HUD draws.
    pub fn view(&self) -> rare_system::hud::Keyboard {
        let k = &self.0;
        rare_system::hud::Keyboard {
            rows: k.rows().iter().map(|r| r.iter().map(|c| c.to_string()).collect()).collect(),
            special: k.special().iter().map(|s| k.label(*s).to_string()).collect(),
            weights: k.weights(),
            focus: k.pos,
            shift: k.lit(),
            hint: k.hint(),
        }
    }
}

/// The key and whether Shift is held, for one character on a US layout (what the phone's Type
/// sends too). None for characters the layout has no key for.
pub fn key_of(c: char) -> Option<(u16, bool)> {
    const LOWER_ROW: &str = "qwertyuiop";
    const MID: &str = "asdfghjkl";
    const LOW: &str = "zxcvbnm";
    let l = c.to_ascii_lowercase();
    if c.is_ascii_alphabetic() {
        let code = LOWER_ROW.find(l).map(|i| 16 + i as u16).or_else(|| MID.find(l).map(|i| 30 + i as u16)).or_else(|| LOW.find(l).map(|i| 44 + i as u16))?;
        return Some((code, c.is_ascii_uppercase()));
    }
    if let Some(d) = c.to_digit(10) {
        return Some((if d == 0 { 11 } else { 1 + d as u16 }, false));
    }
    let plain = [(' ', 57), ('-', 12), ('=', 13), ('[', 26), (']', 27), (';', 39), ('\'', 40), ('`', 41), ('\\', 43), (',', 51), ('.', 52), ('/', 53), ('\n', 28), ('\t', 15)];
    if let Some((_, k)) = plain.iter().find(|(ch, _)| *ch == c) {
        return Some((*k, false));
    }
    let shifted = [('!', 2), ('@', 3), ('#', 4), ('$', 5), ('%', 6), ('^', 7), ('&', 8), ('*', 9), ('(', 10), (')', 11), ('_', 12), ('+', 13), ('{', 26), ('}', 27), (':', 39), ('"', 40), ('~', 41), ('|', 43), ('<', 51), ('>', 52), ('?', 53)];
    shifted.iter().find(|(ch, _)| *ch == c).map(|(_, k)| (*k, true))
}

/// Every key the virtual keyboard can send.
pub fn device_keys() -> Vec<u16> {
    let mut keys: Vec<u16> = (1..=57).collect();
    keys.extend([KEY_LEFT, KEY_RIGHT]);
    for (_, k) in NAMED {
        if !keys.contains(&k) {
            keys.push(k);
        }
    }
    keys
}

struct Live {
    kb: Kb,
    open: bool,
}

static LIVE: Mutex<Live> = Mutex::new(Live { kb: Kb::new(Field::Text), open: false });

fn live() -> std::sync::MutexGuard<'static, Live> {
    LIVE.lock().unwrap_or_else(|e| e.into_inner())
}

/// The typist: one thread that owns the virtual keyboard, so a press never waits for the keys.
enum Job {
    /// Open the device ahead of the first key (gamescope needs a moment to pick it up).
    Warm,
    Taps(Vec<Tap>),
}

fn typist() -> &'static Mutex<Sender<Job>> {
    static TX: OnceLock<Mutex<Sender<Job>>> = OnceLock::new();
    TX.get_or_init(|| {
        let (tx, rx) = channel::<Job>();
        std::thread::Builder::new()
            .name("rare-typist".into())
            .spawn(move || {
                let mut dev: Option<rare_launch::apps::pointer::uinput::Device> = None;
                while let Ok(job) = rx.recv() {
                    if dev.is_none() {
                        match rare_launch::apps::pointer::uinput::Device::open_keys("Rare keyboard", &device_keys()) {
                            Ok(d) => {
                                dev = Some(d);
                                // The compositor needs a moment to see a new input device.
                                std::thread::sleep(Duration::from_millis(350));
                            }
                            Err(e) => {
                                log::warn!("keyboard: no virtual keyboard ({e})");
                                crate::side::toast(tr().features_more.typekb_unavailable, true);
                                continue;
                            }
                        }
                    }
                    let Some(d) = dev.as_mut() else { continue };
                    let Job::Taps(taps) = job else { continue };
                    for Tap::Key(code, shift) in taps {
                        if shift {
                            d.key(KEY_LEFTSHIFT, true);
                            d.syn();
                        }
                        d.key(code, true);
                        d.syn();
                        std::thread::sleep(Duration::from_millis(6));
                        d.key(code, false);
                        d.syn();
                        if shift {
                            d.key(KEY_LEFTSHIFT, false);
                            d.syn();
                        }
                        std::thread::sleep(Duration::from_millis(4));
                    }
                }
            })
            .expect("typist thread");
        Mutex::new(tx)
    })
}

fn send(job: Job) {
    let _ = typist().lock().unwrap_or_else(|e| e.into_inner()).send(job);
}

/// Rare OS game mode: the HUD window and InputPlumber's capture are there. Elsewhere (a desktop
/// session, Rare as a shortcut in someone else's Steam) the launcher's own keyboard is used.
pub fn available() -> bool {
    rare_overlay::gamescope::session_client() || std::env::var_os("RARE_TYPEKB").is_some()
}

/// A game or app has the screen (gamescope shows it, not Rare): the keyboard goes over it.
pub fn wanted() -> bool {
    available() && rare_overlay::gamescope::other_app_shown() && !crate::app::surface_up()
}

pub fn is_open() -> bool {
    live().open
}

/// Brings the keyboard up over the app in front.
pub fn open() {
    open_for(Field::Text);
}

/// Brings the keyboard up for a field of this kind (a browser's address bar: `Field::Url`). Open
/// already: it switches to that kind's keys.
pub fn open_for(field: Field) {
    {
        let mut l = live();
        if l.open {
            if l.kb.0.field != field {
                l.kb = Kb::new(field);
                rare_system::hud::keyboard(Some(l.kb.view()));
            }
            return;
        }
        l.open = true;
        l.kb = Kb::new(field);
        rare_system::hud::keyboard(Some(l.kb.view()));
    }
    log::info!("keyboard: open over the app in front ({field:?})");
    rare_input::ip::capture(true);
    send(Job::Warm);
}

/// Whether a held `p` repeats on the keyboard over the app (features/kbrepeat.rs times it).
pub fn repeats(p: Pad) -> bool {
    let l = live();
    l.open && l.kb.0.repeats(p)
}

/// Takes it down; the app gets the pad back.
pub fn close() {
    {
        let mut l = live();
        if !l.open {
            return;
        }
        l.open = false;
    }
    log::info!("keyboard: closed");
    rare_system::hud::keyboard(None);
    rare_input::ip::capture(false);
}

/// A press from the pad thread, before anything else sees it: true when the keyboard took it.
/// Rare and Quick close it and go on to do what they always do.
pub fn pad(p: Pad, repeat: bool) -> bool {
    let out = {
        let mut l = live();
        if !l.open {
            return false;
        }
        if matches!(p, Pad::Guide | Pad::GuideHold | Pad::Qam) {
            drop(l);
            close();
            return false;
        }
        let out = l.kb.press(p, repeat);
        if matches!(out, Out::Redraw | Out::Type(_)) {
            rare_system::hud::keyboard(Some(l.kb.view()));
        }
        out
    };
    match out {
        Out::Type(taps) if !taps.is_empty() => send(Job::Taps(taps)),
        Out::Close => close(),
        _ => {}
    }
    true
}

/// Every update: the keyboard goes when a Rare surface comes up or the app it was over left the
/// screen.
pub fn tick() {
    if is_open() && (crate::app::surface_up() || !rare_overlay::gamescope::other_app_shown()) {
        close();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::features::kblayout::{Layer, LOWER, MORE, OVER_MORE, SPECIAL_ROW, SYMBOLS, UPPER};

    const KEY_SPACE: u16 = 57;

    #[test]
    fn types_moves_and_shifts() {
        let mut k = Kb::default();
        // Starts on q.
        assert_eq!(k.press(Pad::A, false), Out::Type(vec![Tap::Key(16, false)]));
        assert_eq!(k.press(Pad::Right, false), Out::Redraw);
        assert_eq!(k.0.pos, (1, 1));
        // Y: Shift, then W is typed with Shift and Shift goes off again.
        assert_eq!(k.press(Pad::Y, false), Out::Redraw);
        assert!(k.0.shift);
        assert_eq!(k.press(Pad::A, false), Out::Type(vec![Tap::Key(17, true)]));
        assert!(!k.0.shift);
        // Symbols stay shifted while Shift is on.
        k.press(Pad::Y, false);
        k.0.pos = (0, 0);
        assert_eq!(k.press(Pad::A, false), Out::Type(vec![Tap::Key(2, true)]));
        assert!(k.0.shift);
    }

    #[test]
    fn symbols_type_with_the_right_keys() {
        let mut k = Kb::default();
        // LT: ?123. Row 1's first key is @ (Shift+2).
        assert_eq!(k.press(Pad::Lt, false), Out::Redraw);
        assert_eq!(k.0.layer, Layer::Symbols);
        assert_eq!(k.press(Pad::A, false), Out::Type(vec![Tap::Key(3, true)]));
        // Y: #+=, where ^ and ` are.
        k.press(Pad::Y, false);
        assert_eq!(k.0.layer, Layer::More);
        k.0.pos = (1, 6);
        assert_eq!(k.press(Pad::A, false), Out::Type(vec![Tap::Key(7, true)]));
        k.0.pos = (2, 6);
        assert_eq!(k.press(Pad::A, false), Out::Type(vec![Tap::Key(41, false)]));
        // A web address field: .com is one key, five taps.
        let mut u = Kb::new(Field::Url);
        u.0.pos = (SPECIAL_ROW, 2);
        assert_eq!(
            u.press(Pad::A, false),
            Out::Type(vec![
                Tap::Key(52, false),
                Tap::Key(46, false),
                Tap::Key(24, false),
                Tap::Key(50, false)
            ])
        );
    }

    #[test]
    fn buttons() {
        let mut k = Kb::default();
        assert_eq!(
            k.press(Pad::X, false),
            Out::Type(vec![Tap::Key(KEY_BACKSPACE, false)])
        );
        assert_eq!(
            k.press(Pad::Start, false),
            Out::Type(vec![Tap::Key(KEY_ENTER, false)])
        );
        assert_eq!(
            k.press(Pad::Select, false),
            Out::Type(vec![Tap::Key(KEY_TAB, false)])
        );
        assert_eq!(
            k.press(Pad::Lb, false),
            Out::Type(vec![Tap::Key(KEY_LEFT, false)])
        );
        assert_eq!(k.press(Pad::B, false), Out::Close);
        // Held X deletes again; held A types the letter again; held directions move.
        assert_eq!(
            k.press(Pad::X, true),
            Out::Type(vec![Tap::Key(KEY_BACKSPACE, false)])
        );
        assert_eq!(k.press(Pad::A, true), Out::Type(vec![Tap::Key(16, false)]));
        assert_eq!(k.press(Pad::Down, true), Out::Redraw);
        // A held B, View, LB or RB does nothing more.
        for p in [Pad::B, Pad::Select, Pad::Lb, Pad::Rb] {
            assert_eq!(k.press(p, true), Out::Nothing);
        }
    }

    #[test]
    fn wraps_and_reaches_the_special_row() {
        let mut k = Kb::default();
        k.press(Pad::Left, false);
        assert_eq!(k.0.pos, (1, 9));
        k.press(Pad::Down, false);
        k.press(Pad::Down, false);
        k.press(Pad::Down, false);
        assert_eq!(k.0.pos, (4, 5));
        assert_eq!(k.press(Pad::A, false), Out::Close);
        k.0.pos = (4, 2);
        assert_eq!(
            k.press(Pad::A, false),
            Out::Type(vec![Tap::Key(KEY_SPACE, false)])
        );
        // Down from the special row wraps to the top, Up from the top to the special row.
        k.press(Pad::Down, false);
        assert_eq!(k.0.pos.0, 0);
        k.press(Pad::Up, false);
        assert_eq!(k.0.pos.0, 4);
    }

    #[test]
    fn every_key_can_be_typed() {
        let keys = device_keys();
        for rows in [&LOWER, &UPPER, &SYMBOLS, &MORE, &OVER_MORE] {
            for row in rows.iter() {
                for ch in row.iter().filter(|k| named(k).is_none()).flat_map(|k| k.chars()) {
                    let (code, _) = key_of(ch).unwrap_or_else(|| panic!("no key for {ch}"));
                    assert!(keys.contains(&code), "{ch}");
                }
            }
        }
        for field in [Field::Text, Field::Url, Field::Email] {
            let mut k = Kb::new(field);
            for c in 0..k.0.special().len() {
                k.0.pos = (SPECIAL_ROW, c);
                k.0.layer = Layer::Letters;
                if let Out::Type(t) = k.press(Pad::A, false) {
                    assert!(
                        !t.is_empty() && t.iter().all(|&Tap::Key(c, _)| keys.contains(&c)),
                        "{field:?} {c}"
                    );
                }
            }
            for r in 0..4 {
                for c in 0..10 {
                    let key = k.0.rows()[r][c];
                    assert!(named(key).is_some() || key.chars().all(|ch| key_of(ch).is_some()));
                }
            }
        }
        assert!(keys.contains(&KEY_LEFTSHIFT));
    }

    #[test]
    fn f_keys_and_esc_are_their_own_keys() {
        let mut k = Kb::default();
        k.press(Pad::Lt, false);
        k.press(Pad::Y, false);
        assert_eq!(k.0.layer, Layer::More);
        k.0.pos = (0, 0);
        assert_eq!(k.press(Pad::A, false), Out::Type(vec![Tap::Key(59, false)]), "F1");
        k.0.pos = (3, 1);
        assert_eq!(k.press(Pad::A, false), Out::Type(vec![Tap::Key(88, false)]), "F12");
        k.0.pos = (3, 2);
        assert_eq!(k.press(Pad::A, false), Out::Type(vec![Tap::Key(1, false)]), "Esc");
        let keys = device_keys();
        assert!(NAMED.iter().all(|(_, c)| keys.contains(c)));
        assert!(OVER_MORE.iter().flatten().all(|key| named(key).is_some() || key.chars().count() == 1));
        // Every ASCII symbol still has a key between ?123 and #+= over an app.
        for ch in (33u8..127).map(char::from).filter(|c| !c.is_ascii_alphanumeric()) {
            let s = ch.to_string();
            assert!(SYMBOLS.iter().chain(OVER_MORE.iter()).flatten().any(|k| *k == s), "{ch}");
        }
        // The launcher's own keyboard keeps #+= as it was.
        let mut l = crate::features::kblayout::Kb::new(Field::Text, crate::features::kblayout::Host::Launcher);
        l.layer = Layer::More;
        assert_eq!(l.rows(), MORE);
    }

    #[test]
    fn view_matches_the_layout() {
        let mut k = Kb::default();
        let v = k.view();
        assert_eq!(v.rows.len(), 4);
        assert_eq!(
            v.special,
            vec!["Shift", "?123", "Space", "Delete", "Enter", "Close"]
        );
        assert_eq!(v.weights.len(), v.special.len());
        assert_eq!(v.focus, (1, 0));
        k.press(Pad::Y, false);
        let v = k.view();
        assert_eq!(v.rows[1][0], "Q");
        assert!(v.shift, "Shift drawn lit");
        k.press(Pad::Y, false);
        k.press(Pad::Lt, false);
        let v = k.view();
        assert_eq!(v.rows[1][0], "@");
        assert_eq!(&v.special[..2], &["F1 #+=".to_string(), "abc".to_string()]);
        assert!(v.hint.contains("LT abc"));
        let v = Kb::new(Field::Url).view();
        assert_eq!(v.special[2], ".com");
        assert_eq!(v.rows[3][9], "/");
    }
}
