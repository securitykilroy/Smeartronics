#!/bin/bash
#
# Renders the plugin panel and the containing app's window offscreen as PNGs, so a
# layout change can be looked at without opening a DAW.
#
#   ./Tools/render-ui.sh [output-directory]
#
# The panel is rendered at its preferred size and at several deliberately awkward
# shapes, because the panel reflows and the interesting bugs are at the boundaries.
#
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:-$ROOT/build/ui-preview}"
mkdir -p "$OUT"

if [ -z "${DEVELOPER_DIR:-}" ] && [ ! -d "$(xcode-select -p 2>/dev/null)/Platforms" ]; then
    for CANDIDATE in /Applications/Xcode.app /Applications/Xcode-beta.app; do
        [ -d "$CANDIDATE" ] && export DEVELOPER_DIR="$CANDIDATE/Contents/Developer" && break
    done
fi

SDK="$(xcrun --sdk macosx --show-sdk-path)"
BUILD="$(mktemp -d)"
trap 'rm -rf "$BUILD"' EXIT
cd "$ROOT"

echo "Rendering the plugin panel…"
xcrun swiftc -sdk "$SDK" -target arm64-apple-macos26.0 \
    -cxx-interoperability-mode=default -Xcc -std=c++20 \
    -import-objc-header SmeartronicsExtension/Common/SmeartronicsExtension-Bridging-Header.h \
    -I SmeartronicsExtension/DSP -I SmeartronicsExtension/Parameters -I SmeartronicsExtension/Common/DSP \
    -o "$BUILD/renderpanel" \
    SmeartronicsExtension/Common/UI/ObservableAUParameter.swift \
    SmeartronicsExtension/Common/Parameters/ParameterSpecBase.swift \
    SmeartronicsExtension/Common/Utility/String+Utils.swift \
    SmeartronicsExtension/Common/Utility/CrossPlatform.swift \
    "SmeartronicsExtension/Common/Audio Unit/SmeartronicsExtensionAudioUnit.swift" \
    SmeartronicsExtension/Parameters/Parameters.swift \
    SmeartronicsExtension/Parameters/FactoryPresets.swift \
    SmeartronicsExtension/UI/Theme.swift \
    SmeartronicsExtension/UI/ControlInfo.swift \
    SmeartronicsExtension/UI/Knob.swift \
    SmeartronicsExtension/UI/LoopIndicator.swift \
    SmeartronicsExtension/UI/SectionGraphics.swift \
    SmeartronicsExtension/UI/SmeartronicsExtensionMainView.swift \
    Tools/UIPreview/Panel/main.swift || exit 1
"$BUILD/renderpanel" "$OUT" || exit 1

echo "Rendering the containing app window…"
xcrun swiftc -sdk "$SDK" -target arm64-apple-macos26.0 -o "$BUILD/renderhost" \
    Smeartronics/ContentView.swift Smeartronics/ValidationView.swift \
    Smeartronics/Model/AudioUnitHostModel.swift Smeartronics/Model/AudioUnitViewModel.swift \
    Smeartronics/Common/Audio/SimplePlayEngine.swift Smeartronics/Common/MIDI/MIDIManager.swift \
    Smeartronics/Common/String/StringHelpers.swift Smeartronics/Common/TypeAliases.swift \
    Smeartronics/Common/UI/ViewControllerRepresentable.swift \
    Tools/UIPreview/HostWindow/main.swift || exit 1
# SimplePlayEngine loads this from Bundle.main, which for a command-line build is
# whatever directory the executable sits in.
cp Smeartronics/Common/Audio/Synth.aif "$BUILD/"
"$BUILD/renderhost" "$OUT" || exit 1

echo
echo "PNGs written to $OUT"
echo "Note: ProgressView renders as a placeholder glyph offscreen; it spins in the real app."
