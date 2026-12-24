#!/usr/bin/env bash
set -euo pipefail

KLEAF_WS="${KLEAF_WS:?KLEAF_WS must point to the synced Kleaf workspace}"
COMMON_DIR="$KLEAF_WS/common"
OUT="${OUT:-$PWD/out}"
WORK="${WORK:-$PWD/work}"
BRAND_NAME="${BRAND_NAME:?BRAND_NAME is required}"
SUKISU_REF="${SUKISU_REF:?SUKISU_REF is required}"
USE_FORCE_LOAD="${USE_FORCE_LOAD:-false}"
SUKISU_REPO="https://git.nya.shirkneko.top:20003/shirkneko/SukiSU.git"
SUSFS_REPO="https://gitlab.com/simonpunk/susfs4ksu.git"
SUSFS_REF="gki-android16-6.12"
KPM_RELEASE="https://git.nya.shirkneko.top:20003/shirkneko/SukiSU_KernelPatch_patch/releases/download/kpm-ci"
KPM_SDK_VERSION=123
ANYKERNEL_REPO="https://github.com/Asmodeus7999/AnyKernel3.git"
ANYKERNEL_REF="rock"

[[ "$BRAND_NAME" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,31}$ ]] \
  || { echo "::error::Invalid BRAND_NAME" >&2; exit 1; }
[[ "$SUKISU_REF" =~ ^[A-Za-z0-9][A-Za-z0-9._/-]{0,127}$ ]] \
  || { echo "::error::Invalid SUKISU_REF" >&2; exit 1; }
[[ "$USE_FORCE_LOAD" == "true" || "$USE_FORCE_LOAD" == "false" ]] \
  || { echo "::error::USE_FORCE_LOAD must be true or false" >&2; exit 1; }
[[ -d "$COMMON_DIR" && -x "$KLEAF_WS/tools/bazel" ]] \
  || { echo "::error::Kleaf workspace is incomplete: $KLEAF_WS" >&2; exit 1; }

mkdir -p "$OUT" "$WORK"

fetch_ref() {
  local repository="$1"
  local ref="$2"
  local destination="$3"
  mkdir -p "$destination"
  git -C "$destination" init -q
  git -C "$destination" remote add origin "$repository"
  git -C "$destination" fetch --depth=1 origin "$ref"
  git -C "$destination" checkout --quiet --detach FETCH_HEAD
}

echo "::group::Fetch SukiSU ($SUKISU_REF)"
SUKISU_SRC="$WORK/SukiSU"
rm -rf "$SUKISU_SRC"
fetch_ref "$SUKISU_REPO" "$SUKISU_REF" "$SUKISU_SRC"
SUKISU_COMMIT="$(git -C "$SUKISU_SRC" rev-parse HEAD)"
[[ -d "$SUKISU_SRC/kernel" ]] \
  || { echo "::error::Selected SukiSU ref has no kernel/ directory" >&2; exit 1; }

KSU_DIR="$COMMON_DIR/drivers/kernelsu"
rm -rf "$KSU_DIR"
cp -aL "$SUKISU_SRC/kernel" "$KSU_DIR"
rm -rf "$KSU_DIR/.git" "$KSU_DIR/BUILD.bazel" "$KSU_DIR/WORKSPACE"

grep -qx 'obj-$(CONFIG_KSU) += kernelsu/' "$COMMON_DIR/drivers/Makefile" \
  || printf '\nobj-$(CONFIG_KSU) += kernelsu/\n' >> "$COMMON_DIR/drivers/Makefile"
python3 - "$COMMON_DIR/drivers/Kconfig" <<'PY'
import sys
from pathlib import Path

path = Path(sys.argv[1])
text = path.read_text(encoding="utf-8")
entry = 'source "drivers/kernelsu/Kconfig"'
if entry not in text:
    position = text.rfind("endmenu")
    if position < 0:
        raise SystemExit("Could not find endmenu in drivers/Kconfig")
    text = text[:position] + entry + "\n" + text[position:]
    path.write_text(text, encoding="utf-8")
PY
echo "SukiSU commit: $SUKISU_COMMIT"
echo "::endgroup::"

echo "::group::Apply SUSFS ($SUSFS_REF)"
SUSFS_SRC="$WORK/susfs4ksu"
rm -rf "$SUSFS_SRC"
git clone --depth=1 --branch "$SUSFS_REF" "$SUSFS_REPO" "$SUSFS_SRC"
SUSFS_COMMIT="$(git -C "$SUSFS_SRC" rev-parse HEAD)"
[[ -d "$SUSFS_SRC/kernel_patches/fs" && -d "$SUSFS_SRC/kernel_patches/include/linux" ]] \
  || { echo "::error::SUSFS source tree is incomplete" >&2; exit 1; }
