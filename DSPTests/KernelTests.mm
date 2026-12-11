//
//  KernelTests.mm
//  Smeartronics
//
//  Offline verification for SmeartronicsExtensionDSPKernel. Renders the kernel
//  directly, with no Audio Unit, host or audio device involved, and asserts on the
//  behaviour that matters: loop timing, stability under runaway feedback, freeze,
//  clear, stereo collapse, panning and surround layouts, varispeed continuity,
//  reverse, dry-path transparency and
//  saturation behaviour.
//
//  Run with ./DSPTests/run.sh
//

#import <Foundation/Foundation.h>
#import "SmeartronicsExtensionDSPKernel.hpp"

#include <cstdio>
#include <cmath>
#include <random>
#include <span>
#include <vector>
#include <thread>
#include <string_view>
#include <atomic>

static double kSR = 48000.0;
static AUAudioFrameCount kBlock = 512;

static int gFailures = 0;

static void check(bool condition, const char* name, const char* detail = "") {
    std::printf("  [%s] %s %s\n", condition ? "PASS" : "FAIL", name, detail);
    if (!condition) ++gFailures;
}

struct Rig {
    SmeartronicsExtensionDSPKernel kernel;
    std::vector<float> inL, inR, outL, outR;

    Rig() {
        kernel.setMaximumFramesToRender(kBlock);
        kernel.initialize(2, 2, kSR);
        inL.resize(kBlock); inR.resize(kBlock);
        outL.resize(kBlock); outR.resize(kBlock);
    }

    void set(SmeartronicsExtensionParameterAddress a, float v) {
        kernel.setParameter(a, v);
    }

    // Renders `frames` samples, pulling input from `source(globalIndex)` and
    // handing each output sample to `sink(globalIndex, l, r)`.
    template <typename Source, typename Sink>
    void render(long frames, Source source, Sink sink) {
        long done = 0;
        while (done < frames) {
            const AUAudioFrameCount n = (AUAudioFrameCount)std::min<long>(kBlock, frames - done);
            for (AUAudioFrameCount i = 0; i < n; ++i) {
                const float s = source(done + i);
                inL[i] = s;
                inR[i] = s;
            }
            const float* ins[2]  = { inL.data(), inR.data() };
            float* outs[2] = { outL.data(), outR.data() };
            kernel.process(std::span<float const*>(ins, 2), std::span<float*>(outs, 2), 0, n);
            for (AUAudioFrameCount i = 0; i < n; ++i) {
                sink(done + i, outL[i], outR[i]);
            }
            done += n;
        }
    }

    // A neutral starting point: loop audible, nothing dry, no extras.
    void wetOnlyDefaults(float loopSeconds, float feedback) {
        set(smearAmount, 0);       set(smearSize, 50);
        set(loopTime, loopSeconds); set(loopFeedback, feedback);
        set(recordLevel, 100);
        set(feedbackHighPass, 20); set(feedbackLowPass, 16000);
        set(tapeDrive, 0);         set(wowFlutter, 0);
        set(reverseMix, 0);        set(stereoWidth, 0);
        set(dryWetMix, 100);       set(outputGain, 1.0);
        set(freezeLoop, 0);        set(clearLoop, 0);
    }
};

// Any channel count, with an optional LFE. Each channel's input comes from
// `source(globalIndex, channel)`, and `sink(globalIndex, outputs)` sees every
// output channel for that sample.
struct MultiRig {
    SmeartronicsExtensionDSPKernel kernel;
    int channels;
    int inputs;
    std::vector<std::vector<float>> in, out;

    // `inputCount` below `channelCount` upmixes, with the kernel's default roles.
    MultiRig(int channelCount, int lfeChannel = -1, int inputCount = -1)
        : channels(channelCount), inputs(inputCount < 0 ? channelCount : inputCount) {
        kernel.setMaximumFramesToRender(kBlock);
        kernel.initialize(inputs, channelCount, kSR, lfeChannel);
        in.assign(inputs, std::vector<float>(kBlock));
        out.assign(channelCount, std::vector<float>(kBlock));
    }

    void set(SmeartronicsExtensionParameterAddress a, float v) { kernel.setParameter(a, v); }

