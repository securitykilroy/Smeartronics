//
//  FactoryPresets.swift
//  SmeartronicsExtension
//
//  Starting points for bowed guitar. Each one is a complete parameter set, so
//  recalling a preset always lands somewhere coherent rather than inheriting half
//  of whatever was dialled in before.
//

import Foundation
import AudioToolbox

enum SmeartronicsFactoryPresets {

    struct Preset {
        let name: String
        let values: [SmeartronicsExtensionParameterAddress: AUValue]
    }

    static let all: [Preset] = [
        Preset(name: "Bowed Cathedral", values: [
            .smearAmount: 45,  .smearSize: 60,
            .loopTime: 9.0,    .loopFeedback: 92,  .recordLevel: 65,
            .feedbackHighPass: 120, .feedbackLowPass: 3800,
            .tapeDrive: 50,    .wowFlutter: 30,
            .reverseMix: 0,    .stereoWidth: 75,   .dryWetMix: 65,
            .outputGain: 1.0,  .freezeLoop: 0,     .clearLoop: 0
        ]),

        Preset(name: "Short Smear", values: [
            .smearAmount: 70,  .smearSize: 35,
            .loopTime: 3.5,    .loopFeedback: 78,  .recordLevel: 80,
            .feedbackHighPass: 180, .feedbackLowPass: 6500,
            .tapeDrive: 35,    .wowFlutter: 18,
            .reverseMix: 0,    .stereoWidth: 50,   .dryWetMix: 55,
            .outputGain: 1.0,  .freezeLoop: 0,     .clearLoop: 0
        ]),

        // Feedback above unity with the record head still open: layers keep
        // building until the saturator's ceiling catches them and holds.
        Preset(name: "Frozen Drone", values: [
            .smearAmount: 60,  .smearSize: 80,
            .loopTime: 13.0,   .loopFeedback: 103, .recordLevel: 55,
            .feedbackHighPass: 90,  .feedbackLowPass: 2600,
            .tapeDrive: 70,    .wowFlutter: 40,
            .reverseMix: 0,    .stereoWidth: 90,   .dryWetMix: 80,
            .outputGain: 0.9,  .freezeLoop: 0,     .clearLoop: 0
        ]),

        Preset(name: "Reverse Wash", values: [
            .smearAmount: 55,  .smearSize: 70,
            .loopTime: 7.0,    .loopFeedback: 86,  .recordLevel: 70,
            .feedbackHighPass: 140, .feedbackLowPass: 4200,
            .tapeDrive: 45,    .wowFlutter: 28,
            .reverseMix: 65,   .stereoWidth: 80,   .dryWetMix: 70,
            .outputGain: 1.0,  .freezeLoop: 0,     .clearLoop: 0
        ]),

        // Smear off, drive low, filters open: the reference point for hearing what
        // the tape itself is doing.
        Preset(name: "Clean Tape", values: [
            .smearAmount: 0,   .smearSize: 50,
            .loopTime: 6.0,    .loopFeedback: 70,  .recordLevel: 85,
            .feedbackHighPass: 40,  .feedbackLowPass: 12000,
            .tapeDrive: 10,    .wowFlutter: 8,
            .reverseMix: 0,    .stereoWidth: 35,   .dryWetMix: 50,
            .outputGain: 1.0,  .freezeLoop: 0,     .clearLoop: 0
        ])
    ]
}