cp -a "$SUSFS_SRC/kernel_patches/fs/." "$COMMON_DIR/fs/"
cp -a "$SUSFS_SRC/kernel_patches/include/linux/." "$COMMON_DIR/include/linux/"

SUSFS_PATCH="$SUSFS_SRC/kernel_patches/50_add_susfs_in_${SUSFS_REF}.patch"
if [[ ! -f "$SUSFS_PATCH" ]]; then
  SUSFS_PATCH="$(find "$SUSFS_SRC/kernel_patches" -maxdepth 1 -type f \
    -name '50_add_susfs_in_*.patch' -print -quit)"
fi
[[ -n "$SUSFS_PATCH" && -f "$SUSFS_PATCH" ]] \
  || { echo "::error::SUSFS kernel patch was not found" >&2; exit 1; }
patch -d "$COMMON_DIR" -p1 -F3 --batch --dry-run -i "$SUSFS_PATCH"
patch -d "$COMMON_DIR" -p1 -F3 --batch --no-backup-if-mismatch -i "$SUSFS_PATCH"
echo "SUSFS commit: $SUSFS_COMMIT"
echo "::endgroup::"

echo "::group::Configure SukiSU, KPM, and SUSFS"
FRAGMENT="$COMMON_DIR/arch/arm64/configs/rock_612.fragment"
[[ -f "$FRAGMENT" ]] \
  || { echo "::error::rock_612.fragment not found" >&2; exit 1; }
python3 - "$FRAGMENT" "$BRAND_NAME" "$KSU_DIR/Kconfig" \
  "$COMMON_DIR/fs" "$USE_FORCE_LOAD" <<'PY'
import re
import sys
from pathlib import Path

fragment = Path(sys.argv[1])
brand = sys.argv[2]
ksu_kconfig = Path(sys.argv[3])
fs_dir = Path(sys.argv[4])
force_load = sys.argv[5] == "true"
text = fragment.read_text(encoding="utf-8")
text = re.sub(r"^(?:# )?CONFIG_LOCALVERSION(?:=.*| is not set)$", "", text, flags=re.MULTILINE)
symbols = {
    "KSU": "y",
    "KPM": "y",
    "KALLSYMS": "y",
    "KALLSYMS_ALL": "y",
    "TMPFS_XATTR": "y",
    "TMPFS_POSIX_ACL": "y",
    "KSU_SUSFS": "y",
}
defined = set(re.findall(r"^\s*config\s+([A-Z0-9_]+)", ksu_kconfig.read_text(encoding="utf-8"), re.MULTILINE))
for path in fs_dir.rglob("Kconfig"):
    defined.update(re.findall(r"^\s*config\s+([A-Z0-9_]+)", path.read_text(encoding="utf-8", errors="replace"), re.MULTILINE))
required = ("KSU", "KPM", "KSU_SUSFS")
missing = [symbol for symbol in required if symbol not in defined]
if missing:
    raise SystemExit(f"Required SukiSU/SUSFS Kconfig symbols are missing: {', '.join(missing)}")
if force_load:
    symbols["MODULE_FORCE_LOAD"] = "y"
for symbol in (
    "KSU_SUSFS_SUS_PATH",
    "KSU_SUSFS_SUS_MOUNT",
    "KSU_SUSFS_SUS_KSTAT",
    "KSU_SUSFS_SPOOF_UNAME",
    "KSU_SUSFS_ENABLE_LOG",
    "KSU_SUSFS_HIDE_KSU_SUSFS_SYMBOLS",
    "KSU_SUSFS_SPOOF_CMDLINE_OR_BOOTCONFIG",
    "KSU_SUSFS_OPEN_REDIRECT",
    "KSU_SUSFS_SUS_MAP",
    "KSU_SUSFS_INLINE_HOOK",
    "KSU_SUSFS_PRIORITY_UID_FILTER",
):
    if symbol in defined:
        symbols[symbol] = "y"
for symbol, value in symbols.items():
    text = re.sub(
        rf"^(?:# )?CONFIG_{re.escape(symbol)}(?:=.*| is not set)\n?",
        "",
        text,
        flags=re.MULTILINE,
    )
text = text.rstrip() + "\n\n# Generated by the SukiSU GitHub Actions workflow\n"
text += f'CONFIG_LOCALVERSION="-{brand}"\n'
text += "".join(f"CONFIG_{symbol}={value}\n" for symbol, value in symbols.items())
fragment.write_text(text, encoding="utf-8")
PY

