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

# Renders the WeatherXM WG1200's Muse screens from the production UI in the
# desktop simulator (MUSE_SIM_BOARD=wg1200: 480x480, square corners), as PNGs
# for a release:
#   OUT_DIR/wg1200_<screen>.png      one 480x480 picture per screen
#   OUT_DIR/wg1200_preview_sheet.png all of them on one sheet, labelled
# Each picture is checked: 480x480 and not blank. Needs the built simulator and
# Python 3 with Pillow (python3 -m pip install Pillow); no display.
#   cmake -S esp32/simulator -B esp32/simulator/build -G Ninja && cmake --build esp32/simulator/build
#   esp32/tools/render_wg1200_screens.sh /tmp/wg1200-screens
# MUSE_SIM names another simulator binary. These are the UI's own pixels, not
# the panel's: the firmware's drivers, backlight and touch are not involved.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SIM=${MUSE_SIM:-$ROOT/simulator/build/muse_simulator}
OUT=${1:?usage: render_wg1200_screens.sh OUT_DIR}
PYTHON=${PYTHON:-python3}
[ -x "$SIM" ] || { echo "Error: simulator not found at $SIM (build esp32/simulator, or set MUSE_SIM)" >&2; exit 1; }
"$PYTHON" -c 'import PIL' 2>/dev/null || { echo "Error: $PYTHON has no Pillow (python3 -m pip install Pillow)" >&2; exit 1; }
mkdir -p "$OUT"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

BASE='face=idle
caption=
wifi=connected
ble=connected
paired=true
battery=-1
usb=true
clock=10:09
'
NAMES=()
# shot NAME EXTRA: BASE and then EXTRA's scenario lines, 900 ms later.
shot() {
    printf '%s%s\nadvance=900\n' "$BASE" "$2" > "$WORK/$1.txt"
    if ! MUSE_SIM_BOARD=wg1200 SDL_VIDEODRIVER=dummy SDL_AUDIODRIVER=dummy "$SIM" --headless \
        --scenario "$WORK/$1.txt" --screenshot "$WORK/wg1200_$1.ppm" > "$WORK/$1.log" 2>&1; then
        echo "Error: the simulator failed on $1:" >&2
        cat "$WORK/$1.log" >&2
        exit 1
    fi
    NAMES+=("$1")
}

shot home ""
# Not set up: no device token, "Open Muse app" and the gadget's Bluetooth name.
shot home_unpaired "paired=false
ble=advertising
call=unavailable
ble_name=MuseGadget-WG1200-000001"
shot listening "ring=true
face=listening
level=0.78"
shot thinking "face=thinking
progress=0.42"
shot caption "face=speaking
caption=Light rain until 14:00, then clearing. 18 degrees and a north-west breeze."
shot status "page=status"
shot settings "page=settings"
shot settings_display "page=settings/display"
shot settings_about "page=settings/about"

"$PYTHON" - "$WORK" "$OUT" "${NAMES[@]}" << 'PY'
import sys
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

work, out, names = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3:]
SIZE = 480
shots = []
for name in names:
    img = Image.open(work / f"wg1200_{name}.ppm").convert("RGB")
    if img.size != (SIZE, SIZE):
        sys.exit(f"Error: wg1200_{name}: {img.size[0]}x{img.size[1]}, not {SIZE}x{SIZE}")
    colours = img.getcolors(SIZE * SIZE) or []
    lit = sum(n for n, (r, g, b) in colours if r + g + b > 96)
    if len(colours) < 8 or lit < 200:
        sys.exit(f"Error: wg1200_{name} is blank ({len(colours)} colours, {lit} lit pixels)")
    img.save(out / f"wg1200_{name}.png", optimize=True)
    shots.append((name, img))
    print(f"wg1200_{name}.png  {SIZE}x{SIZE}  {len(colours)} colours  {lit} lit pixels")

# The sheet: the screens in rows, each under its name.
COLS, GAP, LABEL = 3, 16, 28
rows = -(-len(shots) // COLS)
sheet = Image.new("RGB", (COLS * SIZE + (COLS + 1) * GAP, rows * (SIZE + LABEL) + (rows + 1) * GAP), (24, 24, 28))
draw = ImageDraw.Draw(sheet)
try:
    font = ImageFont.load_default(size=20)
except TypeError:           # Pillow before 10.1: its small built-in font
    font = ImageFont.load_default()
for i, (name, img) in enumerate(shots):
    x = GAP + (i % COLS) * (SIZE + GAP)
    y = GAP + (i // COLS) * (SIZE + LABEL + GAP)
    draw.text((x + 2, y), name.replace("_", " "), fill=(214, 214, 220), font=font)
    sheet.paste(img, (x, y + LABEL))
sheet.save(out / "wg1200_preview_sheet.png", optimize=True)
print(f"wg1200_preview_sheet.png  {sheet.size[0]}x{sheet.size[1]}  {len(shots)} screens")
PY
