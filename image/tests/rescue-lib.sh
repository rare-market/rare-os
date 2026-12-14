#!/usr/bin/env bash
# Tests for the Rare Rescue helpers (image/installer/rescue/lib.sh) against fixture directories.
# Needs bash, awk, sed, fold (Linux or Git Bash). No root.
#   image/tests/rescue-lib.sh
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
LIB="$here/../installer/rescue/lib.sh"
CFG="$here/../installer/config.toml"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
# shellcheck source=../installer/rescue/lib.sh
. "$LIB"

pass=0 fail=0 skip=0
ok() { echo "PASS $1"; pass=$((pass + 1)); }
no() { echo "FAIL $1"; [[ -n "${2:-}" ]] && echo "     $2"; fail=$((fail + 1)); }
eq() { # name got want
    if [[ "$2" == "$3" ]]; then ok "$1"; else no "$1" "got [$2] want [$3]"; fi
}
has() { # name text pattern (fixed string)
    if [[ "$2" == *"$3"* ]]; then ok "$1"; else no "$1" "[$2] lacks [$3]"; fi
}
skipped() { echo "SKIPPED $1"; skip=$((skip + 1)); }

H1=$(printf 'a%.0s' {1..64}); H2=$(printf 'b%.0s' {1..64}); H3=$(printf 'c%.0s' {1..64})

# ------------------------------------------------------------------ power
ps="$T/ps"
mk_ps() { # cap status [type]
    rm -rf "$ps"; mkdir -p "$ps/AC" "$ps/BAT0"
    echo Mains >"$ps/AC/type"; echo 0 >"$ps/AC/online"
    echo "${3:-Battery}" >"$ps/BAT0/type"; echo "$1" >"$ps/BAT0/capacity"; echo "$2" >"$ps/BAT0/status"
}
mk_ps 42 Discharging; eq "battery: capacity and status" "$(rl_battery "$ps")" "42 Discharging"
mk_ps 100 Full;       eq "battery: full" "$(rl_battery "$ps")" "100 Full"
rm -rf "$ps"; mkdir -p "$ps/AC"; echo Mains >"$ps/AC/type"
eq "battery: none without a battery" "$(rl_battery "$ps")" "none"
eq "battery: none for a missing dir" "$(rl_battery "$T/nonexistent")" "none"
mk_ps 50 Discharging USB; eq "battery: a non-Battery supply is ignored" "$(rl_battery "$ps")" "none"
mk_ps abc Discharging;    eq "battery: junk capacity is ignored" "$(rl_battery "$ps")" "none"
rm -rf "$ps"; mkdir -p "$ps/BAT0"; echo Battery >"$ps/BAT0/type"; echo 77 >"$ps/BAT0/capacity"
eq "battery: missing status is Unknown" "$(rl_battery "$ps")" "77 Unknown"

has "advice: 2% not charging says charge 1-2 hours" "$(rl_battery_advice "2 Discharging")" "Battery 2%: charge for 1-2 hours before anything else"
has "advice: 14% charging" "$(rl_battery_advice "14 Charging")" "leave it plugged in"
has "advice: 20% not charging" "$(rl_battery_advice "20 Discharging")" "plug in the charger"
has "advice: 20% charging is fine" "$(rl_battery_advice "20 Charging")" "charging: fine"
has "advice: 80% fine" "$(rl_battery_advice "80 Discharging")" "Battery 80%: fine."
has "advice: Full counts as charging" "$(rl_battery_advice "100 Full")" "charging: fine"
has "advice: none" "$(rl_battery_advice none)" "No battery"
has "advice: boundary 15% is not the 1-2 hours case" "$(rl_battery_advice "15 Discharging")" "plug in the charger"
has "advice: boundary 30% is fine" "$(rl_battery_advice "30 Discharging")" "fine."

