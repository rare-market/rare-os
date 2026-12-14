#!/usr/bin/env bash
# The SuiPlay's built-in pad is an Xbox 360-compatible USB controller that needs the xpad kernel module, and the
# installer environment (anaconda's stage2 and initrd) does not carry it. This fetches xpad, and every module it
# needs, from the very kernel build the installer boots (Fedora's kernel-modules-extra, which holds xpad, and
# kernel-modules and kernel-modules-core for its dependencies, all for the version in images/pxeboot/vmlinuz, from
# Fedora's build system), so Rare Rescue can load them: same
# build, same signing key, so they load under Secure Boot too.
#
#   image/installer/pad-modules.sh IN.iso OUTDIR    -> OUTDIR/<kernel version>/{order,SOURCE,*.ko}
#
# `order` lists the module files to load, dependencies first. Needs xorriso, file, curl, rpm2cpio, cpio, xz and
# zstd (for compressed modules), modinfo. KOJI overrides the package source (default Fedora's build system).
set -euo pipefail
in="$1" out="$2"
want=(xpad)
die() { echo "pad-modules: $*" >&2; exit 1; }
w="$(mktemp -d)"; trap 'rm -rf "$w"' EXIT
xorriso -osirrox on -indev "$in" -extract /images/pxeboot/vmlinuz "$w/vmlinuz" >/dev/null 2>&1 || die "no images/pxeboot/vmlinuz in $in"
kver="$(file -b "$w/vmlinuz" | grep -o 'version [^ ]*' | cut -d' ' -f2)"
[[ "$kver" =~ ^([0-9][0-9.]*)-([^-]+)\.(x86_64|aarch64)$ ]] || die "cannot read the kernel version of $in (got '$kver')"
v="${BASH_REMATCH[1]}" r="${BASH_REMATCH[2]}" a="${BASH_REMATCH[3]}"
base="${KOJI:-https://kojipkgs.fedoraproject.org/packages}/kernel/$v/$r/$a"
mkdir -p "$w/root"
: >"$w/SOURCE"
for p in kernel-modules-core kernel-modules kernel-modules-extra; do
    f="$p-$v-$r.$a.rpm"
    curl -fsSL --retry 3 -o "$w/$f" "$base/$f" || die "could not download $base/$f"
    echo "$(sha256sum <"$w/$f" | cut -d' ' -f1)  $base/$f" >>"$w/SOURCE"
    (cd "$w/root" && rpm2cpio "../$f" | cpio -idm --quiet) || die "could not unpack $f"
done
# name -> file, for every module of this kernel (module names treat - and _ alike)
declare -A file
while IFS= read -r -d '' f; do
    n="$(basename "$f")"; n="${n%%.ko*}"; file["${n//-/_}"]="$f"
done < <(find "$w/root" -path "*/modules/$kver/*" -name '*.ko*' -print0)
(( ${#file[@]} )) || die "the packages hold no modules for $kver"
plain() { # FILE -> an uncompressed copy in $w/plain (modinfo and insmod read it everywhere)
    local f="$1" b; b="$(basename "$f")"; mkdir -p "$w/plain"
    case "$f" in
        *.ko.xz) xz -dc "$f" >"$w/plain/${b%.xz}"; echo "$w/plain/${b%.xz}" ;;
        *.ko.zst) zstd -qdc "$f" >"$w/plain/${b%.zst}"; echo "$w/plain/${b%.zst}" ;;
        *.ko.gz) gzip -dc "$f" >"$w/plain/${b%.gz}"; echo "$w/plain/${b%.gz}" ;;
        *) cp "$f" "$w/plain/$b"; echo "$w/plain/$b" ;;
    esac
}
declare -A seen
order=()
visit() { # dependencies first
    local n="${1//-/_}" f d
    [[ -n "${seen[$n]:-}" ]] && return 0
    seen[$n]=1
    [[ -n "${file[$n]:-}" ]] || die "module $n is in none of the kernel-modules packages of $kver"
    f="$(plain "${file[$n]}")"
    for d in $(modinfo -F depends "$f" | tr ',' ' '); do visit "$d"; done
    [[ "$(modinfo -F vermagic "$f")" == "$kver "* ]] || die "$n is not built for $kver"
    [[ "$(modinfo -F sig_id "$f")" == "PKCS#7" ]] || die "$n is not signed"
    order+=("$f")
}
for m in "${want[@]}"; do visit "$m"; done
# the SuiPlay's pad (045e:028e, Microsoft's vendor id) must be one xpad takes
modinfo -F alias "$(plain "${file[xpad]}")" | grep -qi '^usb:v045Ep' || die "xpad claims no Microsoft (045e) pads"
rm -rf "${out:?}/$kver"; mkdir -p "$out/$kver"
for f in "${order[@]}"; do cp "$f" "$out/$kver/"; basename "$f" >>"$out/$kver/order"; done
cp "$w/SOURCE" "$out/$kver/SOURCE"
echo "pad-modules: $kver: $(tr '\n' ' ' <"$out/$kver/order")(signer: $(modinfo -F signer "${order[-1]}"))"