    template <typename Source, typename Sink>
    void render(long frames, Source source, Sink sink) {
        std::vector<const float*> ins(inputs);
        std::vector<float*> outs(channels);
        std::vector<float> frame(channels);
        long done = 0;
        while (done < frames) {
            const AUAudioFrameCount n = (AUAudioFrameCount)std::min<long>(kBlock, frames - done);
            for (int c = 0; c < inputs; ++c) {
                for (AUAudioFrameCount i = 0; i < n; ++i) in[c][i] = source(done + i, c);
                ins[c] = in[c].data();
            }
            for (int c = 0; c < channels; ++c) outs[c] = out[c].data();
            kernel.process(std::span<float const*>(ins.data(), inputs),
                           std::span<float*>(outs.data(), channels), 0, n);
            for (AUAudioFrameCount i = 0; i < n; ++i) {
                for (int c = 0; c < channels; ++c) frame[c] = out[c][i];
                sink(done + i, frame);
            }
            done += n;
        }
    }

    void wetOnlyDefaults(float loopSeconds, float feedback) {
        set(smearAmount, 0);       set(smearSize, 50);
        set(loopTime, loopSeconds); set(loopFeedback, feedback);
        set(recordLevel, 100);
        set(feedbackHighPass, 20); set(feedbackLowPass, 16000);
        set(tapeDrive, 0);         set(wowFlutter, 0);
        set(reverseMix, 0);        set(stereoWidth, 0);
        set(dryWetMix, 100);       set(outputGain, 1.0);
        set(freezeLoop, 0);        set(clearLoop, 0);
    }
};

// ---------------------------------------------------------------------------

static void testLoopTiming() {
    std::printf("Loop repeats at the dialled interval\n");
    Rig rig;
    const float loopSeconds = 4.0f;
    rig.wetOnlyDefaults(loopSeconds, 90);

    // Settle the smoothers before the impulse, so the first echo lands at the
    // dialled time rather than somewhere along the glide.
    rig.render((long)(kSR * 3), [](long){ return 0.0f; }, [](long, float, float){});

    // One short burst, then silence.
    const long burst = 64;
    std::vector<std::pair<long, float>> peaks;
    float runningPeak = 0.0f;
    long runningPeakIndex = 0;
    long lastRegion = -1;

    rig.render((long)(kSR * 13),
        [burst](long i) { return i < burst ? 0.8f : 0.0f; },
        [&](long i, float l, float) {
            // Bucket by half-second so each echo contributes one peak.
            const long region = i / (long)(kSR * 0.5);
            if (region != lastRegion) {
                if (lastRegion >= 0 && runningPeak > 0.02f) {
                    peaks.emplace_back(runningPeakIndex, runningPeak);
                }
                lastRegion = region;
                runningPeak = 0.0f;
            }
            if (std::fabs(l) > runningPeak) { runningPeak = std::fabs(l); runningPeakIndex = i; }
        });

    check(peaks.size() >= 3, "at least three passes audible",
          [&]{ static char b[64]; std::snprintf(b, sizeof b, "(got %zu)", peaks.size()); return b; }());

    if (peaks.size() >= 3) {
        bool spacingOK = true;
        char detail[256] = "";
        for (size_t k = 1; k < peaks.size(); ++k) {
            const double gap = (peaks[k].first - peaks[k - 1].first) / kSR;
            char one[48];
            std::snprintf(one, sizeof one, "%.3fs ", gap);
            strncat(detail, one, sizeof(detail) - strlen(detail) - 1);
            if (std::fabs(gap - loopSeconds) > 0.002) spacingOK = false;
        }
        check(spacingOK, "spacing matches Loop Time", detail);

        // Feedback below unity must decay.
        check(peaks.back().second < peaks.front().second,
              "passes decay at 90% feedback");
    }
}