rl_power_ok "none" && ok "power_ok: no battery" || no "power_ok: no battery"
rl_power_ok "5 Charging" && ok "power_ok: charging at 5%" || no "power_ok: charging at 5%"
rl_power_ok "5 Full" && ok "power_ok: Full at 5%" || no "power_ok: Full at 5%"
rl_power_ok "29 Discharging" 30 && no "power_ok: 29% below 30" || ok "power_ok: 29% below 30"
rl_power_ok "30 Discharging" 30 && ok "power_ok: 30% meets 30" || no "power_ok: 30% meets 30"
rl_power_ok "24 Discharging" 25 && no "power_ok: 24% below 25" || ok "power_ok: 24% below 25"
rl_power_ok "30 Discharging" && ok "power_ok: default minimum is 30" || no "power_ok: default minimum is 30"
rl_power_ok "29 Discharging" && no "power_ok: default minimum rejects 29" || ok "power_ok: default minimum rejects 29"

# ------------------------------------------------------------------ os-release
osr() { printf '%s\n' "$@" >"$T/os-release"; echo "$T/os-release"; }
eq "os_kind: GameOS (ID=playtron-os)" "$(rl_os_kind "$(osr 'NAME="Playtron OS"' 'ID=playtron-os' 'VERSION_ID=43')")" "GameOS"
eq "os_kind: GameOS by ID only" "$(rl_os_kind "$(osr 'NAME="Fedora Linux"' 'ID=playtron')")" "GameOS"
eq "os_kind: Rare OS (base ID kept)" "$(rl_os_kind "$(osr 'NAME="Rare OS"' 'PRETTY_NAME="Rare OS"' 'ID=bazzite' 'ID_LIKE="fedora"')")" "Rare OS"
eq "os_kind: Fedora is other" "$(rl_os_kind "$(osr 'NAME="Fedora Linux"' 'PRETTY_NAME="Fedora Linux 43 (Forty Three)"' 'ID=fedora')")" "other:Fedora Linux 43 (Forty Three)"
eq "os_kind: Bazzite itself is other" "$(rl_os_kind "$(osr 'NAME="Bazzite"' 'PRETTY_NAME="Bazzite"' 'ID=bazzite')")" "other:Bazzite"
eq "os_kind: only an ID" "$(rl_os_kind "$(osr 'ID=arch')")" "other:arch"
eq "os_kind: missing file" "$(rl_os_kind "$T/none")" "other:unknown"

# ------------------------------------------------------------------ ostree admin status
st1="* default $H1.0
    origin: <unknown origin type>
  default $H2.1 (rollback)
    origin: <unknown origin type>"
eq "deployments: booted + rollback" "$(rl_ostree_deployments "$st1")" "0 $H1.0 booted
1 $H2.1 rollback"
st2="  default $H1.0 (pending)
    origin: <unknown origin type>
* default $H2.1
    origin: <unknown origin type>
  default $H3.0 (rollback)"
eq "deployments: pending, booted, rollback" "$(rl_ostree_deployments "$st2")" "0 $H1.0 pending
1 $H2.1 booted
2 $H3.0 rollback"
st3="  default $H1.0 (staged)
* default $H2.0"
eq "deployments: staged" "$(rl_ostree_deployments "$st3")" "0 $H1.0 staged
1 $H2.0 booted"
st4="* default $H1.0
    origin refspec: ostree-unverified-registry:registry.playtron.one/x/playtronos:1.0
  default $H2.0
    Pinned: yes"
eq "deployments: no flags is -, pinned follows its deployment" "$(rl_ostree_deployments "$st4")" "0 $H1.0 booted
1 $H2.0 pinned"
st5="* fedora $H1.0 (pending, finalization locked)"
has "deployments: a comma list in one pair of brackets" "$(rl_ostree_deployments "$st5")" "pending"
eq "deployments: empty text" "$(rl_ostree_deployments "")" ""
eq "deployments: text without deployments" "$(rl_ostree_deployments "error: not an ostree sysroot")" ""

