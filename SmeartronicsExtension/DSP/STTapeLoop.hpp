//
//  STTapeLoop.hpp
//  SmeartronicsExtension
//
//  The tape.
//
//  A single mono circular buffer with a write head advancing at exactly one
//  sample per sample, and read heads trailing it by a *smoothed* distance. That
//  smoothing is the whole varispeed trick: while Loop Time is moving, the read
//  head's effective rate is no longer 1.0, so everything already on the tape
//  glides in pitch exactly like slowing a transport. When the knob stops, the
//  rate returns to 1.0 and pitch settles, at the new loop length.
//

#pragma once

#include "STCore.hpp"

namespace smeartronics {

class TapeLoop {
public:
    /// Longest loop the user can dial in, plus headroom for the reverse head to
    /// read behind the forward head without running off the end of the buffer.
    static constexpr float kMaxLoopSeconds = 15.0f;
    static constexpr float kBufferSeconds = 24.0f;

    /// Reverse grains longer than this stop reading as "reversed phrase" and start
    /// reading as "nothing happening", so long loops get reversed in segments.
    static constexpr float kMaxReverseWindowSeconds = 4.0f;

    void prepare(double sampleRate) {
        mSampleRate = sampleRate;
        mSize = static_cast<int>(std::ceil(sampleRate * kBufferSeconds)) + 8;
        mBuffer.assign(static_cast<size_t>(mSize), 0.0f);
        mWrite = 0;
        mReverseTime = 0.0f;
        mWipeCursor = 0;
        mWipeRemaining = 0;
    }

    void release() {
        mBuffer.clear();
        mBuffer.shrink_to_fit();
        mSize = 0;
        mWipeCursor = 0;
        mWipeRemaining = 0;
    }

    void wipe() {
        std::fill(mBuffer.begin(), mBuffer.end(), 0.0f);
        mWipeRemaining = 0;
    }

    /// Starts an incremental wipe of the whole buffer, to be carried out by
    /// wipeSome() a block at a time so that no single render call pays for
    /// zeroing all 24 seconds at once.
    ///
    /// The whole buffer has to go, not just one loop period: the reverse heads
    /// read up to two windows behind the write head, and lengthening Loop Time
    /// walks the forward head back into older tape. Either would otherwise
    /// resurrect audio from before a Clear.
    void beginWipe() {
        mWipeRemaining = mSize;
    }

    bool isWiping() const { return mWipeRemaining > 0; }

    /// Zeroes up to `count` more samples of a wipe in progress.
    void wipeSome(int count) {
        while (count > 0 && mWipeRemaining > 0) {
            if (mWipeCursor >= mSize) mWipeCursor = 0;
            const int chunk = std::min({count, mWipeRemaining, mSize - mWipeCursor});
            std::fill_n(mBuffer.begin() + mWipeCursor, chunk, 0.0f);
            mWipeCursor += chunk;
            mWipeRemaining -= chunk;
            count -= chunk;
        }
    }

    int size() const { return mSize; }
    double sampleRate() const { return mSampleRate; }

    /// 4-point Hermite interpolation. Linear interpolation would act as a gentle
    /// low-pass on every single pass through the loop; after fifty passes at high
    /// feedback that compounds into exactly the muddy grey wash we are avoiding.
    inline float readAt(float offsetFromWriteHead) const {
        const float maxOffset = static_cast<float>(mSize) - 4.0f;
        const float offset = std::clamp(offsetFromWriteHead, 1.0f, maxOffset);

        float pos = static_cast<float>(mWrite) - offset;
        while (pos < 0.0f) pos += static_cast<float>(mSize);
        while (pos >= static_cast<float>(mSize)) pos -= static_cast<float>(mSize);

        int i1 = static_cast<int>(pos);
        if (i1 >= mSize) i1 = 0;
        const float f = pos - static_cast<float>(i1);

        int i0 = i1 - 1; if (i0 < 0) i0 += mSize;
        int i2 = i1 + 1; if (i2 >= mSize) i2 -= mSize;
        int i3 = i2 + 1; if (i3 >= mSize) i3 -= mSize;

        const float y0 = mBuffer[static_cast<size_t>(i0)];
        const float y1 = mBuffer[static_cast<size_t>(i1)];
        const float y2 = mBuffer[static_cast<size_t>(i2)];
        const float y3 = mBuffer[static_cast<size_t>(i3)];

        const float c0 = y1;
        const float c1 = 0.5f * (y2 - y0);
        const float c2 = y0 - 2.5f * y1 + 2.0f * y2 - 0.5f * y3;
        const float c3 = 0.5f * (y3 - y0) + 1.5f * (y1 - y2);

        return ((c3 * f + c2) * f + c1) * f + c0;
    }

    /// Two backward-running heads, half a window apart, each faded by an
    /// equal-power sine window so that neither one's wrap point is ever audible.
    ///
    /// A head whose distance behind the write head grows at 2 samples per sample
    /// moves backwards through the material at exactly 1 sample per sample, which
    /// is a reversed playback at original pitch.
    inline float readReverse(float windowSamples) {
        const float window = std::clamp(windowSamples,
                                        0.05f * static_cast<float>(mSampleRate),
                                        kMaxReverseWindowSeconds * static_cast<float>(mSampleRate));

        if (mReverseTime >= window) mReverseTime = 0.0f;

        const float t1 = mReverseTime;
        float t2 = t1 + window * 0.5f;
        if (t2 >= window) t2 -= window;

        const float w1 = std::sin(static_cast<float>(M_PI) * (t1 / window));
        const float w2 = std::sin(static_cast<float>(M_PI) * (t2 / window));

        const float out = w1 * readAt(1.0f + 2.0f * t1) + w2 * readAt(1.0f + 2.0f * t2);

        mReverseTime += 1.0f;
        if (mReverseTime >= window) mReverseTime -= window;

        return out;
    }

    /// Keeps the reverse heads moving while Reverse is turned down, so that dialling
    /// it back up does not drop in at an arbitrary point in the grain.
    inline void advanceReverse(float windowSamples) {
        const float window = std::clamp(windowSamples,
                                        0.05f * static_cast<float>(mSampleRate),
                                        kMaxReverseWindowSeconds * static_cast<float>(mSampleRate));
        mReverseTime += 1.0f;
        if (mReverseTime >= window) mReverseTime -= window;
    }

    inline void write(float v) {
        mBuffer[static_cast<size_t>(mWrite)] = undenormal(v);
        if (++mWrite >= mSize) mWrite = 0;
    }

private:
    std::vector<float> mBuffer;
    double mSampleRate = 44100.0;
    int mSize = 0;
    int mWrite = 0;
    float mReverseTime = 0.0f;
    int mWipeCursor = 0;
    int mWipeRemaining = 0;
};

} // namespace smeartronics
