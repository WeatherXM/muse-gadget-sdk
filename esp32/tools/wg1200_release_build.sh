#!/bin/bash
# Copyright (c) Meta Platforms, Inc. and affiliates.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

# Builds the WeatherXM WG1200's Muse firmware for a release and packages it,
# with ESP-IDF v6.0.3 active:
#   tools/wg1200_release_build.sh VERSION OUT_DIR
#
# OUT_DIR/release/, the files of the release:
#   muse-gadget-wg1200-VERSION-unsigned.bin        the app with no signature: what
#       WeatherXM signs with its RSA-3072 key for retail (Secure Boot V2) units.
#       It does not start as it is: the app's startup stops without a signature.
#   muse-gadget-wg1200-VERSION-devkey-signed.bin   the same app signed with the
#       repository's shared development key (dev_signing_key.pem, public): what
#       an unfused development unit boots. No retail unit accepts it.
#   partition-table.bin, otadata_ota1.bin          the dual-boot table (0xC000)
#       and the boot selector for ota_1 (0x13000), as wg1200_dualboot.sh writes.
#   BUILD_INFO.txt, SHA256SUMS.txt
# OUT_DIR/qemu/, for tools/qemu_wg1200_boot.py only (never for a unit):
#   bootloader.bin, partition-table.bin, muse-gadget.bin   the release build
#   muse-gadget-qemu.bin, bootloader-qemu.bin   the same source built for the
#       emulator (devices/sdkconfig.muse-wxm-wg1200-qemu); WG1200_QEMU_BUILD=0
#       skips it.
#
# No SDK token goes into a release image: the build stops if one is set in the
# environment or the build directory, or shows up in an image. A unit gets its
# token over USB serial after flashing (>sdk_token=mgst_...).
set -euo pipefail
VERSION=${1:?usage: wg1200_release_build.sh VERSION OUT_DIR}
OUT=${2:?usage: wg1200_release_build.sh VERSION OUT_DIR}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
[[ $VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z.-]+)?$ ]] ||
    { echo "Error: VERSION '$VERSION' is not MAJOR.MINOR.PATCH[-suffix]" >&2; exit 2; }
mkdir -p "$OUT"
OUT=$(cd "$OUT" && pwd)
cd "$ROOT"
BOOT="python3 $ROOT/tools/qemu_wg1200_boot.py"
B=$(tools/muse/board.sh dir wg1200)
BQ=$B-qemu
DEFAULTS="sdkconfig.defaults;devices/sdkconfig.muse;devices/sdkconfig.muse-wxm-wg1200"

# An SDK token anywhere it could reach the image: stop before building.
for name in $(compgen -e); do
    case $name in
        *SDK_TOKEN*) [ -z "${!name}" ] || { echo "Error: $name is set; a release image carries no SDK token." >&2; exit 1; } ;;
    esac
done
no_token_in_config() {   # the build directory's sdkconfig, when it has one
    [ -f "$1/sdkconfig" ] || return 0
    if ! grep -qx 'CONFIG_GADGET_SDK_TOKEN=""' "$1/sdkconfig"; then
        echo "Error: $1/sdkconfig sets CONFIG_GADGET_SDK_TOKEN; a release image carries no SDK token. Clear it or remove the build directory." >&2
        exit 1
    fi
}
no_token_in_image() {
    python3 - "$@" << 'PY'
import re, sys
for path in sys.argv[1:]:
    if re.search(rb"mgst_[0-9A-Za-z_-]{8,}", open(path, "rb").read()):
        sys.exit(f"Error: {path} holds an SDK token (mgst_...); not packaged.")
PY
}
no_token_in_config "$B"
no_token_in_config "$BQ"

echo "== Building the WG1200 release image ($B)"
if ! tools/muse/board.sh build wg1200; then
    tail -80 "$B/muse_build.log" >&2 || true
    exit 1
fi
no_token_in_config "$B"
[ -f "$B/sdkconfig" ] || { echo "Error: no $B/sdkconfig after the build" >&2; exit 1; }
for f in muse-gadget.bin muse-gadget-unsigned.bin bootloader/bootloader.bin partition_table/partition-table.bin; do
    [ -s "$B/$f" ] || { echo "Error: the build left no $B/$f" >&2; exit 1; }
done
no_token_in_image "$B/muse-gadget.bin" "$B/muse-gadget-unsigned.bin"