# ------------------------------------------------------------------ grubenv
ge="$T/grubenv"
mk_env() { { printf '# GRUB Environment Block\n'; printf '%s\n' "$@"; } >"$ge"; head -c $((1024 - $(wc -c <"$ge"))) /dev/zero | tr '\0' '#' >>"$ge"; }
mk_env boot_success=0 boot_counter=2 saved_entry=abc menu_auto_hide=2
eq "grubenv_get: boot_success" "$(rl_grubenv_get "$ge" boot_success)" "0"
eq "grubenv_get: boot_counter" "$(rl_grubenv_get "$ge" boot_counter)" "2"
eq "grubenv_get: unset key" "$(rl_grubenv_get "$ge" nothing)" ""
eq "grubenv_get: missing file" "$(rl_grubenv_get "$T/none" boot_success)" ""
eq "grubenv_get: a key is not a prefix match" "$(rl_grubenv_get "$ge" boot)" ""
rl_grubenv_set "$ge" boot_counter -unset
eq "grubenv_set: -unset removes the key" "$(rl_grubenv_get "$ge" boot_counter)" ""
eq "grubenv_set: other keys kept (boot_success)" "$(rl_grubenv_get "$ge" boot_success)" "0"
eq "grubenv_set: other keys kept (saved_entry)" "$(rl_grubenv_get "$ge" saved_entry)" "abc"
eq "grubenv_set: stays 1024 bytes" "$(wc -c <"$ge" | tr -d ' ')" "1024"
eq "grubenv_set: header kept" "$(head -1 "$ge")" "# GRUB Environment Block"
eq "grubenv_set: padded with #" "$(tail -c 16 "$ge")" "################"
rl_grubenv_set "$ge" boot_counter 3
eq "grubenv_set: sets a new key" "$(rl_grubenv_get "$ge" boot_counter)" "3"
rl_grubenv_set "$ge" boot_counter 1
eq "grubenv_set: replaces, no duplicate" "$(tr -d '\0' <"$ge" | grep -c '^boot_counter=')" "1"
eq "grubenv_set: replaced value" "$(rl_grubenv_get "$ge" boot_counter)" "1"
rl_grubenv_set "$ge" boot_counter -unset; rl_grubenv_set "$ge" boot_counter -unset
eq "grubenv_set: unsetting twice is fine" "$(wc -c <"$ge" | tr -d ' ')" "1024"
eq "grubenv_set: no temp file left" "$(ls "$T" | grep -c 'rescue\.')" "0"
rm -f "$ge"; rl_grubenv_set "$ge" boot_success 1
eq "grubenv_set: creates a missing file" "$(rl_grubenv_get "$ge" boot_success)" "1"
eq "grubenv_set: new file is 1024 bytes" "$(wc -c <"$ge" | tr -d ' ')" "1024"
big="$(head -c 1200 /dev/zero | tr '\0' x)"
rl_grubenv_set "$ge" big "$big" && no "grubenv_set: refuses a block over 1024 bytes" || ok "grubenv_set: refuses a block over 1024 bytes"
eq "grubenv_set: a refused write keeps the file" "$(rl_grubenv_get "$ge" boot_success)" "1"

has "boot_advice: counter running" "$(rl_boot_advice 0 2)" "2 tries are left"
has "boot_advice: counter -1" "$(rl_boot_advice 0 -1)" "gave up"
has "boot_advice: boot_success 1" "$(rl_boot_advice 1 "")" "finished normally"
has "boot_advice: boot_success 0" "$(rl_boot_advice 0 "")" "did not finish"
has "boot_advice: nothing" "$(rl_boot_advice "" "")" "No start record"

# ------------------------------------------------------------------ SMART
smart_ok="Smart Log for NVME device:nvme0 namespace-id:ffffffff
critical_warning			: 0
temperature				: 38 C (311 K)
available_spare				: 100%
available_spare_threshold		: 10%
percentage_used				: 3%
data_units_read				: 1,234,567
data_units_written			: 2,345,678
media_errors				: 0
num_err_log_entries			: 0"
sp="$(rl_smart_parse "$smart_ok")"
eq "smart_parse: healthy" "$sp" "critical_warning=0 media_errors=0 percentage_used=3 available_spare=100"
has "smart_advice: healthy" "$(rl_smart_advice "$sp")" "no errors (3% of its life used, spare 100%)"
sp="$(rl_smart_parse "${smart_ok/media_errors				: 0/media_errors				: 12}")"
eq "smart_parse: media errors" "$sp" "critical_warning=0 media_errors=12 percentage_used=3 available_spare=100"
has "smart_advice: media errors are hardware" "$(rl_smart_advice "$sp")" "The drive reports errors"
has "smart_advice: says this is hardware" "$(rl_smart_advice "$sp")" "this is hardware"
sp="$(rl_smart_parse "${smart_ok/critical_warning			: 0/critical_warning			: 0x4}")"
has "smart_advice: critical warning (hex)" "$(rl_smart_advice "$sp")" "The drive reports errors"
sp="$(rl_smart_parse "${smart_ok/percentage_used				: 3%/percentage_used				: 95%}")"
has "smart_advice: worn out" "$(rl_smart_advice "$sp")" "worn out (95%"
sp="$(rl_smart_parse "")"
eq "smart_parse: empty" "$sp" "critical_warning=? media_errors=? percentage_used=? available_spare=?"
has "smart_advice: unreadable" "$(rl_smart_advice "$sp")" "could not be read"
sp="$(rl_smart_parse "Smart Log for NVME device:nvme0
critical_warning : 0
media_errors : 0")"
has "smart_advice: unknown wear still says no errors" "$(rl_smart_advice "$sp")" "no errors"

