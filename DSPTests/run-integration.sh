#!/bin/bash
# Exercises AU preset restoration and factory threading without installing the plugin.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

if [ -z "${DEVELOPER_DIR:-}" ] && [ ! -d "$(xcode-select -p 2>/dev/null)/Platforms" ]; then
    for CANDIDATE in /Applications/Xcode.app /Applications/Xcode-beta.app; do
        [ -d "$CANDIDATE" ] && export DEVELOPER_DIR="$CANDIDATE/Contents/Developer" && break
    done
fi

SDK="$(xcrun --sdk macosx --show-sdk-path)"
BUILD="$(mktemp -d)"
trap 'rm -rf "$BUILD"' EXIT
cd "$ROOT"

xcrun swiftc -sdk "$SDK" -target arm64-apple-macos26.0 \
    -cxx-interoperability-mode=default -Xcc -std=c++20 \
    -import-objc-header SmeartronicsExtension/Common/SmeartronicsExtension-Bridging-Header.h \
    -I SmeartronicsExtension/DSP -I SmeartronicsExtension/Parameters -I SmeartronicsExtension/Common/DSP \
    -o "$BUILD/integration-tests" \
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
    SmeartronicsExtension/Common/UI/AudioUnitViewController.swift \
    DSPTests/AudioUnitIntegration/main.swift || exit 1
"$BUILD/integration-tests"
