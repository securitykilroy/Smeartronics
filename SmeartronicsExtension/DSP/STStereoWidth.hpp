//
//  STStereoWidth.hpp
//  SmeartronicsExtension
//
//  Micro-delay stereo splitter. The loop core is mono, so all of the width is
//  manufactured here: two short, slowly-detuned delays of unequal length, then a
//  mid/side stretch. At width 0 both delays are identical and the side signal is
//  empty, so the output collapses to true mono rather than to a phasey near-mono.
//

#pragma once

#include "STCore.hpp"

namespace smeartronics {

class StereoWidener {
public:
    static constexpr float kBaseDelayMs = 1.0f;
    static constexpr float kLeftSpreadMs = 9.0f;
    static constexpr float kRightSpreadMs = 23.0f;
    static constexpr float kDetuneDepthMs = 1.2f;
    static constexpr float kMaxDelayMs = kBaseDelayMs + kRightSpreadMs + kDetuneDepthMs + 4.0f;

    void prepare(double sampleRate) {
        mSampleRate = sampleRate;
        const int maxSamples = static_cast<int>(std::ceil(sampleRate * kMaxDelayMs * 0.001)) + 8;
        mLeft.prepare(maxSamples);
        mRight.prepare(maxSamples);
        // Incommensurate rates so the two sides never re-align.
        mLeftLFO.configure(sampleRate, 0.091f, 0.0f);
        mRightLFO.configure(sampleRate, 0.127f, 2.1f);
    }

    void reset() {
        mLeft.clear();
        mRight.clear();
    }

    inline void process(float mono, float width, float& outL, float& outR) {
        const float w = std::clamp(width, 0.0f, 1.0f);
        const float msToSamples = 0.001f * static_cast<float>(mSampleRate);

        const float detuneL = mLeftLFO.next() * kDetuneDepthMs * w;
        const float detuneR = mRightLFO.next() * kDetuneDepthMs * w;

        const float delayL = (kBaseDelayMs + kLeftSpreadMs * w + detuneL) * msToSamples;
        const float delayR = (kBaseDelayMs + kRightSpreadMs * w + detuneR) * msToSamples;

        mLeft.write(mono);
        mRight.write(mono);

        const float l = mLeft.read(delayL);
        const float r = mRight.read(delayR);

        // Mid/side stretch on top of the micro-delays. Scaled by width so that the
        // control reaches true mono at zero and genuinely wide at one.
        const float mid = 0.5f * (l + r);
        const float side = 0.5f * (l - r) * (1.0f + w * 0.8f);

        outL = mid + side;
        outR = mid - side;
    }

private:
    double mSampleRate = 44100.0;
    FractionalDelay mLeft;
    FractionalDelay mRight;
    LFO mLeftLFO;
    LFO mRightLFO;
};

} // namespace smeartronics
