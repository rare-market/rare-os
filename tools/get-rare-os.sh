#!/usr/bin/env bash
# Get Rare OS: switches this device to Rare OS in place, over the network.
#
#   curl -fsSL https://rare.market/os/get | sudo bash
#
# Works on systems that boot from a container image: Playtron GameOS, Fedora Atomic
# (Kinoite, Silverblue) and other bootc / rpm-ostree systems.
# Nothing is erased: your home folder, Steam library, installed games, Wi-Fi and other
# settings stay. The current system stays installed as the fallback.
# Undo at any time:  sudo rare-undo  and reboot (or pick the old system in the boot menu).
#
# Options (environment):
#   RARE_IMAGE=<registry>/<name>:stable          image to switch to (default: the published image,
#                                                @RARE_IMAGE_REPO@ is filled in when this script is published)
#   RARE_YES=1                                   do not ask for confirmation
#   RARE_REBOOT=1                                reboot when done
#   RARE_IGNORE_BATTERY=1                        skip the battery check
#   RARE_INSECURE_REGISTRY=1                     allow a plain-HTTP registry (testing only)
#   RARE_MOK_PASSWORD=<text>                     one-time password for the Secure Boot key screen
#                                                (default: rare)
#   RARE_PROGRESS=net                            show progress from the network counter even when
#                                                bootc can report it (testing only)
#
# Secure Boot: Rare OS's kernel is signed with Universal Blue's key (Rare OS is built on Bazzite),
# not Fedora's. With Secure Boot on, that key must be added once (a "MOK", machine owner key),
# so this script queues it with mokutil and the device shows a blue key screen at the next start.
# A SuiPlay0X1 that came with GameOS has Secure Boot off (GameOS can't start with it on), so it
# never sees that screen. The key is also in Rare OS at /etc/pki/akmods/certs/akmods-ublue.der.
#
# A log of every run is kept in /var/log/rare-os-get.log. Every way the script can end is written
# there and on screen: done, a failure with bootc's exit code and what to do, or what stopped it
# (Ctrl-C, a stop from outside). A closed SSH session does not stop it. A run that ends without a
# word (killed, or a power cut) is named by the next run.
# RARE_GET_V3
set -euo pipefail

