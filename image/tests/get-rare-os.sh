#!/usr/bin/env bash
# Tests for tools/get-rare-os.sh (the switch to Rare OS in place), run as an unprivileged user with a
# stub bootc, curl and journalctl, its own log and lock dir. Needs flock (Linux).
#   image/tests/get-rare-os.sh
# Each run's screen output and log must say how it ended: done, a failure with bootc's exit code and
# what to do, or what stopped it. A run piped from curl must survive a tool that reads stdin.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
G="$here/../../tools/get-rare-os.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
IMG=localhost:5000/rare-os:test
export T IMG RARE_IMAGE=$IMG RARE_YES=1 RARE_IGNORE_BATTERY=1 RARE_GET_TEST=1
export RARE_GET_LOG="$T/get.log" RARE_GET_RUN="$T/run" PATH="$T/bin:$PATH"
mkdir -p "$T/bin" "$T/run"

# bootc: each switch/upgrade takes the next line of $T/plan (ok when there is none):
#   ok        download (progress on --progress-fd) and stage Rare OS
#   resume    as ok, with part of it already on the device
#   unchanged "Image specification is unchanged", nothing staged
#   eof       the connection drops: exit 1
#   nospace   exit 1, no space left
#   kill      killed (SIGKILL, exit 137)
#   slow      ok after 4 s
# $T/readstdin: the tool reads stdin to the end first (as a command that swallows a piped script).
cat >"$T/bin/bootc" <<'S'
#!/bin/bash
echo "$*" >>"$T/calls"
case "$1" in
  status)
    [[ " $* " == *" --booted "* ]] && { echo "image: quay.io/fedora/fedora-bootc:43"; exit 0; }
    echo "status:"
    if [[ -e "$T/staged" ]]; then printf '  staged:\n    image:\n      image:\n        image: %s\n        transport: registry\n' "$IMG"
    else echo "  staged: null"; fi
    printf '  booted:\n    image:\n      image:\n        image: quay.io/fedora/fedora-bootc:43\n  rollback: null\n'
    exit 0 ;;
  switch|upgrade)
    [[ " $* " == *" --help "* ]] && exit 0 ;;
  *) exit 0 ;;
esac
[[ -e "$T/readstdin" ]] && cat >/dev/null
step="$(head -n 1 "$T/plan" 2>/dev/null)"; sed -i '1d' "$T/plan" 2>/dev/null
fd=""; a=("$@"); for ((i = 0; i < ${#a[@]}; i++)); do [[ "${a[$i]}" == --progress-fd ]] && fd="${a[$((i + 1))]}"; done
ev() { [[ -n "$fd" ]] && echo "{\"apiVersion\":\"org.containers.bootc.progress/v1\",\"bytes\":$1,\"bytesCached\":$2,\"bytesTotal\":$3,\"description\":\"Pulling\",\"id\":\"x\",\"steps\":0,\"stepsCached\":0,\"stepsTotal\":10,\"subtasks\":[{\"bytes\":1,\"bytesCached\":0,\"bytesTotal\":2}],\"task\":\"pulling\",\"type\":\"ProgressBytes\"}" >&"$fd"; }
case "$step" in
  unchanged) echo "Image specification is unchanged."; exit 0 ;;
  eof) echo "layers already present: 0; layers needed: 10 (1.0 GB)"; ev 100000000 0 1000000000
       echo "error: Switching: Pulling: Importing: Unpacking layer: unexpected EOF" >&2; exit 1 ;;
  nospace) echo "error: Switching: Pulling: Writing content object: No space left on device" >&2; exit 1 ;;
  kill) echo "layers already present: 0; layers needed: 10 (1.0 GB)"; kill -KILL $$ ;;
  slow) sleep 4 ;;
esac
cached=0; [[ "$step" == resume ]] && cached=600000000
echo "layers already present: 2; layers needed: 4 (400 MB)"
total=$((1000000000 - cached))
for p in 0 10 20 30 40 50 60 70 80 90 100; do ev $((total * p / 100)) "$cached" "$total"; done
touch "$T/staged"
echo "Queued for next boot: $IMG"
S
# curl: the network checks pass. journalctl: an OOM kill only when $T/oom exists.
printf '#!/bin/sh\necho 200\n' >"$T/bin/curl"
printf '#!/bin/sh\n[ -e "$T/oom" ] && echo "Out of memory: Killed process 4242 (bootc)"\nexit 0\n' >"$T/bin/journalctl"
chmod +x "$T/bin/"*

