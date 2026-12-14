#!/usr/bin/env bash
# Tests for system_files/usr/libexec/rare/vulkan-gpus and the lavapipe filter in
# sessions.d/rare, with a fake sysfs, fake Vulkan ICD directories and a fake Steam root:
#   image/tests/vulkan-gpus.sh
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
V="$here/../system_files/usr/libexec/rare/vulkan-gpus"
S="$here/../system_files/usr/share/gamescope-session-plus/sessions.d/rare"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export RARE_SYSFS="$T/sys" RARE_VK_ICD_DIRS="$T/etc-icd $T/icd" RARE_STEAM_ROOT="$T/steam" HOME="$T/home"
fails=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fails=$((fails + 1)); }
expect() { if [[ "$2" == "$3" ]]; then ok "$1"; else bad "$1: got [$2] want [$3]"; fi; }

# A render node renderD<n> bound to kernel driver <drv>, as sysfs links it.
gpu() {
    mkdir -p "$T/sys/bus/pci/drivers/$2" "$T/sys/devices/gpu$1" "$T/sys/class/drm/renderD$1"
    ln -sfn "$T/sys/bus/pci/drivers/$2" "$T/sys/devices/gpu$1/driver"
    ln -sfn "$T/sys/devices/gpu$1" "$T/sys/class/drm/renderD$1/device"
}
reset() {
    rm -rf "$T/sys" "$T/icd" "$T/etc-icd"; mkdir -p "$T/sys/class/drm" "$T/icd" "$T/etc-icd"
    # Fedora's mesa-vulkan-drivers: every Mesa ICD, lavapipe among them
    for i in radeon intel intel_hasvk nouveau lvp virtio; do : >"$T/icd/${i}_icd.x86_64.json"; : >"$T/icd/${i}_icd.i686.json"; done
}
count() { "$V" count; echo "rc=$?"; }
# What sessions.d/rare leaves in the environment, sourced the way gamescope-session-plus does.
session_env() {
    (unset VK_LOADER_DRIVERS_DISABLE; [[ -n "${1:-}" ]] && export VK_LOADER_DRIVERS_DISABLE="$1"
     # gamescope-session-plus runs without set -u and sets SYS_ID (DMI product name)
     set +u; export SYS_ID="test" RARE_VULKAN_GPUS="$V"
     set -a
     # shellcheck source=/dev/null
     . "$S" >/dev/null 2>&1
     set +a
     env | grep -E '^(VK_LOADER_DRIVERS_DISABLE|rare_vk_gpus)=' | sort | tr '\n' ' ')
}

reset; gpu 128 amdgpu
expect "SuiPlay (amdgpu + RADV): one GPU" "$(count | tr '\n' ' ')" "1 rc=0 "
expect "SuiPlay: session hides lavapipe" "$(session_env)" "VK_LOADER_DRIVERS_DISABLE=lvp_icd* "
expect "an existing filter is kept" "$(session_env 'foo*')" "VK_LOADER_DRIVERS_DISABLE=foo*,lvp_icd* "

reset
expect "VM without render node: none" "$(count | tr '\n' ' ')" "0 rc=1 "
expect "VM: lavapipe stays (no filter)" "$(session_env)" ""
gpu 128 virtio_gpu
expect "VM with virtio-gpu: none (virtual GPUs keep lavapipe)" "$(count | tr '\n' ' ')" "0 rc=1 "
expect "VM with virtio-gpu: lavapipe stays" "$(session_env)" ""

reset; gpu 128 amdgpu; rm -f "$T"/icd/radeon_icd.*
expect "amdgpu but no RADV manifest (broken driver): none" "$(count | tr '\n' ' ')" "0 rc=1 "
expect "broken driver: lavapipe stays" "$(session_env)" ""

reset; gpu 128 nvidia; : >"$T/etc-icd/nvidia_icd.json"; gpu 129 nvidia
expect "two NVIDIA GPUs (ICD in /etc): two" "$(count | tr '\n' ' ')" "2 rc=0 "
reset; gpu 128 nvidia
expect "NVIDIA without its userspace driver: none" "$(count | tr '\n' ' ')" "0 rc=1 "
reset; gpu 128 i915; gpu 129 amdgpu
expect "Intel iGPU + AMD dGPU: two" "$(count | tr '\n' ' ')" "2 rc=0 "
reset; gpu 128 xe; rm -f "$T"/icd/intel_icd.*
expect "xe with only hasvk: one" "$(count | tr '\n' ' ')" "1 rc=0 "