rm -rf "$OUT/release" "$OUT/qemu"
mkdir -p "$OUT/release" "$OUT/qemu"
UNSIGNED=muse-gadget-wg1200-$VERSION-unsigned.bin
DEVKEY=muse-gadget-wg1200-$VERSION-devkey-signed.bin
cp "$B/muse-gadget-unsigned.bin" "$OUT/release/$UNSIGNED"
cp "$B/muse-gadget.bin" "$OUT/release/$DEVKEY"
cp "$B/partition_table/partition-table.bin" "$OUT/release/partition-table.bin"
$BOOT --write-otadata "$OUT/release/otadata_ota1.bin"

# The names say what the files are: check it.
unsigned_info=$($BOOT --inspect "$OUT/release/$UNSIGNED")
devkey_info=$($BOOT --inspect "$OUT/release/$DEVKEY")
case $unsigned_info in *" signed=no "*) ;; *) echo "Error: $UNSIGNED carries a signature: $unsigned_info" >&2; exit 1 ;; esac
case $devkey_info in *" signed=yes "*) ;; *) echo "Error: $DEVKEY carries no signature: $devkey_info" >&2; exit 1 ;; esac
# The signed image is the unsigned one and its signature sector, nothing else.
size=$(wc -c < "$OUT/release/$UNSIGNED" | tr -d ' ')
cmp -n "$size" "$OUT/release/$UNSIGNED" "$OUT/release/$DEVKEY" ||
    { echo "Error: $DEVKEY is not $UNSIGNED with a signature appended" >&2; exit 1; }
# Both fit ota_1 (4 MB at 0x820000): a longer image would reach nvs_key.
for f in "$UNSIGNED" "$DEVKEY"; do
    [ "$(wc -c < "$OUT/release/$f" | tr -d ' ')" -le $((0x400000)) ] ||
        { echo "Error: $f does not fit ota_1 (4 MB)" >&2; exit 1; }
done
# The table is the dual-boot one and the selector picks ota_1: composing the
# unit's flash checks both, and every file's room.
$BOOT --bootloader "$B/bootloader/bootloader.bin" --partition-table "$OUT/release/partition-table.bin" \
    --app "$OUT/release/$DEVKEY" --otadata "$OUT/release/otadata_ota1.bin" \
    --compose-only --flash-out "$OUT/qemu/.flash.bin" > /dev/null
rm -f "$OUT/qemu/.flash.bin"

cp "$B/bootloader/bootloader.bin" "$OUT/qemu/bootloader.bin"
cp "$B/partition_table/partition-table.bin" "$OUT/qemu/partition-table.bin"
cp "$B/muse-gadget.bin" "$OUT/qemu/muse-gadget.bin"

if [ "${WG1200_QEMU_BUILD:-1}" != 0 ]; then
    echo "== Building the WG1200 image for QEMU ($BQ)"
    # As board.sh: each build resolves its components from a clean state.
    rm -rf managed_components dependencies.lock
    mkdir -p "$BQ"
    if ! idf.py -B "$BQ" -DIDF_TARGET=esp32s3 -DSDKCONFIG="$BQ/sdkconfig" \
        -DSDKCONFIG_DEFAULTS="$DEFAULTS;devices/sdkconfig.muse-wxm-wg1200-qemu" build > "$BQ/muse_build.log" 2>&1; then
        tail -80 "$BQ/muse_build.log" >&2
        exit 1
    fi
    rm -rf managed_components dependencies.lock
    no_token_in_config "$BQ"
    grep -qx 'CONFIG_ESPTOOLPY_FLASHMODE_DIO=y' "$BQ/sdkconfig" ||
        { echo "Error: $BQ/sdkconfig is not the QEMU configuration (DIO flash)" >&2; exit 1; }
    no_token_in_image "$BQ/muse-gadget.bin"
    cp "$BQ/muse-gadget.bin" "$OUT/qemu/muse-gadget-qemu.bin"
    cp "$BQ/bootloader/bootloader.bin" "$OUT/qemu/bootloader-qemu.bin"
fi

{
    echo "release: wg1200-v$VERSION"
    echo "commit: $(git -C "$ROOT" rev-parse HEAD 2>/dev/null || echo unknown)"
    echo "$UNSIGNED: $unsigned_info"
    echo "$DEVKEY: $devkey_info"
    echo "sdk token compiled in: no"
    echo "flash: partition-table.bin 0x00C000, otadata_ota1.bin 0x013000, app 0x820000 (ota_1)"
} > "$OUT/release/BUILD_INFO.txt"
(cd "$OUT/release" && if command -v sha256sum > /dev/null; then sha256sum -- *.bin BUILD_INFO.txt; else shasum -a 256 -- *.bin BUILD_INFO.txt; fi > SHA256SUMS.txt)
echo "== Release files in $OUT/release"
cat "$OUT/release/BUILD_INFO.txt"
cat "$OUT/release/SHA256SUMS.txt"
