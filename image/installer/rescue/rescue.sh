#!/usr/bin/env bash
# Rare Rescue: the menu the USB stick shows before the erase-and-install countdown.
#
# Started by the installer's kickstart %pre (image/installer/config.toml) on tty6, with
# /run/install/repo (the stick) mounted. It repairs a SuiPlay that does not start, stops at the boot
# screen or sits on an update screen, on GameOS or on Rare OS, without erasing anything unless the
# owner picks option 7. See docs/RESCUE.md.
#
# Exit codes: 42 = the owner picked "Erase and install" and confirmed: the installer goes on to its own
# countdown (unchanged). Anything else never lets the installer go on (the caller waits).
# Nothing is changed by default: with no input the menu waits for ever.
#
# Environment (tests): RESCUE_LOG (default /tmp/rescue.log), RESCUE_RUN (work dir, /run/rescue),
# RESCUE_REPO (the stick's mount, /run/install/repo), RESCUE_HOLD (seconds to hold A, 3).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib.sh
. "$HERE/lib.sh"

LOG="${RESCUE_LOG:-/tmp/rescue.log}"
RUN="${RESCUE_RUN:-/run/rescue}"
REPO="${RESCUE_REPO:-/run/install/repo}"
HOLD="${RESCUE_HOLD:-3}"
SYSROOT="$RUN/sysroot" ESPMNT="$RUN/esp" USBMNT="$RUN/usb" PROBE="$RUN/probe"
W=108
DEFAULT_REPO_REF="ghcr.io/rare-market/rare-os:stable"
ESP_TYPE=c12a7328-f81f-11d2-ba4b-00a0c93ec93b
SB_VAR=/sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c
mkdir -p "$RUN" "$SYSROOT" "$ESPMNT" "$USBMNT" "$PROBE"
: >>"$LOG"

# ------------------------------------------------------------------ logging: every command is recorded

log() { printf '%s\n' "$*" >>"$LOG"; }
# cap CMD...: runs it, logs command, output and exit code, prints the output, returns its exit code.
cap() {
    local o rc
    log "\$ $*"
    o="$("$@" 2>&1)"; rc=$?
    [[ -n "$o" ]] && log "$o"
    log "(exit $rc)"
    [[ -n "$o" ]] && printf '%s\n' "$o"
    return $rc
}
# quiet CMD...: the same without printing.
quiet() { cap "$@" >/dev/null; }

# ------------------------------------------------------------------ the SuiPlay's pad driver

# The installer environment has no xpad, the driver of the SuiPlay's built-in pad (an Xbox 360-compatible USB
# controller). finish-iso.sh puts it on the stick, with what it needs, from the installer's own kernel build
# (pad-modules.sh): modules/<kernel version>/order lists the files, dependencies first. A module already there is
# left alone; one that does not load (another kernel, a refused signature) leaves the keyboard as the way in.
load_pad() {
    local d f n
    d="$HERE/modules/$(uname -r)"
    [[ -r "$d/order" ]] || { log "pad driver: none on this stick for kernel $(uname -r)"; return 0; }
    while read -r f; do
        [[ -n "$f" ]] || continue
        n="${f%%.ko*}"; n="${n//-/_}"
        if [[ -d "/sys/module/$n" ]]; then log "pad driver: $n is already there"; continue; fi
        if insmod "$d/$f" 2>>"$LOG"; then log "pad driver: $n loaded (taint: '$(cat "/sys/module/$n/taint" 2>/dev/null)')"
        else log "pad driver: $n did not load"; fi
    done <"$d/order"
    command -v udevadm >/dev/null 2>&1 && udevadm settle -t 5 2>/dev/null
    return 0
}
load_pad

# ------------------------------------------------------------------ input: pad and keyboard

KEY=""
INPUT=tty
if command -v python3 >/dev/null 2>&1 && [[ -r "$HERE/input.py" ]]; then
    exec 3< <(exec python3 -I "$HERE/input.py" --hold "$HOLD" 2>>"$LOG")
    INPUT_PID=$! INPUT=py
fi
# The reader holds every /dev/input device open: it goes when the menu does (also on the way to the erase).
input_stop() { [[ -n "${INPUT_PID:-}" ]] && kill "$INPUT_PID" 2>/dev/null; INPUT_PID=""; return 0; }
key() {
    local k
    while :; do
        if [[ $INPUT == py ]]; then
            if read -r -u 3 k; then
                case "$k" in up|down|left|right|a|b|x|y|ahold) KEY="$k"; return ;; esac
                continue
            fi
            INPUT=tty  # the reader ended: fall back to the console
        fi
        IFS= read -rsn1 k || { sleep 1; continue; }
        case "$k" in
            $'\033') read -rsn2 -t 0.05 k || true
                case "$k" in '[A') KEY=up ;; '[B') KEY=down ;; '[C') KEY=right ;; '[D') KEY=left ;; *) KEY=b ;; esac; return ;;
            '') KEY=a; return ;;
            b|B) KEY=b; return ;;
            k) KEY=up; return ;; j) KEY=down; return ;;
        esac
    done
}
# Throw away what was pressed meanwhile.
drain() { [[ $INPUT == py ]] && while read -r -t 0.05 -u 3 _; do :; done; return 0; }

# ------------------------------------------------------------------ screen

R=$'\033[0m' B=$'\033[1m' D=$'\033[2m' REV=$'\033[7m' RED=$'\033[1;31m' GRN=$'\033[1;32m' YEL=$'\033[1;33m'
cls() { printf '\033[2J\033[H'; }
title() { cls; printf '\n   %sRare Rescue%s  %s\n\n' "$B" "$R" "${1:-}"; }
say() { local a; for a in "$@"; do printf '%s\n' "$a"; done | rl_wrap "$W" | sed 's/^/   /'; }
nl() { echo; }
footer() { printf '\n   %s%s%s\n' "$D" "$*" "$R"; }
HINT="D-pad or stick: move    A: choose    B: back"

# pause: wait for A or B.
pause() {
    footer "Press A to go back."
    drain
    while :; do key; [[ $KEY == a || $KEY == b ]] && return; done
}

