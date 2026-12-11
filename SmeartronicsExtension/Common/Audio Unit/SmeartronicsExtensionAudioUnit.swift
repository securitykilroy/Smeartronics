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
    
    /// Matching in/out pairs from mono up to 7.1. Every channel runs its own loop,
    /// so any count works the same way; 8 is where the kernel's fixed-size
    /// per-sample scratch stops.
    public override var channelCapabilities: [NSNumber] {
        get {
            return (1...Int(kernel.maxChannels())).flatMap {
                [NSNumber(value: $0), NSNumber(value: $0)]
            }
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
		
        if outputChannelCount != inputChannelCount {
            setRenderResourcesAllocated(false)
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_FailedInitialization), userInfo: nil)
        }

        inputBus.allocateRenderResources(self.maximumFramesToRender);

		kernel.setMusicalContextBlock(self.musicalContextBlock)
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
        guard let layout = format.channelLayout else { return -1 }
        let tag = layout.layoutTag

        if tag == kAudioChannelLayoutTag_UseChannelBitmap {
            let bitmap = layout.layout.pointee.mChannelBitmap.rawValue
            let lfe = AudioChannelBitmap.bit_LFEScreen.rawValue
            guard bitmap & lfe != 0 else { return -1 }
            // Bitmap layouts are ordered by bit, so the LFE's index is the number
            // of channels whose bits come before it.
            return Int32((bitmap & (lfe - 1)).nonzeroBitCount)
        }

        let labels = tag == kAudioChannelLayoutTag_UseChannelDescriptions
            ? channelLabels(in: layout.layout)
            : channelLabels(forTag: tag)
        guard let index = labels.firstIndex(where: {
            $0 == kAudioChannelLabel_LFEScreen || $0 == kAudioChannelLabel_LFE2
        }) else { return -1 }
        return Int32(index)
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