# ------------------------------------------------------------------ pick_disk
sys="$T/sys"
mkdisk() { # name sectors [removable] [hidden]
    mkdir -p "$sys/$1"; echo "$2" >"$sys/$1/size"
    echo "${3:-0}" >"$sys/$1/removable"; [[ -n "${4:-}" ]] && echo "$4" >"$sys/$1/hidden"
    return 0
}
rm -rf "$sys"; mkdir -p "$sys"
mkdisk nvme0n1 1000000; mkdisk sda 9000000
eq "pick_disk: NVMe before a bigger SATA disk" "$(rl_pick_disk "$sys")" "nvme0n1"
mkdisk nvme1n1 2000000
eq "pick_disk: the larger of two NVMe drives" "$(rl_pick_disk "$sys")" "nvme1n1"
eq "pick_disk: the stick's disk is skipped" "$(rl_pick_disk "$sys" nvme1n1)" "nvme0n1"
rm -rf "$sys"; mkdir -p "$sys"; mkdisk sda 1000; mkdisk sdb 5000
eq "pick_disk: no NVMe: the largest fixed disk" "$(rl_pick_disk "$sys")" "sdb"
eq "pick_disk: no NVMe, stick excluded" "$(rl_pick_disk "$sys" sdb)" "sda"
rm -rf "$sys"; mkdir -p "$sys"
mkdisk mmcblk0 9999999; mkdisk loop0 9999999; mkdisk ram0 9999999; mkdisk zram0 9999999; mkdisk sr0 9999999
mkdisk dm-0 9999999; mkdisk md0 9999999; mkdisk nbd0 9999999; mkdisk fd0 9999999; mkdisk zd0 9999999
eq "pick_disk: SD/eMMC and virtual devices are never picked" "$(rl_pick_disk "$sys")" ""
mkdisk sdc 100 1
eq "pick_disk: removable is never picked" "$(rl_pick_disk "$sys")" ""
mkdisk sdd 100 0 1
eq "pick_disk: hidden is never picked" "$(rl_pick_disk "$sys")" ""
mkdisk sde 0
eq "pick_disk: a zero-size disk is never picked" "$(rl_pick_disk "$sys")" ""
eq "pick_disk: no disks at all" "$(rl_pick_disk "$T/emptysys")" ""
mkdisk vda 100
eq "pick_disk: a plain disk is picked" "$(rl_pick_disk "$sys")" "vda"
# USB / MMC by device path: needs real symlinks
rm -rf "$sys" "$T/dev"; mkdir -p "$sys" "$T/dev/pci0/usb1/host0/block/sdz" "$T/dev/pci0/ata1/block/sdy" "$T/dev/pci0/mmc_host/mmc0/block/vdz"
echo 9000 >"$T/dev/pci0/usb1/host0/block/sdz/size"; echo 100 >"$T/dev/pci0/ata1/block/sdy/size"; echo 9000 >"$T/dev/pci0/mmc_host/mmc0/block/vdz/size"
ln -s "$T/dev/pci0/usb1/host0/block/sdz" "$sys/sdz" 2>/dev/null
if [[ -L "$sys/sdz" ]]; then
    ln -s "$T/dev/pci0/ata1/block/sdy" "$sys/sdy"; ln -s "$T/dev/pci0/mmc_host/mmc0/block/vdz" "$sys/vdz"
    eq "pick_disk: a disk on a USB path is skipped, the SATA one is picked" "$(rl_pick_disk "$sys")" "sdy"
    rm "$sys/sdy"
    eq "pick_disk: a disk on an MMC path or USB path is skipped" "$(rl_pick_disk "$sys")" ""