# The whole script is one block: bash reads all of it before running any of it. Piped from curl, a
# download cut short then runs nothing, and nothing the script starts can read the rest of the script
# from stdin (bash reads a piped script as it goes, so a command that reads stdin would swallow it and
# the script would end without a word when that command does).
{

IMAGE="${RARE_IMAGE:-${RARE_IMAGE_REPO:-@RARE_IMAGE_REPO@}:stable}"
[[ $IMAGE != @* ]] || { echo "Set RARE_IMAGE (this copy of the script was not published with an image)." >&2; exit 1; }
GUIDE="https://rare.market/os"
NEED_GB=20
MIN_BATTERY=30
STEPS=5
LOG="${RARE_GET_LOG:-/var/log/rare-os-get.log}"
# image/tests/get-rare-os.sh runs the script unprivileged, with stub tools and its own log and lock.
RUN="${RARE_GET_RUN:-/run}"
REG="${IMAGE%%/*}"
REF="${IMAGE#*/}"
REPO="${REF%%[:@]*}"
TAG="${REF#"$REPO"}"; TAG="${TAG#[:@]}"; TAG="${TAG:-latest}"
MOK_PASSWORD="${RARE_MOK_PASSWORD:-rare}"

# Universal Blue's kernel signing certificate ("ublue kernel", valid to 2124). Rare OS's kernel
# carries this signature; the same file is /etc/pki/akmods/certs/akmods-ublue.der in Rare OS and
# Bazzite, and secure_boot.der in github.com/ublue-os/bazzite. The copy from the downloaded Rare OS
# is used when it can be found; this one is the fallback.
UBLUE_KEY_SHA256=4e5c68474cb133fd8984d9599762cece9100c3e6cd8a9709aeaabd85dd9e70d1
UBLUE_KEY_B64='
MIIFtjCCA56gAwIBAgIUffh69d7nONn6wvijghk3S+ChgKcwDQYJKoZIhvcNAQELBQAwdTEXMBUGA1UECgwOVW5pdmVyc2FsIEJs
dWUxFzAVBgNVBAsMDmtlcm5lbCBzaWduaW5nMRUwEwYDVQQDDAx1Ymx1ZSBrZXJuZWwxKjAoBgkqhkiG9w0BCQEWG3NlY3VyaXR5
QHVuaXZlcnNhbC1ibHVlLm9yZzAgFw0yNDA3MTEwMzA3MDlaGA8yMTI0MDYxNzAzMDcwOVowdTEXMBUGA1UECgwOVW5pdmVyc2Fs
IEJsdWUxFzAVBgNVBAsMDmtlcm5lbCBzaWduaW5nMRUwEwYDVQQDDAx1Ymx1ZSBrZXJuZWwxKjAoBgkqhkiG9w0BCQEWG3NlY3Vy
aXR5QHVuaXZlcnNhbC1ibHVlLm9yZzCCAiIwDQYJKoZIhvcNAQEBBQADggIPADCCAgoCggIBAJrjC/NmzXRnUWisoRu8vUKr8jq7
QqlYWVSdT2jvsuA9qyQ/GKBg5A7kBV+XpKJCV1M7QkiUvQ7nn2pAYZAjWbRABBcoHlN1eFg7wTVP1C+wV5mdsXO/fBs896GCRcI2
Na+HJQ3o2m8PdCWGzgOYJCe9zHIwdbm6mPjgw56pIc50c7OHqU3qFsFZTXrJkq/cvyyr+Ue6j4JcJERm1IVMktRJ6nZ7NmmWjYTG
SlBQl9YIT2DktSzihxM9f23R1RujdFmy6I6pMwSB3F4ehhFWlgvZa1/AGaXg7dE06RwT8A5U+fb3iV/V66JaisiL8rISvmY7a5LM
RMGRNlVF54JeF08N/w/ylOQb6cSE6H6Ug60hn2sbFy0S7rHQKXb8ZA5Y59na4EfLRnGGJQDWT+znsBTkJ730GvrbWzA1HfzwazeH
QXSzyWf3h+d7tRM9DwjGz3RZ4YNQuttD3NcBBo/x8QZtOjbJGmPNg3k1OQ6m0nSBCf7lbtD9KMoGfAf2hF0y+Pw43AARhJyhrzzI
vhUYXtj/jPn+qQa7x+h/LBqdRVXqYRTnDddqM8OW8/m2oNRWAAqfrCxfNZjD5x1/1trzuw4flLM4xMxEele8x0d1rLoAfUIWU0Fj
WIJF1mCtrpXKNtfSpAyXylxzGTADGPAW+JrALu5/nVZGq8aBtQJOSlp7AgMBAAGjPDA6MAwGA1UdEwEB/wQCMAAwCwYDVR0PBAQD
AgeAMB0GA1UdDgQWBBQsJQYVWLUCDEsNnKVgYuAMbNsEajANBgkqhkiG9w0BAQsFAAOCAgEAUp+arzHK6qsFtCL++BSJCManvz9t
b5IwiqQXyQgh2XmOcALh/JN63evdc2/ECdBBD9qO/0H+a8u59A9C4EqghKFtTsb50vbMgJe/naAxuWU98oT9eqnAMnHJnr4FWY5r
GP3hbxbt51h5nUmcX5dpgOfFmu3bPpPYii9Ky/wN/KGAQBB7eOErbwRZHVFBtlKdN9Vz1UH0LVa1LyPyz8F60Yfjz0waQxm7T0Id
x74yCJbb1PX/1s71FHSOqSlFFycYsN5bBbS8DPTThxjcQjMpRHR+hhW6vPVflphRExGtBY3FP/rOZbWS+LlEJlWmkBD8WPMbt71f
DSpf3R9St7NJu6KtuiCAbrGpkGmhKYQOVVNNO5Uz127UlC7Llt7KUh+ftfIVPGuFyBAhV5jW2T+5FbT9fARITlD33TaAXgzALkch
z1+koiYhxW3SPVdjbkzowae5V+D9yp7kemY3yBT269D7BOwlPAzr2ncSbm6v54s59Wx60rOKq087FakK33YDPdd7guqwm5lQWiEM
WIS5MHsNDcqeaisz3KPe5KEaP2BEkBuVdZGBLwelO8SCJDoQH3ULK3mhL0nu7LfehYBEdj0ZaBIO6V2ej+Cx1uR7Cf4PKlLja/IA
ymEj6a8OJMN6+0pfX3u8DaO51gzKIn1Aumx5L76B64rp7LVWRpnwGPs=
'

# ------------------------------------------------------------------ output

if [[ -t 1 ]]; then
    B=$'\033[1m' D=$'\033[2m' R=$'\033[0m'
    BLUE=$'\033[1;38;2;92;118;255m' OK=$'\033[1;32m' BAD=$'\033[1;31m' WARN=$'\033[1;33m'
else
    B= D= R= BLUE= OK= BAD= WARN=
fi

step=0 STEP_NAME=""
step()  { step=$((step + 1)); STEP_NAME="$*"; printf '\n%s[%d/%d]%s %s%s%s\n' "$BLUE" "$step" "$STEPS" "$R" "$B" "$*" "$R"; }
ok()    { printf '  %s✓%s %s\n' "$OK" "$R" "$*"; }
note()  { printf '  %s%s%s\n' "$D" "$*" "$R"; }
warn()  { printf '  %s!%s %s\n' "$WARN" "$R" "$*"; }
# fail "what happened" "what to do" ...: the end of the run, on screen and in the log.
FAILED=0
fail()  {
    FAILED=1
    printf '\n  %s✗%s %s\n' "$BAD" "$R" "$1" >&2
    shift
    for l in "$@"; do printf '    %s\n' "$l" >&2; done
    printf '\n  Nothing was changed. Help and the full guide: %s\n\n' "$GUIDE" >&2
    exit 1
}

undo_text() {
    cat <<EOF
  Your current system stays installed next to Rare OS. To go back to it:
    - from Rare OS: open a terminal, run  ${B}sudo rare-undo${R}  and restart, or
    - with a USB-C keyboard: hold ${B}Shift${R} (or tap ${B}Esc${R}) while powering on and pick
      the older entry in the boot menu.
  Your files and games are the same in both systems.
EOF
}

qr() {
    # https://rare.market/os
    cat <<'EOF'
    █████████████████████████████
    ██ ▄▄▄▄▄ █ ██▀▀ ▄▄ █ ▄▄▄▄▄ ██
    ██ █   █ █  ▀█ ▀ █ █ █   █ ██
    ██ █▄▄▄█ █▀  █▄ █▄▄█ █▄▄▄█ ██
    ██▄▄▄▄▄▄▄█▄█ ▀▄█▄█ █▄▄▄▄▄▄▄██
    ██▄▄▀▀▄▄▄▀▀█▄█▄█ ▀ ██▄▀ ▄ ▄██
    ██▄▄▄▀▀█▄▄  ▄█▀▄  ▀▄██▄▄ ▀███
    ██ █ ▀▀ ▄▄ ▀▀▄▀█▀▀▀ ▄█▀▄▄ ▄██
    ████▄█ ▀▄██▀▄ ▄▄  █ ▀  ▄ ▀███
    ██▄▄▄▄▄█▄▄ ▄ █▄▀█▄ ▄▄▄ ▄▄████
    ██ ▄▄▄▄▄ █▀▄▀█▀▄▀█ █▄█ ▀▀▀▀██
    ██ █   █ █▄▀ ▄▀▄ █    ▄▄   ██
    ██ █▄▄▄█ █▀█  ▄ ▄▀█▄▄▀▀ ▀ ███
    ██▄▄▄▄▄▄▄█▄▄██▄▄███▄▄███▄▄▄██
    █████████████████████████████
EOF
}

ask() {
    [[ "${RARE_YES:-0}" == 1 ]] && return 0
    local a=""
    if [[ -t 0 ]]; then
        read -r -p "  $1 [y/N] " a || true
    elif { : </dev/tty; } 2>/dev/null; then
        read -r -p "  $1 [y/N] " a </dev/tty || true
    else
        fail "No terminal to ask for confirmation." "Run it again with RARE_YES=1 to continue without asking."
    fi
    [[ "$a" == [yY]* ]]
}

# ------------------------------------------------------------------ Secure Boot

# on | off. Off also covers firmware in setup mode (no platform key: nothing is checked) and
# machines without UEFI.
sb_state() {
    if command -v mokutil >/dev/null; then
        case "$(mokutil --sb-state 2>&1)" in
            *"SecureBoot enabled"*) echo on; return ;;
            *"SecureBoot disabled"*|*"not supported"*|*"doesn't support"*) echo off; return ;;
        esac
    fi
    local v=/sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c
    if [[ -r $v && "$(od -An -tu1 -j4 -N1 "$v" 2>/dev/null | tr -d ' ')" == 1 ]]; then echo on; else echo off; fi
}

