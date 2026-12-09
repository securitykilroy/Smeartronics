//
//  Parameters.swift
//  SmeartronicsExtension
//
//  Created by Ric Messier on 9/11/26.
//

import Foundation
import AudioToolbox

private let readWrite: AudioUnitParameterOptions = [.flag_IsWritable, .flag_IsReadable]

/// Frequency controls span several octaves, so a linear knob taper would bunch
/// everything musically useful into the bottom sliver of the travel.
private let logarithmic: AudioUnitParameterOptions = [.flag_IsWritable, .flag_IsReadable, .flag_DisplayLogarithmic]

let SmeartronicsExtensionParameterSpecs = ParameterTreeSpec {
    ParameterGroupSpec(identifier: "smear", name: "Smear") {
        ParameterSpec(
            address: .smearAmount,
            identifier: "smearAmount",
            name: "Smear",
            units: .percent,
            valueRange: 0.0...100.0,
            defaultValue: 35.0
        )
        ParameterSpec(
            address: .smearSize,
            identifier: "smearSize",
            name: "Smear Length",
            units: .percent,
            valueRange: 0.0...100.0,
            defaultValue: 50.0
        )
    }

    ParameterGroupSpec(identifier: "tape", name: "Tape") {
        ParameterSpec(
            address: .loopTime,
            identifier: "loopTime",
            name: "Loop Time",
            units: .seconds,
            valueRange: 3.0...15.0,
            defaultValue: 7.5
        )
        ParameterSpec(
            address: .loopFeedback,
            identifier: "loopFeedback",
            name: "Feedback",
            units: .percent,
            valueRange: 0.0...110.0,
            defaultValue: 88.0
        )
        ParameterSpec(
            address: .recordLevel,
            identifier: "recordLevel",
            name: "Record Level",
            units: .percent,
            valueRange: 0.0...100.0,
            defaultValue: 70.0
        )
        ParameterSpec(
            address: .tapeDrive,
            identifier: "tapeDrive",
            name: "Tape Drive",
            units: .percent,
            valueRange: 0.0...100.0,
            defaultValue: 45.0
        )
        ParameterSpec(
            address: .wowFlutter,
            identifier: "wowFlutter",
            name: "Wow & Flutter",
            units: .percent,
            valueRange: 0.0...100.0,
            defaultValue: 25.0
        )
    }

    ParameterGroupSpec(identifier: "tone", name: "Feedback Tone") {
        ParameterSpec(
            address: .feedbackHighPass,
            identifier: "feedbackHighPass",
            name: "Low Cut",
            units: .hertz,
            valueRange: 20.0...1200.0,
            defaultValue: 110.0,
            flags: logarithmic
        )
        ParameterSpec(
            address: .feedbackLowPass,
            identifier: "feedbackLowPass",
            name: "High Cut",
            units: .hertz,
            valueRange: 400.0...16000.0,
            defaultValue: 4500.0,
            flags: logarithmic
        )
    }

    ParameterGroupSpec(identifier: "output", name: "Output") {
        ParameterSpec(
            address: .reverseMix,
            identifier: "reverseMix",
            name: "Reverse",
            units: .percent,
            valueRange: 0.0...100.0,
            defaultValue: 0.0
        )
        ParameterSpec(
            address: .stereoWidth,
            identifier: "stereoWidth",
            name: "Width",
            units: .percent,
            valueRange: 0.0...100.0,
            defaultValue: 60.0
        )
        ParameterSpec(
            address: .dryWetMix,
            identifier: "dryWetMix",
            name: "Dry/Wet",
            units: .percent,
            valueRange: 0.0...100.0,
            defaultValue: 60.0
        )
        ParameterSpec(
            address: .outputGain,
            identifier: "outputGain",
            name: "Output",
            units: .linearGain,
            valueRange: 0.0...2.0,
            defaultValue: 1.0
        )
    }

    ParameterGroupSpec(identifier: "transport", name: "Transport") {
        ParameterSpec(
            address: .freezeLoop,
            identifier: "freezeLoop",
            name: "Freeze",
            units: .boolean,
            valueRange: 0.0...1.0,
            defaultValue: 0.0,
            valueStrings: ["Off", "On"]
        )
        ParameterSpec(
            address: .clearLoop,
            identifier: "clearLoop",
            name: "Clear",
            units: .boolean,
            valueRange: 0.0...1.0,
            defaultValue: 0.0,
            valueStrings: ["Idle", "Clear"]
        )
    }
}

extension ParameterSpec {
    init(
        address: SmeartronicsExtensionParameterAddress,
        identifier: String,
        name: String,
        units: AudioUnitParameterUnit,
        valueRange: ClosedRange<AUValue>,
        defaultValue: AUValue,
        unitName: String? = nil,
        flags: AudioUnitParameterOptions = readWrite,
        valueStrings: [String]? = nil,
        dependentParameters: [NSNumber]? = nil
    ) {
        self.init(address: address.rawValue,
                  identifier: identifier,
                  name: name,
                  units: units,
                  valueRange: valueRange,
                  defaultValue: defaultValue,
                  unitName: unitName,
                  flags: flags,
                  valueStrings: valueStrings,
                  dependentParameters: dependentParameters)
    }
}
