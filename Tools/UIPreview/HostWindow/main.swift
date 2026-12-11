// Renders the containing app's window offscreen so its layout can be inspected.
import AppKit
import SwiftUI

@MainActor
func shoot(_ model: AudioUnitHostModel, _ name: String) {
    let renderer = ImageRenderer(content: ContentView(hostModel: model).frame(width: 500))
    renderer.scale = 2.0
    guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:]) else {
        print("render failed: \(name)"); return
    }
    let path = CommandLine.arguments[1] + "/" + name + ".png"
    try? png.write(to: URL(fileURLWithPath: path))
    print("wrote \(name).png")
}

MainActor.assumeIsolated {
    let model = AudioUnitHostModel()

    // As launched: the component manager has nothing registered for an unsigned
    // command-line build, so this is the "not installed" presentation.
    shoot(model, "state-not-installed")

    // Force the happy path to check that presentation too.
    model.installed = .init(name: "WasHere Associates: Smeartronics",
                            manufacturer: "WasHere Associates",
                            version: "1.0.0",
                            isSandboxSafe: true)
    model.stage = .validating
    shoot(model, "state-validating")

    model.stage = .ready
    model.validationResult = .passed
    model.currentValidationData = "PASS"
    model.viewModel = AudioUnitViewModel(showAudioControls: true, showMIDIContols: false,
                                         title: "aufx SMTR WHAK",
                                         message: "Successfully loaded",
                                         viewController: ViewController())
    shoot(model, "state-ready")
}
