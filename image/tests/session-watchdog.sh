#!/usr/bin/env bash
# Tests for a black panel with the stick rings lit: the power record and backlight restore
# (usr/libexec/rare/rare-power), the launcher exit classifier (rare-launcher-exit), and
# rare-session-client's watchdog (gamescope gone, launcher hung) with rare-launcher-native-run,
# on fake processes and a fake sysfs. Linux only (/proc):
#   image/tests/session-watchdog.sh
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
SF="$here/../system_files"
P="$SF/usr/libexec/rare/rare-power"
X="$SF/usr/libexec/rare/rare-launcher-exit"
C="$SF/usr/bin/rare-session-client"
N="$SF/usr/libexec/rare/rare-launcher-native-run"
T="$(mktemp -d)"
pids=()
# kill_tree <pid>: the process and everything under it.
kill_tree() { local c; for c in $(pgrep -P "$1"); do kill_tree "$c"; done; kill -KILL "$1" 2>/dev/null; }
cleanup() { for p in "${pids[@]}"; do kill_tree "$p"; done; rm -rf "$T"; }
trap cleanup EXIT
fails=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fails=$((fails + 1)); }
expect() { if [[ "$2" == "$3" ]]; then ok "$1"; else bad "$1: got [$2] want [$3]"; fi; }
has() { if grep -q -- "$3" "$2" 2>/dev/null; then ok "$1"; else bad "$1: no [$3] in $2: $(cat "$2" 2>/dev/null)"; fi; }
hasnt() { if grep -q -- "$3" "$2" 2>/dev/null; then bad "$1: [$3] in $2"; else ok "$1"; fi; }
# wait_for <seconds> <command...>
wait_for() { local n=$(($1 * 10)); shift; while ((n-- > 0)); do "$@" && return 0; sleep 0.1; done; return 1; }

# ---------------------------------------------------------------- rare-power: the record
export RARE_EVENTS="$T/events.log" RARE_NOW=1000 RARE_POWER_NO_TIMER=1
"$P" event screen-off "stick lights off"
"$P" event resume $'two\nlines'
expect "event lines" "$(cat "$T/events.log")" $'1000 screen-off stick lights off\n1000 resume two lines'
for i in $(seq 1 600); do "$P" event filler "line $i with some text to make the file grow past its cap"; done
size=$(stat -c %s "$T/events.log")
((size < 40000)) && ok "record stays small ($size bytes)" || bad "record grew to $size bytes"
tail -n1 "$T/events.log" | grep -q "line 600" && ok "newest line kept" || bad "newest line lost"
rm -f "$T/events.log"

# ---------------------------------------------------------------- rare-power: suspend, resume, backlight
S="$T/sys"
export RARE_SYSFS="$S" RARE_POWER_RUN="$T/run-power"
mkdir -p "$S/class/backlight/amdgpu_bl1" "$S/class/drm/card1-eDP-1" "$S/power/suspend_stats"
bl="$S/class/backlight/amdgpu_bl1"
echo 5622 >"$bl/brightness"; echo 1667 >"$bl/actual_brightness"
echo connected >"$S/class/drm/card1-eDP-1/status"; echo On >"$S/class/drm/card1-eDP-1/dpms"; echo enabled >"$S/class/drm/card1-eDP-1/enabled"
echo 0 >"$S/power/suspend_stats/fail"
RARE_NOW=2000 "$P" sleep pre suspend
has "suspend recorded with the screen" "$T/events.log" "2000 suspend screen eDP-1 On enabled"
# amdgpu left the panel at 0 after resume
echo 0 >"$bl/brightness"; echo 0 >"$bl/actual_brightness"; echo Off >"$S/class/drm/card1-eDP-1/dpms"
RARE_NOW=2600 "$P" sleep post suspend
expect "backlight at 0 restored" "$(cat "$bl/brightness")" 5622
has "resume recorded" "$T/events.log" "2600 resume after 600 s, suspend, backlight amdgpu_bl1 5622>0/0 restored 5622, screen eDP-1 Off enabled, failed suspends 0"
# a level that is not 0 is never changed (the launcher's idle dim restores its own)
RARE_NOW=3000 "$P" sleep pre suspend
echo 9000 >"$bl/brightness"; echo 2000 >"$bl/actual_brightness"
RARE_NOW=3100 "$P" sleep post suspend
expect "a level above 0 left alone" "$(cat "$bl/brightness")" 9000
# 5 s later: the kernel holds a level the panel does not show
echo 0 >"$bl/actual_brightness"
RARE_NOW=3105 "$P" backlight-check
has "late check rewrites a dark panel" "$T/events.log" "3105 backlight 5 s after resume: amdgpu_bl1 5622>9000/0 rewritten 9000"
echo 2000 >"$bl/actual_brightness"
lines=$(wc -l <"$T/events.log")
RARE_NOW=3200 "$P" backlight-check
expect "late check is quiet when the panel is lit" "$(wc -l <"$T/events.log")" "$lines"