if [[ "$USE_FORCE_LOAD" == "true" ]]; then
  echo "::group::Enable guarded vendor-module force-load"
  python3 "$COMMON_DIR/scripts/ci/apply_force_load.py" "$COMMON_DIR"
  echo "::endgroup::"
fi

cd "$KLEAF_WS"
mkdir -p "$HOME/.cache/bazel-disk" "$HOME/.cache/bazel-repo"
tools/bazel run \
  --disk_cache="$HOME/.cache/bazel-disk" \
  --repository_cache="$HOME/.cache/bazel-repo" \
  --config=local \
  --lto=thin \
  --allow_undeclared_modules \
  //common:rock_dist
echo "::endgroup::"

echo "::group::Verify kernel configuration"
DOTCONFIG="$(find "$KLEAF_WS/bazel-bin/common" -name .config -type f -print -quit)"
[[ -n "$DOTCONFIG" ]] || { echo "::error::Kleaf resolved .config was not found" >&2; exit 1; }
for config in CONFIG_KSU=y CONFIG_KPM=y CONFIG_KSU_SUSFS=y; do
  grep -qx "$config" "$DOTCONFIG" \
    || { echo "::error::Required setting missing from resolved .config: $config" >&2; exit 1; }
done
if [[ "$USE_FORCE_LOAD" == "true" ]]; then
  grep -qx 'CONFIG_MODULE_FORCE_LOAD=y' "$DOTCONFIG" \
    || { echo "::error::Force-load requested but CONFIG_MODULE_FORCE_LOAD is not enabled" >&2; exit 1; }
fi
cp "$DOTCONFIG" "$OUT/rock_resolved.config"
echo "::endgroup::"

DIST_DIR="$KLEAF_WS/out/rock/dist"
for file in Image Image.gz rock.dtb mt6789.dtb; do
  [[ -s "$DIST_DIR/$file" ]] \
    || { echo "::error::Required build output missing: $DIST_DIR/$file" >&2; exit 1; }
done
MODULES_TAR="$KLEAF_WS/bazel-bin/common/rock/modules_staging_dir.tar.gz"
[[ -s "$MODULES_TAR" ]] \
  || { echo "::error::Kleaf modules archive missing: $MODULES_TAR" >&2; exit 1; }

echo "::group::Apply KPM patch"
KPM_TOOLS="$WORK/kpm-tools"
mkdir -p "$KPM_TOOLS"
curl --retry 3 --retry-delay 5 -fsSL "$KPM_RELEASE/kptools-linux" -o "$KPM_TOOLS/kptools-linux"
curl --retry 3 --retry-delay 5 -fsSL "$KPM_RELEASE/kpimg" -o "$KPM_TOOLS/kpimg"
chmod +x "$KPM_TOOLS/kptools-linux"
if ! (cd "$DIST_DIR" && "$KPM_TOOLS/kptools-linux" -p -s "$KPM_SDK_VERSION" \
  -i Image -k "$KPM_TOOLS/kpimg" -o oImage); then
  curl --retry 3 --retry-delay 5 -fsSL "$KPM_RELEASE/patch_linux" -o "$KPM_TOOLS/patch_linux"
  chmod +x "$KPM_TOOLS/patch_linux"
  (cd "$DIST_DIR" && "$KPM_TOOLS/patch_linux")
fi
[[ -s "$DIST_DIR/oImage" ]] \
  || { echo "::error::KPM patcher did not produce oImage" >&2; exit 1; }
mv "$DIST_DIR/oImage" "$DIST_DIR/Image"
gzip -n -k -f -9 "$DIST_DIR/Image"
KPT_TOOLS_SHA256="$(sha256sum "$KPM_TOOLS/kptools-linux" | awk '{print $1}')"
KPIMG_SHA256="$(sha256sum "$KPM_TOOLS/kpimg" | awk '{print $1}')"
echo "::endgroup::"

KERNEL_VERSION="$(make -s -C "$COMMON_DIR" kernelversion)-${BRAND_NAME}"
cp "$DIST_DIR/Image" "$OUT/Image"
cp "$DIST_DIR/Image.gz" "$OUT/Image.gz"
cp "$DIST_DIR/rock.dtb" "$OUT/rock.dtb"
cp "$DIST_DIR/mt6789.dtb" "$OUT/mt6789.dtb"
cp "$MODULES_TAR" "$OUT/modules_staging_dir.tar.gz"
tar -C "$DIST_DIR" -czf "$OUT/rock-sukisu-dist.tar.gz" . \
  -C "$(dirname "$MODULES_TAR")" "$(basename "$MODULES_TAR")"

