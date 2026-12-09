//
//  STCore.hpp
//  SmeartronicsExtension
//
//  Shared primitives: denormal control, parameter smoothing, fractional delay.
//

#pragma once

#include <algorithm>
#include <cmath>
#include <limits>
#include <vector>

namespace smeartronics {

/// Feedback loops with very long decay park tiny values in filter and delay state.
/// On Intel those become denormals and cost hundreds of cycles each; flushing them
/// keeps a 110% feedback loop cheap.
inline float undenormal(float x) {
    return (std::fabs(x) < 1.0e-20f) ? 0.0f : x;
}

inline float lerp(float a, float b, float t) {
    return a + (b - a) * t;
}

/// One-pole parameter smoother. Every knob runs through one of these so that
/// automation and mouse drags never produce zipper noise, and so that Loop Time
/// changes arrive as a glide rather than a jump (which is what creates varispeed).
class Smoother {
public:
    void configure(double sampleRate, float timeMs) {
        const double samples = std::max(1.0, sampleRate * static_cast<double>(timeMs) * 0.001);
        mCoeff = 1.0 - std::exp(-1.0 / samples);
    }

    void snap(float v) { mCurrent = v; mTarget = v; }
    void setTarget(float v) { mTarget = v; }

    /// State is kept in double, and lands exactly on the target once within
    /// kSnapDistance. In float, Loop Time (hundreds of thousands of samples, with
    /// a coefficient near 5e-5) stalls once each step falls below half an ulp:
    /// some 150 samples short of the target at 48 kHz and 600 at 96 kHz. The loop
    /// then runs a few milliseconds long, on a fractional read offset that the
    /// interpolator dulls a little more on every pass.
    inline float next() {
        return advance(std::numeric_limits<double>::infinity());
    }

    /// As next(), but the value may not move by more than `maxStep` per sample.
    ///
    /// Used for Loop Time. A one-pole alone answers an instant 12 s to 3 s jump by
    /// moving the read head thousands of samples in the first few milliseconds,
    /// which is a twentyfold playback rate and a burst of aliasing. A real transport
    /// has a maximum acceleration; this is it.
    inline float nextSlewLimited(float maxStep) {
        return advance(static_cast<double>(maxStep));
    }

    float value() const { return static_cast<float>(mCurrent); }
    float target() const { return static_cast<float>(mTarget); }

private:
    static constexpr double kSnapDistance = 1.0e-4;

    inline float advance(double maxStep) {
        const double remaining = mTarget - mCurrent;
        if (std::fabs(remaining) <= kSnapDistance) {
            mCurrent = mTarget;
        } else {
            mCurrent += std::clamp(remaining * mCoeff, -maxStep, maxStep);
        }
        return undenormal(static_cast<float>(mCurrent));
    }

    double mCurrent = 0.0;
    double mTarget = 0.0;
    double mCoeff = 0.01;
};

/// Circular buffer with linear-interpolated reads. Used by the smear allpasses and
/// the stereo widener, where delays are short and modulation is gentle.
class FractionalDelay {
public:
    void prepare(int maxSamples) {
        mSize = std::max(4, maxSamples);
        mBuffer.assign(static_cast<size_t>(mSize), 0.0f);
        mWrite = 0;
    }

    void clear() {
        std::fill(mBuffer.begin(), mBuffer.end(), 0.0f);
        mWrite = 0;
    }

    inline float read(float delaySamples) const {
        const float limit = static_cast<float>(mSize) - 2.0f;
        const float d = std::clamp(delaySamples, 1.0f, limit);
        float pos = static_cast<float>(mWrite) - d;

        // Both bounds have to be re-checked after wrapping, and the index clamped
        // afterwards. Delays are rarely whole numbers of samples: a nominal 1 ms at
        // 48 kHz is 48.000004, so mWrite - d can be a hair below zero, and
        // (-0.000004 + mSize) rounds back up to exactly mSize in single precision.
        // Indexing there is one past the end of the buffer.
        while (pos < 0.0f) pos += static_cast<float>(mSize);
        while (pos >= static_cast<float>(mSize)) pos -= static_cast<float>(mSize);

        int i0 = static_cast<int>(pos);
        if (i0 >= mSize) i0 = 0;
        const float frac = pos - static_cast<float>(i0);
        int i1 = i0 + 1;
        if (i1 >= mSize) i1 -= mSize;

        return mBuffer[static_cast<size_t>(i0)] +
               frac * (mBuffer[static_cast<size_t>(i1)] - mBuffer[static_cast<size_t>(i0)]);
    }

    inline void write(float v) {
        mBuffer[static_cast<size_t>(mWrite)] = undenormal(v);
        if (++mWrite >= mSize) mWrite = 0;
    }

    int size() const { return mSize; }

private:
    std::vector<float> mBuffer;
    int mSize = 0;
    int mWrite = 0;
};

/// Cheap unipolar/bipolar sine LFO used for wow, flutter and width modulation.
class LFO {
public:
    void configure(double sampleRate, float hz, float initialPhase = 0.0f) {
        mIncrement = static_cast<float>(2.0 * M_PI * static_cast<double>(hz) / sampleRate);
        mPhase = initialPhase;
    }

    inline float next() {
        const float v = std::sin(mPhase);
        mPhase += mIncrement;
        if (mPhase > static_cast<float>(2.0 * M_PI)) mPhase -= static_cast<float>(2.0 * M_PI);
        return v;
    }

private:
    float mPhase = 0.0f;
    float mIncrement = 0.0f;
};

} // namespace smeartronics
