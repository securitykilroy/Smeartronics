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
#import <array>
#import <vector>
#import <span>
#include <atomic>
#include <bit>
#include <memory>
#include <cstdint>

#import "SmeartronicsExtensionParameterAddresses.h"

#import "STCore.hpp"
#import "STFilters.hpp"
#import "STSaturation.hpp"
#import "STSmear.hpp"
#import "STStereoWidth.hpp"
#import "STTapeLoop.hpp"

/*
 SmeartronicsExtensionDSPKernel

 Signal flow, per sample, for each channel (LFE excepted):

     in[c] ──┬──────────────────────────── dry ────────────────────────┐
             │                                                         │
       Diffuser (smear) ──┬── x Record ──┐                             │
                          │              ▼                             │
                          │   saturate(LP(HP(playback))                │
                          │             x Feedback                     │
                          │             + new input)                   │
                          │              │                             │
                          │              ▼ DC block                    │
                          │        ┌── tape write ──┐                  │
                          │        │  TapeLoop[c]   │                  │
                          │        └── playback ────┘                  │
                          │              │                             │
                          │       forward │ reverse                    │
                          │              ▼                             │
                          │     Spreader (all channels) ─── wet ───────┤
                          │                                            ▼
                          └──────────────────────────────────── Mix → out[c]

 Every channel runs its own loop, so whatever image the input has (panning,
 automation, surround placement) carries through into the loop. The transport is
 shared: loop time, wow and flutter, feedback, freeze and clear are computed once
 per sample and applied to every channel, so the channels stay in lockstep and
 the image cannot drift. The LFE channel, if the host names one, bypasses the
 loop entirely.

 As a non-ObjC class, this is safe to use from render thread.
 */
class SmeartronicsExtensionDSPKernel {
public:
    static constexpr int kMaxChannels = smeartronics::Spreader::kMaxChannels;

    /// For Swift, which does not import the constant.
    int maxChannels() const { return kMaxChannels; }

    /// What each output speaker is, so a mono or stereo input can be spread
    /// over a surround layout. Only used when there are more outputs than inputs.
    enum SpeakerRole : int {
        kFrontLeft = 0, kFrontRight, kFrontCenter, kLFE,
        kLeft,      // any other left-side speaker: surrounds, rears, wides, heights
        kRight,
        kCenter,    // any other centred speaker: centre surround, top centre
    };

    /// Set before initialize() for each output channel. Channels never set fall
    /// back to the usual order for their count (L R C LFE Ls Rs Rls Rrs).
    void setOutputRole(int channel, int role) {
        if (channel < 0 || channel >= kMaxChannels || role < kFrontLeft || role > kCenter) return;
        mRoles[static_cast<size_t>(channel)] = role;
        mRoleSet[static_cast<size_t>(channel)] = true;
    }

    /// Mono or stereo in, 1..8 out, or any matching count. The rest the kernel
    /// cannot render.
    static bool supportsChannels(int inputs, int outputs) {
        if (inputs < 1 || outputs < 1 || inputs > kMaxChannels || outputs > kMaxChannels) return false;
        return inputs == outputs || (inputs <= 2 && outputs > inputs);
    }