echo "::group::Package AnyKernel3"
ANYKERNEL_DIR="$WORK/AnyKernel3"
rm -rf "$ANYKERNEL_DIR"
git clone --depth=1 --branch "$ANYKERNEL_REF" "$ANYKERNEL_REPO" "$ANYKERNEL_DIR"
ANYKERNEL_COMMIT="$(git -C "$ANYKERNEL_DIR" rev-parse HEAD)"
python3 - "$ANYKERNEL_DIR/anykernel.sh" "$BRAND_NAME" <<'PY'
import re
import sys
from pathlib import Path

path = Path(sys.argv[1])
brand = sys.argv[2]
text = path.read_text(encoding="utf-8")
text, count = re.subn(
    r"(?m)^kernel\.string=.*$",
    f"kernel.string={brand} SukiSU + KPM + SUSFS (rock)",
    text,
    count=1,
)
if count != 1:
    raise SystemExit("AnyKernel3 template has no kernel.string property")
path.write_text(text, encoding="utf-8")
PY
rm -rf "$ANYKERNEL_DIR/.git" "$ANYKERNEL_DIR/.github" \
  "$ANYKERNEL_DIR/README.md" \
  "$ANYKERNEL_DIR/modules" "$ANYKERNEL_DIR/patch" "$ANYKERNEL_DIR/ramdisk"
cp "$OUT/Image.gz" "$ANYKERNEL_DIR/Image.gz"
ANYKERNEL_ZIP="$OUT/AnyKernel3-${BRAND_NAME}-rock.zip"
rm -f "$ANYKERNEL_ZIP"
(cd "$ANYKERNEL_DIR" && zip -qr9 "$ANYKERNEL_ZIP" . -x '*.zip')
python3 - "$ANYKERNEL_ZIP" "$OUT/Image.gz" <<'PY'
import hashlib
import sys
import zipfile

archive_path, image_path = sys.argv[1:]
required = {"anykernel.sh", "Image.gz", "tools/ak3-core.sh"}
with zipfile.ZipFile(archive_path) as archive, open(image_path, "rb") as image:
    corrupt = archive.testzip()
    missing = required - set(archive.namelist())
    if corrupt or missing:
        raise SystemExit(f"Invalid AnyKernel3 ZIP: corrupt={corrupt}, missing={sorted(missing)}")
    packaged = archive.read("Image.gz")
    if hashlib.sha256(packaged).digest() != hashlib.sha256(image.read()).digest():
        raise SystemExit("AnyKernel3 ZIP does not contain the final built Image.gz")
print(f"Verified AnyKernel3 ZIP: {archive_path}")
PY
rm -rf "$ANYKERNEL_DIR"
echo "::endgroup::"

{
  printf 'Kernel version: %s\n' "$KERNEL_VERSION"
  printf 'Device: POCO M5 / Redmi 11 Prime 4G (rock / MT6789)\n'
  printf 'Source commit: %s\n' "${GITHUB_SHA:-unknown}"
  printf 'Brand: %s\n' "$BRAND_NAME"
  printf 'SukiSU ref: %s\n' "$SUKISU_REF"
  printf 'SukiSU commit: %s\n' "$SUKISU_COMMIT"
  printf 'KPM SDK: %s\n' "$KPM_SDK_VERSION"
  printf 'KPM kptools SHA256: %s\n' "$KPT_TOOLS_SHA256"
  printf 'KPM kpimg SHA256: %s\n' "$KPIMG_SHA256"
  printf 'SUSFS ref: %s\n' "$SUSFS_REF"
  printf 'SUSFS commit: %s\n' "$SUSFS_COMMIT"
  printf 'AnyKernel3 ref: %s\n' "$ANYKERNEL_REF"
  printf 'AnyKernel3 commit: %s\n' "$ANYKERNEL_COMMIT"
  printf 'Vendor module force-load: %s\n' "$USE_FORCE_LOAD"
  printf 'Kernel image was KPM-patched before packaging: yes\n'
} > "$OUT/build-info.txt"

(
  cd "$OUT"
  find . -maxdepth 1 -type f ! -name sha256sums.txt -print0 \
    | sort -z \
    | xargs -0 sha256sum > sha256sums.txt
)
cat "$OUT/build-info.txt" >> "$GITHUB_STEP_SUMMARY"
printf '\n### Artifacts\n\n' >> "$GITHUB_STEP_SUMMARY"
printf '%s\n' '- AnyKernel3 flashable ZIP (includes the KPM-patched Image.gz)' \
  '- Kleaf distribution and modules archives' \
  '- Image, Image.gz, Rock/MT6789 DTBs, resolved config, metadata, and SHA-256 checksums' \
  >> "$GITHUB_STEP_SUMMARY"
