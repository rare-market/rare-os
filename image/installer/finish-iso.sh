#!/usr/bin/env bash
# Finishes the installer ISO bootc-image-builder makes (anaconda-iso) for a handheld:
#   - GRUB boots the install after 2 s with no menu on screen (Esc shows it): its stock menu waited
#     60 s for keys a handheld does not have
#   - the entries say "Rare OS", not "Rare OS 44" (the Fedora release the installer comes from)
#   - the install entry boots with the splash (rhgb) instead of a screen of systemd lines
#   - a second entry, "Rare Rescue", is the install entry plus the kernel argument rare.rescue: the kickstart then
#     opens the Rare Rescue menu (image/installer/rescue) before anything else. The default entry is unchanged.
#   - Rare Rescue goes on the ISO as /rescue, with the SuiPlay pad's driver for the ISO's kernel in
#     /rescue/modules (pad-modules.sh downloads it; RESCUE_PAD_MODULES=DIR uses one made before)
# Both copies of grub.cfg change: the ISO's (BIOS and El Torito) and the one in the EFI partition
# (images/efiboot.img, appended as the ISO's EFI system partition, which USB sticks boot from).
#
#   image/installer/finish-iso.sh IN.iso OUT.iso
# Needs xorriso and mtools, and what pad-modules.sh needs.
set -euo pipefail
in="$1" out="$2"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
rescue="$here/rescue"
[[ -f "$rescue/rescue.sh" && -f "$rescue/lib.sh" && -f "$rescue/input.py" ]] || { echo "finish-iso: $rescue is incomplete" >&2; exit 1; }
w="$(mktemp -d)"; trap 'rm -rf "$w"' EXIT
xorriso -osirrox on -indev "$in" \
    -extract /EFI/BOOT/grub.cfg "$w/efi.cfg" -extract /boot/grub2/grub.cfg "$w/bios.cfg" \
    -extract /images/efiboot.img "$w/efiboot.img" >/dev/null 2>&1
chmod u+w "$w"/*
if [[ -n "${RESCUE_PAD_MODULES:-}" ]]; then cp -r "$RESCUE_PAD_MODULES" "$w/modules"; else "$here/pad-modules.sh" "$in" "$w/modules"; fi
ls "$w"/modules/*/order >/dev/null 2>&1 && grep -qx 'xpad.ko' "$w"/modules/*/order || { echo "finish-iso: no pad driver for Rare Rescue" >&2; exit 1; }
for f in "$w/efi.cfg" "$w/bios.cfg"; do
    sed -i -E \
        -e 's/^set timeout=[0-9]+/set timeout_style=hidden\nset timeout=2/' \
        -e "s/Rare OS [0-9]+/Rare OS/g" \
        -e '0,/osbuild.ks quiet$/s//osbuild.ks quiet rhgb/' \
        "$f"
    # "Rare Rescue" right after the first entry: a copy of it with rare.rescue on the kernel line
    awk '
        !done && /^menuentry / { inblk = 1; blk = "" }
        { print }
        inblk { blk = blk $0 "\n"; if ($0 ~ /^}/) { inblk = 0; done = 1
            sub(/^menuentry '\''[^'\'']*'\''/, "menuentry '\''Rare Rescue'\''", blk)
            sub(/osbuild\.ks quiet rhgb/, "osbuild.ks quiet rhgb rare.rescue", blk)
            printf "\n%s", blk } }' "$f" >"$f.new" && mv "$f.new" "$f"
    grep -q 'timeout_style=hidden' "$f" && grep -q 'quiet rhgb$' "$f" && grep -q "^menuentry 'Rare Rescue'" "$f" \
        && grep -q 'quiet rhgb rare.rescue$' "$f" || { echo "finish-iso: $f did not change as expected" >&2; exit 1; }
done
mcopy -o -i "$w/efiboot.img" "$w/efi.cfg" ::/EFI/BOOT/grub.cfg
rm -f "$out"
xorriso -indev "$in" -outdev "$out" -boot_image any replay \
    -append_partition 2 0xef "$w/efiboot.img" \
    -map "$w/efi.cfg" /EFI/BOOT/grub.cfg -map "$w/bios.cfg" /boot/grub2/grub.cfg -map "$w/efiboot.img" /images/efiboot.img -not_leaf __pycache__ -map "$rescue" /rescue -map "$w/modules" /rescue/modules \
    2>&1 | grep -vE '^xorriso : (UPDATE|NOTE)' || true
[[ -s "$out" ]] || { echo "finish-iso: no output" >&2; exit 1; }
ls -l "$out"