else
    skipped "pick_disk: /usb and /mmc path cases (no real symlinks on this system)"
fi

# ------------------------------------------------------------------ sysroot
sr="$T/sr"
mk_sysroot() { # extra deployments as "os/checksum.n"
    rm -rf "$sr"; mkdir -p "$sr/ostree/repo"
    local d; for d in "$@"; do mkdir -p "$sr/ostree/deploy/${d%%/*}/deploy/${d#*/}"; done
}
mk_sysroot "default/$H1.0"
rl_sysroot_reason "$sr" >/dev/null && ok "sysroot_reason: a sysroot with a deployment" || no "sysroot_reason: a sysroot with a deployment"
mk_sysroot
r="$(rl_sysroot_reason "$sr")"; rc=$?
eq "sysroot_reason: a repo with no system fails" "$rc" "1"; has "sysroot_reason: says why (no system)" "$r" "holds no system"
rm -rf "$sr"; mkdir -p "$sr/home"
r="$(rl_sysroot_reason "$sr")"; rc=$?
eq "sysroot_reason: no repo fails" "$rc" "1"; has "sysroot_reason: says why (no repo)" "$r" "no ostree repository"
mk_sysroot "default/notachecksum.0"
rl_sysroot_reason "$sr" >/dev/null && no "sysroot_reason: a badly named directory is not a deployment" || ok "sysroot_reason: a badly named directory is not a deployment"
mk_sysroot "default/$H1.0" "default/$H2.1" "other/$H3.0"
rl_sysroot_reason "$sr" >/dev/null && ok "sysroot_reason: several deployments and stateroots" || no "sysroot_reason: several deployments and stateroots"

bt="$T/boot"
rm -rf "$bt"; mkdir -p "$bt/loader/entries"
r="$(rl_boot_reason "$bt")"; rc=$?
eq "boot_reason: no entries fails" "$rc" "1"; has "boot_reason: says why" "$r" "no ostree boot entries"
touch "$bt/loader/entries/ostree-1.conf"
rl_boot_reason "$bt" >/dev/null && ok "boot_reason: an ostree entry" || no "boot_reason: an ostree entry"
rm -f "$bt/loader/entries/ostree-1.conf"; touch "$bt/loader/entries/windows.conf"
rl_boot_reason "$bt" >/dev/null && no "boot_reason: a non-ostree entry does not count" || ok "boot_reason: a non-ostree entry does not count"

# deployments
mk_sysroot "default/$H1.0" "default/$H2.1"
eq "deploy_dir: found" "$(rl_deploy_dir "$sr" "$H1.0")" "$sr/ostree/deploy/default/deploy/$H1.0"
eq "deploy_dir: missing is empty" "$(rl_deploy_dir "$sr" "$H3.0")" ""
d1="$sr/ostree/deploy/default/deploy/$H1.0"; d2="$sr/ostree/deploy/default/deploy/$H2.1"
mkdir -p "$d1/etc" "$d1/usr/lib" "$d2/usr/lib"
printf 'NAME="Rare OS"\nID=bazzite\n' >"$d1/etc/os-release"
printf 'NAME="Fedora Linux"\nID=playtron-os\n' >"$d2/usr/lib/os-release"
eq "deploy_kind: Rare OS from etc/os-release" "$(rl_deploy_kind "$d1")" "Rare OS"
eq "deploy_kind: GameOS from usr/lib/os-release" "$(rl_deploy_kind "$d2")" "GameOS"
eq "deploy_kind: nothing readable" "$(rl_deploy_kind "$sr")" "other:unknown"
d3="$T/d3"; mkdir -p "$d3/usr/etc"; printf 'ID=fedora\nPRETTY_NAME="Fedora Linux 43"\n' >"$d3/usr/etc/os-release"
eq "deploy_kind: usr/etc/os-release is the last resort" "$(rl_deploy_kind "$d3")" "other:Fedora Linux 43"
d4="$T/d4"; mkdir -p "$d4/etc" "$d4/usr/lib"
printf 'NAME="Rare OS"\nID=bazzite\n' >"$d4/usr/lib/os-release"
printf 'NAME="Playtron GameOS"\nID=playtron-os\n' >"$d4/etc/os-release"   # a /etc copy kept from the old system
eq "deploy_kind: the image's usr/lib/os-release wins over a carried-over /etc copy" "$(rl_deploy_kind "$d4")" "Rare OS"
eq "deploy_osname" "$(rl_deploy_osname "$d1")" "default"
eq "deploy_osname: another stateroot" "$(rl_deploy_osname "/x/ostree/deploy/playtron/deploy/$H1.0")" "playtron"