# Writes the key Rare OS's kernel is signed with to $1: from the downloaded (staged) Rare OS when
# it can be found, else the copy in this script. Prints where it came from.
write_key() {
    local out="$1" csum f
    # The first deployment listed is the one the next start uses: the staged Rare OS.
    csum="$(ostree admin status 2>/dev/null | awk '{for (i = 1; i <= NF; i++) if ($i ~ /^[0-9a-f]+\.[0-9]+$/ && length($i) > 64) {print $i; exit}}')"
    if [[ -n "$csum" ]]; then
        for f in /ostree/deploy/*/deploy/"$csum"/usr/etc/pki/akmods/certs/akmods-ublue.der \
                 /ostree/deploy/*/deploy/"$csum"/etc/pki/akmods/certs/akmods-ublue.der; do
            if [[ -s "$f" ]] && openssl x509 -inform der -in "$f" -noout 2>/dev/null; then
                cp "$f" "$out"; echo "Rare OS"; return 0
            fi
        done
    fi
    printf '%s' "$UBLUE_KEY_B64" | base64 -d > "$out"
    [[ "$(sha256sum "$out" | cut -d' ' -f1)" == "$UBLUE_KEY_SHA256" ]] || return 1
    echo "built in"
}

# enrolled | pending | missing
key_state() {
    local o; o="$(mokutil --test-key "$1" 2>&1 || true)"
    case "$o" in
        *"already in the enrollment request"*) echo pending ;;
        *"already enrolled"*) echo enrolled ;;
        *) echo missing ;;
    esac
}

key_screen_text() {
    cat <<EOF
  ${B}The blue key screen at the next start${R}
  Secure Boot is on, so the device asks once to trust Rare OS's start-up key.
  It needs a ${B}USB-C keyboard${R} plugged into the device: the screen is driven with the arrow
  keys and Enter, and a password has to be typed. Plug it in before you restart.

    1. "Perform MOK management"   press Down once to ${B}Enroll MOK${R}, press Enter
                                  (not "Continue boot": that skips it)
    2. "[Enroll MOK]"             pick ${B}Continue${R}, press Enter
    3. "Enroll the key(s)?"       pick ${B}Yes${R}, press Enter
    4. "Password:"                type ${B}${MOK_PASSWORD}${R} (nothing shows as you type), press Enter
    5. "Perform MOK management"   pick ${B}Reboot${R}, press Enter

  Rare OS then starts. This happens only once.
  Skipped it? The next screen says "bad shim signature" and shows a menu: pick the older entry
  (the one that is not Rare OS) to start as before, then run this command again.
  No keyboard? Turn Secure Boot off instead (firmware settings: Security > Secure Boot >
  Disabled, then Save), then restart.
EOF
}

# ------------------------------------------------------------------ download progress

# bootc and rpm-ostree show no progress when their output is not a terminal (here it goes through
# tee to the log), so the download ran for 10 to 30 minutes without a line. The script prints its own:
# from bootc's --progress-fd JSON lines when bootc has it, else from the network counter.

