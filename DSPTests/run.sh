#!/bin/bash
# Builds and runs the offline DSP checks at several sample rates and block sizes,
# with and without AddressSanitizer.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$(mktemp -d)"
trap 'rm -rf "$BUILD"' EXIT

if [ -z "${DEVELOPER_DIR:-}" ] && [ ! -d "$(xcode-select -p 2>/dev/null)/Platforms" ]; then
    for CANDIDATE in /Applications/Xcode.app /Applications/Xcode-beta.app; do
        [ -d "$CANDIDATE" ] && export DEVELOPER_DIR="$CANDIDATE/Contents/Developer" && break
    done
fi

SDK="$(xcrun --sdk macosx --show-sdk-path)"

compile() {
    xcrun clang++ -std=c++20 -isysroot "$SDK" "$@" \
        -I"$ROOT/SmeartronicsExtension/DSP" \
        -I"$ROOT/SmeartronicsExtension/Parameters" \
        -framework Foundation -framework AudioToolbox \
        "$ROOT/DSPTests/KernelTests.mm"
}

STATUS=0

echo "=== optimised build ==="
compile -O2 -o "$BUILD/tests" || exit 1
for RATE in 44100 48000 96000; do
    "$BUILD/tests" "$RATE" 512 || STATUS=1
done
# An unusual block size shakes out anything that assumed a fixed buffer length.
"$BUILD/tests" 48000 129 || STATUS=1

echo "=== AddressSanitizer build ==="
compile -O1 -g -fsanitize=address,undefined -fno-omit-frame-pointer -o "$BUILD/tests-asan" || exit 1
"$BUILD/tests-asan" 48000 512 || STATUS=1

echo "=== ThreadSanitizer control/render checks ==="
compile -O1 -g -fsanitize=thread -o "$BUILD/tests-tsan" || exit 1
"$BUILD/tests-tsan" 48000 512 --concurrency-only || STATUS=1

[ $STATUS -eq 0 ] && echo "All DSP checks passed." || echo "DSP checks FAILED."
exit $STATUS
