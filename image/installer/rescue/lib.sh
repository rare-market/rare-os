#!/usr/bin/env bash
# Rare Rescue: parsing and decision helpers. No side effects, no menu: every function reads the
# paths it is given (defaults are the real system's), so image/tests/rescue-lib.sh can run them
# against fixture directories. Sourced by rescue.sh.

# ------------------------------------------------------------------ power

# "CAPACITY STATUS" of the first battery under $1 (default /sys/class/power_supply), or "none".
rl_battery() {
    local root="${1:-/sys/class/power_supply}" p cap="" st=""
    for p in "$root"/*; do
        [[ -r "$p/type" && "$(cat "$p/type")" == Battery ]] || continue
        [[ "$(cat "$p/scope" 2>/dev/null)" == Device ]] && continue   # a controller or other peripheral, not the system
        cap="$(cat "$p/capacity" 2>/dev/null || true)"
        st="$(cat "$p/status" 2>/dev/null || echo Unknown)"
        [[ "$cap" =~ ^[0-9]+$ ]] && { echo "$cap $st"; return 0; }
    done
    echo none
}

# One plain sentence for "CAPACITY STATUS" (or none).
rl_battery_advice() {
    local cap="${1%% *}" st="${1#* }"
    [[ "$1" == none ]] && { echo "No battery found (a desktop or a virtual machine)."; return; }
    case "$st" in Charging|Full) st=charging ;; *) st=notcharging ;; esac
    if (( cap < 15 )) && [[ $st == notcharging ]]; then
        echo "Battery ${cap}%: charge for 1-2 hours before anything else. A flat battery is the most common reason a handheld will not start."
    elif (( cap < 15 )); then
        echo "Battery ${cap}% and charging: leave it plugged in for 1-2 hours before anything else."
    elif (( cap < 30 )) && [[ $st == notcharging ]]; then
        echo "Battery ${cap}%: plug in the charger before you repair or switch anything."
    elif [[ $st == charging ]]; then
        echo "Battery ${cap}%, charging: fine."
    else
        echo "Battery ${cap}%: fine."
    fi
}

# Exit 0 when it is safe to write: charging, or at least $2 percent. $1 = "CAPACITY STATUS" or none.
rl_power_ok() {
    local min="${2:-30}"
    [[ "$1" == none ]] && return 0
    case "${1#* }" in Charging|Full) return 0 ;; esac
    (( ${1%% *} >= min ))
}

# ------------------------------------------------------------------ systems

# GameOS | Rare OS | other:<name> from an os-release file. Rare OS keeps its base's ID and sets NAME.
rl_os_kind() {
    local f="$1" id="" name="" pretty=""
    [[ -r "$f" ]] || { echo "other:unknown"; return; }
    id="$(sed -n 's/^ID=//p' "$f" | tr -d '"' | head -1)"
    name="$(sed -n 's/^NAME=//p' "$f" | tr -d '"' | head -1)"
    pretty="$(sed -n 's/^PRETTY_NAME=//p' "$f" | tr -d '"' | head -1)"
    shopt -s nocasematch
    if [[ "$id" == *playtron* || "$name" == *playtron* || "$pretty" == *playtron* ]]; then echo "GameOS"
    elif [[ "$name" == "Rare OS"* || "$pretty" == "Rare OS"* ]]; then echo "Rare OS"
    else echo "other:${pretty:-${name:-${id:-unknown}}}"; fi
    shopt -u nocasematch
}

# Deployments from `ostree admin status` text, one per line: "INDEX CHECKSUM.SERIAL FLAGS"
# (FLAGS: booted, pending, rollback, staged, pinned, or - for none). Index 0 is what starts next.
rl_ostree_deployments() {
    awk '
        function flush() { if (id != "") printf "%d %s %s\n", n++, id, (flags ? flags : "-"); id = "" }
        /^[* ] +[^ ]+ +[0-9a-f]{64}\.[0-9]+/ {
            flush()
            booted = ($1 == "*")
            for (i = 1; i <= NF; i++) if ($i ~ /^[0-9a-f]{64}\.[0-9]+$/) { id = $i; break }
            flags = booted ? "booted" : ""
            line = $0
            while (match(line, /\([a-z, -]+\)/)) {
                f = substr(line, RSTART + 1, RLENGTH - 2); gsub(/, */, ",", f); gsub(/ /, "_", f)
                flags = flags (flags ? "," : "") f
                line = substr(line, RSTART + RLENGTH)
            }
            next
        }
        id != "" && /Pinned: yes/ { flags = flags (flags ? "," : "") "pinned" }
        END { flush() }
    ' <<<"$1"
}

