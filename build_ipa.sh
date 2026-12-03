#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
SRC_IPA="${1:-${ROOT_DIR}/闲鱼 - 上闲鱼赚一笔_7.29.30.ipa}"
if [ ! -f "${SRC_IPA}" ]; then
  echo "Error: source IPA not found at ${SRC_IPA}" >&2
  echo "Usage: bash build_ipa.sh [/path/to/decrypted_xianyu.ipa]" >&2
  exit 1
fi
BUILD_DIR="${ROOT_DIR}/build"
WORK_PAYLOAD="${BUILD_DIR}/work"
OUT_DIR="${ROOT_DIR}/dist"
OUT_IPA="${OUT_DIR}/闲鱼_7.29.30_iPadOS台前调度_无广告.ipa"
DYLIB_PATH="${BUILD_DIR}/libXianyuPad.dylib"

echo "=== 1. Compiling libXianyuPad.dylib (arm64) ==="
rm -rf "${BUILD_DIR}"
mkdir -p "${BUILD_DIR}" "${WORK_PAYLOAD}" "${OUT_DIR}"

IOS_SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
xcrun --sdk iphoneos clang \
  -arch arm64 \
  -isysroot "${IOS_SDK}" \
  -miphoneos-version-min=15.0 \
  -dynamiclib \
  -fobjc-arc \
  -O2 -Wall -Wextra \
  -install_name "@rpath/libXianyuPad.dylib" \
  -framework UIKit \
  -framework Foundation \
  -framework QuartzCore \
  -framework CoreGraphics \
  "${ROOT_DIR}/Tweak/TweakMain.m" \
  "${ROOT_DIR}/Tweak/StageManagerLayout.m" \
  "${ROOT_DIR}/Tweak/AdBlocker.m" \
  -o "${DYLIB_PATH}"

echo "=== 2. Extracting source IPA ==="
unzip -q "${SRC_IPA}" "Payload/*" -d "${WORK_PAYLOAD}"

echo "=== 3. Patching Info.plist, injecting dylib, and signing ==="
python3 "${ROOT_DIR}/scripts/patch_ipa.py" "${WORK_PAYLOAD}/Payload/Runner.app" "${DYLIB_PATH}"

echo "=== 4. Repackaging IPA (UTF-8 filenames + UNIX permissions + symlinks preserved) ==="
rm -f "${OUT_IPA}"
python3 - "${WORK_PAYLOAD}" "${OUT_IPA}" <<'PY'
import os, shutil, stat, sys, zipfile

work_dir, out_ipa = sys.argv[1], sys.argv[2]
payload_dir = os.path.join(work_dir, "Payload")

def add_entry(zf, full, rel, st):
    zi = zipfile.ZipInfo(rel)
    zi.create_system = 3
    zi.external_attr = (st.st_mode & 0xffff) << 16
    if not rel.isascii():
        zi.flag_bits |= 0x800
    if stat.S_ISLNK(st.st_mode):
        zi.compress_type = zipfile.ZIP_STORED
        zf.writestr(zi, os.readlink(full).encode("utf-8"))
    else:
        zi.compress_type = zipfile.ZIP_DEFLATED
        with open(full, "rb") as src, zf.open(zi, "w") as dst:
            shutil.copyfileobj(src, dst, length=1024 * 1024)

with zipfile.ZipFile(out_ipa, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
    for root, dirs, files in os.walk(payload_dir, followlinks=False):
        dirs.sort()
        files.sort()
        # Handle symlinked directories as symlink entries instead of descending
        keep_dirs = []
        for dn in dirs:
            dfull = os.path.join(root, dn)
            dst_st = os.lstat(dfull)
            if stat.S_ISLNK(dst_st.st_mode):
                add_entry(zf, dfull, os.path.relpath(dfull, work_dir), dst_st)
            else:
                keep_dirs.append(dn)
        dirs[:] = keep_dirs
        for fn in files:
            full = os.path.join(root, fn)
            add_entry(zf, full, os.path.relpath(full, work_dir), os.lstat(full))
PY

echo "=== 5. Done: ${OUT_IPA} ==="
ls -lh "${OUT_IPA}"
