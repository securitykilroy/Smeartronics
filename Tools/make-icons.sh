#!/bin/bash
#
# Regenerates every app icon in Smeartronics/Assets.xcassets from a single square
# master PNG, using sips. Run it again whenever the artwork changes.
#
#   ./Tools/make-icons.sh [path-to-master.png]
#
# The master should be 1024x1024 or larger. Artwork is used full-bleed: what you
# see in the master is what ships, with no mask, inset or shadow applied.
#
set -euo pipefail

SOURCE="${1:-$HOME/Downloads/SmeartronicsIcon.png}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ASSETS="$ROOT/Smeartronics/Assets.xcassets"

[ -f "$SOURCE" ] || { echo "No such file: $SOURCE" >&2; exit 1; }

WIDTH=$(sips -g pixelWidth "$SOURCE" | awk '/pixelWidth/{print $2}')
HEIGHT=$(sips -g pixelHeight "$SOURCE" | awk '/pixelHeight/{print $2}')
[ "$WIDTH" = "$HEIGHT" ] || echo "warning: master is ${WIDTH}x${HEIGHT}, not square; icons will be distorted" >&2
[ "$WIDTH" -ge 1024 ] || echo "warning: master is only ${WIDTH}px; 1024 or larger is recommended" >&2

echo "Master: $SOURCE (${WIDTH}x${HEIGHT})"

# scale <size> <destination>
scale() {
    sips -z "$1" "$1" "$SOURCE" --out "$2" >/dev/null
}

# ---- macOS: the classic ten-image set -------------------------------------
APPICON="$ASSETS/AppIcon.appiconset"
mkdir -p "$APPICON"
rm -f "$APPICON"/*.png

scale 16   "$APPICON/mac_16.png"
scale 32   "$APPICON/mac_16@2x.png"
scale 32   "$APPICON/mac_32.png"
scale 64   "$APPICON/mac_32@2x.png"
scale 128  "$APPICON/mac_128.png"
scale 256  "$APPICON/mac_128@2x.png"
scale 256  "$APPICON/mac_256.png"
scale 512  "$APPICON/mac_256@2x.png"
scale 512  "$APPICON/mac_512.png"
scale 1024 "$APPICON/mac_512@2x.png"

# ---- iOS / iPadOS: one 1024 master, Xcode derives the rest -----------------
scale 1024 "$APPICON/ios_1024.png"

# ---- visionOS: a three-layer solid image stack ----------------------------
# The artwork goes in the back layer. The middle and front layers are present
# but empty, which is what gives a flat image with no parallax rather than a
# broken icon.
STACK="$ASSETS/AppIcon.solidimagestack"
TRANSPARENT="$(mktemp -t transparent).png"
printf 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR42mNkYAAAAAYAAjhRAAAAAElFTkSuQmCC' \
    | base64 --decode > "$TRANSPARENT"
sips -z 1024 1024 "$TRANSPARENT" --out "$TRANSPARENT" >/dev/null

for LAYER in Back Middle Front; do
    IMAGESET="$STACK/$LAYER.solidimagestacklayer/Content.imageset"
    mkdir -p "$IMAGESET"
    rm -f "$IMAGESET"/*.png
    if [ "$LAYER" = "Back" ]; then
        scale 1024 "$IMAGESET/vision_${LAYER}.png"
    else
        cp "$TRANSPARENT" "$IMAGESET/vision_${LAYER}.png"
    fi
done
rm -f "$TRANSPARENT"

# ---- The app's own large artwork ------------------------------------------
LARGE="$ASSETS/LargeIcon.imageset"
mkdir -p "$LARGE"
rm -f "$LARGE"/*.png
scale 256 "$LARGE/large.png"
scale 512 "$LARGE/large@2x.png"
scale 768 "$LARGE/large@3x.png"

COUNT=$(find "$ASSETS" -name '*.png' | wc -l | tr -d ' ')
echo "Wrote $COUNT PNGs into $(basename "$ASSETS")"