gb() { # bytes -> "1.2 GB", "350 MB"
    local b=$1
    if (( b >= 1000000000 )); then printf '%d.%d GB' $((b / 1000000000)) $(((b % 1000000000) / 100000000))
    else printf '%d MB' $((b / 1000000)); fi
}
left() { # seconds -> "about 12 minutes left"
    local m=$((($1 + 59) / 60))
    if (( m <= 1 )); then printf 'about a minute left'
    elif (( m < 90 )); then printf 'about %d minutes left' "$m"
    else printf 'about %d hours left' $(((m + 30) / 60)); fi
}
# A line at every 5 %, and at least once a minute while bytes arrive; a word after 5 minutes without any.
# stdin: bootc's progress JSON (one event a line; top-level keys come before "subtasks").
progress_reader() {
    # A process substitution keeps the script's traps: without this, its end ran the script's
    # cleanup (SELinux back to enforcing, the run marked as ended) while bootc was still going.
    trap - EXIT ERR INT TERM
    set +e
    local line r b c t got all pct shown_pct=-1 shown_t=$SECONDS shown_b=0 moved_t=$SECONDS last_done=-1 quiet=0 first=1 rate
    while :; do
        IFS= read -r -t 30 line; r=$?
        if (( r > 128 )); then
            if (( !quiet && SECONDS - moved_t >= 300 )); then
                warn "Nothing has arrived for 5 minutes. Check the Wi-Fi: the download carries on by itself when it is back."
                quiet=1
            fi
            continue
        fi
        (( r == 0 )) || break
        [[ "$line" == *'"ProgressBytes"'* ]] || continue
        [[ "$line" =~ \"bytes\":([0-9]+) ]] && b=${BASH_REMATCH[1]} || continue
        [[ "$line" =~ \"bytesCached\":([0-9]+) ]] && c=${BASH_REMATCH[1]} || c=0
        [[ "$line" =~ \"bytesTotal\":([0-9]+) ]] && t=${BASH_REMATCH[1]} || continue
        got=$((c + b)) all=$((c + t))
        (( all > 0 )) || continue
        if (( first )); then
            first=0 shown_b=$got
            if (( c > 0 )); then ok "$(gb "$c") of $(gb "$all") is already on this device from an earlier run: carrying on from there"; fi
        fi
        if (( got != last_done )); then
            last_done=$got moved_t=$SECONDS
            if (( quiet )); then note "Downloading again."; quiet=0; fi
        fi
        pct=$((got * 100 / all))
        if (( pct / 5 > shown_pct / 5 || (SECONDS - shown_t >= 60 && got > shown_b) )); then
            rate=0
            (( SECONDS > shown_t )) && rate=$(((got - shown_b) / (SECONDS - shown_t)))
            if (( rate > 0 && got < all )); then
                note "Downloaded $(gb "$got") of $(gb "$all") (${pct}%), $(gb "$rate")/s, $(left $(((all - got) / rate)))"
            else
                note "Downloaded $(gb "$got") of $(gb "$all") (${pct}%)"
            fi
            shown_pct=$pct shown_t=$SECONDS shown_b=$got
        fi
    done
}
# All interfaces' received bytes but lo.
net_rx() { awk 'NR > 2 { sub(/^[^:]*:/, ""); if ($0 != "") s += $1 } END { printf "%d\n", s }' /proc/net/dev 2>/dev/null; }
# Without bootc's numbers: what arrived over the network, once a minute. $1: the tool's output so far,
# where bootc names the download size ("layers needed: 122 (4.8 GB)").
net_progress() {
    trap - EXIT ERR INT
    set +e
    local out="$1" start now last lt=$SECONDS need="" rate sp=""
    trap '[[ -n "$sp" ]] && kill "$sp" 2>/dev/null; exit 0' TERM
    start="$(net_rx)"; last=$start
    while :; do
        sleep 60 >/dev/null 2>&1 & sp=$!
        wait "$sp"
        now="$(net_rx)"
        [[ -n "$need" ]] || need="$(sed -n 's/.*layers needed: [0-9]* (\([0-9.]*\) \([kMG]\)B).*/\1 \2/p' "$out" 2>/dev/null | tail -n 1 | awk '{ m = ($2 == "G") ? 1e9 : ($2 == "M") ? 1e6 : 1e3; printf "%d", $1 * m }')"
        rate=$(((now - last) / (SECONDS - lt > 0 ? SECONDS - lt : 1)))
        if [[ -n "$need" ]] && (( need > 0 )); then
            note "Still downloading: about $(gb $((now - start))) of $(gb "$need") so far, $(gb "$rate")/s"
        else
            note "Still downloading: about $(gb $((now - start))) so far, $(gb "$rate")/s"
        fi
        last=$now lt=$SECONDS
    done
}

# ------------------------------------------------------------------ start

printf '\n%sRare OS%s  %sswitch this device to Rare OS%s\n\n' "$BLUE" "$R" "$D" "$R"
printf '  The full guide, with pictures, is at %s%s%s.\n  Scan to open it on your phone:\n\n' "$B" "$GUIDE" "$R"
qr
printf '\n  What happens: five quick checks, then Rare OS downloads (about 8 GB) next to your\n'
printf '  current system. Nothing changes until you restart, and you can always go back.\n'

[[ $EUID -eq 0 || "${RARE_GET_TEST:-0}" == 1 ]] || fail "This needs administrator rights." "Run it with sudo:  curl -fsSL $GUIDE/get | sudo bash"

# One run at a time. A second one (the same command again after a dropped connection, or the phone
# command next to the computer one) follows the first one's progress instead of starting bootc twice.
LOCK="$RUN/rare-os-get.lock" PIDFILE="$RUN/rare-os-get.pid"
if command -v flock >/dev/null && exec 8>>"$LOCK" && ! flock -n 8; then
    other="$(cat "$PIDFILE" 2>/dev/null || true)"
    if [[ "$other" =~ ^[0-9]+$ ]] && kill -0 "$other" 2>/dev/null; then
        ok "Rare OS is already downloading on this device (an earlier run that is still going)."
        note "Following it here. Ctrl-C stops only the watching, not the download."
        printf '\n'
        tail -n 4 -F --pid="$other" "$LOG" 2>/dev/null | grep -av --line-buffered '^----- ' || true
        end="$(grep -a '^----- end ' "$LOG" 2>/dev/null | tail -n 1 || true)"
        [[ "$end" == *" exit 0"* ]] && exit 0
        exit 1
    fi
    FAILED=1
    printf '\n  %s!%s An earlier run'"'"'s download is still finishing in the background.\n' "$WARN" "$R" >&2
    printf '    Wait a few minutes, then run the same command again.\n\n' >&2
    exit 1
fi
echo $$ >"$PIDFILE" 2>/dev/null || true

# A log of the run from here on (output still shows on screen). The previous run's last mark says
# whether it ended in a known way.
LOGGING=0 TEE_PID=""
if touch "$LOG" 2>/dev/null; then
    last_mark="$(grep -a '^----- ' "$LOG" 2>/dev/null | tail -n 1 || true)"
    printf '\n----- %s get-rare-os v3\n' "$(date -Is)" >>"$LOG"
    # tee in a session of its own: Ctrl-C and a closed terminal (signals to the terminal's process
    # group) don't reach it, so the log gets the end of every run. (Not `trap '' INT HUP` in the
    # process substitution: that left the script's own TERM trap unrun under systemctl stop.)
    if command -v setsid >/dev/null; then exec > >(exec setsid tee -p -a "$LOG") 2>&1; else exec > >(exec tee -p -a "$LOG") 2>&1; fi
    TEE_PID=$!
    LOGGING=1
    if [[ "$last_mark" == *" get-rare-os v3" ]]; then
        printf '\n'
        warn "The last run (started ${last_mark:6:19}) ended without a word: it was killed, or the device"
        note "  restarted or lost power. This run carries on from there and keeps what it downloaded."
    fi
fi

# Whatever happens from here on, the script puts back what it changed for the switch (SELinux mode,
# temporary files) and says how it ended: on an error, Ctrl-C or a stop from outside.
# A closed SSH session or terminal does not stop it: HUP is ignored (bootc and the rest inherit
# that), so the download carries on and the log gets the result. Running the command again follows it.
KEY_FILE="" SWITCH_OUT="" SELINUX_RELAXED=0 PROGRESS_PID="" SIGNAL="" SWITCHING=0 MAIN_PID=$BASHPID
ERR_RC=0 ERR_LINE="" ERR_CMD=""
selinux_back() {
    if (( SELINUX_RELAXED )); then { echo 1 > /sys/fs/selinux/enforce; } 2>/dev/null || true; SELINUX_RELAXED=0; fi
}
stop_progress() {
    if [[ -n "$PROGRESS_PID" ]]; then kill "$PROGRESS_PID" 2>/dev/null || true; wait "$PROGRESS_PID" 2>/dev/null || true; PROGRESS_PID=""; fi
}
# The last words of a run: on screen through tee, or straight into the log when tee is gone (a stop
# from outside reaches it too).
say_end() {
    if [[ -n "$TEE_PID" ]] && kill -0 "$TEE_PID" 2>/dev/null; then
        printf '%s\n' "$@" >&2 || true
    else
        { printf '%s\n' "$@" >&2; } 2>/dev/null || true
        if (( LOGGING )); then printf '%s\n' "$@" >>"$LOG" 2>/dev/null || true; fi
    fi
}
cleanup() {
    local rc=$? what
    # Only the script itself: a subshell that kept the trap (a process substitution does) just ends.
    [[ "$BASHPID" == "$MAIN_PID" ]] || return 0
    trap '' PIPE INT TERM HUP
    # Ended by a signal whose trap did not get to run first (bash runs this on a fatal signal too).
    if [[ -z "$SIGNAL" ]] && (( rc > 128 )); then
        case $((rc - 128)) in 2) SIGNAL=INT ;; 15) SIGNAL=TERM ;; esac
    fi
    stop_progress
    selinux_back
    if [[ -n "$KEY_FILE" ]]; then rm -f "$KEY_FILE"; fi
    if [[ -n "$SWITCH_OUT" ]]; then rm -f "$SWITCH_OUT"; fi
    if (( rc != 0 && FAILED == 0 )); then
        if (( SWITCHING )); then
            what="The download stopped; what it already downloaded is kept, and your current system is untouched."
        else
            what="Nothing was changed."
        fi
        case "$SIGNAL" in
            INT)  say_end "" "  ${BAD}✗${R} Stopped with Ctrl-C (exit code $rc)." \
                      "    $what" "    Run the same command again to carry on." "" ;;
            TERM) say_end "" "  ${BAD}✗${R} Something on this device stopped the run (SIGTERM, exit code $rc): a restart or" \
                      "    shutdown, a system update, or systemctl stop." "    $what" \
                      "    Run the same command again to carry on." "" ;;
            *)    say_end "" "  ${BAD}✗${R} The run stopped unexpectedly at step ${step}/${STEPS} (${STEP_NAME:-start}): exit code $(( ERR_RC ? ERR_RC : rc ))" \
                      "    from: ${ERR_CMD:-unknown} (line ${ERR_LINE:-?} of the script)." "    $what" \
                      "    Run the same command again. If it stops at the same place, the full guide has help: $GUIDE" "" ;;
        esac
    fi
    if [[ "$(cat "$PIDFILE" 2>/dev/null)" == "$$" ]]; then rm -f "$PIDFILE"; fi
    # Wait for tee to write the last lines, then mark the end of this run.
    if (( LOGGING )); then
        exec >&- 2>&-
        local _
        for _ in {1..50}; do [[ -n "$TEE_PID" ]] && kill -0 "$TEE_PID" 2>/dev/null || break; sleep 0.1; done
        printf -- '----- end %s exit %d%s\n' "$(date -Is)" "$rc" "${SIGNAL:+ (SIG$SIGNAL)}" >>"$LOG" 2>/dev/null || true
    fi
}
set -E
trap 'ERR_RC=$? ERR_LINE=$LINENO ERR_CMD=$BASH_COMMAND' ERR
trap cleanup EXIT
trap 'SIGNAL=INT; exit 130' INT
trap 'SIGNAL=TERM; exit 143' TERM
trap '' HUP

# ------------------------------------------------------------------ 1. device

step "Checking this device"
[[ "$(uname -m)" == x86_64 ]] || fail "Rare OS needs an x86_64 PC or handheld; this is $(uname -m)."

if command -v bootc >/dev/null && bootc status --booted >/dev/null 2>&1; then
    TOOL=bootc
elif command -v rpm-ostree >/dev/null && rpm-ostree status >/dev/null 2>&1; then
    TOOL=rpm-ostree
else
    fail "This system does not boot from an image, so it can't switch in place." \
         "Use the Rare OS USB-C installer instead (it erases the device): $GUIDE"
fi

. /etc/os-release
PRODUCT="$(cat /sys/class/dmi/id/product_name 2>/dev/null || echo PC)"
ok "${PRODUCT}, running ${PRETTY_NAME:-$NAME}"
ok "Boots from an image (${TOOL}), so it can switch and switch back"

if [[ $TOOL == bootc ]]; then BOOTED="$(bootc status --booted 2>/dev/null || true)"; else BOOTED="$(rpm-ostree status --booted 2>/dev/null || true)"; fi
if [[ "$BOOTED" == *"$REG/$REPO"* && "${RARE_FORCE:-0}" != 1 ]]; then
    ok "This device already runs Rare OS. Updates arrive by themselves; nothing to do."
    exit 0
fi

SB="$(sb_state)" MOK_NEEDED=0
if [[ $SB == off ]]; then
    ok "Secure Boot is off, so no extra step at the next start"
else
    command -v mokutil >/dev/null || fail "Secure Boot is on, and this system can't add Rare OS's start-up key (mokutil is missing)." \
        "Turn Secure Boot off in the firmware settings (Security > Secure Boot > Disabled, then Save)" \
        "and run the command again."
    KEY_FILE="$(mktemp /tmp/rare-os-key.XXXXXX.der)"
    printf '%s' "$UBLUE_KEY_B64" | base64 -d > "$KEY_FILE"
    case "$(key_state "$KEY_FILE")" in
        enrolled) ok "Secure Boot is on and Rare OS's start-up key is already trusted" ;;
        *)  MOK_NEEDED=1
            ok "Secure Boot is on: Rare OS's start-up key gets added once, at the next start"
            warn "That start shows a blue key screen which needs a USB-C keyboard (steps follow)." ;;
    esac