static void testStabilityAtHighFeedback() {
    std::printf("Runaway feedback is held by the saturator\n");
    Rig rig;
    rig.wetOnlyDefaults(5.0f, 110);   // deliberately above unity
    rig.set(tapeDrive, 60);
    rig.set(feedbackHighPass, 110);
    rig.set(feedbackLowPass, 4500);

    std::mt19937 rng(7);
    std::uniform_real_distribution<float> noise(-0.5f, 0.5f);

    float peak = 0.0f;
    bool finite = true;

    // Four minutes of continuous excitation: far longer than any real take.
    rig.render((long)(kSR * 240),
        [&](long) { return noise(rng); },
        [&](long i, float l, float r) {
            if (!std::isfinite(l) || !std::isfinite(r)) finite = false;
            // Ignore the first pass, which still includes the raw input burst-in.
            if (i > (long)(kSR * 5)) peak = std::max({peak, std::fabs(l), std::fabs(r)});
        });

    check(finite, "output stays finite (no NaN or Inf)");
    check(peak < 4.0f, "output stays bounded",
          [&]{ static char b[64]; std::snprintf(b, sizeof b, "(peak %.3f)", peak); return b; }());
    check(peak > 0.05f, "loop actually sustains",
          [&]{ static char b[64]; std::snprintf(b, sizeof b, "(peak %.3f)", peak); return b; }());
}

static void testFreezeHolds() {
    std::printf("Freeze sustains without new input\n");
    Rig rig;
    rig.wetOnlyDefaults(4.0f, 85);
    rig.set(tapeDrive, 30);

    std::mt19937 rng(11);
    std::uniform_real_distribution<float> noise(-0.4f, 0.4f);

    // Fill the loop.
    rig.render((long)(kSR * 8), [&](long){ return noise(rng); }, [](long, float, float){});

    rig.set(freezeLoop, 1);

    // Silence in. A frozen loop should still be playing 30 seconds later.
    float earlyPeak = 0.0f, latePeak = 0.0f;
    rig.render((long)(kSR * 30), [](long){ return 0.0f; },
        [&](long i, float l, float) {
            if (i < (long)(kSR * 2)) earlyPeak = std::max(earlyPeak, std::fabs(l));
            if (i > (long)(kSR * 28)) latePeak = std::max(latePeak, std::fabs(l));
        });

    char detail[96];
    std::snprintf(detail, sizeof detail, "(early %.3f, late %.3f)", earlyPeak, latePeak);
    check(latePeak > earlyPeak * 0.98f, "level holds over 30s of silence", detail);

    // The same loop with Freeze off must die away instead.
    Rig decay;
    decay.wetOnlyDefaults(4.0f, 85);
    decay.set(tapeDrive, 30);
    std::mt19937 rng2(11);
    std::uniform_real_distribution<float> noise2(-0.4f, 0.4f);
    decay.render((long)(kSR * 8), [&](long){ return noise2(rng2); }, [](long, float, float){});

    float decayEarly = 0.0f, decayLate = 0.0f;
    decay.render((long)(kSR * 30), [](long){ return 0.0f; },
        [&](long i, float l, float) {
            if (i < (long)(kSR * 2)) decayEarly = std::max(decayEarly, std::fabs(l));
            if (i > (long)(kSR * 28)) decayLate = std::max(decayLate, std::fabs(l));
        });
    std::snprintf(detail, sizeof detail, "(early %.3f, late %.3f)", decayEarly, decayLate);
    check(decayLate < decayEarly * 0.5f, "unfrozen loop decays instead", detail);
}

static void testClearWipesTape() {
    std::printf("Clear empties the tape and fades rather than clicks\n");
    Rig rig;
    rig.wetOnlyDefaults(4.0f, 95);

    // A sine rather than noise: a click has to be distinguishable from the
    // signal's own slew, and white noise steps by up to twice its amplitude
    // every sample.
    auto tone = [](long i) { return 0.5f * std::sin(2.0 * M_PI * 180.0 * (double)i / kSR); };
    rig.render((long)(kSR * 8), tone, [](long, float, float){});

    // Rising edge on the momentary control.
    rig.set(clearLoop, 1);
    rig.set(clearLoop, 0);

    float maxStep = 0.0f;
    float prev = 0.0f;
    float tailPeak = 0.0f;
    bool first = true;

    rig.render((long)(kSR * 10), [](long){ return 0.0f; },
        [&](long i, float l, float) {
            if (!first) maxStep = std::max(maxStep, std::fabs(l - prev));
            prev = l; first = false;
            if (i > (long)(kSR * 6)) tailPeak = std::max(tailPeak, std::fabs(l));
        });

    char detail[96];
    std::snprintf(detail, sizeof detail, "(peak %.6f)", tailPeak);
    check(tailPeak < 1e-9f, "tape is silent afterwards", detail);
    std::snprintf(detail, sizeof detail, "(max step %.4f)", maxStep);
    check(maxStep < 0.1f, "no discontinuity at the moment of clearing", detail);
}