# ---------------------------------------------------------------- rare-power: GPU resets
mkdir -p "$S/class/devcoredump/devcd1/failing_device" "$S/class/devcoredump/devcd2/failing_device" "$S/bus/pci/drivers/iwlwifi" "$S/bus/pci/drivers/amdgpu"
ln -sfn "$S/bus/pci/drivers/iwlwifi" "$S/class/devcoredump/devcd1/failing_device/driver"
ln -sfn "$S/bus/pci/drivers/amdgpu" "$S/class/devcoredump/devcd2/failing_device/driver"
RARE_NOW=4000 "$P" gpu-reset coredump=devcd1
hasnt "a Wi-Fi firmware dump is not a GPU reset" "$T/events.log" "4000 gpu-reset"
RARE_NOW=4001 "$P" gpu-reset coredump=devcd2
has "amdgpu's dump is" "$T/events.log" "4001 gpu-reset coredump=devcd2 screen eDP-1"
RARE_NOW=4002 "$P" gpu-reset wedged=none
has "the wedged event is" "$T/events.log" "4002 gpu-reset wedged=none"
unset RARE_SYSFS RARE_POWER_RUN

# ---------------------------------------------------------------- rare-launcher-exit
export XDG_RUNTIME_DIR="$T/rt" RARE_POWER="$P"
mkdir -p "$XDG_RUNTIME_DIR"
expect "exit 0 is ok" "$("$X" native 0)" ok
expect "SIGTERM is ok" "$("$X" native 143)" ok
expect "a segfault is a crash" "$(RARE_NOW=5000 "$X" native 139)" crash
has "crash recorded" "$T/events.log" "5000 launcher-crash native signal 11 (segfault)"
touch "$XDG_RUNTIME_DIR/rare-launcher-hung"
expect "a watchdog kill is a hang" "$("$X" native 137)" hung
[[ -e "$XDG_RUNTIME_DIR/rare-launcher-hung" ]] && bad "hung flag left" || ok "hung flag taken"
cp /bin/sleep "$T/gamescope"
"$T/gamescope" 600 & gs=$!; pids+=("$gs")
expect "gamescope alive: a crash" "$(RARE_GAMESCOPE_PID=$gs "$X" native 1)" crash
kill -KILL "$gs"; wait "$gs" 2>/dev/null
expect "gamescope gone: display" "$(RARE_NOW=5100 RARE_GAMESCOPE_PID=$gs "$X" native 1)" display
has "display loss recorded" "$T/events.log" "5100 launcher-exit native exit 1: gamescope is gone"