# ------------------------------------------------------------------ the last start (grubenv)

# VALUE of KEY in a GRUB environment block file; empty when unset. The block is plain text
# ("# GRUB Environment Block", key=value lines, '#' padding to 1024 bytes).
rl_grubenv_get() {
    [[ -r "$1" ]] || return 0
    tr -d '\0' <"$1" | sed -n "s/^$2=//p" | tail -1
}

# Sets KEY=VALUE (or removes KEY when VALUE is "-unset") in the environment block FILE, keeping
# every other variable, and writes a valid 1024-byte block. Writes through a temporary file.
rl_grubenv_set() {
    local f="$1" key="$2" val="$3" tmp body
    tmp="$f.rescue.$$"
    body="$({ [[ -r "$f" ]] && tr -d '\0' <"$f" | grep -E '^[A-Za-z_][A-Za-z0-9_]*=' | grep -v "^$key=" || true
              [[ "$val" == -unset ]] || printf '%s=%s\n' "$key" "$val"; })"
    { printf '# GRUB Environment Block\n'; if [[ -n "$body" ]]; then printf '%s\n' "$body"; fi; } >"$tmp" || { rm -f "$tmp"; return 1; }
    local size; size="$(wc -c <"$tmp")"
    (( size <= 1024 )) || { rm -f "$tmp"; return 1; }
    head -c $(( 1024 - size )) /dev/zero | tr '\0' '#' >>"$tmp"
    # write through the file itself, so a symlinked grubenv (to the EFI copy) stays a symlink
    cat "$tmp" >"$f" || { rm -f "$tmp"; return 1; }
    rm -f "$tmp"
}

# What boot_success / boot_counter say, in a sentence. $1 = boot_success, $2 = boot_counter.
rl_boot_advice() {
    local ok="$1" ctr="$2"
    if [[ -n "$ctr" && "$ctr" != -1 ]]; then
        echo "The last start of a new system did not finish: ${ctr} tries are left before the loader goes back to the previous one."
    elif [[ "$ctr" == -1 ]]; then
        echo "A new system failed to start enough times, so the loader gave up on it and starts the previous one. Option 2 or 3 can make that permanent."
    elif [[ "$ok" == 1 ]]; then
        echo "The last start finished normally."
    elif [[ "$ok" == 0 ]]; then
        echo "The last start did not finish (boot_success=0). The system may be failing to start, or the power was cut early."
    else
        echo "No start record found in the loader's environment."
    fi
}

# ------------------------------------------------------------------ the drive

# Values from `nvme smart-log` text: critical_warning, media_errors, percentage_used, available_spare.
# Prints "critical_warning=N media_errors=N percentage_used=N available_spare=N" (missing ones as ?).
rl_smart_parse() {
    awk -F: '
        function num(s) { gsub(/[^0-9]/, "", s); return s == "" ? "?" : s }
        { k = $1; gsub(/[ \t]+/, "", k) }
        k == "critical_warning"  { cw = num($2) }
        k == "media_errors"      { me = num($2) }
        k == "percentage_used"   { pu = num($2) }
        k == "available_spare"   { sp = num($2) }
        END { printf "critical_warning=%s media_errors=%s percentage_used=%s available_spare=%s\n", cw == "" ? "?" : cw, me == "" ? "?" : me, pu == "" ? "?" : pu, sp == "" ? "?" : sp }
    ' <<<"$1"
}