// Fills a short loop, then a second, much longer stretch of older tape behind it,
// so that anything reading further back than one loop period finds audio.
static void fillTapeThenClear(Rig& rig) {
    auto tone = [](long i) { return 0.5f * std::sin(2.0 * M_PI * 220.0 * (double)i / kSR); };
    rig.render((long)(kSR * 20), tone, [](long, float, float){});
    rig.set(clearLoop, 1);
    rig.set(clearLoop, 0);
}

static void testClearSilencesReverseHeads() {
    std::printf("Clear also silences the reverse heads\n");
    Rig rig;
    // A 3 s loop gives a 3 s reverse window, so the reverse heads reach back
    // 6 s: twice as far as the one period the write head lays silence over.
    rig.wetOnlyDefaults(3.0f, 90);
    rig.set(reverseMix, 100);
    fillTapeThenClear(rig);

    float tailPeak = 0.0f;
    rig.render((long)(kSR * 10), [](long){ return 0.0f; },
        [&](long i, float l, float r) {
            if (i > (long)(kSR * 3.5)) tailPeak = std::max({tailPeak, std::fabs(l), std::fabs(r)});
        });

    char detail[96];
    std::snprintf(detail, sizeof detail, "(peak %.6f)", tailPeak);
    check(tailPeak < 1e-6f, "no pre-clear audio plays in reverse", detail);
}

static void testClearSurvivesLongerLoopTime() {
    std::printf("Lengthening Loop Time after Clear finds empty tape\n");
    Rig rig;
    rig.wetOnlyDefaults(3.0f, 90);
    fillTapeThenClear(rig);

    // Let the clear finish, then open the loop out to its maximum.
    rig.render((long)(kSR * 4), [](long){ return 0.0f; }, [](long, float, float){});
    rig.set(loopTime, 15.0f);

    float peak = 0.0f;
    rig.render((long)(kSR * 30), [](long){ return 0.0f; },
        [&](long, float l, float r) { peak = std::max({peak, std::fabs(l), std::fabs(r)}); });

    char detail[96];
    std::snprintf(detail, sizeof detail, "(peak %.6f)", peak);
    check(peak < 1e-6f, "no pre-clear audio returns", detail);
}

static void testWidthMonoAtZero() {
    std::printf("Width 0 keeps a mono source mono\n");
    Rig rig;
    rig.wetOnlyDefaults(4.0f, 80);
    rig.set(stereoWidth, 0);

    std::mt19937 rng(5);
    std::uniform_real_distribution<float> noise(-0.5f, 0.5f);

    float maxDiff = 0.0f;
    rig.render((long)(kSR * 6), [&](long){ return noise(rng); },
        [&](long, float l, float r) { maxDiff = std::max(maxDiff, std::fabs(l - r)); });

    char detail[64];
    std::snprintf(detail, sizeof detail, "(max L-R %.8f)", maxDiff);
    check(maxDiff < 1e-6f, "L and R identical at width 0", detail);

    // And genuinely different once opened up.
    Rig wide;
    wide.wetOnlyDefaults(4.0f, 80);
    wide.set(stereoWidth, 100);
    std::mt19937 rng2(5);
    std::uniform_real_distribution<float> noise2(-0.5f, 0.5f);
    float wideDiff = 0.0f;
    wide.render((long)(kSR * 6), [&](long){ return noise2(rng2); },
        [&](long, float l, float r) { wideDiff = std::max(wideDiff, std::fabs(l - r)); });
    std::snprintf(detail, sizeof detail, "(max L-R %.4f)", wideDiff);
    check(wideDiff > 0.05f, "L and R decorrelated at width 100", detail);
}

