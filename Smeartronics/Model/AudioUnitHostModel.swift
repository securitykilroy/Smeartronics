//
//  AudioUnitHostModel.swift
//  Smeartronics
//
//  Created by Ric Messier on 9/11/26.
//

import SwiftUI
import CoreMIDI
import AudioToolbox
import AVFAudio

@MainActor
@Observable
class AudioUnitHostModel {
    /// The playback engine used to play audio.
    private let playEngine = SimplePlayEngine()

    /// The model providing information about the current Audio Unit
    var viewModel = AudioUnitViewModel()

    var isPlaying: Bool { playEngine.isPlaying }
    
    var audioUnitCrashed = false

    /// Audio Component Description
    let type: String
    let subType: String
    let manufacturer: String

    let wantsAudio: Bool
    let wantsMIDI: Bool
    let isFreeRunning: Bool

    let auValString: String
    
    private let instanceInvalidationNotifcation = Notification.Name(String(kAudioComponentInstanceInvalidationNotification))

    var validationResult: AudioComponentValidationResult?
    var currentValidationData: String?

    /// What the app is doing right now, so the window can say so rather than
    /// sitting there looking identical whether it worked or not.
    enum Stage: Equatable {
        case searching
        case loading
        case validating
        case ready
        case notInstalled
        case failed(String)

        var isWorking: Bool {
            switch self {
            case .searching, .loading, .validating: return true
            case .ready, .notInstalled, .failed: return false
            }
        }

        var label: String {
            switch self {
            case .searching:    return "Looking for the Audio Unit…"
            case .loading:      return "Loading the Audio Unit…"
            case .validating:   return "Validating…"
            case .ready:        return "Ready"
            case .notInstalled: return "Not installed"
            case .failed(let reason): return reason
            }
        }
    }

    var stage: Stage = .searching

    /// Details of the installed component, read back from the system rather than
    /// from our own build settings, so this reflects what a DAW would actually find.
    struct InstalledComponent {
        var name: String
        var manufacturer: String
        var version: String
        var isSandboxSafe: Bool
    }

    var installed: InstalledComponent?

    
    init(type: String = "aufx", subType: String = "SMTR", manufacturer: String = "WHAK") {
        self.type = type
        self.subType = subType
        self.manufacturer = manufacturer
        let wantsAudio = type.fourCharCode == kAudioUnitType_MusicEffect || type.fourCharCode == kAudioUnitType_Effect
        self.wantsAudio = wantsAudio

        let wantsMIDI = type.fourCharCode == kAudioUnitType_MIDIProcessor ||
        type.fourCharCode == kAudioUnitType_MusicDevice ||
        type.fourCharCode == kAudioUnitType_MusicEffect
        self.wantsMIDI = wantsMIDI

        let isFreeRunning = type.fourCharCode == kAudioUnitType_MIDIProcessor ||
        type.fourCharCode == kAudioUnitType_MusicDevice ||
        type.fourCharCode == kAudioUnitType_Generator
        self.isFreeRunning = isFreeRunning

        auValString = "\(type) \(subType) \(manufacturer)"

        setupNotifications()
        loadAudioUnit()
    }

    /// Asks the system what it has registered for our component description. This is
    /// the question the user actually cares about: a DAW will find the plugin if and
    /// only if something comes back here.
    func refreshInstallationStatus() {
        var description = AudioComponentDescription()
        description.componentType = type.fourCharCode ?? 0
        description.componentSubType = subType.fourCharCode ?? 0
        description.componentManufacturer = manufacturer.fourCharCode ?? 0
        description.componentFlags = 0
        description.componentFlagsMask = 0

        let matches = AVAudioUnitComponentManager.shared().components(matching: description)

        if let component = matches.first {
            installed = InstalledComponent(name: component.name,
                                           manufacturer: component.manufacturerName,
                                           version: component.versionString,
                                           isSandboxSafe: component.isSandboxSafe)
        } else {
            installed = nil
        }
    }

    private func loadAudioUnit() {
        Task {
            refreshInstallationStatus()

            guard installed != nil else {
                stage = .notInstalled
                viewModel = AudioUnitViewModel(showAudioControls: false,
                                               showMIDIContols: false,
                                               title: auValString,
                                               message: "Not registered with the system.",
                                               viewController: nil)
                return
            }

            stage = .loading
            let viewController = await playEngine.initComponent(type: type, subType: subType, manufacturer: manufacturer)

            self.viewModel = AudioUnitViewModel(showAudioControls: self.wantsAudio,
                                                showMIDIContols: self.wantsMIDI,
                                                title: self.auValString,
                                                message: "Successfully loaded (\(self.auValString))",
                                                viewController: viewController)

            if self.isFreeRunning {
                self.playEngine.startPlaying()
            }

            guard let audioUnit = playEngine.avAudioUnit else {
                stage = .failed("Loaded, but the audio unit could not be instantiated.")
                return
            }

            stage = .validating
            let (validationResult, validationData) = await validateAU(audioUnit: audioUnit)
            self.validationResult = validationResult
            self.currentValidationData = validationData
            self.stage = .ready
        }
    }
    
    private func setupNotifications() {
        let notificationName = Notification.Name(instanceInvalidationNotifcation.rawValue)
        NotificationCenter.default.addObserver(forName: notificationName, object: nil, queue: nil) { [weak self] notification in
            guard let self = self else { return }
            if let _ = notification.object as? AUAudioUnit {
                Task { @MainActor in
                    self.audioUnitCrashed = true
                }
            }
        }
    }
    
    private func validateAU(audioUnit: AVAudioUnit) async -> (AudioComponentValidationResult, String) {
        await withCheckedContinuation { continuation in
            let validationParameters: [String: Any] = ["ForceValidation": true]

            AudioComponentValidateWithResults(audioUnit.auAudioUnit.component, validationParameters as CFDictionary) { @Sendable result, output in
                let formattedOutput: String

                if let validationDict = output as? [String: Any],
                   let rawOutput = validationDict["Output"] as? [String] {
                    formattedOutput = rawOutput.joined(separator: "\n")
                } else {
                    formattedOutput = "Validation probably crashed"
                }

                print(formattedOutput)
                
                continuation.resume(returning: (result, formattedOutput))
            }
        }
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self, name: instanceInvalidationNotifcation, object: nil)
    }

    func startPlaying() {
        playEngine.startPlaying()
    }

    func stopPlaying() {
        playEngine.stopPlaying()
    }
}