fi

# ------------------------------------------------------------------ 2. power

step "Checking power"
battery="" ac=0
for p in /sys/class/power_supply/*; do
    [[ -r "$p/type" ]] || continue
    case "$(cat "$p/type")" in
        Battery)
            if [[ -r "$p/capacity" && -z "$battery" ]]; then battery="$(cat "$p/capacity")"; fi
            case "$(cat "$p/status" 2>/dev/null || true)" in Charging|Full) ac=1 ;; esac ;;
        Mains|USB|USB_C|USB_PD)
            if [[ "$(cat "$p/online" 2>/dev/null || true)" == 1 ]]; then ac=1; fi ;;
    esac
done
if [[ -z "$battery" ]]; then
    ok "No battery (desktop or virtual machine)"
elif (( ac )); then
    ok "Battery ${battery}%, charger connected"
elif (( battery >= MIN_BATTERY )); then
    ok "Battery ${battery}%"
    warn "Plug in the charger if you can: the download and install take a while."
elif [[ "${RARE_IGNORE_BATTERY:-0}" == 1 ]]; then
    warn "Battery ${battery}%, continuing because RARE_IGNORE_BATTERY=1"
else
    fail "Battery is at ${battery}% and the charger is not connected." \
         "Plug in the charger (or charge to ${MIN_BATTERY}% or more) and run the command again."
fi

# ------------------------------------------------------------------ 3. disk

step "Checking free space"
avail_kb="$(df --output=avail -k /sysroot 2>/dev/null | tail -1 || true)"
[[ "$avail_kb" =~ ^[[:space:]]*[0-9]+$ ]] || avail_kb="$(df --output=avail -k / | tail -1)"
FREE_GB=$(( avail_kb / 1024 / 1024 ))
if (( FREE_GB >= NEED_GB )); then
    ok "${FREE_GB} GB free on the system drive (Rare OS needs about ${NEED_GB} GB)"
else
    fail "Only ${FREE_GB} GB is free on the system drive; Rare OS needs about ${NEED_GB} GB." \
         "Uninstall a game or two to make room (Steam > Library > Manage > Uninstall), then run it again."
fi

# ------------------------------------------------------------------ 4. network

step "Checking the network"
SCHEME=https
[[ "${RARE_INSECURE_REGISTRY:-0}" == 1 ]] && SCHEME=http

code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 15 "$SCHEME://$REG/v2/" 2>/dev/null || true)"
case "$code" in
    200|401) ok "Connected to the download server ($REG)" ;;
    *) fail "Can't reach the download server ($REG)." \
            "Check that Wi-Fi is connected and has internet, then run the command again." ;;
esac

if [[ "$REG" == ghcr.io ]]; then
    token="$(curl -fsS --max-time 15 "https://ghcr.io/token?scope=repository:${REPO}:pull" 2>/dev/null | sed -n 's/.*"token":"\([^"]*\)".*/\1/p' || true)"
    mcode="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 15 -I \
        -H "Authorization: Bearer ${token}" \
        -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json, application/vnd.docker.distribution.manifest.list.v2+json' \
        "https://ghcr.io/v2/${REPO}/manifests/${TAG}" 2>/dev/null || true)"
    [[ "$mcode" == 200 ]] || fail "Rare OS is not available for download yet." \
        "Follow $GUIDE to hear when it is. Nothing on this device was changed."
    ok "Rare OS (${TAG}) is ready to download"