static void testPanningSurvivesTheLoop() {
    std::printf("A hard-panned source stays on its side of the loop\n");
    MultiRig rig(2);
    rig.wetOnlyDefaults(2.0f, 85);
    rig.set(tapeDrive, 60);
    rig.set(wowFlutter, 40);
    rig.set(smearAmount, 60);

    std::mt19937 rng(9);
    std::uniform_real_distribution<float> noise(-0.5f, 0.5f);

    // Left only for the first 4 seconds, then silence while the loop repeats.
    float leftPeak = 0.0f, rightPeak = 0.0f;
    rig.render((long)(kSR * 10),
        [&](long i, int c) { return (c == 0 && i < (long)(kSR * 4)) ? noise(rng) : 0.0f; },
        [&](long i, const std::vector<float>& o) {
            if (i > (long)(kSR * 4)) {
                leftPeak = std::max(leftPeak, std::fabs(o[0]));
                rightPeak = std::max(rightPeak, std::fabs(o[1]));
            }
        });

    char detail[96];
    std::snprintf(detail, sizeof detail, "(left %.3f, right %.8f)", leftPeak, rightPeak);
    check(leftPeak > 0.05f, "loop audible on the left", detail);
    check(rightPeak < 1e-6f, "nothing leaks to the right at width 0", detail);

    // Opened up, the spreader may bleed some across, but the image must still
    // lean clearly to the side it was played on.
    MultiRig wide(2);
    wide.wetOnlyDefaults(2.0f, 85);
    wide.set(stereoWidth, 100);
    std::mt19937 rng2(9);
    double leftEnergy = 0.0, rightEnergy = 0.0;
    wide.render((long)(kSR * 10),
        [&](long i, int c) { return (c == 0 && i < (long)(kSR * 4)) ? noise(rng2) : 0.0f; },
        [&](long i, const std::vector<float>& o) {
            if (i > (long)(kSR * 4)) { leftEnergy += o[0] * o[0]; rightEnergy += o[1] * o[1]; }
        });
    std::snprintf(detail, sizeof detail, "(left/right energy %.1f)", leftEnergy / std::max(rightEnergy, 1e-12));
    check(leftEnergy > rightEnergy * 4.0, "image still leans left at width 100", detail);
}

static void testSurroundLayout() {
    std::printf("5.1: each channel loops on its own and the LFE passes through\n");
    // L R C LFE Ls Rs, with the LFE at index 3.
    const int lfe = 3;
    MultiRig rig(6, lfe);
    rig.wetOnlyDefaults(1.5f, 85);

    std::mt19937 rng(21);
    std::uniform_real_distribution<float> noise(-0.5f, 0.5f);
    auto lfeTone = [](long i) -> float { return 0.6f * std::sin(2.0 * M_PI * 50.0 * (double)i / kSR); };

    // Centre only (plus the LFE tone), for 3 seconds, then silence on the centre.
    std::vector<float> peaks(6, 0.0f);
    float lfeError = 0.0f;
    bool finite = true;
    rig.render((long)(kSR * 8),
        [&](long i, int c) {
            if (c == lfe) return lfeTone(i);
            return (c == 2 && i < (long)(kSR * 3)) ? noise(rng) : 0.0f;
        },
        [&](long i, const std::vector<float>& o) {
            for (int c = 0; c < 6; ++c) if (!std::isfinite(o[c])) finite = false;
            lfeError = std::max(lfeError, (float)std::fabs(o[lfe] - lfeTone(i)));
            if (i > (long)(kSR * 3)) {
                for (int c = 0; c < 6; ++c) peaks[c] = std::max(peaks[c], std::fabs(o[c]));
            }
        });

    char detail[128];
    check(finite, "all six outputs stay finite");
    std::snprintf(detail, sizeof detail, "(centre %.3f)", peaks[2]);
    check(peaks[2] > 0.05f, "loop audible on the centre", detail);
    const float others = std::max({peaks[0], peaks[1], peaks[4], peaks[5]});
    std::snprintf(detail, sizeof detail, "(loudest other %.8f)", others);
    check(others < 1e-6f, "nothing leaks to L, R or surrounds at width 0", detail);
    std::snprintf(detail, sizeof detail, "(max error %.8f)", lfeError);
    check(lfeError < 1e-6f, "LFE passes through untouched at 100% wet", detail);
}