    /// `lfeChannel` is the index of the LFE channel in the host's layout, or -1
    /// if there is none. It passes through without entering the loop.
    void initialize(int inputChannelCount, int outputChannelCount, double inSampleRate, int lfeChannel = -1) {
        mSampleRate = inSampleRate;

        if (!supportsChannels(inputChannelCount, outputChannelCount)) {
            // Fall back to the channels both sides share, one loop each.
            inputChannelCount = outputChannelCount =
                std::clamp(std::min(inputChannelCount, outputChannelCount), 0, kMaxChannels);
        }
        mInputCount = inputChannelCount;
        mChannelCount = outputChannelCount;
        if (mInputCount < mChannelCount && lfeChannel < 0) {
            for (int c = 0; c < mChannelCount; ++c) {
                if (roleOf(c) == kLFE) { lfeChannel = c; break; }
            }
        }
        mLFEChannel = (lfeChannel >= 0 && lfeChannel < mChannelCount && mChannelCount > 1) ? lfeChannel : -1;
        buildRoutes();

        // One loop per channel that is not the LFE. Allocated here, never on the
        // render thread.
        mLoops.clear();
        mLoops.resize(static_cast<size_t>(mChannelCount - (mLFEChannel >= 0 ? 1 : 0)));
        for (int c = 0, loop = 0; c < mChannelCount; ++c) {
            if (c == mLFEChannel) continue;
            ChannelLoop& l = mLoops[static_cast<size_t>(loop)];
            l.channel = c;
            l.tape.prepare(inSampleRate);
            l.smear.prepare(inSampleRate);
            l.highPass.setSampleRate(inSampleRate);
            l.lowPass.setSampleRate(inSampleRate);
            l.dcBlocker.setSampleRate(inSampleRate);
            ++loop;
        }

        mSpreader.prepare(inSampleRate);

        // Wow is the slow drift of a tape transport; flutter is the faster scrape
        // against the heads. Two flutter rates keep it from sounding like vibrato.
        mWow.configure(inSampleRate, 0.55f, 0.0f);
        mFlutterA.configure(inSampleRate, 6.3f, 1.0f);
        mFlutterB.configure(inSampleRate, 11.7f, 2.4f);

        configureSmoothers();
        consumePendingParameters();
        resetState();
    }

    void deInitialize() {
        for (auto& loop : mLoops) loop.tape.release();
    }

    // MARK: - Channel routing

    /// Where each output channel's loop and dry signal come from. Matching
    /// counts route each input straight to its own output. Upmixing feeds every
    /// loop from the input on its side (both, halved, for centred speakers) so
    /// the wet signal fills the room, while the dry signal stays where a
    /// mono or stereo source would sit: the front pair, or the centre for mono.
    struct Route {
        int sourceA = 0, sourceB = 0;
        float feedA = 0.0f, feedB = 0.0f;
        float dryA = 0.0f, dryB = 0.0f;
    };

    int roleOf(int channel) const {
        if (mRoleSet[static_cast<size_t>(channel)]) return mRoles[static_cast<size_t>(channel)];
        static constexpr int kDefaults[kMaxChannels + 1][kMaxChannels] = {
            {},
            {kFrontCenter},
            {kFrontLeft, kFrontRight},
            {kFrontLeft, kFrontRight, kFrontCenter},
            {kFrontLeft, kFrontRight, kLeft, kRight},
            {kFrontLeft, kFrontRight, kFrontCenter, kLeft, kRight},
            {kFrontLeft, kFrontRight, kFrontCenter, kLFE, kLeft, kRight},
            {kFrontLeft, kFrontRight, kFrontCenter, kLFE, kLeft, kRight, kCenter},
            {kFrontLeft, kFrontRight, kFrontCenter, kLFE, kLeft, kRight, kLeft, kRight},
        };
        return kDefaults[mChannelCount][channel];
    }

    void buildRoutes() {
        mRoutes = {};
        if (mInputCount == mChannelCount) {
            for (int c = 0; c < mChannelCount; ++c) {
                Route& r = mRoutes[static_cast<size_t>(c)];
                r.sourceA = r.sourceB = c;
                r.feedA = (c == mLFEChannel) ? 0.0f : 1.0f;
                r.dryA = 1.0f;
            }
            return;
        }

        const bool stereo = mInputCount == 2;
        bool hasFrontCenter = false;
        for (int c = 0; c < mChannelCount; ++c) hasFrontCenter |= roleOf(c) == kFrontCenter;
        constexpr float kHalfPower = 0.70710678f;

        for (int c = 0; c < mChannelCount; ++c) {
            Route& r = mRoutes[static_cast<size_t>(c)];
            r.sourceA = 0;
            r.sourceB = stereo ? 1 : 0;
            const int role = (c == mLFEChannel) ? kLFE : roleOf(c);
            if (role == kLFE) continue;     // silent: nothing in a mono/stereo source is LFE

            if (!stereo) {
                r.feedA = 1.0f;
                if (role == kFrontCenter) r.dryA = 1.0f;
                else if (!hasFrontCenter && (role == kFrontLeft || role == kFrontRight)) r.dryA = kHalfPower;
                continue;
            }
            switch (role) {
                case kFrontLeft:  r.feedA = 1.0f; r.dryA = 1.0f; break;
                case kFrontRight: r.feedB = 1.0f; r.dryB = 1.0f; break;
                case kLeft:       r.feedA = 1.0f; break;
                case kRight:      r.feedB = 1.0f; break;
                default:          r.feedA = r.feedB = 0.5f; break;   // centred speakers
            }
        }
    }

