#!/usr/bin/env bash
set -euo pipefail

KLEAF_WS="${KLEAF_WS:?KLEAF_WS must point to the synced Kleaf workspace}"
COMMON_DIR="$KLEAF_WS/common"
OUT="${OUT:-$PWD/out}"
WORK="${WORK:-$PWD/work}"
SUKISU_REF="${SUKISU_REF:?SUKISU_REF is required}"
USE_CUSTOM_CONFIG="${USE_CUSTOM_CONFIG:-false}"
FRAGMENT="$COMMON_DIR/arch/arm64/configs/rock_612.fragment"
SUKISU_REPO="https://git.nya.shirkneko.top:20003/shirkneko/SukiSU.git"
SUSFS_REPO="https://gitlab.com/simonpunk/susfs4ksu.git"
SUSFS_REF="gki-android16-6.12"
KPM_RELEASE="https://git.nya.shirkneko.top:20003/shirkneko/SukiSU_KernelPatch_patch/releases/download/kpm-ci"
KPM_SDK_VERSION=123
ANYKERNEL_REPO="https://github.com/Asmodeus7999/AnyKernel3.git"
ANYKERNEL_REF="rock"

[[ "$SUKISU_REF" =~ ^[A-Za-z0-9][A-Za-z0-9._/-]{0,127}$ ]] \
  || { echo "::error::Invalid SUKISU_REF" >&2; exit 1; }
[[ "$USE_CUSTOM_CONFIG" == "true" || "$USE_CUSTOM_CONFIG" == "false" ]] \
  || { echo "::error::USE_CUSTOM_CONFIG must be true or false" >&2; exit 1; }
[[ -d "$COMMON_DIR" && -x "$KLEAF_WS/tools/bazel" ]] \
  || { echo "::error::Kleaf workspace is incomplete: $KLEAF_WS" >&2; exit 1; }
[[ -f "$FRAGMENT" ]] \
  || { echo "::error::rock_612.fragment not found" >&2; exit 1; }

mkdir -p "$OUT" "$WORK"

LOCALVERSION="$(python3 - "$FRAGMENT" <<'PY'
import re
import sys
from pathlib import Path

text = Path(sys.argv[1]).read_text(encoding="utf-8")
matches = re.findall(r'^CONFIG_LOCALVERSION="([^"]*)"$', text, re.MULTILINE)
if len(matches) != 1:
    raise SystemExit(f"Expected one CONFIG_LOCALVERSION in rock_612.fragment, found {len(matches)}")
print(matches[0])
PY
)"
BRAND_NAME="${LOCALVERSION#-}"
[[ "$BRAND_NAME" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,31}$ ]] \
  || { echo "::error::Invalid repository CONFIG_LOCALVERSION: $LOCALVERSION" >&2; exit 1; }
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  printf 'brand_name=%s\n' "$BRAND_NAME" >> "$GITHUB_OUTPUT"
fi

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
python3 - "$FRAGMENT" "$KSU_DIR/Kconfig" "$COMMON_DIR/fs" <<'PY'
import re
import sys
from pathlib import Path

fragment = Path(sys.argv[1])
ksu_kconfig = Path(sys.argv[2])
fs_dir = Path(sys.argv[3])
text = fragment.read_text(encoding="utf-8")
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
text += "".join(f"CONFIG_{symbol}={value}\n" for symbol, value in symbols.items())
fragment.write_text(text, encoding="utf-8")
PY

if [[ "$USE_CUSTOM_CONFIG" == "true" ]]; then
  CUSTOM_CONFIG="$COMMON_DIR/scripts/ci/custom_module.config"
  APPLIED_CUSTOM_CONFIG="$WORK/applied_custom_module.config"
  echo "::group::Apply custom module config"
  python3 - "$FRAGMENT" "$CUSTOM_CONFIG" "$COMMON_DIR" "$APPLIED_CUSTOM_CONFIG" <<'PY'
import re
import sys
from pathlib import Path

fragment = Path(sys.argv[1])
custom_config = Path(sys.argv[2])
source_root = Path(sys.argv[3])
applied_config = Path(sys.argv[4])
if not custom_config.is_file():
    raise SystemExit(f"Custom config file not found: {custom_config}")

defined_symbols = set()
for path in source_root.rglob("Kconfig"):
    defined_symbols.update(
        re.findall(
            r"^\s*(?:menu)?config\s+([A-Z0-9_]+)",
            path.read_text(encoding="utf-8", errors="replace"),
            re.MULTILINE,
        )
    )

lines = custom_config.read_text(encoding="utf-8").splitlines()
symbols = {}
for line_number, line in enumerate(lines, start=1):
    stripped = line.strip()
    if not stripped or (
        stripped.startswith("#")
        and not re.fullmatch(r"# CONFIG_[A-Z0-9_]+ is not set", stripped)
    ):
        continue
    match = re.fullmatch(
        r"(?:CONFIG_([A-Z0-9_]+)=.*|# CONFIG_([A-Z0-9_]+) is not set)",
        stripped,
    )
    if not match:
        raise SystemExit(f"Invalid custom config line {line_number}: {line}")
    symbol = match.group(1) or match.group(2)
    if symbol == "LOCALVERSION":
        raise SystemExit("CONFIG_LOCALVERSION is controlled by the repository fragment")
    if symbol in symbols:
        raise SystemExit(f"Duplicate custom config symbol CONFIG_{symbol}")
    symbols[symbol] = stripped

if not symbols:
    raise SystemExit(f"Custom config contains no settings: {custom_config}")

