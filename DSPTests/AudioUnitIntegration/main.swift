import AVFoundation
import Foundation

// Supply saved state without writing to the user's preset directory.
final class PresetUnit: SmeartronicsExtensionAudioUnit, @unchecked Sendable {
    var savedState: [String: Any]?
    override func presetState(for userPreset: AUAudioUnitPreset) throws -> [String: Any] {
        guard let savedState else { throw CocoaError(.fileNoSuchFile) }
        return savedState
    }
}

let description = AudioComponentDescription(componentType: kAudioUnitType_Effect,
    componentSubType: 0x534D5452, componentManufacturer: 0x5748414B,
    componentFlags: 0, componentFlagsMask: 0)
let unit = try PresetUnit(componentDescription: description, options: [])
unit.setupParameterTree(SmeartronicsExtensionParameterSpecs.createAUParameterTree())
let mix = unit.parameterTree!.parameter(withAddress: SmeartronicsExtensionParameterAddress.dryWetMix.rawValue)!
mix.value = 23
unit.savedState = unit.fullState
precondition(unit.savedState != nil, "Audio Unit must provide preset state")
mix.value = 81
let preset = AUAudioUnitPreset()
preset.number = -1
preset.name = "Regression preset"
unit.currentPreset = preset
precondition(mix.value == 23, "User preset must restore parameter values")
precondition(unit.currentPreset?.number == -1)
unit.savedState = nil
let missing = AUAudioUnitPreset()
missing.number = -2
missing.name = "Missing preset"
unit.currentPreset = missing
precondition(unit.currentPreset?.number == -1 && mix.value == 23,
             "Failed preset restoration must preserve current preset and values")
print("PASS: saved preset restoration and missing-preset handling")

precondition(Thread.isMainThread)
let controller = AudioUnitViewController()
let mainUnit = try controller.createAudioUnit(with: description)
precondition(mainUnit.parameterTree?.allParameters.count == 15)
print("PASS: Audio Unit creation on the main thread")

final class Completion: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    func finish() { lock.lock(); finished = true; lock.unlock() }
    var isFinished: Bool { lock.lock(); defer { lock.unlock() }; return finished }
}
let completion = Completion()
DispatchQueue.global().async {
    do {
        let backgroundUnit = try controller.createAudioUnit(with: description)
        precondition(backgroundUnit.parameterTree?.allParameters.count == 15)
        completion.finish()
    } catch { fatalError("Background factory failed: \(error)") }
}
let deadline = Date().addingTimeInterval(10)
while !completion.isFinished && Date() < deadline {
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
}
precondition(completion.isFinished, "Background factory must complete without deadlock")
print("PASS: Audio Unit creation from a background thread")
