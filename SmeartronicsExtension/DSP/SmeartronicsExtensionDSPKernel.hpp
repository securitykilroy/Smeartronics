//
//  SmeartronicsExtensionDSPKernel.hpp
//  SmeartronicsExtension
//
//  Created by Ric Messier on 9/11/26.
//

#pragma once

#import <AudioToolbox/AudioToolbox.h>
#import <algorithm>
#import <cmath>
#import <vector>
#import <span>

#import "SmeartronicsExtensionParameterAddresses.h"

#import "STCore.hpp"
#import "STFilters.hpp"
#import "STSaturation.hpp"
#import "STSmear.hpp"
#import "STStereoWidth.hpp"
#import "STTapeLoop.hpp"

/*
 SmeartronicsExtensionDSPKernel

 Signal flow, per sample:

     in L/R ──┬────────────────────────── dry ─────────────────────────┐
              │                                                        │
         sum→mono → Diffuser (smear) ──┬── x Record ──┐                │
                                       │              ▼                │
                                       │   saturate(LP(HP(playback))   │
                                       │             x Feedback        │
                                       │             + new input)      │
                                       │              │                │
                                       │              ▼ DC block       │
                                       │        ┌── tape write ──┐     │
                                       │        │  TapeLoop      │     │
                                       │        └── playback ────┘     │
                                       │              │                │
                                       │       forward │ reverse       │
                                       │              ▼                │
                                       │        StereoWidener ─── wet ─┤
                                       │                               ▼
                                       └────────────────────────── Mix → out
 
 As a non-ObjC class, this is safe to use from render thread.
 */
class SmeartronicsExtensionDSPKernel {
public:
    void initialize(int inputChannelCount, int outputChannelCount, double inSampleRate) {
        mSampleRate = inSampleRate;

        mTape.prepare(inSampleRate);
        mSmear.prepare(inSampleRate);
        mWidener.prepare(inSampleRate);

        mHighPass.setSampleRate(inSampleRate);
        mLowPass.setSampleRate(inSampleRate);
        mDCBlocker.setSampleRate(inSampleRate);

        // Wow is the slow drift of a tape transport; flutter is the faster scrape
        // against the heads. Two flutter rates keep it from sounding like vibrato.
        mWow.configure(inSampleRate, 0.55f, 0.0f);
        mFlutterA.configure(inSampleRate, 6.3f, 1.0f);
        mFlutterB.configure(inSampleRate, 11.7f, 2.4f);

        configureSmoothers();
        resetState();
    }

    void deInitialize() {
        mTape.release();
    }

    // MARK: - Bypass
    bool isBypassed() {
        return mBypassed;
    }

    void setBypass(bool shouldBypass) {
        mBypassed = shouldBypass;
    }