fi

if [[ "${RARE_INSECURE_REGISTRY:-0}" == 1 ]]; then
    mkdir -p /etc/containers/registries.conf.d
    printf '[[registry]]\nlocation = "%s"\ninsecure = true\n' "$REG" > /etc/containers/registries.conf.d/50-rare-test.conf
    warn "Plain-HTTP registry allowed for testing ($REG)"
fi

# ------------------------------------------------------------------ 5. switch

step "Switching to Rare OS"
cat <<EOF
  ${B}Stays:${R} your home folder, Steam and other game libraries, installed games, Flatpak
         apps, Wi-Fi networks and Bluetooth pairings.
  ${B}Changes:${R} the system itself. After a restart you start in the Rare Launcher.
  ${B}Undo:${R}
EOF
undo_text
if (( MOK_NEEDED )); then
    printf '\n'
    key_screen_text
fi
printf '\n'
ask "Download Rare OS now? Your files and games stay." || { FAILED=1; printf '\n  Stopped. Nothing was changed.\n\n'; exit 1; }

# The current OS does not have Rare's signing key yet, so this first download is checked by
# TLS only. Rare OS ships the key and moves its own updates to signature-checked downloads
# on its first boot.
note "Downloading about 5 GB. On good Wi-Fi this takes 10 to 30 minutes; keep the device awake and plugged in."
note "Progress shows here every few percent. If this window closes or the connection drops, the download"
note "keeps going on the device: sign in again and run the same command to follow it. If it stops, run"
note "the same command again: it keeps what it already downloaded."