# A sentence for rl_smart_parse's output.
rl_smart_advice() {
    local cw me pu sp kv
    for kv in $1; do
        case "$kv" in
            critical_warning=*) cw="${kv#*=}" ;; media_errors=*) me="${kv#*=}" ;;
            percentage_used=*) pu="${kv#*=}" ;; available_spare=*) sp="${kv#*=}" ;;
        esac
    done
    if [[ "$cw" == "?" && "$me" == "?" ]]; then
        echo "The drive's health could not be read (no SMART data from this drive)."
    elif [[ "$cw" != 0 && "$cw" != "?" ]] || { [[ "$me" != 0 && "$me" != "?" ]]; }; then
        echo "The drive reports errors (warning ${cw}, media errors ${me}): this is hardware. Repairs here will not fix it; keep a copy of what matters and contact support."
    elif [[ "$pu" != "?" ]] && (( pu >= 90 )); then
        echo "The drive is worn out (${pu}% of its life used): plan to replace it."
    else
        echo "The drive reports no errors (${pu}% of its life used, spare ${sp}%)."
    fi
}

# The internal drive, by the installer's rules (image/installer/config.toml, %pre): an NVMe drive
# first, else the largest other fixed disk; never USB, removable, hidden, SD or eMMC (mmcblk), the
# disk the stick runs from ($2), or a virtual device. $1 = sysfs block dir (default /sys/block).
# Prints the kernel name (nvme0n1) or nothing.
rl_pick_disk() {
    local sys="${1:-/sys/block}" src="${2:-}" d n s rank best="" bestsize=0 bestrank=9
    for d in "$sys"/*; do
        [[ -e "$d" ]] || continue
        n="$(basename "$d")"
        case "$n" in loop*|ram*|zram*|sr*|dm-*|md*|mmcblk*|nbd*|fd*|zd*) continue ;; esac
        [[ "$n" == "$src" ]] && continue
        [[ "$(cat "$d/removable" 2>/dev/null)" == 1 ]] && continue
        [[ "$(cat "$d/hidden" 2>/dev/null)" == 1 ]] && continue
        readlink -f "$d" | grep -qE "/usb|/mmc" && continue
        s="$(cat "$d/size" 2>/dev/null || echo 0)"
        [[ "$s" -gt 0 ]] || continue
        case "$n" in nvme*) rank=0 ;; *) rank=1 ;; esac
        if [[ "$rank" -lt "$bestrank" ]] || { [[ "$rank" == "$bestrank" && "$s" -gt "$bestsize" ]]; }; then
            best="$n"; bestsize="$s"; bestrank="$rank"
        fi
    done
    echo "$best"
}

# ------------------------------------------------------------------ the sysroot

# Exit 0 when $1 (the mounted root file system) is an ostree sysroot with at least one
# deployment: ostree/repo, and ostree/deploy/<os>/deploy/<checksum>.<n>. Prints why not on failure.
rl_sysroot_reason() {
    local root="$1" d
    [[ -d "$root/ostree/repo" ]] || { echo "there is no ostree repository on it"; return 1; }
    for d in "$root"/ostree/deploy/*/deploy/*; do
        [[ -d "$d" && "${d##*/}" =~ ^[0-9a-f]{64}\.[0-9]+$ ]] && return 0
    done
    echo "the ostree repository holds no system"; return 1
}

# Exit 0 when the boot partition (mounted at $1) has loader entries ostree wrote.
rl_boot_reason() {
    local boot="$1" e
    for e in "$boot"/loader/entries/ostree-*.conf; do [[ -f "$e" ]] && return 0; done
    echo "the boot partition has no ostree boot entries"; return 1
}

# The deployment directory of "CHECKSUM.SERIAL" under sysroot $1, or nothing.
rl_deploy_dir() {
    local d
    for d in "$1"/ostree/deploy/*/deploy/"$2"; do [[ -d "$d" ]] && { echo "$d"; return; }; done
    return 0
}

# GameOS | Rare OS | other:... of the deployment $1 (reads its /etc/os-release, else /usr/lib/os-release).
rl_deploy_kind() {
    local f
    # The image's own identity first: /etc may carry a locally changed copy that survives a switch.
    for f in "$1/usr/lib/os-release" "$1/etc/os-release" "$1/usr/etc/os-release"; do
        [[ -r "$f" ]] && { rl_os_kind "$f"; return; }
    done
    echo "other:unknown"
}

# The stateroot (OS name) a deployment directory belongs to: .../deploy/<this>... is
# ostree/deploy/<osname>/deploy/<checksum>.<n>.
rl_deploy_osname() { local p="${1%/deploy/*}"; echo "${p##*/}"; }