    float routedInput(std::span<float const*> inputs, const Route& r, AUAudioFrameCount frame) const {
        return inputs[static_cast<size_t>(r.sourceA)][frame] * r.feedA
             + inputs[static_cast<size_t>(r.sourceB)][frame] * r.feedB;
    }

    float routedDry(std::span<float const*> inputs, const Route& r, AUAudioFrameCount frame) const {
        return inputs[static_cast<size_t>(r.sourceA)][frame] * r.dryA
             + inputs[static_cast<size_t>(r.sourceB)][frame] * r.dryB;
    }

    // MARK: - Bypass
    bool isBypassed() const {
        return mControls->bypassed.load(std::memory_order_relaxed);
    }

    void setBypass(bool shouldBypass) const {
        mControls->bypassed.store(shouldBypass, std::memory_order_relaxed);
    }

    // MARK: - Parameter Getter / Setter
    // Only the mailbox is shared with control/UI threads. DSP state is owned by
    // the render thread (or resource allocation while rendering is stopped).
    void setParameter(AUParameterAddress address, AUValue value) const {
        if (address >= kParameterCount || !std::isfinite(value)) return;
        auto& slot = mControls->parameters[address];
        uint64_t old = slot.load(std::memory_order_relaxed);
        uint64_t next;
        do {
            next = uint64_t(std::bit_cast<uint32_t>(value)) | kPending;
            // Preserve a brief Clear press even if release arrives before render.
            next |= old & kClearTriggered;
            if (address == clearLoop && value >= 0.5f &&
                std::bit_cast<float>(uint32_t(old)) < 0.5f) {
                next |= kClearTriggered;
            }
        } while (!slot.compare_exchange_weak(old, next, std::memory_order_relaxed));
    }

    AUValue getParameter(AUParameterAddress address) const {
        if (address >= kParameterCount) return 0.0f;
        return std::bit_cast<float>(uint32_t(mControls->parameters[address].load(std::memory_order_relaxed)));
    }

private:
    void consumePendingParameters() {
        for (AUParameterAddress address = 0; address < kParameterCount; ++address) {
            auto& slot = mControls->parameters[address];
            if (!(slot.load(std::memory_order_relaxed) & kPending)) continue;
            const uint64_t update = slot.fetch_and(kValueMask, std::memory_order_relaxed);
            if (address == clearLoop) {
                if (update & kClearTriggered) triggerClear();
                mClearParam = std::bit_cast<float>(uint32_t(update));
            } else {
                applyParameter(address, std::bit_cast<float>(uint32_t(update)));
            }
        }
    }

    void applyParameter(AUParameterAddress address, AUValue value) {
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
            default: break;
        }
    }