    // MARK: - Parameter Getter / Setter
    void setParameter(AUParameterAddress address, AUValue value) {
        switch (address) {
            case SmeartronicsExtensionParameterAddress::smearAmount:
                mSmearAmountParam = value;
                mSmearAmount.setTarget(value * 0.01f);
                break;
            case SmeartronicsExtensionParameterAddress::smearSize:
                mSmearSizeParam = value;
                mSmearSize.setTarget(value * 0.01f);
                break;
            case SmeartronicsExtensionParameterAddress::loopTime:
                mLoopTimeParam = value;
                // Clamped rather than trusted: nothing stops a host writing outside
                // the advertised range, and the tape buffer is sized for this limit.
                mDelaySamples.setTarget(loopTimeToSamples(value));
                break;
            case SmeartronicsExtensionParameterAddress::loopFeedback:
                mFeedbackParam = value;
                mFeedback.setTarget(value * 0.01f);
                break;
            case SmeartronicsExtensionParameterAddress::recordLevel:
                mRecordLevelParam = value;
                mRecordLevel.setTarget(value * 0.01f);
                break;
            case SmeartronicsExtensionParameterAddress::feedbackHighPass:
                mHighPassParam = value;
                mHighPassHz.setTarget(value);
                break;
            case SmeartronicsExtensionParameterAddress::feedbackLowPass:
                mLowPassParam = value;
                mLowPassHz.setTarget(value);
                break;
            case SmeartronicsExtensionParameterAddress::tapeDrive:
                mDriveParam = value;
                mDrive.setTarget(value * 0.01f);
                break;
            case SmeartronicsExtensionParameterAddress::wowFlutter:
                mWowFlutterParam = value;
                mWowFlutter.setTarget(value * 0.01f);
                break;
            case SmeartronicsExtensionParameterAddress::reverseMix:
                mReverseMixParam = value;
                mReverseMix.setTarget(value * 0.01f);
                break;
            case SmeartronicsExtensionParameterAddress::stereoWidth:
                mWidthParam = value;
                mWidth.setTarget(value * 0.01f);
                break;
            case SmeartronicsExtensionParameterAddress::dryWetMix:
                mMixParam = value;
                mMix.setTarget(value * 0.01f);
                break;
            case SmeartronicsExtensionParameterAddress::outputGain:
                mOutputGainParam = value;
                mOutputGain.setTarget(value);
                break;
            case SmeartronicsExtensionParameterAddress::freezeLoop:
                mFreezeParam = value;
                mFreeze.setTarget(value >= 0.5f ? 1.0f : 0.0f);
                break;
            case SmeartronicsExtensionParameterAddress::clearLoop:
                mClearParam = value;
                // Momentary: fire once on the rising edge so that a host holding the
                // parameter at 1.0 does not wipe the tape continuously.
                if (value >= 0.5f && !mClearArmed) {
                    triggerClear();
                }
                mClearArmed = (value >= 0.5f);
                break;
        }
    }

    AUValue getParameter(AUParameterAddress address) {
        // Return the goal. It is not thread safe to return the ramping value.

        switch (address) {
            case SmeartronicsExtensionParameterAddress::smearAmount:      return mSmearAmountParam;
            case SmeartronicsExtensionParameterAddress::smearSize:        return mSmearSizeParam;
            case SmeartronicsExtensionParameterAddress::loopTime:         return mLoopTimeParam;
            case SmeartronicsExtensionParameterAddress::loopFeedback:     return mFeedbackParam;
            case SmeartronicsExtensionParameterAddress::recordLevel:      return mRecordLevelParam;
            case SmeartronicsExtensionParameterAddress::feedbackHighPass: return mHighPassParam;
            case SmeartronicsExtensionParameterAddress::feedbackLowPass:  return mLowPassParam;
            case SmeartronicsExtensionParameterAddress::tapeDrive:        return mDriveParam;
            case SmeartronicsExtensionParameterAddress::wowFlutter:       return mWowFlutterParam;
            case SmeartronicsExtensionParameterAddress::reverseMix:       return mReverseMixParam;
            case SmeartronicsExtensionParameterAddress::stereoWidth:      return mWidthParam;
            case SmeartronicsExtensionParameterAddress::dryWetMix:        return mMixParam;
            case SmeartronicsExtensionParameterAddress::outputGain:       return mOutputGainParam;
            case SmeartronicsExtensionParameterAddress::freezeLoop:       return mFreezeParam;
            case SmeartronicsExtensionParameterAddress::clearLoop:        return mClearParam;

            default: return 0.f;
        }
    }

    // MARK: - UI Metering
    //
    // Plain floats rather than std::atomic: atomics would delete the kernel's copy
    // constructor and it would stop importing into Swift as a value type. These are
    // naturally-aligned 32-bit scalars written once per render block and read by a
    // 30 Hz UI poll, where a torn read is not a meaningful failure mode.

    /// Position of the playback head within the loop, 0..1.
    float loopPhase() const { return mLoopPhaseReadout; }

    /// Smoothed peak level of the tape playback, for the loop indicator.
    float loopLevel() const { return mLoopLevelReadout; }