# ------------------------------------------------------------------ boot loader files
bl="$T/bl"
mk_new() { # root; the /usr/lib/efi layout (Fedora 45 bases)
    mkdir -p "$1/usr/lib/efi/shim/15.8-3/EFI/fedora" "$1/usr/lib/efi/shim/15.8-3/EFI/BOOT" "$1/usr/lib/efi/grub2/2.12-43/EFI/fedora"
    touch "$1/usr/lib/efi/shim/15.8-3/EFI/fedora/shimx64.efi" "$1/usr/lib/efi/shim/15.8-3/EFI/BOOT/BOOTX64.EFI" "$1/usr/lib/efi/grub2/2.12-43/EFI/fedora/grubx64.efi"
}
rm -rf "$bl"; mk_new "$bl"
eq "find_bootloader: /usr/lib/efi layout" "$(rl_find_bootloader "$bl")" "$bl/usr/lib/efi/shim/15.8-3/EFI/fedora/shimx64.efi $bl/usr/lib/efi/grub2/2.12-43/EFI/fedora/grubx64.efi $bl/usr/lib/efi/shim/15.8-3/EFI/BOOT/BOOTX64.EFI"
rm "$bl/usr/lib/efi/shim/15.8-3/EFI/BOOT/BOOTX64.EFI"
eq "find_bootloader: no fallback shim is -" "$(rl_find_bootloader "$bl")" "$bl/usr/lib/efi/shim/15.8-3/EFI/fedora/shimx64.efi $bl/usr/lib/efi/grub2/2.12-43/EFI/fedora/grubx64.efi -"
mkdir -p "$bl/usr/lib/efi/shim/15.9-1/EFI/fedora"; touch "$bl/usr/lib/efi/shim/15.9-1/EFI/fedora/shimx64.efi"
eq "find_bootloader: two shim matches: nothing (never guess)" "$(rl_find_bootloader "$bl")" ""
old="$T/old"; rm -rf "$old"; m="$old/usr/lib/bootupd/updates/EFI"
mkdir -p "$m/fedora" "$m/BOOT"; touch "$m/fedora/shimx64.efi" "$m/fedora/grubx64.efi" "$m/BOOT/BOOTX64.EFI"
eq "find_bootloader: older bootupd/updates layout" "$(rl_find_bootloader "$old")" "$m/fedora/shimx64.efi $m/fedora/grubx64.efi $m/BOOT/BOOTX64.EFI"
rm -rf "$old/usr/lib/bootupd/updates/EFI/fedora/grubx64.efi"
eq "find_bootloader: shim without GRUB: nothing" "$(rl_find_bootloader "$old")" ""
eq "find_bootloader: empty deployment: nothing" "$(rl_find_bootloader "$T/emptydep")" ""
# a new layout missing its GRUB falls back to the old one (as bootloader-update does)
mix="$T/mix"; rm -rf "$mix"; mk_new "$mix"; rm "$mix/usr/lib/efi/grub2/2.12-43/EFI/fedora/grubx64.efi"
m="$mix/usr/lib/bootupd/updates/EFI"; mkdir -p "$m/fedora"; touch "$m/fedora/shimx64.efi" "$m/fedora/grubx64.efi"
eq "find_bootloader: never mixes layouts (new shim + missing GRUB uses the old pair)" "$(rl_find_bootloader "$mix")" "$m/fedora/shimx64.efi $m/fedora/grubx64.efi -"