# RDR2's saved adapter
SET="pfx/drive_c/users/steamuser/Documents/Rockstar Games/Red Dead Redemption 2/Settings"
xml() { # file adapterIndex
    mkdir -p "$(dirname "$1")"
    printf '<?xml version="1.0" encoding="UTF-8"?>\r\n<rage__fwuiSystemSettingsCollection>\r\n  <video>\r\n    <adapterIndex value="%s" />\r\n    <outputIndex value="1" />\r\n    <screenWidth value="1280" />\r\n  </video>\r\n</rage__fwuiSystemSettingsCollection>\r\n' "$2" >"$1"
    chmod 640 "$1"
}
rm -rf "$T/steam" "$T/lib2"; mkdir -p "$T/steam/steamapps"
printf '"libraryfolders"\n{\n\t"0"\n\t{\n\t\t"path"\t\t"%s"\n\t}\n\t"1"\n\t{\n\t\t"path"\t\t"%s"\n\t}\n}\n' "$T/steam" "$T/lib2" >"$T/steam/steamapps/libraryfolders.vdf"
F="$T/lib2/steamapps/compatdata/1174180/$SET/system.xml"
xml "$F" 1
# older prefixes reach the same folder as "My Documents"
ln -s Documents "$T/lib2/steamapps/compatdata/1174180/pfx/drive_c/users/steamuser/My Documents"
cp "$F" "$T/want"; sed -i 's/adapterIndex value="1"/adapterIndex value="0"/' "$T/want"
"$V" rdr2-adapter 2>"$T/log"
if cmp -s "$F" "$T/want"; then ok "RDR2 adapterIndex 1 -> 0 in a second library, nothing else changed (CRLF kept)"; else bad "RDR2 reset: $(diff "$F" "$T/want" | head -5)"; fi
expect "the original is kept" "$(grep -o 'adapterIndex value="[0-9]*"' "$F.rare-bak")" 'adapterIndex value="1"'
expect "mode kept" "$(stat -c %a "$F")" "640"
expect "one file changed once (My Documents is the same folder)" "$(grep -c 'reset to 0' "$T/log")" "1"
expect "no temp file left" "$(ls "$(dirname "$F")" | tr '\n' ' ')" "system.xml system.xml.rare-bak "

# 0 already: untouched, no backup
xml "$F" 0; rm -f "$F.rare-bak"; touch -d '2020-01-01' "$F"; before="$(stat -c %Y "$F")"
"$V" rdr2-adapter 2>/dev/null
expect "adapterIndex 0: untouched" "$(stat -c %Y "$F")" "$before"
expect "adapterIndex 0: no backup" "$(ls "$(dirname "$F")" | tr '\n' ' ')" "system.xml "

# A later stale value: reset again, the first backup stays
xml "$F" 1; "$V" rdr2-adapter 2>/dev/null; cp "$F" "$T/first-fixed"
xml "$F" 2; "$V" rdr2-adapter 2>/dev/null
expect "adapterIndex 2 -> 0" "$(grep -o 'adapterIndex value="[0-9]*"' "$F")" 'adapterIndex value="0"'
expect "the first backup is not overwritten" "$(grep -o 'adapterIndex value="[0-9]*"' "$F.rare-bak")" 'adapterIndex value="1"'
expect "outputIndex untouched" "$(grep -o 'outputIndex value="[0-9]*"' "$F")" 'outputIndex value="1"'

# No RDR2, no library file, unreadable vdf: nothing to do, exit 0
rm -rf "$T/steam" "$T/lib2"
"$V" rdr2-adapter 2>/dev/null; expect "no Steam: exit 0" "$?" "0"

# The session runs the reset with one GPU only (two GPUs: index 1 can be the player's choice)
reset; gpu 128 amdgpu; mkdir -p "$T/steam/steamapps"; F="$T/steam/steamapps/compatdata/1174180/$SET/system.xml"
xml "$F" 1; session_env >/dev/null
expect "session, one GPU: RDR2 reset" "$(grep -o 'adapterIndex value="[0-9]*"' "$F")" 'adapterIndex value="0"'
reset; gpu 128 amdgpu; gpu 129 i915; rm -f "$F.rare-bak"; xml "$F" 1; session_env >/dev/null
expect "session, two GPUs: RDR2 left alone" "$(grep -o 'adapterIndex value="[0-9]*"' "$F")" 'adapterIndex value="1"'

(( fails == 0 )) && echo "all passed" || { echo "$fails failed"; exit 1; }