def read_values(path):
    values = {}
    if not path.is_file():
        return values
    for line in path.read_text(encoding="utf-8").splitlines():
        setting = re.fullmatch(r"CONFIG_([A-Z0-9_]+)=(.*)", line)
        if setting:
            values[setting.group(1)] = setting.group(2)
            continue
        unset = re.fullmatch(r"# CONFIG_([A-Z0-9_]+) is not set", line)
        if unset:
            values[unset.group(1)] = "n"
    return values

text = fragment.read_text(encoding="utf-8")
current_values = read_values(source_root / "arch/arm64/configs/gki_defconfig")
current_values.update(read_values(fragment))

changes = {}
for symbol, setting in symbols.items():
    if symbol not in defined_symbols:
        print(f"Skipping CONFIG_{symbol}: symbol is not defined in source")
        continue
    desired_value = "n" if setting.startswith("# ") else setting.split("=", 1)[1]
    if current_values.get(symbol, "n") == desired_value:
        print(f"Keeping CONFIG_{symbol}: already set to {desired_value}")
        continue
    changes[symbol] = setting

for symbol in changes:
    text = re.sub(
        rf"^(?:# )?CONFIG_{re.escape(symbol)}(?:=.*| is not set)\n?",
        "",
        text,
        flags=re.MULTILINE,
    )
if changes:
    text = text.rstrip() + "\n\n# Applied custom module config\n"
    text += "\n".join(changes.values()) + "\n"
    fragment.write_text(text, encoding="utf-8")
applied_config.write_text("\n".join(
    setting
    for symbol, setting in symbols.items()
    if symbol in defined_symbols
) + (
    "\n"
    if any(symbol in defined_symbols for symbol in symbols)
    else ""
), encoding="utf-8")
PY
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
if [[ "$USE_CUSTOM_CONFIG" == "true" ]]; then
  python3 - "$APPLIED_CUSTOM_CONFIG" "$DOTCONFIG" <<'PY'
import re
import sys
from pathlib import Path

applied_config = Path(sys.argv[1])
resolved_config = {}
for line in Path(sys.argv[2]).read_text(encoding="utf-8").splitlines():
    setting = re.fullmatch(r"CONFIG_([A-Z0-9_]+)=(.*)", line)
    if setting:
        resolved_config[setting.group(1)] = setting.group(2)
        continue
    unset = re.fullmatch(r"# CONFIG_([A-Z0-9_]+) is not set", line)
    if unset:
        resolved_config[unset.group(1)] = "n"

expected = []
for line in applied_config.read_text(encoding="utf-8").splitlines():
    stripped = line.strip()
    if not stripped:
        continue
    unset = re.fullmatch(r"# CONFIG_([A-Z0-9_]+) is not set", stripped)
    if unset:
        expected.append((unset.group(1), "n"))
    elif stripped.startswith("#"):
        continue
    else:
        setting = re.fullmatch(r"CONFIG_([A-Z0-9_]+)=(.*)", stripped)
        if not setting:
            raise SystemExit(f"Invalid custom config line: {line}")
        value = "n" if setting.group(2) == "n" else setting.group(2)
        expected.append((setting.group(1), value))

different = [
    f"CONFIG_{symbol}: expected {expected_value}, got {resolved_config[symbol]}"
    for symbol, expected_value in expected
    if symbol in resolved_config and resolved_config[symbol] != expected_value
]
if different:
    raise SystemExit(
        "Custom settings differ in resolved .config: " + ", ".join(different)
    )
PY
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

KERNEL_VERSION="$(make -s -C "$COMMON_DIR" kernelversion)${LOCALVERSION}"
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
python3 - "$OUT/Image.gz" "$COMMON_DIR/scripts/ci/anykernel.sh" \
  "$ANYKERNEL_DIR/anykernel.sh" <<'PY'
import gzip
import re
import sys
from pathlib import Path

image_path, template_path, output_path = map(Path, sys.argv[1:])
with gzip.open(image_path, "rb") as image:
    image_data = image.read()
match = re.search(rb"Linux version ([^\s\x00]+)", image_data)
if not match:
    raise SystemExit("Could not detect kernel release from packaged Image.gz")

kernel_version = match.group(1).decode("ascii")
template = template_path.read_text(encoding="utf-8")
if template.count("__KERNEL_STRING__") != 1 or template.count("__KERNEL_VERSION__") != 1:
    raise SystemExit("AnyKernel template placeholders are missing or duplicated")
output = template.replace(
    "__KERNEL_STRING__", f"Rock {kernel_version} SukiSU + KPM + SUSFS"
).replace("__KERNEL_VERSION__", kernel_version)
output_path.write_text(output, encoding="utf-8")
print(f"Packaging device-specific AnyKernel3 installer for {kernel_version}")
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
import re
import sys
import zipfile

archive_path, image_path = sys.argv[1:]
required = {"anykernel.sh", "Image.gz", "tools/ak3-core.sh"}
with zipfile.ZipFile(archive_path) as archive, open(image_path, "rb") as image:
    corrupt = archive.testzip()
    missing = required - set(archive.namelist())
    if corrupt or missing:
        raise SystemExit(f"Invalid AnyKernel3 ZIP: corrupt={corrupt}, missing={sorted(missing)}")
    installer = archive.read("anykernel.sh").decode("utf-8")
    if (
        "__KERNEL_" in installer
        or not re.search(r"(?m)^BLOCK=boot;$", installer)
        or not re.search(r"(?m)^IS_SLOT_DEVICE=auto;$", installer)
        or "device.name1=rock" not in installer
        or "omap/omap_hsmmc" in installer
        or not re.search(r"(?m)^split_boot;$", installer)
        or not re.search(r"(?m)^flash_boot;$", installer)
    ):
        raise SystemExit("AnyKernel installer does not match the Rock boot-image layout")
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
  printf 'Custom module config: %s\n' "$USE_CUSTOM_CONFIG"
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