# MokManager and the fallback from the same shim build
ex="$T/ex"; rm -rf "$ex"; mk_new "$ex"; sh="$ex/usr/lib/efi/shim/15.8-3/EFI"
eq "bootloader_extras: none next to shim and BOOTX64" "$(rl_bootloader_extras "$sh/fedora/shimx64.efi" "$sh/BOOT/BOOTX64.EFI")" ""
touch "$sh/fedora/mmx64.efi" "$sh/BOOT/fbx64.efi"
eq "bootloader_extras: mmx64 and fbx64 from the same build" "$(rl_bootloader_extras "$sh/fedora/shimx64.efi" "$sh/BOOT/BOOTX64.EFI")" "$sh/fedora/mmx64.efi:EFI/fedora/mmx64.efi
$sh/BOOT/fbx64.efi:EFI/BOOT/fbx64.efi"
eq "bootloader_extras: no fallback shim, no fbx64" "$(rl_bootloader_extras "$sh/fedora/shimx64.efi" -)" "$sh/fedora/mmx64.efi:EFI/fedora/mmx64.efi"
eq "bootloader_extras: no shim, nothing" "$(rl_bootloader_extras "" "")" ""

# grub2 has an epoch: Fedora's /usr/lib/efi folder is named 1:2.12-83.fc45
ep="$T/epoch"; rm -rf "$ep"; mkdir -p "$ep/usr/lib/efi/shim/16.1-7/EFI/fedora" "$ep/usr/lib/efi/grub2/1:2.12-83.fc45/EFI/fedora"
touch "$ep/usr/lib/efi/shim/16.1-7/EFI/fedora/shimx64.efi" "$ep/usr/lib/efi/grub2/1:2.12-83.fc45/EFI/fedora/grubx64.efi"
eq "find_bootloader: a GRUB folder with an epoch colon" "$(rl_find_bootloader "$ep")" "$ep/usr/lib/efi/shim/16.1-7/EFI/fedora/shimx64.efi $ep/usr/lib/efi/grub2/1:2.12-83.fc45/EFI/fedora/grubx64.efi -"
pr="$ep/usr/lib/efi/grub2/1:2.12-83.fc45/EFI/fedora/grubx64.efi:EFI/fedora/grubx64.efi"
eq "pair_src: keeps the epoch colon in the source" "$(rl_pair_src "$pr")" "$ep/usr/lib/efi/grub2/1:2.12-83.fc45/EFI/fedora/grubx64.efi"
eq "pair_dst: the EFI path" "$(rl_pair_dst "$pr")" "EFI/fedora/grubx64.efi"
[[ -f "$(rl_pair_src "$pr")" ]] && ok "pair_src: the source file exists" || no "pair_src: the source file exists"

# ------------------------------------------------------------------ kickstart image ref
ks="$T/ks.ks"
printf '%s\n' '%post --erroronfail' 'bootc switch --mutate-in-place --transport registry ghcr.io/rare-market/rare-os:stable' '%end' >"$ks"
eq "ks_imgref: the bootc switch line" "$(rl_ks_imgref "$ks")" "ghcr.io/rare-market/rare-os:stable"
printf '%s\n' 'bootc switch --transport registry registry.example/a/b:1' 'bootc switch --mutate-in-place --transport registry ghcr.io/x/y:stable' >"$ks"
eq "ks_imgref: the last one wins" "$(rl_ks_imgref "$ks")" "ghcr.io/x/y:stable"
printf '%s\n' 'cmdline' >"$ks"
eq "ks_imgref: no switch line" "$(rl_ks_imgref "$ks")" ""
eq "ks_imgref: missing file" "$(rl_ks_imgref "$T/none.ks")" ""
cp "$ks" "$T/b.ks"; printf '%s\n' 'bootc switch --transport registry ghcr.io/m/n:stable' >"$T/b.ks"
eq "ks_imgref: several files" "$(rl_ks_imgref "$ks" "$T/b.ks")" "ghcr.io/m/n:stable"