public:
    // MARK: - UI Metering
    //
    // Independently published lock-free readouts; UI never reads smoother state.

    /// Position of the playback head within the loop, 0..1.
    float loopPhase() const { return mControls->loopPhase.load(std::memory_order_relaxed); }

    /// Smoothed peak level of the tape playback, for the loop indicator.
    float loopLevel() const { return mControls->loopLevel.load(std::memory_order_relaxed); }

    /// Seconds of tape currently in the loop, for the UI readout.
    float currentLoopSeconds() const {
        return mControls->loopSeconds.load(std::memory_order_relaxed);
    }

    // MARK: - Max Frames
    AUAudioFrameCount maximumFramesToRender() const {
        return mControls->maxFrames.load(std::memory_order_relaxed);
    }

    void setMaximumFramesToRender(const AUAudioFrameCount &maxFrames) const {
        mControls->maxFrames.store(maxFrames, std::memory_order_relaxed);
    }

    // MARK: - Musical Context
    void setMusicalContextBlock(AUHostMusicalContextBlock contextBlock) {
        mMusicalContextBlock = contextBlock;
    }

    /**
     MARK: - Internal Process
     */
    void process(std::span<float const*> inputBuffers, std::span<float *> outputBuffers, AUEventSampleTime bufferStartTime, AUAudioFrameCount frameCount) {
        consumePendingParameters();
        if (isBypassed() && mChannelCount > 0 && inputBuffers.size() >= static_cast<size_t>(mInputCount)
            && outputBuffers.size() >= static_cast<size_t>(mChannelCount)) {
            // Bypass passes the dry signal, laid out as it would be with Mix at 0.
            const size_t channels = static_cast<size_t>(mChannelCount);
            for (AUAudioFrameCount i = 0; i < frameCount; ++i) {
                // Read every input before writing: the buffers may be shared.
                std::array<float, kMaxChannels> dry;
                for (size_t c = 0; c < channels; ++c) dry[c] = routedDry(inputBuffers, mRoutes[c], i);
                for (size_t c = 0; c < channels; ++c) outputBuffers[c][i] = dry[c];
            }
            for (size_t c = channels; c < outputBuffers.size(); ++c) {
                std::fill_n(outputBuffers[c], frameCount, 0.0f);
            }
            return;
        }
        if (isBypassed()) {
            const size_t channels = std::min(inputBuffers.size(), outputBuffers.size());
            for (size_t channel = 0; channel < channels; ++channel) {
                std::copy_n(inputBuffers[channel], frameCount, outputBuffers[channel]);
            }
            for (size_t channel = channels; channel < outputBuffers.size(); ++channel) {
                std::fill_n(outputBuffers[channel], frameCount, 0.0f);
            }
            return;
        }

        // Not prepared, or handed fewer buffers than we were initialized for:
        // output silence rather than index past what we were given.
        const size_t channelCount = static_cast<size_t>(mChannelCount);
        if (mLoops.empty() || mLoops.front().tape.size() <= 0 ||
            inputBuffers.size() < static_cast<size_t>(mInputCount) || outputBuffers.size() < channelCount) {
            for (size_t channel = 0; channel < outputBuffers.size(); ++channel) {
                std::fill_n(outputBuffers[channel], frameCount, 0.0f);
            }
            return;
        }
        for (size_t channel = channelCount; channel < outputBuffers.size(); ++channel) {
            std::fill_n(outputBuffers[channel], frameCount, 0.0f);
        }

        // A Clear in progress zeroes the rest of the tape a slice per block, paced
        // in triggerClear() to finish well before the write head stops laying down
        // silence. Done up front so the whole block reads already-wiped tape.
        for (auto& loop : mLoops) {
            if (loop.tape.isWiping()) {
                loop.tape.wipeSome(static_cast<int>(frameCount) * mWipeSamplesPerFrame);
            }
        }

        const int loopCount = static_cast<int>(mLoops.size());
        const float sampleRateF = static_cast<float>(mSampleRate);

        // Cutoffs are recalculated per block rather than per sample: a tan() and a
        // reciprocal per filter per sample is real cost, and the smoothers make the
        // block-rate steps inaudible.
        for (auto& loop : mLoops) {
            loop.highPass.setCutoff(mHighPassHz.value());
            loop.lowPass.setCutoff(mLowPassHz.value());
        }

        std::array<float, kMaxChannels> wet {};

        for (AUAudioFrameCount frameIndex = 0; frameIndex < frameCount; ++frameIndex) {
            // ---- Smoothed controls (shared by every channel) -----------------------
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

            // ---- Tape transport ----------------------------------------------------
            // Capped at two samples of head movement per sample, so the read rate
            // stays within roughly a third to three times normal: a strong, clearly
            // audible tape glide that never turns into aliased noise.
            const float delayTarget = mDelaySamples.nextSlewLimited(kMaxVarispeedSlew);

            // Wow and flutter modulate the read offset only. Because the write head
            // runs at a fixed rate, a moving read offset is a change in playback
            // rate, i.e. genuine pitch wobble rather than amplitude tremolo. One
            // transport for all channels, so they wobble together.
            const float wowSamples =
                wowAmount * sampleRateF *
                (0.0035f * mWow.next() + 0.0006f * mFlutterA.next() + 0.0003f * mFlutterB.next());

            const float readOffset = std::max(4.0f, delayTarget + wowSamples);
            const float reverseWindow = std::min(delayTarget,
                                                 smeartronics::TapeLoop::kMaxReverseWindowSeconds * sampleRateF);
            const float pre = smeartronics::drivePreGain(drive);
            const float makeup = clearFade * smeartronics::driveOutputMakeup(drive);

            // While clearing, zeroes are laid down at the write head. After one loop
            // period the tape is genuinely empty, with no memset on the render thread.
            bool clearing = false;
            bool clearFinished = false;
            if (mClearSamplesRemaining > 0) {
                clearing = true;
                if (--mClearSamplesRemaining == 0) {
                    clearFinished = true;
                    mClearFade.setTarget(1.0f);
                }
            }

            float peak = 0.0f;

            for (int index = 0; index < loopCount; ++index) {
                ChannelLoop& loop = mLoops[static_cast<size_t>(index)];
                const float in = routedInput(inputBuffers, mRoutes[static_cast<size_t>(loop.channel)], frameIndex);

                // ---- Input diffuser ------------------------------------------------
                const float smeared = loop.smear.process(in, smearAmount, smearSize);

                const float playback = loop.tape.readAt(readOffset);

                // ---- Feedback conditioning ----------------------------------------
                // High-pass first so the low-frequency build-up never reaches the
                // saturator, where it would eat all the headroom and grey everything out.
                float conditioned = loop.highPass.processHighPass(playback);
                conditioned = loop.lowPass.processLowPass(conditioned);

                // The saturator sees the *sum* of the decaying loop and the new note, so
                // a fresh bow stroke is itself what compresses the older layers down.
                float toRecord = smeartronics::tapeSaturate(conditioned * effectiveFeedback + smeared * effectiveRecord,
                                                            pre);
                toRecord = loop.dcBlocker.process(toRecord);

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

                if (clearing) {
                    toRecord = 0.0f;
                    if (clearFinished) {
                        // The read head only reaches the silence one loop period after
                        // clearing begins, so the feedback filters are still being fed
                        // the old loop at full level right up to this moment. Left
                        // alone, they ring down into the first samples written after
                        // the wipe, and that ringdown then recirculates for minutes.
                        loop.highPass.reset();
                        loop.lowPass.reset();
                        loop.dcBlocker.reset();
                    }
                }

                loop.tape.write(smeartronics::undenormal(toRecord));

                // ---- Playback tap --------------------------------------------------
                float loopOut = playback;
                if (reverseMix > 1.0e-4f) {
                    loopOut = smeartronics::lerp(playback, loop.tape.readReverse(reverseWindow), reverseMix);
                } else {
                    loop.tape.advanceReverse(reverseWindow);
                }

                // Makeup for the ceiling that drive imposed, applied here rather than in
                // the feedback path so that it cannot turn the loop into a net gain.
                wet[static_cast<size_t>(index)] = loopOut * makeup;

                peak = std::max(peak, std::fabs(playback));
            }

            // ---- Output stage ------------------------------------------------------
            mSpreader.process(wet.data(), loopCount, width);

            // The host may share memory between input and output, and when upmixing
            // one input feeds several outputs. Read them all before writing any.
            std::array<float, kMaxChannels> dry;
            for (size_t c = 0; c < channelCount; ++c) dry[c] = routedDry(inputBuffers, mRoutes[c], frameIndex);

            const float dryAmount = 1.0f - mix;
            for (int index = 0; index < loopCount; ++index) {
                const size_t channel = static_cast<size_t>(mLoops[static_cast<size_t>(index)].channel);
                outputBuffers[channel][frameIndex] = (dry[channel] * dryAmount + wet[static_cast<size_t>(index)] * mix) * outputGain;
            }

            // The LFE never enters the loop. Passing it at full level regardless of
            // Mix keeps the low end of a surround mix intact even at 100% wet. When
            // upmixing there is no LFE source, so its route leaves it silent.
            if (mLFEChannel >= 0) {
                const size_t channel = static_cast<size_t>(mLFEChannel);
                outputBuffers[channel][frameIndex] = dry[channel] * outputGain;
            }

            // ---- Metering ----------------------------------------------------------
            mLoopPhaseCounter += 1.0f;
            if (mLoopPhaseCounter >= delayTarget) mLoopPhaseCounter -= delayTarget;

            if (peak > mLoopLevel) {
                mLoopLevel = peak;
            } else {
                mLoopLevel += (peak - mLoopLevel) * mLevelDecay;
            }
        }

        // One cross-thread write per block rather than per sample.
        mControls->loopPhase.store((mDelaySamples.value() > 1.0f) ? (mLoopPhaseCounter / mDelaySamples.value()) : 0.0f, std::memory_order_relaxed);
        mControls->loopLevel.store(smeartronics::undenormal(mLoopLevel), std::memory_order_relaxed);
        mControls->loopSeconds.store(static_cast<float>(mDelaySamples.value() / mSampleRate), std::memory_order_relaxed);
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
        for (auto& loop : mLoops) {
            loop.tape.wipe();
            loop.smear.reset();
            loop.highPass.reset();
            loop.lowPass.reset();
            loop.dcBlocker.reset();
            loop.highPass.setCutoff(mHighPassParam);
            loop.lowPass.setCutoff(mLowPassParam);
        }
        mSpreader.reset();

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

        mLoopPhaseCounter = 0.0f;
        mLoopLevel = 0.0f;
        mControls->loopPhase.store(0.0f, std::memory_order_relaxed);
        mControls->loopLevel.store(0.0f, std::memory_order_relaxed);
        mControls->loopSeconds.store(static_cast<float>(mDelaySamples.value() / mSampleRate), std::memory_order_relaxed);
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
        for (auto& loop : mLoops) loop.tape.beginWipe();
        const int tapeSize = mLoops.empty() ? 0 : mLoops.front().tape.size();
        const int clearSamples = std::max(1, mClearSamplesRemaining);
        mWipeSamplesPerFrame = (2 * tapeSize + clearSamples - 1) / clearSamples + 1;
    }

