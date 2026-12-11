//
//  STFilters.hpp
//  SmeartronicsExtension
//
//  Topology-preserving-transform state variable filter and a DC blocker.
//  These live inside the feedback path, so they are re-evaluated thousands of
//  times on the same signal. A TPT/ZDF structure is used because it stays stable
//  when its cutoff is modulated and does not blow up at extreme feedback.
//

#pragma once

#include "STCore.hpp"

namespace smeartronics {

/// 12 dB/octave state variable filter (Zavalishin TPT form).
/// Produces low and high outputs from one pass; we run one instance as the
/// feedback high-pass and another as the feedback low-pass.
class StateVariableFilter {
public:
    void setSampleRate(double sampleRate) {
        mSampleRate = sampleRate;
        setCutoff(mCutoff);
        reset();
    }

    void reset() {
        mS1 = 0.0f;
        mS2 = 0.0f;
    }

    /// Butterworth response by default (R2 = sqrt(2) = 1/Q).
    void setResonance(float r2) {
        mR2 = std::clamp(r2, 0.05f, 2.0f);
        updateCoefficients();
    }

    void setCutoff(float hz) {
        const float maxHz = static_cast<float>(mSampleRate * 0.49);
        mCutoff = std::clamp(hz, 5.0f, maxHz);
        updateCoefficients();
    }

    inline void process(float x, float& lowOut, float& highOut) {
        const float hp = mH * (x - (mR2 + mG) * mS1 - mS2);
        const float bp = mG * hp + mS1;
        mS1 = undenormal(mG * hp + bp);
        const float lp = mG * bp + mS2;
        mS2 = undenormal(mG * bp + lp);
        lowOut = lp;
        highOut = hp;
    }

    inline float processLowPass(float x) {
        float lo, hi;
        process(x, lo, hi);
        return lo;
    }

    inline float processHighPass(float x) {
        float lo, hi;
        process(x, lo, hi);
        return hi;
    }

private:
    void updateCoefficients() {
        mG = std::tan(static_cast<float>(M_PI) * mCutoff / static_cast<float>(mSampleRate));
        mH = 1.0f / (1.0f + mR2 * mG + mG * mG);
    }

    double mSampleRate = 44100.0;
    float mCutoff = 1000.0f;
    float mR2 = 1.41421356f;
    float mG = 0.0f;
    float mH = 1.0f;
    float mS1 = 0.0f;
    float mS2 = 0.0f;
};

/// Asymmetric tape saturation introduces a DC offset that would otherwise
/// accumulate pass after pass and eventually pin the loop against the ceiling.
class DCBlocker {
public:
    void setSampleRate(double sampleRate) {
        mR = 1.0f - static_cast<float>(2.0 * M_PI * 6.0 / sampleRate);
        reset();
    }

    void reset() {
        mX1 = 0.0f;
        mY1 = 0.0f;
    }

    inline float process(float x) {
        const float y = x - mX1 + mR * mY1;
        mX1 = x;
        mY1 = undenormal(y);
        return mY1;
    }

private:
    float mX1 = 0.0f;
    float mY1 = 0.0f;
    float mR = 0.999f;
};

} // namespace smeartronics