# The image's boot loader files in deployment $1, as bootloader-update finds them (the same
# paths and the same "exactly one match" rule): prints "SHIM GRUB BOOT" (BOOT may be empty "-"),
# or nothing when there is no single shim + GRUB pair.
rl_find_bootloader() {
    local d="$1" shim grub boot m f
    one() { local out=() g; for g in $1; do [[ -f "$g" ]] && out+=("$g"); done; (( ${#out[@]} == 1 )) && echo "${out[0]}"; return 0; }
    shim="$(one "$d/usr/lib/efi/shim/*/EFI/fedora/shimx64.efi")"
    grub="$(one "$d/usr/lib/efi/grub2/*/EFI/fedora/grubx64.efi")"
    boot="$(one "$d/usr/lib/efi/shim/*/EFI/BOOT/BOOTX64.EFI")"
    if [[ -z "$shim" || -z "$grub" ]]; then
        m="$d/usr/lib/bootupd/updates/EFI"
        shim="$(one "$m/fedora/shimx64.efi")"; grub="$(one "$m/fedora/grubx64.efi")"; boot="$(one "$m/BOOT/BOOTX64.EFI")"
    fi
    [[ -n "$shim" && -n "$grub" ]] || return 0
    echo "$shim $grub ${boot:--}"
}

# The shim build's other x64 files that sit next to the ones rl_find_bootloader found, as bootupd puts
# them on the EFI partition: MokManager (mmx64.efi, next to shimx64.efi) and the fallback (fbx64.efi, next to
# BOOTX64.EFI). They must come from the same shim build: a newer shim refuses an older MokManager or fallback
# whose SBAT generation it has revoked. $1 = SHIM, $2 = BOOT (or - / empty). Prints "SRC:EFI-PATH" lines.
rl_bootloader_extras() {
    local shim="$1" boot="${2:-}"
    [[ -n "$shim" && -f "${shim%/*}/mmx64.efi" ]] && echo "${shim%/*}/mmx64.efi:EFI/fedora/mmx64.efi"
    [[ -n "$boot" && "$boot" != - && -f "${boot%/*}/fbx64.efi" ]] && echo "${boot%/*}/fbx64.efi:EFI/BOOT/fbx64.efi"
    return 0
}

# "SRC:EFI-PATH" as used for the boot loader copy: the EFI path has no colon, the source can (grub2's epoch
# in /usr/lib/efi/grub2/1:2.12-83.fc45/EFI/fedora/grubx64.efi), so the split is at the last colon.
rl_pair_src() { echo "${1%:*}"; }
rl_pair_dst() { echo "${1##*:}"; }

# The image ref the installer's kickstart tells the installed system to follow ("bootc switch ...
# REF:stable"), from the kickstart file(s) $@. Prints the ref or nothing.
rl_ks_imgref() {
    grep -h 'bootc switch ' "$@" 2>/dev/null | awk '{print $NF}' | tail -1
}

# Text wrapped to the console at spaces: $1 = width. awk, not fold: the installer environment (anaconda's
# stage2) has no fold, and `fold | sed` there printed nothing, so every sentence of the menu was blank.
# A line that fits is printed as it is (indentation kept); a longer one is re-flowed word by word, and a
# word longer than the width is cut.
rl_wrap() {
    awk -v w="${1:-108}" '
        length($0) <= w { print; next }
        {
            n = split($0, a, " "); line = ""
            for (i = 1; i <= n; i++) {
                word = a[i]
                while (length(word) > w) { if (line != "") { print line; line = "" } print substr(word, 1, w); word = substr(word, w + 1) }
                if (word == "") continue
                if (line == "") line = word
                else if (length(line) + 1 + length(word) <= w) line = line " " word
                else { print line; line = word }
            }
            if (line != "") print line
        }'
}
