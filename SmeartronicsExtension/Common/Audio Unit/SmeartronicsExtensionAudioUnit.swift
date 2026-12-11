//
//  SmeartronicsExtensionAudioUnit.swift
//  SmeartronicsExtension
//
//  Created by Ric Messier on 9/11/26.
//

import AVFoundation
import os

public class SmeartronicsExtensionAudioUnit: AUAudioUnit, @unchecked Sendable
{
	// C++ Objects
	var kernel = SmeartronicsExtensionDSPKernel()
    var processHelper: AUProcessHelper?
    var inputBus = BufferedInputBus()

	private var outputBus: AUAudioUnitBus?
    private var _inputBusses: AUAudioUnitBusArray!
    private var _outputBusses: AUAudioUnitBusArray!
    private var _currentPreset: AUAudioUnitPreset?

	@objc override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions) throws {
		let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
		try super.init(componentDescription: componentDescription, options: options)
		outputBus = try AUAudioUnitBus(format: format)
        outputBus?.maximumChannelCount = AVAudioChannelCount(kernel.maxChannels())
        
        // Create the input and output busses.
        inputBus.initialize(format, AVAudioChannelCount(kernel.maxChannels()));

        // Create the input and output bus arrays.
        _inputBusses = AUAudioUnitBusArray(audioUnit: self, busType: AUAudioUnitBusType.input, busses: [inputBus.bus!])
        
        // Create the input and output bus arrays.
		_outputBusses = AUAudioUnitBusArray(audioUnit: self, busType: AUAudioUnitBusType.output, busses: [outputBus!])
        
        processHelper = AUProcessHelper(&kernel, &inputBus)
	}

    public override var inputBusses: AUAudioUnitBusArray {
        return _inputBusses
    }

    public override var outputBusses: AUAudioUnitBusArray {
        return _outputBusses
    }
    
    /// Matching in/out pairs from mono up to 7.1, plus mono and stereo upmixed to
    /// every larger count, so the effect can sit on a mono or stereo source
    /// (an instrument, say) in a surround channel strip. Every output channel runs
    /// its own loop; 8 is where the kernel's fixed-size per-sample scratch stops.
    public override var channelCapabilities: [NSNumber] {
        get {
            return Self.channelPairs(max: Int(kernel.maxChannels())).flatMap {
                [NSNumber(value: $0.inputs), NSNumber(value: $0.outputs)]
            }
        }
    }

    static func channelPairs(max: Int) -> [(inputs: Int, outputs: Int)] {
        (1...max).flatMap { outputs in
            (1...min(outputs, 2)).map { (inputs: $0, outputs: outputs) }
                + (outputs > 2 ? [(inputs: outputs, outputs: outputs)] : [])
        }
    }

    public override var  maximumFramesToRender: AUAudioFrameCount {
        get {
            return kernel.maximumFramesToRender()
        }

        set {
            kernel.setMaximumFramesToRender(newValue)
        }
    }

    public override var  shouldBypassEffect: Bool {
        get {
            return kernel.isBypassed()
        }

        set {
            kernel.setBypass(newValue)
        }
    }

    /// A loop at high feedback keeps sounding long after the last note. Hosts use
    /// this to decide how long to keep rendering after transport stop, and to size
    /// the tail on an offline bounce.
    public override var tailTime: TimeInterval {
        return 30.0
    }

    // MARK: - Metering
    //
    // Read by the SwiftUI panel through atomic snapshots published by rendering.

    /// Playback head position within the loop, 0..1.
    public var loopPhase: Float {
        return kernel.loopPhase()
    }

    /// Smoothed peak level of the tape playback, roughly 0..1.
    public var loopLevel: Float {
        return kernel.loopLevel()
    }

    /// Loop length actually in effect, which trails the knob while varispeed glides.
    public var loopSeconds: Float {
        return kernel.currentLoopSeconds()
    }
	
    // MARK: - Rendering
    public override var internalRenderBlock: AUInternalRenderBlock {
        return processHelper!.internalRenderBlock()
    }

    // Allocate resources required to render.
    // Subclassers should call the superclass implementation.
    public override func allocateRenderResources() throws {
        let inputChannelCount = self.inputBusses[0].format.channelCount
        let outputChannelCount = self.outputBusses[0].format.channelCount
		
        if !SmeartronicsExtensionDSPKernel.supportsChannels(Int32(inputChannelCount), Int32(outputChannelCount)) {
            setRenderResourcesAllocated(false)
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_FailedInitialization), userInfo: nil)
        }

        inputBus.allocateRenderResources(self.maximumFramesToRender);

		kernel.setMusicalContextBlock(self.musicalContextBlock)
        for (channel, role) in Self.speakerRoles(of: outputBus!.format).enumerated() {
            kernel.setOutputRole(Int32(channel), role)
        }
        kernel.initialize(Int32(inputChannelCount), Int32(outputChannelCount), outputBus!.format.sampleRate,
                          Self.lfeChannelIndex(of: outputBus!.format))

        processHelper?.setChannelCount(inputChannelCount, outputChannelCount)

        // initialize() rebuilds the tape and snaps every smoother, so push the
        // current parameter values back down into the kernel afterwards.
        if let tree = parameterTree {
            for param in tree.allParameters {
                kernel.setParameter(param.address, param.value)
            }
        }

		try super.allocateRenderResources()
	}

    // Deallocate resources allocated in allocateRenderResourcesAndReturnError:
    // Subclassers should call the superclass implementation.
    public override func deallocateRenderResources() {
        
        // Deallocate your resources.
        kernel.deInitialize()
        
        super.deallocateRenderResources()
    }

    // MARK: - Presets

    public override var supportsUserPresets: Bool {
        return true
    }

    public override var factoryPresets: [AUAudioUnitPreset]? {
        return SmeartronicsFactoryPresets.all.enumerated().map { index, preset in
            let auPreset = AUAudioUnitPreset()
            auPreset.number = index
            auPreset.name = preset.name
            return auPreset
        }
    }

    public override var currentPreset: AUAudioUnitPreset? {
        get {
            return _currentPreset
        }
        set {
            guard let preset = newValue else {
                _currentPreset = nil
                return
            }

            if preset.number < 0 {
                do {
                    fullState = try presetState(for: preset)
                } catch {
                    Logger(subsystem: "com.washere.SmeartronicsExtension", category: "Presets")
                        .error("Unable to restore user preset: \(error.localizedDescription)")
                    return
                }
            } else {
                guard preset.number < SmeartronicsFactoryPresets.all.count else { return }
                apply(SmeartronicsFactoryPresets.all[preset.number])
            }
            _currentPreset = preset
        }
    }

    private func apply(_ preset: SmeartronicsFactoryPresets.Preset) {
        guard let tree = parameterTree else { return }
        for (address, value) in preset.values {
            tree.parameter(withAddress: address.rawValue)?.value = value
        }
    }

	public func setupParameterTree(_ parameterTree: AUParameterTree) {
		self.parameterTree = parameterTree

		// Set the Parameter default values before setting up the parameter callbacks
		for param in parameterTree.allParameters {
            kernel.setParameter(param.address, param.value)
		}

		setupParameterCallbacks()
	}

	private func setupParameterCallbacks() {
		// implementorValueObserver is called when a parameter changes value.
		parameterTree?.implementorValueObserver = { [weak self] param, value -> Void in
            self?.kernel.setParameter(param.address, value)
		}

		// implementorValueProvider is called when the value needs to be refreshed.
		parameterTree?.implementorValueProvider = { [weak self] param in
            return self?.kernel.getParameter(param.address) ?? 0
		}

		// A function to provide string representations of parameter values.
		parameterTree?.implementorStringFromValueCallback = { param, valuePtr in
			guard let value = valuePtr?.pointee else {
				return "-"
			}
            return SmeartronicsExtensionAudioUnit.displayString(for: param, value: value)
		}
	}

    /// Hosts show this in generic views, automation lanes and preset browsers, so it
    /// is worth spelling out units rather than printing a bare number.
    static func displayString(for param: AUParameter, value: AUValue) -> String {
        switch param.unit {
        case .boolean:
            return value >= 0.5 ? "On" : "Off"
        case .seconds:
            return String(format: "%.2f s", value)
        case .hertz:
            return value >= 1000
                ? String(format: "%.2f kHz", value / 1000)
                : String(format: "%.0f Hz", value)
        case .percent:
            return String(format: "%.0f %%", value)
        case .linearGain:
            if value <= 0.0001 { return "-inf dB" }
            return String(format: "%.1f dB", 20 * log10(value))
        default:
            return String(format: "%.2f", value)
        }
    }

    // MARK: - Channel layout

    /// Index of the LFE channel in `format`'s channel layout, or -1 if it has
    /// none. The LFE bypasses the loop, so it has to be found by label: its
    /// position differs between layouts (5.1 puts it fourth in some orderings and
    /// sixth in others).
    static func lfeChannelIndex(of format: AVAudioFormat) -> Int32 {
        guard let index = channelLabels(of: format).firstIndex(where: {
            $0 == kAudioChannelLabel_LFEScreen || $0 == kAudioChannelLabel_LFE2
        }) else { return -1 }
        return Int32(index)
    }

    /// The kernel's SpeakerRole for each channel of `format`, used to spread a
    /// mono or stereo input over a surround layout. Empty when the host gives no
    /// layout, in which case the kernel assumes the usual order for the count.
    static func speakerRoles(of format: AVAudioFormat) -> [Int32] {
        let labels = channelLabels(of: format)
        guard labels.count == Int(format.channelCount) else { return [] }
        return labels.map { label -> Int32 in
            switch label {
            case kAudioChannelLabel_Left: return 0
            case kAudioChannelLabel_Right: return 1
            case kAudioChannelLabel_Center, kAudioChannelLabel_Mono: return 2
            case kAudioChannelLabel_LFEScreen, kAudioChannelLabel_LFE2: return 3
            case kAudioChannelLabel_LeftSurround, kAudioChannelLabel_LeftCenter,
                 kAudioChannelLabel_RearSurroundLeft, kAudioChannelLabel_LeftWide,
                 kAudioChannelLabel_LeftSurroundDirect, kAudioChannelLabel_VerticalHeightLeft,
                 kAudioChannelLabel_TopBackLeft,
                 kAudioChannelLabel_LeftTopMiddle, kAudioChannelLabel_LeftTopRear:
                return 4
            case kAudioChannelLabel_RightSurround, kAudioChannelLabel_RightCenter,
                 kAudioChannelLabel_RearSurroundRight, kAudioChannelLabel_RightWide,
                 kAudioChannelLabel_RightSurroundDirect, kAudioChannelLabel_VerticalHeightRight,
                 kAudioChannelLabel_TopBackRight,
                 kAudioChannelLabel_RightTopMiddle, kAudioChannelLabel_RightTopRear:
                return 5
            default: return 6
            }
        }
    }

    /// The label of each channel in `format`'s layout, in channel order, or
    /// empty if it has none.
    static func channelLabels(of format: AVAudioFormat) -> [AudioChannelLabel] {
        guard let layout = format.channelLayout else { return [] }
        let tag = layout.layoutTag
        switch tag {
        case kAudioChannelLayoutTag_UseChannelBitmap:
            // Bitmap layouts are ordered by bit, and the first 18 bits match the
            // labels one above them (bit 0 is Left, label 1).
            let bitmap = layout.layout.pointee.mChannelBitmap.rawValue
            return (0..<32).compactMap { bit in
                guard bitmap & (1 << bit) != 0 else { return nil }
                return bit < 18 ? AudioChannelLabel(bit + 1) : kAudioChannelLabel_Unknown
            }
        case kAudioChannelLayoutTag_UseChannelDescriptions:
            return channelLabels(in: layout.layout)
        default:
            return channelLabels(forTag: tag)
        }
    }

    /// Expands a standard layout tag into the label of each of its channels.
    private static func channelLabels(forTag tag: AudioChannelLayoutTag) -> [AudioChannelLabel] {
        var tag = tag
        let specifierSize = UInt32(MemoryLayout<AudioChannelLayoutTag>.size)
        var size: UInt32 = 0
        guard AudioFormatGetPropertyInfo(kAudioFormatProperty_ChannelLayoutForTag,
                                         specifierSize, &tag, &size) == noErr,
              size >= UInt32(MemoryLayout<AudioChannelLayout>.size) else { return [] }

        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size),
                                                   alignment: MemoryLayout<AudioChannelLayout>.alignment)
        defer { raw.deallocate() }
        guard AudioFormatGetProperty(kAudioFormatProperty_ChannelLayoutForTag,
                                     specifierSize, &tag, &size, raw) == noErr else { return [] }
        return channelLabels(in: UnsafePointer(raw.assumingMemoryBound(to: AudioChannelLayout.self)))
    }

    /// Reads the variable-length channel description array that trails an
    /// AudioChannelLayout. Swift imports it as a one-element tuple, so it has to
    /// be walked through a pointer.
    private static func channelLabels(in layout: UnsafePointer<AudioChannelLayout>) -> [AudioChannelLabel] {
        let count = Int(layout.pointee.mNumberChannelDescriptions)
        guard count > 0,
              let offset = MemoryLayout<AudioChannelLayout>.offset(of: \.mChannelDescriptions) else { return [] }
        let first = (UnsafeRawPointer(layout) + offset).assumingMemoryBound(to: AudioChannelDescription.self)
        return (0..<count).map { first[$0].mChannelLabel }
    }
}
