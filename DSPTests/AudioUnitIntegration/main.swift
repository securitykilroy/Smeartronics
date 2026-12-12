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

// Stereo into a 5.1 bus: the upmix Logic offers as "Stereo->5.1".
let caps = mainUnit.channelCapabilities!.map(\.intValue)
precondition(stride(from: 0, to: caps.count, by: 2).contains { caps[$0] == 2 && caps[$0 + 1] == 6 },
             "Must offer stereo to 5.1")
// C L R Ls Rs LFE, so roles have to come from the labels rather than position.
let surround = AVAudioFormat(standardFormatWithSampleRate: 48_000,
                             channelLayout: AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_MPEG_5_1_D)!)
precondition(SmeartronicsExtensionAudioUnit.speakerRoles(of: surround) == [2, 0, 1, 4, 5, 3],
             "Speaker roles must follow the layout's labels")
precondition(SmeartronicsExtensionAudioUnit.lfeChannelIndex(of: surround) == 5)
let upmixUnit = try SmeartronicsExtensionAudioUnit(componentDescription: description, options: [])
try upmixUnit.inputBusses[0].setFormat(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!)
try upmixUnit.outputBusses[0].setFormat(surround)
try upmixUnit.allocateRenderResources()
upmixUnit.deallocateRenderResources()
do {
    try upmixUnit.inputBusses[0].setFormat(AVAudioFormat(standardFormatWithSampleRate: 48_000,
        channelLayout: AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_MPEG_3_0_A)!))
    try upmixUnit.allocateRenderResources()
    fatalError("3 in, 6 out must be refused")
} catch {}
print("PASS: stereo to 5.1 upmix format and layout roles")

// A host may pass no output buffers, or hand over the same memory for input and
// output. Either way an upmix must render what it does into separate buffers.
enum OutputBuffers { case separate, none, sharedWithInput }

func renderUpmix(inputs: Int, buffers: OutputBuffers, bypassed: Bool) throws -> [[Float]] {
    let unit = try SmeartronicsExtensionAudioUnit(componentDescription: description, options: [])
    unit.setupParameterTree(SmeartronicsExtensionParameterSpecs.createAUParameterTree())
    let frames = 256, outputs = 6
    unit.maximumFramesToRender = AUAudioFrameCount(frames)
    try unit.inputBusses[0].setFormat(
        AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: AVAudioChannelCount(inputs))!)
    // L R C LFE Ls Rs, so the centre is written after the front pair.
    try unit.outputBusses[0].setFormat(AVAudioFormat(standardFormatWithSampleRate: 48_000,
        channelLayout: AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_MPEG_5_1_A)!))
    unit.shouldBypassEffect = bypassed
    try unit.allocateRenderResources()
    defer { unit.deallocateRenderResources() }

    let memory = (0..<outputs).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: frames) }
    defer { memory.forEach { $0.deallocate() } }
    let list = AudioBufferList.allocate(maximumBuffers: outputs)
    defer { free(list.unsafeMutablePointer) }
    let bytes = UInt32(frames * MemoryLayout<Float>.size)

    let pull: AURenderPullInputBlock = { _, _, count, _, data in
        let input = UnsafeMutableAudioBufferListPointer(data)
        for c in 0..<input.count {
            if buffers == .sharedWithInput { input[c].mData = UnsafeMutableRawPointer(memory[c]) }
            let samples = input[c].mData!.assumingMemoryBound(to: Float.self)
            for i in 0..<Int(count) { samples[i] = sin(Float(i) * 0.05 * Float(c + 1)) * 0.5 }
        }
        return noErr
    }

    let render = unit.renderBlock
    var result = [[Float]](repeating: [], count: outputs)
    for block in 0..<4 {
        for c in 0..<outputs {
            list[c] = AudioBuffer(mNumberChannels: 1, mDataByteSize: bytes,
                                  mData: buffers == .none ? nil : UnsafeMutableRawPointer(memory[c]))
        }
        var flags: UInt32 = 0
        var time = AudioTimeStamp()
        time.mSampleTime = Double(block * frames)
        time.mFlags = .sampleTimeValid
        let status = render(&flags, &time, AUAudioFrameCount(frames), 0, list.unsafeMutablePointer, pull)
        precondition(status == noErr, "Render failed: \(status)")
        precondition(Set(list.map { $0.mData }).count == outputs && !list.contains { $0.mData == nil },
                     "Every output channel needs its own memory")
        for c in 0..<outputs {
            let samples = list[c].mData!.assumingMemoryBound(to: Float.self)
            result[c] += UnsafeBufferPointer(start: samples, count: frames)
        }
    }
    return result
}

for inputs in [1, 2] {
    for bypassed in [false, true] {
        let expected = try renderUpmix(inputs: inputs, buffers: .separate, bypassed: bypassed)
        precondition(expected.joined().contains { abs($0) > 0.1 }, "Upmix must produce sound")
        for buffers in [OutputBuffers.none, .sharedWithInput] {
            let actual = try renderUpmix(inputs: inputs, buffers: buffers, bypassed: bypassed)
            precondition(actual == expected, "\(inputs) to 6, \(buffers), bypass \(bypassed): output differs")
        }
    }
}
print("PASS: upmix with host-omitted and shared output buffers")