    /// Seconds of tape currently in the loop, for the UI readout.
    float currentLoopSeconds() const {
        return (mSampleRate > 0.0) ? static_cast<float>(mDelaySamples.value() / mSampleRate) : 0.0f;
    }

    // MARK: - Max Frames
    AUAudioFrameCount maximumFramesToRender() const {
        return mMaxFramesToRender;
    }

    void setMaximumFramesToRender(const AUAudioFrameCount &maxFrames) {
        mMaxFramesToRender = maxFrames;
    }

    // MARK: - Musical Context
    void setMusicalContextBlock(AUHostMusicalContextBlock contextBlock) {
        mMusicalContextBlock = contextBlock;
    }

    /**
     MARK: - Internal Process
     */
    void process(std::span<float const*> inputBuffers, std::span<float *> outputBuffers, AUEventSampleTime bufferStartTime, AUAudioFrameCount frameCount) {
        if (mBypassed) {
            const size_t channels = std::min(inputBuffers.size(), outputBuffers.size());
            for (size_t channel = 0; channel < channels; ++channel) {
                std::copy_n(inputBuffers[channel], frameCount, outputBuffers[channel]);
            }
            return;
        }

        if (mTape.size() <= 0) {
            for (size_t channel = 0; channel < outputBuffers.size(); ++channel) {
                std::fill_n(outputBuffers[channel], frameCount, 0.0f);
            }
            return;
        }

        // A Clear in progress zeroes the rest of the tape a slice per block, paced
        // in triggerClear() to finish well before the write head stops laying down
        // silence. Done up front so the whole block reads already-wiped tape.
        if (mTape.isWiping()) {
            mTape.wipeSome(static_cast<int>(frameCount) * mWipeSamplesPerFrame);
        }

        const size_t inputChannels = inputBuffers.size();
        const size_t outputChannels = outputBuffers.size();
        const float sampleRateF = static_cast<float>(mSampleRate);

        // Cutoffs are recalculated per block rather than per sample: a tan() and a
        // reciprocal per filter per sample is real cost, and the smoothers make the
        // block-rate steps inaudible.
        mHighPass.setCutoff(mHighPassHz.value());
        mLowPass.setCutoff(mLowPassHz.value());

        for (AUAudioFrameCount frameIndex = 0; frameIndex < frameCount; ++frameIndex) {
            const float inL = inputBuffers[0][frameIndex];
            const float inR = (inputChannels > 1) ? inputBuffers[1][frameIndex] : inL;
            const float mono = 0.5f * (inL + inR);

            // ---- Smoothed controls -------------------------------------------------
            const float smearAmount = mSmearAmount.next();
            const float smearSize   = mSmearSize.next();
            const float feedback    = mFeedback.next();
            const float recordLevel = mRecordLevel.next();
            const float drive       = mDrive.next();
            const float wowAmount   = mWowFlutter.next();
            const float reverseMix  = mReverseMix.next();
            const float width       = mWidth.next();
            const float mix         = mMix.next();
            const float outputGain  = mOutputGain.next();
            const float freeze      = mFreeze.next();
            const float clearFade   = mClearFade.next();
            mHighPassHz.next();
            mLowPassHz.next();

            // Freeze mutes the record head and pins feedback at unity, turning the
            // loop into a pad that sustains while you keep playing over the top.
            // Unity alone is not enough to hold it: see the bypass further down.
            const float effectiveRecord   = recordLevel * (1.0f - freeze);
            const float effectiveFeedback = smeartronics::lerp(feedback, 1.0f, freeze);

            // ---- Input diffuser ----------------------------------------------------
            const float smeared = mSmear.process(mono, smearAmount, smearSize);

            // ---- Tape transport ----------------------------------------------------
            // Capped at two samples of head movement per sample, so the read rate
            // stays within roughly a third to three times normal: a strong, clearly
            // audible tape glide that never turns into aliased noise.
            const float delayTarget = mDelaySamples.nextSlewLimited(kMaxVarispeedSlew);

            // Wow and flutter modulate the read offset only. Because the write head
            // runs at a fixed rate, a moving read offset is a change in playback
            // rate, i.e. genuine pitch wobble rather than amplitude tremolo.
            const float wowSamples =
                wowAmount * sampleRateF *
                (0.0035f * mWow.next() + 0.0006f * mFlutterA.next() + 0.0003f * mFlutterB.next());

            const float readOffset = std::max(4.0f, delayTarget + wowSamples);
            const float playback = mTape.readAt(readOffset);

            // ---- Feedback conditioning --------------------------------------------
            // High-pass first so the low-frequency build-up never reaches the
            // saturator, where it would eat all the headroom and grey everything out.
            float conditioned = mHighPass.processHighPass(playback);
            conditioned = mLowPass.processLowPass(conditioned);

            // The saturator sees the *sum* of the decaying loop and the new note, so
            // a fresh bow stroke is itself what compresses the older layers down.
            const float pre = smeartronics::drivePreGain(drive);
            float toRecord = smeartronics::tapeSaturate(conditioned * effectiveFeedback + smeared * effectiveRecord,
                                                        pre);
            toRecord = mDCBlocker.process(toRecord);

            // Last-resort guard: at >100% feedback the loop is deliberately unstable,
            // and the saturator's ceiling is what holds it. This catches anything the
            // ceiling cannot, without ever engaging in normal use.
            toRecord = std::clamp(toRecord, -4.0f, 4.0f);

            // Frozen, the playback goes straight back to tape. The filters, the
            // biased saturator (small-signal gain ~0.994) and the DC blocker each
            // take a little on every pass, and at unity feedback that still adds
            // up to the pad halving within half a minute. They keep running on
            // the playback regardless, so unfreezing crossfades back into a
            // feedback path whose state is already current.
            toRecord = smeartronics::lerp(toRecord, playback, freeze);

            // While clearing, zeroes are laid down at the write head. After one loop
            // period the tape is genuinely empty, with no memset on the render thread.
            if (mClearSamplesRemaining > 0) {
                toRecord = 0.0f;
                if (--mClearSamplesRemaining == 0) {
                    mClearFade.setTarget(1.0f);

                    // The read head only reaches the silence one loop period after
                    // clearing begins, so the feedback filters are still being fed
                    // the old loop at full level right up to this moment. Left
                    // alone, they ring down into the first samples written after
                    // the wipe, and that ringdown then recirculates for minutes.
                    mHighPass.reset();
                    mLowPass.reset();
                    mDCBlocker.reset();
                }
            }

            mTape.write(smeartronics::undenormal(toRecord));

            // ---- Playback tap ------------------------------------------------------
            const float reverseWindow = std::min(delayTarget,
                                                 smeartronics::TapeLoop::kMaxReverseWindowSeconds * sampleRateF);

            float loopOut = playback;
            if (reverseMix > 1.0e-4f) {
                loopOut = smeartronics::lerp(playback, mTape.readReverse(reverseWindow), reverseMix);
            } else {
                mTape.advanceReverse(reverseWindow);
            }

            // Makeup for the ceiling that drive imposed, applied here rather than in
            // the feedback path so that it cannot turn the loop into a net gain.
            loopOut *= clearFade * smeartronics::driveOutputMakeup(drive);

            // ---- Output stage ------------------------------------------------------
            float wetL = 0.0f;
            float wetR = 0.0f;
            mWidener.process(loopOut, width, wetL, wetR);

            const float dryAmount = 1.0f - mix;
            outputBuffers[0][frameIndex] = (inL * dryAmount + wetL * mix) * outputGain;
            if (outputChannels > 1) {
                outputBuffers[1][frameIndex] = (inR * dryAmount + wetR * mix) * outputGain;
            }

            // ---- Metering ----------------------------------------------------------
            mLoopPhaseCounter += 1.0f;
            if (mLoopPhaseCounter >= delayTarget) mLoopPhaseCounter -= delayTarget;

            const float magnitude = std::fabs(playback);
            if (magnitude > mLoopLevel) {
                mLoopLevel = magnitude;
            } else {
                mLoopLevel += (magnitude - mLoopLevel) * mLevelDecay;
            }
        }

        // One cross-thread write per block rather than per sample.
        mLoopPhaseReadout = (mDelaySamples.value() > 1.0f) ? (mLoopPhaseCounter / mDelaySamples.value()) : 0.0f;
        mLoopLevelReadout = smeartronics::undenormal(mLoopLevel);
    }

