//
//  STSmear.hpp
//  SmeartronicsExtension
//
//  Input all-pass diffuser. A bowed note still has a transient where the hair
//  catches the string; four cascaded Schroeder all-passes spread that transient
//  over tens of milliseconds without colouring the steady-state tone, so what
//  lands on the tape is already a soft swell.
//

#pragma once

#include "STCore.hpp"

namespace smeartronics {

class Diffuser {
public:
    static constexpr int kStages = 4;

    /// Prime-ish delays in milliseconds, chosen so the stages do not line up and
    /// produce a ringing comb.
    static constexpr float kBaseDelaysMs[kStages] = { 13.7f, 21.3f, 31.7f, 47.1f };

    /// Size knob scales all four delays between these limits.
    static constexpr float kMinScale = 0.20f;
    static constexpr float kMaxScale = 1.60f;

    void prepare(double sampleRate) {
        mSampleRate = sampleRate;
        for (int i = 0; i < kStages; ++i) {
            const int maxSamples =
                static_cast<int>(std::ceil(sampleRate * kBaseDelaysMs[i] * kMaxScale * 0.001)) + 8;
            mStages[i].prepare(maxSamples);
            // Slow, mutually-prime modulation rates keep the diffusion from
            // settling into a static comb filter.
            mModulators[i].configure(sampleRate, 0.07f + 0.031f * static_cast<float>(i),
                                     static_cast<float>(i) * 1.3f);
        }
    }

    void reset() {
        for (auto& stage : mStages) stage.clear();
    }

    /// `amount` is the diffuser's own dry/wet (0 = bypass, 1 = fully smeared).
    /// `size` (0..1) scales the all-pass times.
    inline float process(float x, float amount, float size) {
        const float scale = lerp(kMinScale, kMaxScale, std::clamp(size, 0.0f, 1.0f));

        // Deeper all-pass coefficients as the smear increases: a light smear stays
        // transparent, a heavy one genuinely dissolves the attack.
        const float g = lerp(0.45f, 0.72f, std::clamp(amount, 0.0f, 1.0f));

        float v = x;
        for (int i = 0; i < kStages; ++i) {
            const float modSamples = mModulators[i].next() * 0.6f * 0.001f * static_cast<float>(mSampleRate);
            const float delaySamples =
                kBaseDelaysMs[i] * scale * 0.001f * static_cast<float>(mSampleRate) + modSamples;

            const float delayed = mStages[i].read(delaySamples);
            const float feed = v + g * delayed;
            mStages[i].write(feed);
            v = delayed - g * feed;
        }

        return lerp(x, v, std::clamp(amount, 0.0f, 1.0f));
    }

private:
    double mSampleRate = 44100.0;
    FractionalDelay mStages[kStages];
    LFO mModulators[kStages];
};

} // namespace smeartronics