static void testStereoUpmix() {
    std::printf("Stereo in, 5.1 out: loops fill the room, dry stays in front\n");
    // Default 5.1 order: L R C LFE Ls Rs.
    MultiRig rig(6, -1, 2);
    rig.wetOnlyDefaults(1.0f, 80);
    rig.set(dryWetMix, 50);

    std::mt19937 rng(5);
    std::uniform_real_distribution<float> noise(-0.5f, 0.5f);

    // Left input only for 2 s, then silence: the loop carries on alone.
    std::vector<float> dryPeaks(6, 0.0f), wetPeaks(6, 0.0f);
    bool finite = true;
    rig.render((long)(kSR * 5),
        [&](long i, int c) { return (c == 0 && i < (long)(kSR * 2)) ? noise(rng) : 0.0f; },
        [&](long i, const std::vector<float>& o) {
            for (int c = 0; c < 6; ++c) {
                if (!std::isfinite(o[c])) finite = false;
                // The first pass of the loop has not come back yet in the first second.
                auto& peaks = i < (long)(kSR * 0.9) ? dryPeaks : wetPeaks;
                if (i > (long)(kSR * 2.1) || i < (long)(kSR * 0.9)) peaks[c] = std::max(peaks[c], std::fabs(o[c]));
            }
        });

    char detail[160];
    check(finite, "all six outputs stay finite");
    std::snprintf(detail, sizeof detail, "(L %.3f, others %.8f)", dryPeaks[0],
                  std::max({dryPeaks[1], dryPeaks[2], dryPeaks[3], dryPeaks[4], dryPeaks[5]}));
    check(dryPeaks[0] > 0.1f && std::max({dryPeaks[1], dryPeaks[2], dryPeaks[3], dryPeaks[4], dryPeaks[5]}) < 1e-6f,
          "dry left input stays on front left only", detail);
    std::snprintf(detail, sizeof detail, "(L %.3f, C %.3f, Ls %.3f)", wetPeaks[0], wetPeaks[2], wetPeaks[4]);
    check(wetPeaks[0] > 0.02f && wetPeaks[2] > 0.01f && wetPeaks[4] > 0.02f,
          "loop plays on left, centre and left surround", detail);
    std::snprintf(detail, sizeof detail, "(R %.8f, Rs %.8f)", wetPeaks[1], wetPeaks[5]);
    check(std::max(wetPeaks[1], wetPeaks[5]) < 1e-6f, "right side stays silent at width 0", detail);
    std::snprintf(detail, sizeof detail, "(LFE %.8f)", std::max(dryPeaks[3], wetPeaks[3]));
    check(std::max(dryPeaks[3], wetPeaks[3]) < 1e-9f, "LFE stays silent", detail);

    // Bypass passes the dry layout, not the input copied channel by channel.
    rig.kernel.setBypass(true);
    float bypassLs = 0.0f, bypassL = 0.0f;
    rig.render(kBlock * 4, [&](long, int c) { return c == 0 ? 0.25f : 0.0f; },
        [&](long, const std::vector<float>& o) { bypassL = std::max(bypassL, o[0]); bypassLs = std::max(bypassLs, std::fabs(o[4])); });
    std::snprintf(detail, sizeof detail, "(L %.3f, Ls %.8f)", bypassL, bypassLs);
    check(std::fabs(bypassL - 0.25f) < 1e-6f && bypassLs < 1e-9f, "bypass keeps dry on the front pair", detail);
}

static void testMonoChannel() {
    std::printf("Mono in, mono out\n");
    MultiRig rig(1);
    rig.wetOnlyDefaults(1.0f, 85);
    rig.set(stereoWidth, 100);

    float peak = 0.0f;
    bool finite = true;
    rig.render((long)(kSR * 4),
        [](long i, int) { return i < 64 ? 0.8f : 0.0f; },
        [&](long i, const std::vector<float>& o) {
            if (!std::isfinite(o[0])) finite = false;
            if (i > (long)(kSR * 0.5)) peak = std::max(peak, std::fabs(o[0]));
        });

    char detail[64];
    std::snprintf(detail, sizeof detail, "(peak %.3f)", peak);
    check(finite, "mono output stays finite");
    check(peak > 0.02f, "mono loop repeats", detail);
}