# SELinux: the switch writes Rare OS's files with Rare OS's own SELinux labels, from Rare OS's
# policy, which has types the running system's may not (Fedora 43's, which GameOS 43 is built
# on, has no steamos_manager_*, waydroid_* or mysqld_unit_file_t, for example). Under Enforcing
# the kernel refuses an unknown label unless the writer has mac_admin. bootc started from a terminal runs as install_t, which
# has it; started from a systemd-run job (the phone route) it stays in the job's initrc_t, which
# does not: "fsetxattr(security.selinux): Invalid argument" once everything is downloaded. So
# SELinux is permissive while the switch writes; it is enforcing again right after, on any exit
# (cleanup), and at the next start in any case.
SELINUX_ENFORCE=/sys/fs/selinux/enforce
if [[ "$(cat "$SELINUX_ENFORCE" 2>/dev/null)" == 1 ]] && { echo 0 > "$SELINUX_ENFORCE"; } 2>/dev/null; then
    SELINUX_RELAXED=1
    note "SELinux is permissive while Rare OS is written to disk, and enforcing again right after."
fi
printf '\n'

# bootc's progress JSON (bootc 1.1.5 and later; the flag is hidden from --help but parsed).
PROGRESS_FD=0
if [[ $TOOL == bootc && "${RARE_PROGRESS:-}" != net ]] && bootc switch --progress-fd 3 --help >/dev/null 2>&1 3>/dev/null; then
    PROGRESS_FD=1
fi
# Rare OS queued for the next start (bootc status: the staged deployment is $IMAGE). A bootc whose
# status can't be read this way gets the benefit of the doubt.
staged_rare() {
    [[ $TOOL == bootc ]] || return 0
    local st
    st="$(bootc status --format yaml 2>/dev/null || bootc status 2>/dev/null || true)"
    grep -q '^  staged:' <<<"$st" || return 0
    awk '/^  staged:/ { s = 1; next } /^  [a-zA-Z]+:/ { s = 0 } s && $1 == "image:" && NF == 2 { print $2 }' <<<"$st" \
        | grep -qxF "$IMAGE"
}
# One download-and-stage. $1: switch (to $IMAGE) or upgrade (the image already set, not staged).
# stdin is /dev/null: nothing bootc starts may read stdin, which is this script when piped from curl.
switch_once() {
    local cmd
    if [[ $TOOL == rpm-ostree ]]; then
        cmd=(rpm-ostree rebase "ostree-unverified-registry:${IMAGE}")
    elif [[ $1 == upgrade ]]; then
        cmd=(bootc upgrade)
    else
        cmd=(bootc switch --transport registry "$IMAGE")
    fi
    if (( PROGRESS_FD )); then
        "${cmd[@]}" --progress-fd 3 </dev/null 3> >(progress_reader) 2>&1 | tee -a "$SWITCH_OUT"
    else
        net_progress "$SWITCH_OUT" & PROGRESS_PID=$!
        "${cmd[@]}" </dev/null 2>&1 | tee -a "$SWITCH_OUT"
    fi
    local rc=${PIPESTATUS[0]}
    stop_progress
    return "$rc"
}
# A failure another try may get past: the connection dropped, the server was busy.
passing_error() {
    grep -qiE 'unexpected eof|connection reset|broken pipe|timed out|timeout|temporary failure|network is unreachable|no route|connection refused|tls handshake|too many requests| 50[0234] |internal server error|bad gateway|service unavailable|i/o error on read|stream error|http2' "$1"
}
# bootc's own error, for the failure message (the lines may have scrolled away).
tool_said() {
    grep -aiE 'error|failed|denied' "$1" 2>/dev/null | grep -v '^  ' | tail -n 2 | cut -c1-300 || true
}

SWITCH_OUT="$(mktemp /tmp/rare-os-switch.XXXXXX.log)"
SWITCHING=1
verb=switch tries=0 rc=0
while :; do
    tries=$((tries + 1)) rc=0
    : >"$SWITCH_OUT"
    switch_once "$verb" || rc=$?
    if (( rc == 0 )); then
        # Done only when Rare OS is really queued. bootc says "Image specification is unchanged" and
        # stages nothing when Rare OS was already chosen but its staged copy is gone (a GameOS update,
        # a forced power-off before the restart): bootc upgrade stages it again from what is downloaded.
        staged_rare && break
        if [[ $verb == switch && $tries -lt 3 ]]; then
            note "Rare OS is chosen but not queued for the next start yet; queueing it again."
            verb=upgrade
            continue
        fi
        rc=1
        echo "error: bootc finished, but Rare OS is not queued for the next start" >>"$SWITCH_OUT"
        break
    fi
    (( rc > 128 )) && break
    if (( tries < 3 )) && passing_error "$SWITCH_OUT"; then
        warn "The download stopped (bootc exit code $rc): $(tool_said "$SWITCH_OUT" | tail -n 1)"
        note "Trying again in 15 seconds (try $((tries + 1)) of 3); what is downloaded is kept."
        sleep "${RARE_GET_RETRY_WAIT:-15}"
        continue
    fi
    break