# confirm TEXT...: shows what will change and needs A held for $HOLD seconds. 0 = confirmed.
confirm() {
    title "Please check"
    say "$@"
    nl
    printf '   %sHold A for %s seconds to do it.%s  B: cancel, nothing is changed.\n' "$YEL" "$HOLD" "$R"
    drain
    while :; do
        key
        case "$KEY" in
            ahold) return 0 ;;
            b) return 1 ;;
            a) if [[ $INPUT == tty ]]; then  # a console keyboard cannot hold a key: Enter twice
                   printf '   Press Enter again to confirm, or B to cancel.\n'; key; [[ $KEY == a ]] && return 0; return 1
               else printf '\r   %sThat was a short press: hold A for %s seconds.%s\033[K' "$RED" "$HOLD" "$R"; fi ;;
        esac
    done
}

# pick TITLE DEFAULT_INDEX ITEM...: a list; sets PICK to the chosen index (0-based), or "" on B.
PICK=""
pick() {
    local ttl="$1" sel="$2" i n; shift 2
    local items=("$@"); n=${#items[@]}
    drain
    while :; do
        title "$ttl"
        for ((i = 0; i < n; i++)); do
            if (( i == sel )); then printf '   %s %s %s\n' "$REV" "${items[i]}" "$R"; else printf '     %s\n' "${items[i]}"; fi
        done
        footer "$HINT"
        key
        case "$KEY" in
            up) (( sel > 0 )) && sel=$((sel - 1)) ;;
            down) (( sel < n - 1 )) && sel=$((sel + 1)) ;;
            a) PICK="$sel"; return 0 ;;
            b) PICK=""; return 1 ;;
        esac
    done
}

# ------------------------------------------------------------------ the internal drive and its system

DISK="" SRC="" SYS_OK=0 SYS_WHY="" ROOTDEV="" ROOTOPT="" BOOTDEV="" ESPDEV="" MOUNT_RW=0
POWER="none"

stick_disk() {
    local srcdev
    srcdev="$(findmnt -no SOURCE "$REPO" 2>/dev/null | head -1)"
    [[ -n "$srcdev" ]] && SRC="$(lsblk -dno PKNAME "$srcdev" 2>/dev/null | head -1)"
    [[ -z "$SRC" && -n "$srcdev" ]] && SRC="$(basename "$srcdev")"
    return 0
}