static void testVarispeedGlideIsContinuous() {
    std::printf("Loop Time sweep glides without clicking\n");
    Rig rig;
    rig.wetOnlyDefaults(12.0f, 92);
    rig.set(wowFlutter, 0);

    // Sine, for the same reason as the clear test: only a tonal loop makes a
    // genuine discontinuity distinguishable from ordinary signal slew.
    auto tone = [](long i) { return 0.45f * std::sin(2.0 * M_PI * 200.0 * (double)i / kSR); };
    rig.render((long)(kSR * 14), tone, [](long, float, float){});

    // Slam Loop Time from 12s to 3s in one jump, the worst case a host can produce.
    rig.set(loopTime, 3.0f);

    float maxStep = 0.0f, prev = 0.0f, peak = 0.0f;
    bool first = true, finite = true;
    rig.render((long)(kSR * 20), [](long){ return 0.0f; },
        [&](long, float l, float) {
            if (!std::isfinite(l)) finite = false;
            if (!first) maxStep = std::max(maxStep, std::fabs(l - prev));
            prev = l; first = false;
            peak = std::max(peak, std::fabs(l));
        });

    char detail[96];
    check(finite, "output stays finite through the sweep");
    std::snprintf(detail, sizeof detail, "(max step %.4f, peak %.3f)", maxStep, peak);
    // A click would show up as a sample-to-sample jump comparable to the signal
    // itself; a glide cannot produce one.
    check(maxStep < peak * 0.5f, "no click when Loop Time jumps", detail);
}

static void testReverseIsStable() {
    std::printf("Reverse head stays bounded and audible\n");
    Rig rig;
    rig.wetOnlyDefaults(6.0f, 90);
    rig.set(reverseMix, 100);

    std::mt19937 rng(17);
    std::uniform_real_distribution<float> noise(-0.4f, 0.4f);

    float peak = 0.0f;
    bool finite = true;
    rig.render((long)(kSR * 40), [&](long i){ return i < (long)(kSR * 10) ? noise(rng) : 0.0f; },
        [&](long i, float l, float r) {
            if (!std::isfinite(l) || !std::isfinite(r)) finite = false;
            if (i > (long)(kSR * 12)) peak = std::max(peak, std::fabs(l));
        });

    char detail[64];
    check(finite, "reverse output stays finite");
    std::snprintf(detail, sizeof detail, "(peak %.3f)", peak);
    check(peak > 0.01f && peak < 4.0f, "reverse output present and bounded", detail);
}

static void testDryPathIsClean() {
    std::printf("Mix at 0%% passes the input through untouched\n");
    Rig rig;
    rig.wetOnlyDefaults(5.0f, 90);
    rig.set(dryWetMix, 0);

    auto sine = [](long i) { return 0.5f * std::sin(2.0 * M_PI * 220.0 * (double)i / kSR); };

    // Let the Mix smoother finish gliding down from its previous setting.
    rig.render((long)(kSR * 1), sine, [](long, float, float){});

    float maxError = 0.0f;
    rig.render((long)(kSR * 3), sine,
        [&](long i, float l, float) {
            maxError = std::max(maxError, (float)std::fabs(l - sine(i)));
        });

    char detail[64];
    std::snprintf(detail, sizeof detail, "(max error %.8f)", maxError);
    check(maxError < 1e-6f, "dry output is bit-accurate", detail);
}

static void testSaturationCompressesOldLayers() {
    std::printf("A new note compresses what is already on the tape\n");
    Rig rig;
    rig.wetOnlyDefaults(4.0f, 95);
    rig.set(tapeDrive, 80);

    // Fill the loop with a steady tone and let it settle.
    auto tone = [](long i) { return 0.35f * std::sin(2.0 * M_PI * 330.0 * (double)i / kSR); };
    rig.render((long)(kSR * 20), tone, [](long, float, float){});

    // Measure the established loop with no new input.
    float before = 0.0f;
    rig.render((long)(kSR * 4), [](long){ return 0.0f; },
        [&](long, float l, float) { before = std::max(before, std::fabs(l)); });

    // Now drive a loud new note in and measure what the loop alone does afterwards.
    rig.render((long)(kSR * 4), [](long i) { return 0.9f * std::sin(2.0 * M_PI * 440.0 * (double)i / kSR); },
               [](long, float, float){});

    float after = 0.0f;
    rig.render((long)(kSR * 4), [](long){ return 0.0f; },
        [&](long, float l, float) { after = std::max(after, std::fabs(l)); });

    char detail[128];
    std::snprintf(detail, sizeof detail, "(loop alone %.3f, after a loud note %.3f)", before, after);
    // Without compression the two would simply sum; the ceiling means the total
    // grows far less than the sum of the parts.
    check(after < before + 0.9f, "loud input does not simply add on top", detail);
    check(after > 0.01f, "loop survives the new note", detail);
}

