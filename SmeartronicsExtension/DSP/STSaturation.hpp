//
//  STSaturation.hpp
//  SmeartronicsExtension
//
//  Tape record-head saturation.
//

#pragma once

#include "STCore.hpp"

namespace smeartronics {

/// Small fixed record bias. Driving tanh off-centre adds second harmonic, which
/// is what separates tape warmth from a symmetrical clipper's third-harmonic edge.
constexpr float kTapeBias = 0.08f;

/// tanhf(kTapeBias), as an exact hex float literal.
///
/// Worth being bit-exact rather than merely close: whatever this misses by is a
/// constant DC offset the saturator emits for zero input, and constants injected
/// into a loop running at 95% feedback are the kind of thing that accumulates.
constexpr float kTapeBiasOffset = 0x1.46fb94p-4f;

/// Pre-gain into the nonlinearity. Drive 0..1 maps to 1x..6x.
inline float drivePreGain(float drive) {
    return 1.0f + drive * 5.0f;
}

/// Level compensation for the lower ceiling that drive imposes. Applied to the
/// *playback tap only*, never inside the feedback path: any makeup in the feedback
/// path multiplies the small-signal gain too, and a small-signal gain above 1.0
/// would mean 85% feedback no longer decays. Feedback has to keep meaning feedback.
inline float driveOutputMakeup(float drive) {
    return 1.0f + drive * 1.8f;
}

/// `pre` comes from the smoothed drive parameter, evaluated per sample so that
/// automating Tape Drive glides instead of stepping.
///
/// tanh(pre * x) / pre holds small-signal gain at unity while dropping the ceiling
/// to 1/pre, so the harder you drive, the more the accumulated loop is squashed to
/// make room for the note arriving on top of it.
inline float tapeSaturate(float x, float pre) {
    return (std::tanh(pre * x + kTapeBias) - kTapeBiasOffset) / pre;
}

} // namespace smeartronics