public:
    // MARK: Member Variables
    AUHostMusicalContextBlock mMusicalContextBlock;

    double mSampleRate = 44100.0;

    /// Maximum movement of the playback head, in samples per sample.
    static constexpr float kMaxVarispeedSlew = 2.0f;

private:
    // Everything that holds per-channel audio state.
    struct ChannelLoop {
        int channel = 0;
        smeartronics::TapeLoop tape;
        smeartronics::Diffuser smear;
        smeartronics::StateVariableFilter highPass;
        smeartronics::StateVariableFilter lowPass;
        smeartronics::DCBlocker dcBlocker;
    };

    // DSP blocks
    std::vector<ChannelLoop> mLoops;
    int mChannelCount = 0;      // outputs; one loop each, bar the LFE
    int mInputCount = 0;
    int mLFEChannel = -1;
    std::array<int, kMaxChannels> mRoles{};
    std::array<bool, kMaxChannels> mRoleSet{};
    std::array<Route, kMaxChannels> mRoutes{};
    smeartronics::Spreader mSpreader;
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
    int mClearSamplesRemaining = 0;
    int mWipeSamplesPerFrame = 0;

    // Metering
    float mLoopPhaseCounter = 0.0f;
    float mLoopLevel = 0.0f;
    float mLevelDecay = 0.0001f;
    static constexpr size_t kParameterCount = 15;
    static constexpr uint64_t kPending = uint64_t(1) << 32;
    static constexpr uint64_t kClearTriggered = uint64_t(1) << 33;
    static constexpr uint64_t kValueMask = 0xffffffffULL;

    struct Controls {
        static_assert(std::atomic<uint64_t>::is_always_lock_free);
        static_assert(std::atomic<float>::is_always_lock_free);
        static_assert(std::atomic<bool>::is_always_lock_free);
        static_assert(std::atomic<AUAudioFrameCount>::is_always_lock_free);
        std::array<std::atomic<uint64_t>, kParameterCount> parameters;
        std::atomic<bool> bypassed { false };
        std::atomic<AUAudioFrameCount> maxFrames { 1024 };
        std::atomic<float> loopPhase { 0 }, loopLevel { 0 }, loopSeconds { 0 };

        Controls() {
            constexpr float defaults[kParameterCount] = {
                35, 50, 7.5f, 88, 70, 110, 4500, 45, 25, 0, 60, 60, 1, 0, 0
            };
            for (size_t i = 0; i < kParameterCount; ++i)
                parameters[i].store(std::bit_cast<uint32_t>(defaults[i]), std::memory_order_relaxed);
        }
    };
    // Heap ownership keeps the kernel copyable for Swift C++ interop. No allocation
    // or shared_ptr copying occurs in the render path.
    std::shared_ptr<Controls> mControls = std::make_shared<Controls>();
};
