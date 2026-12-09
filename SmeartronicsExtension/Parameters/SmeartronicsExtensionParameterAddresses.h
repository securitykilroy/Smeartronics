//
//  SmeartronicsExtensionParameterAddresses.h
//  SmeartronicsExtension
//
//  Created by Ric Messier on 9/11/26.
//

#pragma once

#include <AudioToolbox/AUParameters.h>

typedef NS_ENUM(AUParameterAddress, SmeartronicsExtensionParameterAddress) {
    // Input diffuser
    smearAmount      = 0,
    smearSize        = 1,

    // Tape
    loopTime         = 2,
    loopFeedback     = 3,
    recordLevel      = 4,

    // Feedback-path tone shaping
    feedbackHighPass = 5,
    feedbackLowPass  = 6,
    tapeDrive        = 7,
    wowFlutter       = 8,

    // Playback
    reverseMix       = 9,

    // Output
    stereoWidth      = 10,
    dryWetMix        = 11,
    outputGain       = 12,

    // Transport
    freezeLoop       = 13,
    clearLoop        = 14
};