    void handleOneEvent(AUEventSampleTime now, AURenderEvent const *event) {
        switch (event->head.eventType) {
            case AURenderEventParameter: {
                handleParameterEvent(now, event->parameter);
                break;
            }

            default:
                break;
        }
    }

    void handleParameterEvent(AUEventSampleTime now, AUParameterEvent const& parameterEvent) {
        setParameter(parameterEvent.parameterAddress, parameterEvent.value);
    }

private:
    void configureSmoothers() {
        // Loop Time gets a deliberately long constant: this smoother *is* the tape
        // transport's inertia, and the audible pitch glide is its output.
        mDelaySamples.configure(mSampleRate, 420.0f);

        mSmearAmount.configure(mSampleRate, 30.0f);
        mSmearSize.configure(mSampleRate, 120.0f);
        mFeedback.configure(mSampleRate, 40.0f);
        mRecordLevel.configure(mSampleRate, 30.0f);
        mHighPassHz.configure(mSampleRate, 40.0f);
        mLowPassHz.configure(mSampleRate, 40.0f);
        mDrive.configure(mSampleRate, 40.0f);
        mWowFlutter.configure(mSampleRate, 80.0f);
        mReverseMix.configure(mSampleRate, 60.0f);
        mWidth.configure(mSampleRate, 60.0f);
        mMix.configure(mSampleRate, 30.0f);
        mOutputGain.configure(mSampleRate, 30.0f);
        mFreeze.configure(mSampleRate, 90.0f);
        mClearFade.configure(mSampleRate, 70.0f);

        mLevelDecay = 1.0f - std::exp(-1.0f / static_cast<float>(mSampleRate * 0.25));
    }

