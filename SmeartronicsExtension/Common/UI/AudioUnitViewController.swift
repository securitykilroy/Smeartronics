//
//  AudioUnitViewController.swift
//  SmeartronicsExtension
//
//  Created by Ric Messier on 9/11/26.
//

import Combine
import CoreAudioKit
import os
import SwiftUI

private let log = Logger(subsystem: "com.washere.SmeartronicsExtension", category: "AudioUnitViewController")

@MainActor
public class AudioUnitViewController: AUViewController, AUAudioUnitFactory {
    var audioUnit: AUAudioUnit?
    
    var hostingController: HostingController<SmeartronicsExtensionMainView>?
    
    private var observation: NSKeyValueObservation?

	/* iOS View lifcycle
	public override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)

		// Recreate any view related resources here..
	}

	public override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)

		// Destroy any view related content here..
	}
	*/

	/* macOS View lifcycle
	public override func viewWillAppear() {
		super.viewWillAppear()
		
		// Recreate any view related resources here..
	}

	public override func viewDidDisappear() {
		super.viewDidDisappear()

		// Destroy any view related content here..
	}
	*/

	deinit {
	}

    public override func viewDidLoad() {
        super.viewDidLoad()
        
        // Accessing the `audioUnit` parameter prompts the AU to be created via createAudioUnit(with:)
        guard let audioUnit = self.audioUnit else {
            return
        }
        configureSwiftUIView(audioUnit: audioUnit)
    }
    
    nonisolated public func createAudioUnit(with componentDescription: AudioComponentDescription) throws -> AUAudioUnit {
        if Thread.isMainThread {
            return try MainActor.assumeIsolated {
                try makeAudioUnit(with: componentDescription)
            }
        }
        return try DispatchQueue.main.sync {
            try makeAudioUnit(with: componentDescription)
        }
    }

    private func makeAudioUnit(with description: AudioComponentDescription) throws -> AUAudioUnit {
        let unit = try SmeartronicsExtensionAudioUnit(componentDescription: description, options: [])
        unit.setupParameterTree(SmeartronicsExtensionParameterSpecs.createAUParameterTree())
        audioUnit = unit
        observation = unit.observe(\.allParameterValues, options: [.new]) { [weak unit] _, _ in
            guard let tree = unit?.parameterTree else { return }
            for param in tree.allParameters { param.value = param.value }
        }
        DispatchQueue.main.async { [weak self] in
            self?.configureSwiftUIView(audioUnit: unit)
        }
        return unit
    }

    private func configureSwiftUIView(audioUnit: AUAudioUnit) {
        if let host = hostingController {
            host.removeFromParent()
            host.view.removeFromSuperview()
        }
        
        guard let observableParameterTree = audioUnit.observableParameterTree else {
            return
        }
        let content = SmeartronicsExtensionMainView(
            parameterTree: observableParameterTree,
            audioUnit: audioUnit as? SmeartronicsExtensionAudioUnit
        )
        let host = HostingController(rootView: content)
        self.addChild(host)
        host.view.frame = self.view.bounds
        self.view.addSubview(host.view)
        hostingController = host
        
        // Ask the host to open the window at the size the wide layout wants. Without
        // this the host picks its own default, which was squarer than the panel and
        // cut the right-hand controls off. Anything narrower is still handled by the
        // panel's own arrangements, so this is a preference, not a requirement.
        preferredContentSize = SmeartronicsExtensionMainView.preferredSize

        // Make sure the SwiftUI view fills the full area provided by the view controller
        host.view.translatesAutoresizingMaskIntoConstraints = false
        host.view.topAnchor.constraint(equalTo: self.view.topAnchor).isActive = true
        host.view.leadingAnchor.constraint(equalTo: self.view.leadingAnchor).isActive = true
        host.view.trailingAnchor.constraint(equalTo: self.view.trailingAnchor).isActive = true
        host.view.bottomAnchor.constraint(equalTo: self.view.bottomAnchor).isActive = true
        self.view.bringSubviewToFront(host.view)
    }
    
}
