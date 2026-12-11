// Renders SmeartronicsExtensionMainView offscreen at a range of window sizes and
// writes a PNG for each, so the panel's behaviour under resizing can be inspected
// rather than reasoned about.

import AppKit
import AudioToolbox
import SwiftUI

@MainActor
func render(width: CGFloat, height: CGFloat, to path: String,
            configure: (AUParameterTree, PanelHelp) -> Void = { _, _ in }) {
    let tree = SmeartronicsExtensionParameterSpecs.createAUParameterTree()
    let help = PanelHelp()
    configure(tree, help)
    let group = ObservableAUParameterGroup(tree)
    let view = SmeartronicsExtensionMainView(parameterTree: group, audioUnit: nil, help: help)
        .frame(width: width, height: height)

    // Drawn through a real NSHostingView in an offscreen window rather than
    // ImageRenderer, which cannot draw AppKit-backed views: the panel's ScrollView
    // came out blank and its preset menu as a placeholder glyph.
    let frame = NSRect(x: 0, y: 0, width: width, height: height)
    let host = NSHostingView(rootView: view)
    host.frame = frame
    let window = NSWindow(contentRect: frame, styleMask: [.borderless],
                          backing: .buffered, defer: false)
    window.contentView = host
    window.appearance = NSAppearance(named: .darkAqua)
    host.layoutSubtreeIfNeeded()
    // Two run-loop turns let SwiftUI finish its deferred layout passes.
    RunLoop.main.run(until: Date().addingTimeInterval(0.15))
    host.layoutSubtreeIfNeeded()

    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
        print("render failed at \(Int(width))x\(Int(height))")
        return
    }
    host.cacheDisplay(in: host.bounds, to: rep)
    guard let png = rep.representation(using: .png, properties: [:]) else { return }
    try? png.write(to: URL(fileURLWithPath: path))
    print("wrote \(path)  (\(Int(width))x\(Int(height)))")
}

let outDir = CommandLine.arguments[1]
let preferred = SmeartronicsExtensionMainView.preferredSize
print("preferredSize = \(Int(preferred.width)) x \(Int(preferred.height))")

_ = NSApplication.shared
NSApp.setActivationPolicy(.prohibited)

MainActor.assumeIsolated {
    render(width: preferred.width, height: preferred.height, to: "\(outDir)/a-preferred.png")
    render(width: 900, height: 420, to: "\(outDir)/b-900x420.png")
    render(width: 600, height: 500, to: "\(outDir)/c-600x500.png")
    render(width: 460, height: 760, to: "\(outDir)/d-460x760.png")
    render(width: 1200, height: 600, to: "\(outDir)/e-1200x600-tall.png")

    // States the default render never shows: Freeze on with the help line
    // explaining a control, and every readout at an extreme.
    render(width: preferred.width, height: preferred.height, to: "\(outDir)/g-frozen-with-help.png") { tree, help in
        tree.parameter(withAddress: SmeartronicsExtensionParameterAddress.freezeLoop.rawValue)?.value = 1
        help.show("Feedback", ControlInfo.explanation(for: SmeartronicsExtensionParameterAddress.loopFeedback.rawValue),
                  accent: Theme.tape)
    }
    render(width: preferred.width, height: preferred.height, to: "\(outDir)/h-extremes.png") { tree, _ in
        let set = { (a: SmeartronicsExtensionParameterAddress, v: AUValue) in
            tree.parameter(withAddress: a.rawValue)?.value = v
        }
        set(.smearAmount, 0); set(.loopFeedback, 105); set(.recordLevel, 0)
        set(.dryWetMix, 100); set(.reverseMix, 50); set(.stereoWidth, 0)
        set(.feedbackHighPass, 600); set(.feedbackLowPass, 1200); set(.loopTime, 15)
    }
}
