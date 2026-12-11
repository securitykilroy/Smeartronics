//
//  STStereoWidth.hpp
//  SmeartronicsExtension
//
//  Micro-delay spreader for the wet signal, for any channel count up to
//  kMaxChannels. Each channel runs its own loop, so the wet signal already carries
//  the input's image, panning and all. Width only adds space on top of that: each
//  channel gets a short, slowly-detuned delay of a different length, then the
//  channels are stretched away from their common mid.
//
//  At width 0 every channel gets the same 1 ms delay and no stretch, so the wet
//  image matches the input exactly. A source that is identical on every channel
//  therefore stays identical: mono in, mono out.
//
//  With two channels this is the original stereo widener: same delays, same LFOs,
//  same mid/side stretch.
//

#pragma once

#include <algorithm>
#include <array>

#include "STCore.hpp"

namespace smeartronics {

class Spreader {
public:
    static constexpr int kMaxChannels = 8;

    static constexpr float kBaseDelayMs = 1.0f;
    static constexpr float kDetuneDepthMs = 1.2f;

    /// The first two are the original left/right spreads. The rest continue the
    /// pattern: unequal and not multiples of each other, so no two channels line up.
    static constexpr std::array<float, kMaxChannels> kSpreadMs =
        { 9.0f, 23.0f, 15.0f, 31.0f, 5.0f, 19.0f, 27.0f, 12.0f };
    static constexpr std::array<float, kMaxChannels> kLFOHz =
        { 0.091f, 0.127f, 0.103f, 0.149f, 0.083f, 0.117f, 0.139f, 0.097f };
    static constexpr std::array<float, kMaxChannels> kLFOPhase =
        { 0.0f, 2.1f, 1.1f, 3.4f, 0.6f, 2.7f, 4.3f, 1.7f };

    static constexpr float kMaxDelayMs = kBaseDelayMs + 31.0f + kDetuneDepthMs + 4.0f;

    void prepare(double sampleRate) {
        mSampleRate = sampleRate;
        const int maxSamples = static_cast<int>(std::ceil(sampleRate * kMaxDelayMs * 0.001)) + 8;
        for (int c = 0; c < kMaxChannels; ++c) {
            mDelays[c].prepare(maxSamples);
            // Incommensurate rates so the channels never re-align.
            mLFOs[c].configure(sampleRate, kLFOHz[c], kLFOPhase[c]);
        }
    }

    void reset() {
        for (auto& delay : mDelays) delay.clear();
    }

    /// Spreads `count` wet samples in place. A single channel has nothing to
    /// spread against, so it passes through untouched.
    inline void process(float* wet, int count, float width) {
        if (count < 2) return;
        count = std::min(count, kMaxChannels);

        const float w = std::clamp(width, 0.0f, 1.0f);
        const float msToSamples = 0.001f * static_cast<float>(mSampleRate);

        float mid = 0.0f;
        for (int c = 0; c < count; ++c) {
            const float detune = mLFOs[c].next() * kDetuneDepthMs * w;
            const float delay = (kBaseDelayMs + kSpreadMs[c] * w + detune) * msToSamples;
            mDelays[c].write(wet[c]);
            wet[c] = mDelays[c].read(delay);
            mid += wet[c];
        }
        mid /= static_cast<float>(count);

        // Stretch away from the mid, scaled by width, so that width 0 is
        // the input's own image and width 1 is genuinely wide.
        const float stretch = 1.0f + w * 0.8f;
        for (int c = 0; c < count; ++c) {
            wet[c] = mid + (wet[c] - mid) * stretch;
        }
    }

private:
    double mSampleRate = 44100.0;
    std::array<FractionalDelay, kMaxChannels> mDelays;
    std::array<LFO, kMaxChannels> mLFOs;
};

} // namespace smeartronics