static void testParameterHandoff() {
    std::printf("Parameter handoff preserves startup values and event order\n");
    SmeartronicsExtensionDSPKernel kernel;
    kernel.setParameter(loopTime, 3.0f);
    kernel.setParameter(dryWetMix, 0);
    kernel.initialize(1, 1, kSR);
    check(std::fabs(kernel.currentLoopSeconds() - 3.0f) < 1e-5f,
          "pre-allocation parameters are snapped at startup");
    kernel.setParameter(outputGain, 0.5f);
    AURenderEvent event {};
    event.parameter.eventType = AURenderEventParameter;
    event.parameter.parameterAddress = outputGain;
    event.parameter.value = 1.0f;
    kernel.handleOneEvent(0, &event);
    std::vector<float> input(kBlock, 0.25f), output(kBlock);
    const float* ins[] = {input.data()};
    float* outs[] = {output.data()};
    kernel.process(ins, outs, 0, kBlock);
    check(kernel.getParameter(outputGain) == 1.0f && output.back() == 0.25f,
          "scheduled event supersedes earlier UI value");
}

static void testConcurrentControls() {
    std::printf("Rendering tolerates concurrent controls and meter reads\n");
    Rig rig;
    std::atomic<bool> started {false}, done {false};
    std::atomic<bool> metersFinite {true};
    std::thread controls([&] {
        started.store(true);
        unsigned i = 0;
        while (!done.load()) {
            rig.kernel.setParameter(loopTime, 3.0f + float(i % 13));
            rig.kernel.setParameter(dryWetMix, float(i % 101));
            rig.kernel.setParameter(clearLoop, 1);
            rig.kernel.setParameter(clearLoop, 0);
            rig.kernel.setBypass(i % 2);
            (void)rig.kernel.getParameter(loopTime);
            if (!std::isfinite(rig.kernel.loopPhase()) ||
                !std::isfinite(rig.kernel.loopLevel()) ||
                !std::isfinite(rig.kernel.currentLoopSeconds())) metersFinite.store(false);
            ++i;
        }
    });
    while (!started.load()) std::this_thread::yield();
    bool finite = true;
    rig.render(static_cast<long>(kSR), [](long) { return 0.1f; },
               [&](long, float l, float r) { finite &= std::isfinite(l) && std::isfinite(r); });
    done.store(true);
    controls.join();
    check(finite && metersFinite.load(), "concurrent render and readouts stay finite");
}

int main(int argc, char** argv) {
    if (argc > 1) kSR = atof(argv[1]);
    if (argc > 2) kBlock = (AUAudioFrameCount)atoi(argv[2]);

    std::printf("\nSmeartronics DSP kernel — offline verification @ %.0f Hz, %u-frame blocks\n\n",
                kSR, kBlock);
    testParameterHandoff();
    testConcurrentControls();
    if (argc > 3 && std::string_view(argv[3]) == "--concurrency-only") return gFailures ? 1 : 0;
    testLoopTiming();
    testStabilityAtHighFeedback();
    testFreezeHolds();
    testClearWipesTape();
    testClearSilencesReverseHeads();
    testClearSurvivesLongerLoopTime();
    testWidthMonoAtZero();
    testPanningSurvivesTheLoop();
    testSurroundLayout();
    testStereoUpmix();
    testMonoChannel();
    testVarispeedGlideIsContinuous();
    testReverseIsStable();
    testDryPathIsClean();
    testSaturationCompressesOldLayers();

    std::printf("\n%s (%d failing check%s)\n\n",
                gFailures == 0 ? "ALL CHECKS PASSED" : "FAILURES",
                gFailures, gFailures == 1 ? "" : "s");
    return gFailures == 0 ? 0 : 1;
}