    void resetState() {
        mTape.wipe();
        mSmear.reset();
        mWidener.reset();
        mHighPass.reset();
        mLowPass.reset();
        mDCBlocker.reset();

        // Snap every smoother to the value the host already handed us, so the plugin
        // does not audibly ramp up from zero on the first block.
        mSmearAmount.snap(mSmearAmountParam * 0.01f);
        mSmearSize.snap(mSmearSizeParam * 0.01f);
        mDelaySamples.snap(loopTimeToSamples(mLoopTimeParam));
        mFeedback.snap(mFeedbackParam * 0.01f);
        mRecordLevel.snap(mRecordLevelParam * 0.01f);
        mHighPassHz.snap(mHighPassParam);
        mLowPassHz.snap(mLowPassParam);
        mDrive.snap(mDriveParam * 0.01f);
        mWowFlutter.snap(mWowFlutterParam * 0.01f);
        mReverseMix.snap(mReverseMixParam * 0.01f);
        mWidth.snap(mWidthParam * 0.01f);
        mMix.snap(mMixParam * 0.01f);
        mOutputGain.snap(mOutputGainParam);
        mFreeze.snap(mFreezeParam >= 0.5f ? 1.0f : 0.0f);
        mClearFade.snap(1.0f);

        mHighPass.setCutoff(mHighPassParam);
        mLowPass.setCutoff(mLowPassParam);

        mLoopPhaseCounter = 0.0f;
        mLoopLevel = 0.0f;
        mLoopPhaseReadout = 0.0f;
        mLoopLevelReadout = 0.0f;
        mClearSamplesRemaining = 0;
    }