pass=0; fail=0
ok() { pass=$((pass + 1)); echo "ok   $1"; }
bad() { fail=$((fail + 1)); echo "FAIL $1"; }
has() { if grep -qF -- "$3" "$2"; then ok "$1"; else bad "$1 (no '$3' in $(basename "$2"))"; sed 's/^/     | /' "$2" | tail -n 15; fi; }
hasnt() { if grep -qF -- "$3" "$2"; then bad "$1 ('$3' in $(basename "$2"))"; else ok "$1"; fi; }
eq() { if [[ "$2" == "$3" ]]; then ok "$1"; else bad "$1 (got '$2', want '$3')"; fi; }
reset() { rm -f "$T/staged" "$T/plan" "$T/readstdin" "$T/oom" "$T/calls" "$RARE_GET_LOG"; printf '%s\n' "$@" >"$T/plan"; }
run() { bash "$G" >"$T/out" 2>&1 </dev/null; echo $?; }
# The script in a process group of its own with Ctrl-C not ignored (a background job's is), as in a
# terminal or a systemd unit, so a signal can go to the whole job.
job() { python3 -c 'import os, signal, sys; signal.signal(signal.SIGINT, signal.SIG_DFL); os.setsid(); os.execvp("bash", ["bash", "-c", sys.argv[1], "job", sys.argv[2]])' "${1:-bash \"\$1\"}" "$G" >"$T/out" 2>&1 </dev/null & }
# Until the run has marked its end in the log (a stopped job's parent may be gone before the script).
ended() { for _ in {1..100}; do grep -q '^----- end ' "$RARE_GET_LOG" 2>/dev/null && return; sleep 0.1; done; }
lastend() { grep -a '^----- end ' "$RARE_GET_LOG" | tail -n 1; }

# 1. a plain run: progress on screen and in the log, the end marked
reset ok
eq "done: exit 0" "$(run)" 0
has "done: progress shows" "$T/out" "Downloaded 500 MB of 1.0 GB (50%)"
has "done: says it is installed" "$T/out" "Rare OS is installed and starts the next time you restart."
has "done: progress is in the log" "$RARE_GET_LOG" "Downloaded 1.0 GB of 1.0 GB (100%)"
has "done: the log marks the end" "$RARE_GET_LOG" "exit 0"
# The progress reader (a process substitution, which keeps the script's traps) must not run the
# script's cleanup when it ends: that marked the run ended (and put SELinux back) while bootc ran.
eq "done: one end mark, the last line" "$(grep -c '^----- end ' "$RARE_GET_LOG")/$(tail -n 1 "$RARE_GET_LOG" | cut -c1-9)" "1/----- end"
hasnt "done: no failure line" "$T/out" "✗"
eq "done: one switch, with progress" "$(grep -v -- --help "$T/calls" | grep -c -- '^switch .*--progress-fd 3')" 1

# 2. piped from curl, with a tool that reads stdin: the script was read whole before it ran
reset ok; touch "$T/readstdin"
cat "$G" | bash >"$T/out" 2>&1
eq "piped: exit 0" "$?" 0
has "piped: still finishes" "$T/out" "Rare OS is installed"

# 3. a resumed download says what was already there
reset resume
run >/dev/null
has "resume: names what is already on the device" "$T/out" "600 MB of 1.0 GB is already on this device from an earlier run"

# 4. the connection drops once: tried again, then done
reset eof ok
eq "retry: exit 0" "$(RARE_GET_RETRY_WAIT=0 run)" 0
has "retry: says why and tries again" "$T/out" "The download stopped (bootc exit code 1): error: Switching: Pulling: Importing: Unpacking layer: unexpected EOF"
has "retry: try 2 of 3" "$T/out" "try 2 of 3"
has "retry: finishes" "$T/out" "Rare OS is installed"