# ---------------------------------------------------------------- the session client's watchdog
# systemctl stub: records the stop the client asks for.
mkdir -p "$T/bin"
cat >"$T/bin/systemctl" <<EOF
#!/usr/bin/bash
echo "\$*" >>"$T/systemctl.log"
EOF
chmod +x "$T/bin/systemctl"
# A launcher that beats once and then hangs (the event loop stuck in a present, a deadlock).
cat >"$T/hang-launcher" <<'EOF'
#!/usr/bin/bash
echo "$$ 1" >"$XDG_RUNTIME_DIR/rare-launcher-alive"
echo start >>"$XDG_RUNTIME_DIR/starts"
exec sleep 600
EOF
chmod +x "$T/hang-launcher"
client_env() {
    env PATH="$T/bin:$PATH" XDG_STATE_HOME="$T/state" RARE_SESSION_SERVICE=test.service RARE_SESSION_POLL=0.2 \
        RARE_LAUNCHER_HANG_S=1 RARE_LAUNCHER_BIN="$N" RARE_NATIVE_BIN="$T/hang-launcher" RARE_LAUNCHER_EXIT="$X" "$@"
}
stopped() { grep -q -- "--user --no-block stop test.service" "$T/systemctl.log" 2>/dev/null; }

# 1. A hung launcher is killed and started again (native, not the web launcher); a second hang
#    in 20 minutes restarts the session.
rm -f "$T/events.log" "$T/systemctl.log"
"$T/gamescope" 600 & gs=$!; pids+=("$gs")
client_env RARE_GAMESCOPE_PID="$gs" "$C" & cl=$!; pids+=("$cl")
wait_for 15 stopped && ok "second hang restarts the session" || bad "no session restart after two hangs"
expect "the launcher was started twice" "$(wc -l <"$XDG_RUNTIME_DIR/starts" 2>/dev/null)" 2
[[ -e "$XDG_RUNTIME_DIR/rare-launcher-bin" ]] && bad "a hang fell back to the web launcher: $(cat "$XDG_RUNTIME_DIR/rare-launcher-bin")" || ok "no web launcher fallback after a hang"
has "first hang recorded with the wait point" "$T/events.log" "launcher-hung pid [0-9]*, no heartbeat for .* s, main S .*; 0 thread(s) in D, hang 1 in 20 min"
has "second hang recorded" "$T/events.log" "hang 2 in 20 min"
has "session restart recorded" "$T/events.log" "session-restart the launcher hung twice in 20 minutes"
has "session start recorded" "$T/events.log" "session-start gamescope $gs"
kill_tree "$cl"; kill -KILL "$gs" 2>/dev/null
rm -f "$XDG_RUNTIME_DIR/starts" "$XDG_RUNTIME_DIR/rare-launcher-hangs" "$XDG_RUNTIME_DIR/rare-launcher-restart"

# 2. gamescope dies under a launcher that keeps running: the session is restarted.
rm -f "$T/events.log" "$T/systemctl.log"
cat >"$T/quiet-launcher" <<'EOF'
#!/usr/bin/bash
exec sleep 600
EOF
chmod +x "$T/quiet-launcher"
"$T/gamescope" 600 & gs=$!; pids+=("$gs")
client_env RARE_NATIVE_BIN="$T/quiet-launcher" RARE_GAMESCOPE_PID="$gs" "$C" & cl=$!; pids+=("$cl")
sleep 0.6
stopped && bad "restarted while gamescope runs" || ok "nothing happens while gamescope runs"
kill -KILL "$gs"; wait "$gs" 2>/dev/null
wait_for 5 stopped && ok "gamescope gone: session restarted" || bad "gamescope gone: no session restart"
has "recorded" "$T/events.log" "session-restart gamescope exited under the launcher"
kill_tree "$cl"

# 3. A launcher without a heartbeat (the web launcher) is never killed.
rm -f "$T/events.log" "$T/systemctl.log" "$XDG_RUNTIME_DIR/rare-launcher-alive"
"$T/gamescope" 600 & gs=$!; pids+=("$gs")
client_env RARE_NATIVE_BIN="$T/quiet-launcher" RARE_GAMESCOPE_PID="$gs" "$C" & cl=$!; pids+=("$cl")
sleep 2
hasnt "no beat, no kill" "$T/events.log" "launcher-hung"
kill -0 "$cl" 2>/dev/null && ok "client still up" || bad "client ended"
kill_tree "$cl"; kill -KILL "$gs" 2>/dev/null

echo
if ((fails)); then echo "$fails failed"; exit 1; fi
echo "all passed"