mounted() { mountpoint -q "$1" 2>/dev/null; }
umount_all() {
    sync
    local m; for m in "$USBMNT" "$ESPMNT" "$SYSROOT/boot" "$SYSROOT" "$PROBE"; do
        mounted "$m" && umount "$m" 2>/dev/null
    done
    MOUNT_RW=0
    return 0
}
# While the menu only looks, the internal drive's partitions are also read-only at the block layer: a read-only
# mount alone still lets XFS write its log and superblock (the VM's idle test saw the drive change with nothing
# chosen). An option that writes lifts the flag for exactly the partitions it writes, and puts it back after.
# Only partitions: a read-only whole drive makes every partition on it read-only too.
RO_DEVS=()
hold_ro() {
    local d; for d in "$@"; do
        [[ -n "$d" ]] && blockdev --setro "$d" 2>/dev/null || continue
        case " ${RO_DEVS[*]} " in *" $d "*) ;; *) RO_DEVS+=("$d") ;; esac
    done
    return 0
}
lift_ro() { local d; for d in "$@"; do [[ -n "$d" ]] && blockdev --setrw "$d" 2>/dev/null; done; return 0; }
release_ro() { (( ${#RO_DEVS[@]} )) && lift_ro "${RO_DEVS[@]}"; RO_DEVS=(); return 0; }
# mount DEV on DIR read-only (OPTS added). A filesystem whose journal must be replayed first cannot be mounted from
# a read-only device; it then mounts the way any system start would, replaying the journal, and the log says so.
mount_look() {
    local o="ro${3:+,$3}"
    mount -o "$o" "$1" "$2" 2>/dev/null && return 0
    case " ${RO_DEVS[*]} " in *" $1 "*) ;; *) return 1 ;; esac
    lift_ro "$1"
    if mount -o "$o" "$1" "$2" 2>/dev/null; then
        log "$1: mounted after replaying its journal"; hold_ro "$1"; return 0
    fi
    hold_ro "$1"; return 1
}

# 0 when nothing of ours is mounted any more (the installer is about to repartition the drive).
all_unmounted() {
    local m; for m in "$USBMNT" "$ESPMNT" "$SYSROOT/boot" "$SYSROOT" "$PROBE"; do mounted "$m" && return 1; done
    return 0
}

# Finds the internal drive and its ostree root, boot and EFI partitions, and mounts them read-only.
# Sets SYS_OK=1 or SYS_WHY. Never guesses: anything unusual (encryption, several candidates) refuses.
find_sysroot() {
    SYS_OK=0 SYS_WHY="" ROOTDEV="" ROOTOPT="" BOOTDEV="" ESPDEV=""
    DISK="$(rl_pick_disk /sys/block "$SRC")"
    [[ -n "$DISK" ]] || { SYS_WHY="No internal drive was found."; return; }
    # shellcheck disable=SC2046 # one device name per line
    hold_ro $(lsblk -nrpo NAME,TYPE "/dev/$DISK" | awk '$2 == "part" { print $1 }')
    local p fs pt roots=() opts=() crypt=0 o r esps=() boots=()
    while read -r p; do
        fs="$(lsblk -ndo FSTYPE "$p" 2>/dev/null)"; pt="$(lsblk -ndo PARTTYPE "$p" 2>/dev/null)"
        [[ "${pt,,}" == "$ESP_TYPE" ]] && { esps+=("$p"); continue; }
        [[ "$fs" == crypto_LUKS ]] && { crypt=1; continue; }
        case "$fs" in xfs|btrfs|ext4) ;; *) continue ;; esac
        # A separate boot partition is known by what it holds (ostree's loader entries at its top), not by its
        # label: anaconda leaves /boot unlabelled (Rare OS's own USB installer, GameOS's and Bazzite's).
        umount "$PROBE" 2>/dev/null
        if mount_look "$p" "$PROBE"; then
            if rl_boot_reason "$PROBE" >/dev/null; then boots+=("$p"); umount "$PROBE"; continue; fi
            umount "$PROBE"
        fi
        for o in "" "subvol=root"; do
            [[ -n "$o" && "$fs" != btrfs ]] && continue
            umount "$PROBE" 2>/dev/null
            mount_look "$p" "$PROBE" "$o" || continue
            if rl_sysroot_reason "$PROBE" >/dev/null; then roots+=("$p"); opts+=("$o"); umount "$PROBE"; break; fi
            umount "$PROBE"
        done
    done < <(lsblk -nrpo NAME,TYPE "/dev/$DISK" | awk '$2 == "part" { print $1 }')
    if (( ${#roots[@]} == 0 )); then
        if (( crypt )); then SYS_WHY="The internal drive is encrypted. Rare Rescue cannot open it."
        else SYS_WHY="The internal drive ($DISK) does not hold a system this tool recognizes (no ostree system: not GameOS or Rare OS)."; fi
        return
    fi
    (( ${#roots[@]} == 1 )) || { SYS_WHY="The internal drive holds ${#roots[@]} candidate systems, so Rare Rescue will not guess."; return; }
    # exactly one EFI partition and at most one boot partition, as bootloader-update insists: never pick one of several
    (( ${#esps[@]} == 1 )) && ESPDEV="${esps[0]}"
    (( ${#boots[@]} <= 1 )) || { SYS_WHY="The internal drive has ${#boots[@]} boot partitions with ostree boot entries, so Rare Rescue will not guess."; return; }
    (( ${#boots[@]} == 1 )) && BOOTDEV="${boots[0]}"
    ROOTDEV="${roots[0]}" ROOTOPT="${opts[0]}"
    mount_look "$ROOTDEV" "$SYSROOT" "$ROOTOPT" || { SYS_WHY="The system partition would not mount."; return; }
    # A separate boot partition (GameOS, Bazzite's and Rare OS's own installer) is mounted over /boot; a stock bootc
    # disk keeps /boot in the root.
    if [[ -n "$BOOTDEV" ]]; then
        mount_look "$BOOTDEV" "$SYSROOT/boot" || { SYS_WHY="The boot partition would not mount."; umount "$SYSROOT"; return; }
    fi
    if ! r="$(rl_boot_reason "$SYSROOT/boot")"; then SYS_WHY="Not a layout Rare Rescue knows: $r."; umount_all; return; fi
    SYS_OK=1
}

# remount everything read-write (for an option that writes) or read-only again.
set_rw() {
    local m
    lift_ro "$ROOTDEV" "$BOOTDEV"
    for m in "$SYSROOT" "$SYSROOT/boot"; do mounted "$m" && { quiet mount -o remount,rw "$m" || { set_ro; return 1; }; }; done
    MOUNT_RW=1
}
set_ro() {
    sync
    local m; for m in "$SYSROOT/boot" "$SYSROOT"; do mounted "$m" && quiet mount -o remount,ro "$m"; done
    mounted "$ESPMNT" && quiet umount "$ESPMNT"
    hold_ro "$ROOTDEV" "$BOOTDEV" "$ESPDEV"
    MOUNT_RW=0
    return 0
}
esp_mount() { # $1 = ro|rw
    mounted "$ESPMNT" && umount "$ESPMNT" 2>/dev/null
    [[ -n "$ESPDEV" ]] || return 1
    if [[ "$1" == rw ]]; then lift_ro "$ESPDEV"; else hold_ro "$ESPDEV"; fi
    quiet mount -t vfat -o "$1,nodev,nosuid,noexec" "$ESPDEV" "$ESPMNT"
}

GRUBENV=""
find_grubenv() {
    GRUBENV=""
    local f
    for f in "$SYSROOT/boot/grub2/grubenv" "$SYSROOT/boot/efi/EFI/fedora/grubenv"; do
        [[ -f "$f" ]] && { GRUBENV="$f"; return; }
    done
    # a loader record that lives only on the EFI partition
    if [[ -n "$ESPDEV" ]]; then
        mounted "$ESPMNT" || esp_mount ro
        [[ -f "$ESPMNT/EFI/fedora/grubenv" ]] && GRUBENV="$ESPMNT/EFI/fedora/grubenv"
    fi
    return 0
}
# the 1024-byte block is rewritten whole; grub2-editenv does it when this stick has it
# Returns 0 when boot_counter is gone afterwards, 1 when it could not be cleared or no record was found.
env_unset_counter() {
    find_grubenv
    [[ -n "$GRUBENV" ]] || { log "no grubenv found"; return 1; }
    [[ "$GRUBENV" == "$ESPMNT"/* ]] && { lift_ro "$ESPDEV"; quiet mount -o remount,rw "$ESPMNT"; }
    log "grubenv: $GRUBENV: unset boot_counter"
    if command -v grub2-editenv >/dev/null 2>&1; then quiet grub2-editenv "$GRUBENV" unset boot_counter
    else rl_grubenv_set "$GRUBENV" boot_counter -unset; fi
    sync
    [[ -z "$(rl_grubenv_get "$GRUBENV" boot_counter)" ]]
}

# Deployments of the sysroot: DEP_N, and arrays DEP_ID (CHECKSUM.SERIAL), DEP_FLAGS, DEP_KIND, DEP_DIR.
DEP_N=0 DEP_ID=() DEP_FLAGS=() DEP_KIND=() DEP_DIR=() DEP_OS=()
load_deployments() {
    local st i id fl d
    DEP_N=0 DEP_ID=() DEP_FLAGS=() DEP_KIND=() DEP_DIR=() DEP_OS=()
    st="$(cap ostree admin status --sysroot="$SYSROOT")" || true
    while read -r i id fl; do
        [[ -n "$id" ]] || continue
        d="$(rl_deploy_dir "$SYSROOT" "$id")"
        DEP_ID[i]="$id" DEP_FLAGS[i]="$fl" DEP_DIR[i]="$d"
        DEP_KIND[i]="$([[ -n "$d" ]] && rl_deploy_kind "$d" || echo other:unknown)"
        DEP_OS[i]="$([[ -n "$d" ]] && rl_deploy_osname "$d")"
        DEP_N=$((i + 1))
    done < <(rl_ostree_deployments "$st")
}
kn() { local k="${DEP_KIND[$1]:-other:unknown}"; echo "${k#other:}"; }
dep_line() { # index
    local k="${DEP_KIND[$1]}"; k="${k#other:}"
    printf '%d: %s  %s  %s' "$1" "$k" "${DEP_ID[$1]:0:12}" "$([[ "${DEP_FLAGS[$1]}" == - ]] && echo "" || echo "(${DEP_FLAGS[$1]})")"
}

sb_on() { [[ -r "$SB_VAR" && "$(od -An -t u1 "$SB_VAR" | awk '{print $NF}')" == 1 ]]; }
free_gb() { df -Pk "$SYSROOT" | awk 'NR == 2 { print int($4 / 1048576) }'; }
power_refresh() { POWER="$(rl_battery)"; }
power_gate() { # min percent
    power_refresh
    rl_power_ok "$POWER" "$1" && return 0
    title "Battery too low"
    say "$(rl_battery_advice "$POWER")"
    say "Nothing was changed. Plug in the charger (this option needs ${1}% or the charger connected) and try again."
    pause; return 1
}

# ------------------------------------------------------------------ 1. check

smart_text() {
    [[ -n "$DISK" ]] || return 0
    if command -v nvme >/dev/null 2>&1 && [[ "$DISK" == nvme* ]]; then cap nvme smart-log "/dev/$DISK" 2>/dev/null
    elif command -v smartctl >/dev/null 2>&1; then cap smartctl -H -A "/dev/$DISK"; fi
}
check_text() { # used by the screen and the report
    local model size gb kv i st=""
    power_refresh
    echo "Battery: $(rl_battery_advice "$POWER")"
    if [[ -z "$DISK" ]]; then echo "Internal drive: none found."
    else
        model="$(xargs <"/sys/block/$DISK/device/model" 2>/dev/null)"; size="$(cat "/sys/block/$DISK/size" 2>/dev/null || echo 0)"
        gb=$(( size * 512 / 1000000000 ))
        echo "Internal drive: ${model:-unknown model}, $DISK, ${gb} GB"
        st="$(smart_text)"
        if [[ -n "$st" ]] && grep -q critical_warning <<<"$st"; then kv="$(rl_smart_parse "$st")"; echo "Drive health: $(rl_smart_advice "$kv")"
        else echo "Drive health: not readable here (this stick has no nvme tool, or the drive is not NVMe)."; fi
    fi
    if (( SYS_OK )); then
        load_deployments
        echo "System: $(kn 0) is the one that starts next. $DEP_N system(s) installed:"
        for ((i = 0; i < DEP_N; i++)); do echo "  $(dep_line "$i")"; done
        find_grubenv
        if [[ -n "$GRUBENV" ]]; then echo "Last start: $(rl_boot_advice "$(rl_grubenv_get "$GRUBENV" boot_success)" "$(rl_grubenv_get "$GRUBENV" boot_counter)")"
        else echo "Last start: the loader's record (grubenv) was not found."; fi
    else
        echo "System: $SYS_WHY"
        echo "  Options 2 to 5 are off: they only work on a system Rare Rescue recognizes."
    fi
}
opt_check() {
    title "Check this device"
    check_text | while IFS= read -r l; do say "$l"; nl; done
    pause
}

# ------------------------------------------------------------------ 2. start the previous version

opt_previous() {
    local items=() i sel
    load_deployments
    (( DEP_N >= 2 )) || { title "Start the previous version"; say "Only one system is installed (or none could be read), so there is no previous version to start."; pause; return; }
    for ((i = 0; i < DEP_N; i++)); do items+=("$(dep_line "$i")$([[ $i == 0 ]] && echo '   <- starts now')"); done
    pick "Start which system next? (the previous one is selected)" 1 "${items[@]}" || return
    sel="$PICK"
    (( sel == 0 )) && { title "Start the previous version"; say "That system already starts first. Nothing to change."; pause; return; }
    power_gate 25 || return
    confirm "Rare Rescue will make this system start next: ${items[sel]%%   <-*}" "" \
        "It changes: the order of the boot entries on the boot partition, and it clears the loader's trial counter (boot_counter), so the loader does not go back to the newer system." \
        "It does not change: your files, games and settings, and the systems themselves. The other system stays installed." || return
    set_rw || { title "Could not write"; say "The internal drive would not mount for writing. Nothing was changed."; pause; return; }
    local chosen="${DEP_ID[sel]}" out envok=1 rc
    out="$(cap ostree admin set-default --sysroot="$SYSROOT" "$sel")"; rc=$?
    env_unset_counter || envok=0
    load_deployments
    set_ro
    title "Start the previous version"
    if (( rc == 0 )) && [[ "${DEP_ID[0]:-}" == "$chosen" ]]; then
        say "${GRN}Done.${R} $(kn 0) (${chosen:0:12}) starts next. Choose Restart."
        (( envok )) || say "${YEL}Note:${R} the loader's trial counter could not be cleared (no readable record). If the device still starts the newer system, save a report (option 6)."
    else
        say "${RED}It did not work.${R} Nothing else was changed. The error:"; say "$out"
    fi
    pause
}

# ------------------------------------------------------------------ 3. cancel a stuck update

# The deployment the last start ran, from the journal of the internal drive (the kernel command line
# names it: ostree=/ostree/boot.N/<os>/<checksum>/<serial>). Prints CHECKSUM.SERIAL or nothing.
last_booted() {
    local j o
    command -v journalctl >/dev/null 2>&1 || return 0
    for j in "$SYSROOT"/ostree/deploy/*/var/log/journal; do
        [[ -d "$j" ]] || continue
        o="$(journalctl -D "$j" -b 0 -k --no-pager -o cat 2>/dev/null | grep -m1 -o 'ostree=/ostree/boot\.[0-9]*/[^/]*/[0-9a-f]\{64\}/[0-9]*')"
        [[ -n "$o" ]] && { awk -F/ '{print $(NF-1) "." $NF}' <<<"$o"; return; }
    done
    return 0
}
opt_cancel() {
    local items=() i hint="" sel
    load_deployments
    (( DEP_N )) || { title "Cancel a stuck update"; say "No installed system could be read, so there is nothing to clean up safely."; pause; return; }
    hint="$(last_booted)"
    for ((i = 0; i < DEP_N; i++)); do
        items+=("$(dep_line "$i")$([[ -n "$hint" && "${DEP_ID[i]}" == "$hint" ]] && echo '   <- ran at the last start')")
    done
    items+=("None of them: only clean up partial downloads")
    local def=$DEP_N
    for ((i = 0; i < DEP_N; i++)); do [[ -n "$hint" && "${DEP_ID[i]}" == "$hint" ]] && def=$i; done
    pick "Which system was working? Anything listed above it is removed." "$def" "${items[@]}" || return
    sel="$PICK"
    local drop=() rm_text=""
    if (( sel < DEP_N )); then for ((i = 0; i < sel; i++)); do drop+=("$i"); rm_text+="  - $(dep_line "$i")"$'\n'; done; fi
    power_gate 25 || return
    local conf="It removes: "
    if (( ${#drop[@]} )); then conf+=$'the newer system(s) that were waiting or failing:\n'"$rm_text"; else conf+="no system."; fi
    confirm "$conf" "" \
        "It also: deletes partial downloads from the system store (ostree cleanup), clears the loader's trial counter (boot_counter), and empties the update cache (/var/cache/rpm-ostree) if there is one." \
        "It does not change: your files, games and settings, or the system you kept." || return
    set_rw || { title "Could not write"; say "The internal drive would not mount for writing. Nothing was changed."; pause; return; }
    local ok=1 envok=1 n
    for ((n = ${#drop[@]} - 1; n >= 0; n--)); do quiet ostree admin undeploy --sysroot="$SYSROOT" "${drop[n]}" || ok=0; done
    rm -rf "$SYSROOT"/ostree/repo/tmp/staging-* 2>/dev/null
    quiet ostree admin cleanup --sysroot="$SYSROOT" || ok=0
    env_unset_counter || envok=0
    local d
    for d in "$SYSROOT"/ostree/deploy/*/var/cache/rpm-ostree; do [[ -d "$d" ]] && rm -rf "${d:?}"/* 2>/dev/null; done
    local conf_file="" f cfg=""
    for f in "$SYSROOT"/ostree/deploy/*/deploy/*/etc/playtron-os.conf; do [[ -f "$f" ]] && conf_file="$f"; done
    [[ -n "$conf_file" ]] && cfg="$(grep -E '^(BASE|TAG|PROJECT)=' "$conf_file" | tr '\n' ' ')" && log "GameOS updater settings ($conf_file): $cfg"
    load_deployments
    set_ro
    title "Cancel a stuck update"
    if (( ok )); then say "${GRN}Done.${R} $DEP_N system(s) are installed now; $(kn 0) starts next. Choose Restart."
    else say "${RED}Part of it did not work.${R} The commands and their errors are in the report (option 6)."; fi
    (( envok )) || say "${YEL}Note:${R} the loader's trial counter could not be cleared (no readable record)."
    [[ -n "$cfg" ]] && say "GameOS's update settings were left as they are: $cfg"
    pause
}

# ------------------------------------------------------------------ 4. repair the boot loader

opt_bootloader() {
    local items=() i sel files shim grub boot
    load_deployments
    (( DEP_N )) || { title "Repair the boot loader"; say "No installed system could be read, so there is no boot loader to restore from."; pause; return; }
    [[ -n "$ESPDEV" ]] || { title "Repair the boot loader"; say "The internal drive has no single EFI system partition."; pause; return; }
    for ((i = 0; i < DEP_N; i++)); do items+=("$(dep_line "$i")"); done
    pick "Whose boot loader should be put back? (the system that starts next is selected)" 0 "${items[@]}" || return
    sel="$PICK"
    # never an empty path: rl_find_bootloader "" would look at this stick's own /usr/lib/efi
    [[ -n "${DEP_DIR[sel]}" && -d "${DEP_DIR[sel]}" ]] || { title "Repair the boot loader"; say "$(kn "$sel")'s files could not be found on the drive. Nothing was changed."; pause; return; }
    files="$(rl_find_bootloader "${DEP_DIR[sel]}")"
    [[ -n "$files" ]] || { title "Repair the boot loader"; say "$(kn "$sel") carries no single shim and GRUB pair Rare Rescue can use. Nothing was changed."; pause; return; }
    read -r shim grub boot <<<"$files"; [[ "$boot" == - ]] && boot=""
    local extras=() x extra_text=""
    while IFS= read -r x; do [[ -n "$x" ]] && extras+=("$x") && extra_text+=" ${x##*:}"; done < <(rl_bootloader_extras "$shim" "$boot")
    power_gate 25 || return
    esp_mount ro || { title "Repair the boot loader"; say "The EFI partition would not mount."; pause; return; }
    local note=""
    [[ -f "$ESPMNT/EFI/fedora/grub.cfg" ]] || note="Note: the EFI partition has no EFI/fedora/grub.cfg. This repair does not recreate it, so the system may still not start. The report (option 6) records this."
    umount "$ESPMNT"
    confirm "Rare Rescue will copy $(kn "$sel")'s own boot loader from ${DEP_ID[sel]:0:12} onto the EFI partition:" \
        "  shim  -> EFI/fedora/shimx64.efi" "  GRUB  -> EFI/fedora/grubx64.efi" "${boot:+  fallback -> EFI/BOOT/BOOTX64.EFI}" \
        "${extra_text:+  and from the same shim build:$extra_text}" "" \
        "All files come from the same system, never mixed. Other files on the partition and the firmware's boot entries are not touched. $note" || return
    esp_mount rw || { title "Repair the boot loader"; say "The EFI partition would not mount for writing. Nothing was changed."; pause; return; }
    mkdir -p "$ESPMNT/EFI/fedora" "$ESPMNT/EFI/BOOT"
    # Two phases: every file is copied next to its target and checked first; only then are they renamed into place,
    # one after the other, so a failed copy changes nothing and the pair is swapped as close together as possible.
    local ok=1 pair src dst srcs=() dsts=() k stage="copy"
    for pair in "$shim:EFI/fedora/shimx64.efi" "$grub:EFI/fedora/grubx64.efi" ${boot:+"$boot:EFI/BOOT/BOOTX64.EFI"} ${extras[@]+"${extras[@]}"}; do
        # split at the last colon: the source path itself can hold one (grub2's epoch, /usr/lib/efi/grub2/1:2.12-83.fc45/...)
        src="$(rl_pair_src "$pair")" dst="$ESPMNT/$(rl_pair_dst "$pair")"
        if quiet cp "$src" "$dst.rescue-new" && sync && [[ "$(sha256sum <"$src")" == "$(sha256sum <"$dst.rescue-new")" ]]; then
            srcs+=("$src") dsts+=("$dst")
        else ok=0; rm -f "$dst.rescue-new"; fi
    done
    if (( ok )); then
        stage="rename"
        for dst in "${dsts[@]}"; do quiet mv -f "$dst.rescue-new" "$dst" || ok=0; done
        sync
        for k in "${!dsts[@]}"; do [[ "$(sha256sum <"${srcs[k]}")" == "$(sha256sum <"${dsts[k]}")" ]] || ok=0; done
    else
        for dst in "${dsts[@]}"; do rm -f "$dst.rescue-new"; done
    fi
    umount "$ESPMNT"; hold_ro "$ESPDEV"
    title "Repair the boot loader"
    if (( ok )); then say "${GRN}Done.${R} The boot loader files match $(kn "$sel")'s. Choose Restart."; [[ -n "$note" ]] && say "$note"
    elif [[ $stage == copy ]]; then say "${RED}It did not work.${R} A file could not be copied, so nothing on the EFI partition was replaced. See the report (option 6)."
    else say "${RED}It stopped part way.${R} The EFI partition may now hold a mix of old and new files. Run this repair again before you restart. See the report (option 6)."; fi
    pause
}

# ------------------------------------------------------------------ 5. switch to Rare OS, keep my files

IMGREF_REF=""
payload_state() { # prints a reason when option 5 cannot run, nothing when it can
    [[ -r "$REPO/container/index.json" ]] || { echo "This stick carries no Rare OS image (the container folder is missing)."; return; }
    command -v ostree >/dev/null 2>&1 || { echo "This stick has no ostree tool."; return; }
    ostree container image deploy --help >/dev/null 2>&1 || { echo "This stick's ostree cannot deploy a container image (ostree container image deploy is missing)."; return; }
    if sb_on && ! command -v mokutil >/dev/null 2>&1; then echo "Secure Boot is on and this stick has no mokutil to queue Rare OS's key. Turn Secure Boot off in the firmware settings."; return; fi
}
opt_switch() {
    local why i have_rare=0
    why="$(payload_state)"
    [[ -n "$why" ]] && { title "Switch to Rare OS"; say "$why"; pause; return; }
    load_deployments
    (( DEP_N )) || { title "Switch to Rare OS"; say "No installed system could be read. Nothing was changed."; pause; return; }
    for ((i = 0; i < DEP_N; i++)); do [[ "${DEP_KIND[i]}" == "Rare OS" ]] && have_rare=1; done
    (( have_rare )) && { title "Switch to Rare OS"; say "Rare OS is already installed on this device. To start it, use option 2."; pause; return; }
    local gb; gb="$(free_gb)"
    (( gb >= 20 )) || { title "Switch to Rare OS"; say "Only ${gb} GB are free on the system drive; Rare OS needs about 20 GB. Nothing was changed."; pause; return; }
    power_gate 30 || return
    local os="${DEP_OS[0]:-}" old0="${DEP_ID[0]}" ref sbtext="" tag oci
    [[ -n "$os" ]] || { title "Switch to Rare OS"; say "The system's name could not be read. Nothing was changed."; pause; return; }
    ref="$(rl_ks_imgref "$REPO"/*.ks)"; ref="${ref:-$DEFAULT_REPO_REF}"
    tag="$(grep -o '"org.opencontainers.image.ref.name": *"[^"]*"' "$REPO/container/index.json" | head -1 | sed 's/.*: *"\(.*\)"/\1/')"
    oci="ostree-unverified-image:oci:$REPO/container${tag:+:$tag}"
    sb_on && sbtext="Secure Boot is on: Rare OS's key is queued, and a blue screen at the next start asks for it. That screen needs a USB keyboard (password: rare). No keyboard: cancel now and turn Secure Boot off in the firmware settings."
    confirm "Rare Rescue will install the Rare OS image on this stick next to $(kn 0)." "" \
        "Stays: your files, games, Wi-Fi and settings (/var and /etc are kept)." \
        "Changes: Rare OS becomes the system that starts next. $(kn 0) stays installed as the previous system and is pinned so updates do not remove it." \
        "Updates will follow $ref." "$sbtext" "This takes several minutes. Do not turn the device off." || return
    set_rw || { title "Could not write"; say "The internal drive would not mount for writing. Nothing was changed."; pause; return; }
    # Pin the system that stays BEFORE the deploy, so the new deployment can never push it out of the boot list.
    local pinned_by_us=0
    if [[ "${DEP_FLAGS[0]}" != *pinned* ]]; then
        quiet ostree admin pin --sysroot="$SYSROOT" 0 || { set_ro; title "Switch to Rare OS"; say "Could not protect $(kn 0) from being removed. Nothing was changed."; pause; return; }
        pinned_by_us=1
    fi
    # put things back as they were: drop a deployment this run added, and the pin this run made
    undo_switch() {
        load_deployments
        if [[ "${DEP_ID[0]:-}" != "$old0" ]]; then quiet ostree admin undeploy --sysroot="$SYSROOT" 0; fi
        (( pinned_by_us )) && quiet ostree admin pin --sysroot="$SYSROOT" --unpin 0
        load_deployments
    }
    title "Switch to Rare OS"
    say "Installing Rare OS. This takes several minutes..."
    local rc
    cap ostree container image deploy --sysroot="$SYSROOT" --stateroot="$os" --imgref="$oci" --target-imgref="ostree-unverified-registry:$ref" >/dev/null
    rc=$?
    load_deployments
    if (( rc != 0 )) || [[ "$(kn 0)" != "Rare OS" ]]; then
        undo_switch; set_ro; title "Switch to Rare OS"
        say "${RED}It did not work.${R} Rare OS was not installed, and the old system still starts first (any half-written Rare OS was removed). Details are in the report (option 6)."
        pause; return
    fi
    local keyq=0
    if sb_on; then
        local key="" f t="" reason=""
        for f in "${DEP_DIR[0]}/etc/pki/akmods/certs/akmods-ublue.der" "${DEP_DIR[0]}/usr/etc/pki/akmods/certs/akmods-ublue.der"; do [[ -s "$f" ]] && key="$f" && break; done
        if [[ -z "$key" ]]; then reason="Rare OS's key was not found inside the new system."
        else
            t="$(mokutil --test-key "$key" 2>&1)"; log "mokutil --test-key: $t"
            if [[ "$t" == *"already enrolled"* ]]; then keyq=2   # trusted already: no blue screen needed
            else
                quiet mokutil --revoke-import; quiet mokutil --timeout -1
                printf 'rare\nrare\n' | mokutil --import "$key" >>"$LOG" 2>&1
                t="$(mokutil --test-key "$key" 2>&1)"; log "mokutil --test-key: $t"
                [[ "$t" == *"already in the enrollment request"* ]] && keyq=1
                (( keyq )) || reason="The firmware did not take Rare OS's key request."
            fi
        fi
        if [[ -n "$reason" ]]; then
            undo_switch; set_ro; title "Switch to Rare OS"
            say "${RED}Secure Boot is on and Rare OS cannot start without its key.${R} $reason Rare OS was removed again, so the device starts as before. Turn Secure Boot off in the firmware settings and try again."
            pause; return
        fi
    fi
    load_deployments; set_ro
    title "Switch to Rare OS"
    say "${GRN}Done.${R} Rare OS starts next; $(kn 1) stays as the previous system. Choose Restart."
    [[ "${DEP_FLAGS[1]:-}" == *pinned* ]] || say "${YEL}Note:${R} the previous system is not pinned, so a later update may remove it."
    (( keyq == 1 )) && say "Plug in a USB keyboard before you restart: at the blue screen choose Enroll MOK, Continue, Yes, type rare, Reboot."
    (( keyq == 2 )) && say "Secure Boot is on and Rare OS's key is already trusted: no blue screen."
    pause
}

# ------------------------------------------------------------------ 6. save a report

report_text() {
    echo "Rare Rescue report, $(date -u +%FT%TZ)"
    echo "Stick: ${SRC:-unknown}; internal drive: ${DISK:-none}; system recognized: $SYS_OK ${SYS_WHY}"
    echo; echo "== Check =="; check_text
    if (( SYS_OK )); then
        echo; echo "== ostree admin status =="; ostree admin status --sysroot="$SYSROOT" 2>&1
        find_grubenv
        echo; echo "== grubenv (${GRUBENV:-not found}) =="; [[ -n "$GRUBENV" ]] && tr -d '\0' <"$GRUBENV" | grep -v '^#'
        echo; echo "== journal of the last start =="
        local j found=0
        for j in "$SYSROOT"/ostree/deploy/*/var/log/journal; do
            [[ -d "$j" ]] || continue; found=1
            journalctl -D "$j" -b 0 --no-pager -n 400 2>&1 | tail -n 400
        done
        (( found )) || echo "(the internal drive keeps no journal)"
    fi
    echo; echo "== lsblk =="; lsblk -o NAME,TRAN,RM,SIZE,FSTYPE,LABEL,MOUNTPOINTS 2>&1
    echo; echo "== power =="; for p in /sys/class/power_supply/*; do [[ -r "$p/type" ]] && echo "$(basename "$p"): $(cat "$p/type") $(cat "$p/status" 2>/dev/null) $(cat "$p/capacity" 2>/dev/null)"; done
    echo; echo "== SMART =="; smart_text
    echo; echo "== commands run by Rare Rescue =="; cat "$LOG"
}
usb_candidates() { # lines "DEVICE|description": FAT or exFAT partitions on USB or SD disks, never the stick or the internal drive
    local p fs disk tran size
    while read -r p; do
        fs="$(lsblk -ndo FSTYPE "$p" 2>/dev/null)"; [[ "$fs" == vfat || "$fs" == exfat ]] || continue
        disk="$(lsblk -ndo PKNAME "$p" 2>/dev/null)"; [[ -n "$disk" && "$disk" != "$SRC" && "$disk" != "$DISK" ]] || continue
        [[ "$(lsblk -ndo PARTTYPE "$p" 2>/dev/null | tr A-Z a-z)" == "$ESP_TYPE" ]] && continue
        lsblk -nro FSTYPE "/dev/$disk" 2>/dev/null | grep -q iso9660 && continue      # the stick's own ISO layout
        lsblk -nro MOUNTPOINTS "/dev/$disk" 2>/dev/null | grep -q '^/run/install' && continue
        tran="$(lsblk -ndo TRAN "/dev/$disk" 2>/dev/null)"
        [[ "$tran" == usb || "$disk" == mmcblk* ]] || continue
        size="$(lsblk -ndo SIZE "$p")"
        echo "$p|$p  $fs  $size  $(lsblk -ndo LABEL "$p")"
    done < <(lsblk -nrpo NAME,TYPE | awk '$2 == "part" { print $1 }')
}
opt_report() {
    local name="rescue-report-$(date -u +%Y%m%d-%H%M%S).txt" dest="" where="" cands=() devs=() i
    while IFS='|' read -r dv ds; do devs+=("$dv"); cands+=("$ds"); done < <(usb_candidates)
    cands+=("The internal drive (/var/lib/rare on the device)")
    local def=$(( ${#cands[@]} - 1 )); (( ${#devs[@]} )) && def=0
    pick "Where should the report go?" "$def" "${cands[@]}" || return
    if (( PICK >= ${#devs[@]} && ! SYS_OK )); then
        title "Save a report"; say "The internal drive has no system Rare Rescue recognizes, so there is no place on it to save to. Plug in a FAT or exFAT USB drive or SD card and try again."; pause; return
    fi
    if (( PICK < ${#devs[@]} )); then
        confirm "Rare Rescue will write one text file, $name, to ${cands[PICK]}." "" \
            "It contains the system status, the loader's record, the last start's log, the drive list, battery and drive health, and the commands this tool ran. Nothing else on that drive is touched." || return
    else
        confirm "Rare Rescue will write one text file, $name, to /var/lib/rare on the internal drive." "" \
            "It contains the system status, the loader's record, the last start's log, the drive list, battery and drive health, and the commands this tool ran. The system partition is mounted for writing for a moment; nothing else on it is changed." || return
    fi
    local tmp="$RUN/report.txt"
    title "Save a report"; say "Collecting..."
    report_text >"$tmp" 2>&1
    if (( PICK < ${#devs[@]} )); then
        if mount -o rw "${devs[PICK]}" "$USBMNT" 2>>"$LOG" && cp "$tmp" "$USBMNT/$name" && sync; then where="${devs[PICK]} as $name"; fi
        mounted "$USBMNT" && umount "$USBMNT"
    elif (( SYS_OK )); then
        load_deployments
        local os="${DEP_OS[0]:-$(basename "$(dirname "$(dirname "${DEP_DIR[0]:-/x/y}")")")}" d
        set_rw && d="$SYSROOT/ostree/deploy/$os/var/lib/rare" && mkdir -p "$d" && cp "$tmp" "$d/$name" && sync && where="the internal drive: /var/lib/rare/$name"
        set_ro
    fi
    title "Save a report"
    if [[ -n "$where" ]]; then say "${GRN}Saved${R} to $where."; else say "${RED}The report could not be saved${R} (no drive to write to). The commands run so far are in $LOG."; fi
    pause
}

# ------------------------------------------------------------------ 7. erase and install

opt_erase() {
    confirm "Erase and install Rare OS." "" \
        "The next screen names the internal drive it erases and counts down 20 seconds; power off to cancel there. This is the installer's own screen, unchanged." \
        "Everything on the internal drive is removed. The USB stick is not touched." || return
    umount_all
    if ! all_unmounted; then
        title "Erase and install"
        say "Something on the internal drive is still in use, so the erase screen was not started and nothing was erased. Choose Restart, then try again."
        pause; return
    fi
    release_ro    # the installer partitions this drive next
    input_stop; exec 3<&- 2>/dev/null
    exit 42
}

# ------------------------------------------------------------------ menu

power_off() { umount_all; log "power off"; systemctl poweroff 2>/dev/null || poweroff; sleep 3600; }
restart() { umount_all; log "restart"; systemctl reboot 2>/dev/null || reboot; sleep 3600; }

trap 'umount_all; release_ro; exit 1' TERM HUP
trap 'umount_all; release_ro; input_stop' EXIT
# Secure Boot state (and mokutil) need efivarfs
[[ -d /sys/firmware/efi/efivars ]] && ! mountpoint -q /sys/firmware/efi/efivars && mount -t efivarfs efivarfs /sys/firmware/efi/efivars 2>/dev/null
log "kernel $(uname -r); Secure Boot: $(sb_on && echo on || echo off); lockdown: $(cat /sys/kernel/security/lockdown 2>/dev/null || echo unknown)"
stick_disk
find_sysroot
power_refresh

LABELS=("Check this device" "Start the previous version" "Cancel a stuck update" "Repair the boot loader" \
        "Switch to Rare OS and keep my files" "Save a report" "Erase and install Rare OS" "Restart" "Turn off")
# The stick's tools do not change while the menu runs: checked once, not on every redraw (each check starts
# ostree or rpm-ostree, several per button press on the main menu).
HAVE_OSTREE=0 HAVE_SETDEFAULT=0
command -v ostree >/dev/null 2>&1 && HAVE_OSTREE=1
(( HAVE_OSTREE )) && ostree admin set-default --help >/dev/null 2>&1 && HAVE_SETDEFAULT=1
PAYLOAD_WHY="$(payload_state)"
# why option N (1-based) is off, or nothing
disabled_why() {
    case "$1" in
        2|3|4|5)
            (( SYS_OK )) || { echo "$SYS_WHY"; return; }
            (( HAVE_OSTREE )) || { echo "This stick has no ostree tool."; return; } ;;&
        2) (( HAVE_SETDEFAULT )) || echo "This stick's ostree has no set-default." ;;
        4) [[ -n "$ESPDEV" ]] || echo "No EFI system partition on the internal drive." ;;
        5) [[ -n "$PAYLOAD_WHY" ]] && echo "$PAYLOAD_WHY" ;;
    esac
    return 0
}
sel=0
while :; do
    title "$([[ -n "$DISK" ]] && echo "Internal drive: $DISK" || echo "No internal drive found")"
    printf '   %sNothing is changed until you pick an option and confirm it.%s\n\n' "$D" "$R"
    for i in "${!LABELS[@]}"; do
        n=$((i + 1)); w="$(disabled_why "$n")"
        if (( i == sel )); then printf '   %s %d  %s %s%s\n' "$REV" "$n" "${LABELS[i]}" "$R" "${w:+  (off)}"
        elif [[ -n "$w" ]]; then printf '   %s %d  %s  (off)%s\n' "$D" "$n" "${LABELS[i]}" "$R"
        else printf '    %d  %s\n' "$n" "${LABELS[i]}"; fi
    done
    w="$(disabled_why $((sel + 1)))"
    [[ -n "$w" ]] && { nl; say "${YEL}Off:${R} $w"; }
    footer "$HINT"
    key
    case "$KEY" in
        up) (( sel > 0 )) && sel=$((sel - 1)) ;;
        down) (( sel < ${#LABELS[@]} - 1 )) && sel=$((sel + 1)) ;;
        a)
            w="$(disabled_why $((sel + 1)))"
            if [[ -n "$w" ]]; then continue; fi
            case $((sel + 1)) in
                1) opt_check ;; 2) opt_previous ;; 3) opt_cancel ;; 4) opt_bootloader ;; 5) opt_switch ;;
                6) opt_report ;; 7) opt_erase ;; 8) restart ;; 9) power_off ;;
            esac ;;
    esac
done