# 5. it keeps dropping: a failure with the exit code and what to do
reset eof eof eof
eq "dropping: exit 1" "$(RARE_GET_RETRY_WAIT=0 run)" 1
has "dropping: exit code and tries" "$T/out" "kept dropping (bootc exit code 1, 3 tries)"
has "dropping: what to do" "$T/out" "run the same command again: it keeps what it already downloaded"
has "dropping: the log has it" "$RARE_GET_LOG" "kept dropping"

# 6. no space: named, with the exit code
reset nospace
eq "space: exit 1" "$(run)" 1
has "space: named" "$T/out" "ran out of space during the download (bootc exit code 1)"

# 7. bootc killed: the signal and the exit code; out of memory when the kernel says so
reset kill
run >/dev/null
has "killed: signal and exit code" "$T/out" "bootc was killed with SIGKILL, exit code 137"
reset kill; touch "$T/oom"
run >/dev/null
has "oom: says out of memory" "$T/out" "The device ran out of memory and stopped the download"

# 8. Rare OS chosen but its staged copy gone: bootc upgrade queues it again
reset unchanged ok
eq "restage: exit 0" "$(run)" 0
has "restage: runs bootc upgrade" "$T/calls" "upgrade --progress-fd 3"
has "restage: done" "$T/out" "Rare OS is installed"

# 9. stopped from outside (systemctl stop): the log says so even though tee went with it
reset slow
job
for _ in {1..50}; do grep -q 'switch' "$T/calls" 2>/dev/null && break; sleep 0.1; done
sleep 0.5
kill -TERM -- "-$!" 2>/dev/null; wait $! 2>/dev/null; ended
has "term: the log says what stopped it" "$RARE_GET_LOG" "Something on this device stopped the run (SIGTERM, exit code 143)"
has "term: the log says the download is kept" "$RARE_GET_LOG" "what it already downloaded is kept"
eq "term: end marked" "$(lastend | grep -o 'exit 143 (SIGTERM)')" "exit 143 (SIGTERM)"

# 9b. the same for the phone command's shape: systemd-run ... bash -c 'curl ... | bash', stopped
reset slow
job 'cat "$1" | bash'
for _ in {1..50}; do grep -q 'switch' "$T/calls" 2>/dev/null && break; sleep 0.1; done
sleep 0.5
kill -TERM -- "-$!" 2>/dev/null; wait $! 2>/dev/null; ended
has "term piped: the log says what stopped it" "$RARE_GET_LOG" "Something on this device stopped the run (SIGTERM, exit code 143)"
eq "term piped: one end mark" "$(grep -c '^----- end ' "$RARE_GET_LOG")" 1

# 10. a run that ended without a word (killed, power cut) is named by the next one
reset ok
printf '\n----- 2026-12-13T10:00:00-08:00 get-rare-os v3\nlayers already present: 6; layers needed: 122 (4.8 GB)\n' >"$RARE_GET_LOG"
run >/dev/null
has "unfinished: named" "$T/out" "The last run (started 2026-12-13T10:00:00) ended without a word"

# 11. a second run while one is downloading follows it instead of starting bootc again
reset slow
bash "$G" >"$T/out1" 2>&1 </dev/null &
first=$!
for _ in {1..50}; do [[ -s "$T/run/rare-os-get.pid" ]] && break; sleep 0.1; done
sleep 0.5
bash "$G" >"$T/out2" 2>&1 </dev/null
r2=$?
wait "$first"
eq "follow: exit 0 when the first one finishes" "$r2" 0
has "follow: says it follows" "$T/out2" "Rare OS is already downloading on this device"
has "follow: shows the first one's end" "$T/out2" "Rare OS is installed"
eq "follow: bootc switched once" "$(grep -v -- --help "$T/calls" | grep -c '^switch ')" 1

# 12. Ctrl-C (SIGINT to the whole job) says so and how to carry on
reset slow
job
for _ in {1..50}; do grep -q 'switch' "$T/calls" 2>/dev/null && break; sleep 0.1; done
sleep 0.5
kill -INT -- "-$!" 2>/dev/null; wait $! 2>/dev/null; ended
has "ctrl-c: says so" "$T/out" "Stopped with Ctrl-C (exit code 130)."
has "ctrl-c: how to carry on" "$T/out" "Run the same command again to carry on."

echo "get-rare-os: $pass passed, $fail failed"
((fail == 0))