# ------------------------------------------------------------------ wrap
w="$(printf 'one two three four five six seven eight nine ten' | rl_wrap 20)"
eq "wrap: breaks at spaces within the width" "$(awk '{ if (length($0) > 20) bad = 1 } END { print bad + 0 }' <<<"$w")" "0"
eq "wrap: keeps all words" "$(tr -s ' \n' '  ' <<<"$w" | sed 's/ *$//')" "one two three four five six seven eight nine ten"
eq "wrap: a short line is unchanged" "$(echo "hello" | rl_wrap)" "hello"
eq "wrap: a short indented line keeps its indentation" "$(echo "  shim  -> EFI/fedora/shimx64.efi" | rl_wrap 108)" "  shim  -> EFI/fedora/shimx64.efi"
eq "wrap: an empty line stays" "$(printf 'a\n\nb\n' | rl_wrap 20 | wc -l | tr -d ' ')" "3"
eq "wrap: a word longer than the width is cut" "$(echo "abcdefghij" | rl_wrap 4)" "abcd
efgh
ij"
# the installer environment has no fold: rl_wrap must not need it
mkdir -p "$T/onlyawk"; ln -sf "$(command -v awk)" "$T/onlyawk/awk"
nofold="$(PATH="$T/onlyawk" "$BASH" -c ". '$LIB'; command -v fold >/dev/null && echo FOLD-FOUND; printf 'one two three four five six seven\n' | rl_wrap 10")"
eq "wrap: works without fold" "$nofold" "one two
three four
five six
seven"

# ------------------------------------------------------------------ drift: the installer's exclusion list
pat='loop\*|ram\*|zram\*|sr\*|dm-\*|md\*|mmcblk\*|nbd\*|fd\*|zd\*'
pat_lib="$(grep -oE 'case "\$n" in [a-z*|\\-]+\) continue' "$LIB" | head -1)"
pat_cfg="$(grep -oE 'case "\$n" in [a-z*|\\-]+\) continue' "$CFG" | head -1)"
if [[ -n "$pat_lib" && "$pat_lib" == "$pat_cfg" ]]; then ok "drift: rescue's exclusion list is the installer's ($pat_lib)"
else no "drift: rescue's exclusion list differs from config.toml's" "lib=[$pat_lib] config=[$pat_cfg]"; fi
rule_lib="$(grep -c 'readlink -f "\$d" | grep -qE "/usb|/mmc"' "$LIB")"
rule_cfg="$(grep -c 'readlink -f "\$d" | grep -qE "/usb|/mmc"' "$CFG")"
eq "drift: the /usb|/mmc path rule is in both" "$rule_lib/$rule_cfg" "1/1"
: "$pat"

# ------------------------------------------------------------------ review fixes
mk_ps 60 Discharging; echo Device >"$ps/BAT0/scope"
eq "battery: a peripheral battery (scope Device) is not the system battery" "$(rl_battery "$ps")" "none"
ge2="$T/lastvar.env"; printf '# GRUB Environment Block\nonly=1\n' >"$ge2"
rl_grubenv_set "$ge2" only -unset; rc=$?
eq "grubenv_set: removing the last variable works (rc)" "$rc" "0"
eq "grubenv_set: ...and leaves a 1024-byte block without it" "$(wc -c <"$ge2" | tr -d ' ') $(rl_grubenv_get "$ge2" only)" "1024 "
ge3="$T/missing.env"; rl_grubenv_set "$ge3" boot_counter -unset; rc=$?
eq "grubenv_set: unsetting in a missing file works (rc)" "$rc" "0"
eq "grubenv_set: no temporary file is left behind" "$(ls "$T" | grep -c 'rescue\.')" "0"
real="$T/real.env"; link="$T/link.env"; printf '# GRUB Environment Block\nx=1\n' >"$real"
if ln -s "$real" "$link" 2>/dev/null && [[ -L "$link" ]]; then
    rl_grubenv_set "$link" y 2
    eq "grubenv_set: a symlinked grubenv stays a symlink and the target changes" "$([[ -L "$link" ]] && echo link) $(rl_grubenv_get "$real" y)" "link 2"
else skipped "grubenv_set symlink (no real symlinks here)"; fi
st="* default $H1.0 (pending, finalization locked)"
eq "ostree_deployments: a multi-word flag has no space" "$(rl_ostree_deployments "$st")" "0 $H1.0 booted,pending,finalization_locked"

echo
echo "rescue-lib: $pass passed, $fail failed, $skip skipped"
exit $(( fail > 0 ))