    /// Whole samples, so that a settled loop reads the tape at an integer offset
    /// where the interpolator returns the stored sample untouched. A fractional
    /// offset would low-pass the loop a little more on every pass.
    float loopTimeToSamples(float seconds) const {
        const double clamped = std::clamp(seconds, 0.05f, smeartronics::TapeLoop::kMaxLoopSeconds);
        return static_cast<float>(std::round(clamped * mSampleRate));
    }

    void triggerClear() {
        // Duck the output quickly, then lay down silence for one full loop period
        // plus a margin so nothing survives to wrap around.
        mClearFade.setTarget(0.0f);
        const float periodSamples = std::max(mDelaySamples.value(), mDelaySamples.target());
        mClearSamplesRemaining = static_cast<int>(periodSamples) + static_cast<int>(mSampleRate * 0.1);

        // Wipe the whole tape at twice the pace needed to finish within that
        // window. Each block wipes its share before rendering, so the wipe is
        // always ahead of schedule and done before new audio is written.
        mTape.beginWipe();
        const int clearSamples = std::max(1, mClearSamplesRemaining);
        mWipeSamplesPerFrame = (2 * mTape.size() + clearSamples - 1) / clearSamples + 1;
    }

public:
    // MARK: Member Variables
    AUHostMusicalContextBlock mMusicalContextBlock;

    double mSampleRate = 44100.0;
    bool mBypassed = false;
    AUAudioFrameCount mMaxFramesToRender = 1024;

    /// Maximum movement of the playback head, in samples per sample.
    static constexpr float kMaxVarispeedSlew = 2.0f;

private:
    // DSP blocks
    smeartronics::TapeLoop mTape;
    smeartronics::Diffuser mSmear;
    smeartronics::StereoWidener mWidener;
    smeartronics::StateVariableFilter mHighPass;
    smeartronics::StateVariableFilter mLowPass;
    smeartronics::DCBlocker mDCBlocker;
    smeartronics::LFO mWow;
    smeartronics::LFO mFlutterA;
    smeartronics::LFO mFlutterB;

    // Smoothed control signals
    smeartronics::Smoother mSmearAmount;
    smeartronics::Smoother mSmearSize;
    smeartronics::Smoother mDelaySamples;
    smeartronics::Smoother mFeedback;
    smeartronics::Smoother mRecordLevel;
    smeartronics::Smoother mHighPassHz;
    smeartronics::Smoother mLowPassHz;
    smeartronics::Smoother mDrive;
    smeartronics::Smoother mWowFlutter;
    smeartronics::Smoother mReverseMix;
    smeartronics::Smoother mWidth;
    smeartronics::Smoother mMix;
    smeartronics::Smoother mOutputGain;
    smeartronics::Smoother mFreeze;
    smeartronics::Smoother mClearFade;

    // Raw parameter values, in the units the host sees.
    float mSmearAmountParam = 35.0f;
    float mSmearSizeParam = 50.0f;
    float mLoopTimeParam = 7.5f;
    float mFeedbackParam = 88.0f;
    float mRecordLevelParam = 70.0f;
    float mHighPassParam = 110.0f;
    float mLowPassParam = 4500.0f;
    float mDriveParam = 45.0f;
    float mWowFlutterParam = 25.0f;
    float mReverseMixParam = 0.0f;
    float mWidthParam = 60.0f;
    float mMixParam = 60.0f;
    float mOutputGainParam = 1.0f;
    float mFreezeParam = 0.0f;
    float mClearParam = 0.0f;

    // Transport state
    bool mClearArmed = false;
    int mClearSamplesRemaining = 0;
    int mWipeSamplesPerFrame = 0;

    // Metering
    float mLoopPhaseCounter = 0.0f;
    float mLoopLevel = 0.0f;
    float mLevelDecay = 0.0001f;
    float mLoopPhaseReadout = 0.0f;
    float mLoopLevelReadout = 0.0f;
};