done
selinux_back
if (( rc != 0 )); then
    said="$(tool_said "$SWITCH_OUT")"
    tool="${TOOL}"
    sig=""
    if (( rc > 128 )); then sig="$(kill -l $((rc - 128)) 2>/dev/null || echo $((rc - 128)))"; fi
    if [[ -n "$sig" ]] && journalctl -k -b --since "-3h" --no-pager -q 2>/dev/null | grep -qiE 'out of memory|oom-kill|oom_reaper'; then
        fail "The device ran out of memory and stopped the download ($tool was killed with SIG$sig, exit code $rc)." \
             "Close any game or app that is running (or restart the device), then run the same command again:" \
             "it keeps what it already downloaded. Your current system is untouched."
    elif [[ -n "$sig" ]]; then
        fail "The download was stopped from outside ($tool was killed with SIG$sig, exit code $rc)." \
             "Something on the device ended it: a system update, a shutdown, or another program." \
             "Run the same command again: it keeps what it already downloaded. Your current system is untouched."
    elif grep -q 'GetLayerInfo' "$SWITCH_OUT"; then
        fail "This system's image tools are too old to read this Rare OS download ($tool exit code $rc: GetLayerInfo)." \
             "Install your current system's latest update first (on a SuiPlay: GameOS's own system" \
             "update), restart, then run the command again. Your current system is untouched."
    elif grep -q 'security.selinux' "$SWITCH_OUT"; then
        fail "SELinux refused Rare OS's files ($tool exit code $rc)." \
             "Run  sudo setenforce 0  and then the command again (SELinux is enforcing again at the next start)." \
             "Your current system is untouched."
    elif grep -qi 'no space left' "$SWITCH_OUT"; then
        fail "The system drive ran out of space during the download ($tool exit code $rc)." \
             "Uninstall a game or two to make room, then run the command again. Your current system is untouched."
    elif grep -qiE 'sysroot lock|transaction in progress|another operation|locked' "$SWITCH_OUT"; then
        fail "Another system change is running on this device ($tool exit code $rc), probably a system update." \
             "Wait until it is done (or restart the device), then run the command again. Your current system is untouched."
    elif grep -qiE 'manifest unknown|not found|denied|unauthorized' "$SWITCH_OUT"; then
        fail "The download server refused the Rare OS download ($tool exit code $rc)." \
             "${said:-No reason given.}" \
             "Try again in a few minutes. Your current system is untouched."
    elif passing_error "$SWITCH_OUT"; then
        fail "The connection to the download server kept dropping ($tool exit code $rc, $tries tries)." \
             "${said:-No reason given.}" \
             "Check the Wi-Fi, then run the same command again: it keeps what it already downloaded."
    fi
    fail "The switch did not finish ($tool exit code $rc)." \
         "${tool} said: ${said:-nothing (its full output is just above)}" \
         "Your current system is untouched. Run the same command again: it keeps what it already downloaded."
fi
SWITCHING=0

drop_staged() {
    if [[ $TOOL == bootc ]]; then
        rpm-ostree cleanup -p >/dev/null 2>&1 || ostree admin undeploy 0 >/dev/null 2>&1 || true
    else
        rpm-ostree cleanup -p >/dev/null 2>&1 || true
    fi
}

if (( MOK_NEEDED )); then
    # Queue Rare OS's key for the blue key screen (shim's MokManager), the way Bazzite's
    # `ujust enroll-secure-boot-key` does, with a fixed one-time password.
    src="$(write_key "$KEY_FILE")" || { drop_staged; fail "Couldn't prepare Rare OS's start-up key." \
        "The download was removed again; Secure Boot is on, so Rare OS could not start without it."; }
    note "Start-up key: ublue kernel ($src copy), $(openssl x509 -inform der -in "$KEY_FILE" -noout -fingerprint -sha256 2>/dev/null | cut -d= -f2)"
    mokutil --revoke-import >/dev/null 2>&1 || true
    mokutil --timeout -1 >/dev/null 2>&1 || true
    printf '%s\n%s\n' "$MOK_PASSWORD" "$MOK_PASSWORD" | mokutil --import "$KEY_FILE" >/dev/null 2>&1 || true
    if [[ "$(key_state "$KEY_FILE")" != pending ]]; then
        drop_staged
        fail "Secure Boot is on and the firmware did not accept Rare OS's start-up key request." \
             "The download was removed again, so the device starts as before." \
             "Turn Secure Boot off in the firmware settings (Security > Secure Boot > Disabled, then Save)," \
             "then run the command again."
    fi
    ok "Start-up key queued for the blue key screen (password: ${MOK_PASSWORD})"
fi

printf '\n'
ok "Rare OS is installed and starts the next time you restart."
printf '\n  %sNext:%s restart with  %ssudo reboot%s  (or hold the power button and pick Restart).\n' "$B" "$R" "$B" "$R"
printf '  The first start takes a little longer. Rare OS then walks you through Wi-Fi, signing in,\n'
printf '  moving assets from your old wallet, and Steam.\n'
if [[ "$ID" == *playtron* ]]; then
    printf '  Restart before you use GameOS again: a GameOS update installed before the restart\n'
    printf '  replaces Rare OS (just run this command again if that happens).\n'
fi
if (( MOK_NEEDED )); then
    printf '\n'
    key_screen_text
fi
printf '\n  %sChanged your mind?%s\n' "$B" "$R"
undo_text
if [[ "$ID" == *playtron* || -d /var/home/playtron ]]; then
    printf '\n  On a SuiPlay that came with GameOS, change the default password after the switch:\n'
    printf '  open a terminal in Rare OS and run  %spasswd%s\n' "$B" "$R"
fi
printf '\n'
if [[ "${RARE_REBOOT:-0}" == 1 ]]; then
    systemctl reboot
elif [[ "${RARE_YES:-0}" != 1 ]] && { [[ -t 0 ]] || { : </dev/tty; } 2>/dev/null; } && ask "Restart now?"; then
    printf '\n  Restarting...\n'
    systemctl reboot
fi
exit 0
}
