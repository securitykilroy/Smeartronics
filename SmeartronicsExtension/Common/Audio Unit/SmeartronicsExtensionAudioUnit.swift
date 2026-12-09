//
//  SmeartronicsExtensionAudioUnit.swift
//  SmeartronicsExtension
//
//  Created by Ric Messier on 9/11/26.
//

import AVFoundation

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
        outputBus?.maximumChannelCount = 2
        
        // Create the input and output busses.
        inputBus.initialize(format, 8);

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
    
    public override var channelCapabilities: [NSNumber] {
        get {
            return [NSNumber(value: 2), NSNumber(value: 2)]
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
    // Read by the SwiftUI panel's loop indicator. These are plain scalar reads of
    // values the render thread publishes once per block.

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
        kernel.initialize(Int32(inputChannelCount), Int32(outputChannelCount), outputBus!.format.sampleRate)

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

            // Negative numbers denote user presets, whose state the base class
            // restores through fullState for us.
            if preset.number >= 0, preset.number < SmeartronicsFactoryPresets.all.count {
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
            return self!.kernel.getParameter(param.address)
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
}
