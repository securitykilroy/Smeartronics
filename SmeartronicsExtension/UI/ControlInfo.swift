//
//  ControlInfo.swift
//  SmeartronicsExtension
//
//  What each control does, in plain language, and the shared help line that shows
//  it. Tooltips alone are not enough: they take a second to appear, some hosts
//  suppress them, and they do not exist on touch screens. The help line updates the
//  moment the pointer reaches a control or a finger starts turning it.
//

import AudioToolbox
import Observation
import SwiftUI

enum ControlInfo {
    /// One or two sentences: what the control does, and what turning it up sounds like.
    static func explanation(for address: AUParameterAddress) -> String {
        switch SmeartronicsExtensionParameterAddress(rawValue: address) {
        case .smearAmount:
            return "How much each note's attack is blurred before it reaches the tape. At 0 notes stay as played; turned up, every note arrives as a soft swell, like a bowed string."
        case .smearSize:
            return "How long the blur lasts. Short keeps notes defined; long spreads each attack out over a fraction of a second."
        case .loopTime:
            return "The length of the loop: how long before you hear a note again. Moving it while the loop plays bends the pitch of everything on the tape, like slowing a tape machine."
        case .loopFeedback:
            return "How much of each pass survives into the next. Lower settings fade quickly; around 90% layers linger and slowly fade; above 100% the loop keeps building until the tape saturates."
        case .recordLevel:
            return "How loudly your playing is recorded onto the tape. Turn it down to play over the loop without adding to it."
        case .tapeDrive:
            return "Tape saturation. Adds warmth, and lets each new note squash the older layers so the loop does not pile up into a wall."
        case .wowFlutter:
            return "Tape-speed wobble: a slow pitch drift plus a faster flutter. A little makes the loop feel alive; a lot sounds like a worn-out machine."
        case .feedbackHighPass:
            return "Takes bass out of the loop on every pass, so low notes do not build up into rumble. Turned up, older layers grow thinner faster."
        case .feedbackLowPass:
            return "Takes treble out of the loop on every pass, so older layers grow darker and recede behind new ones. Turned down, they darken faster."
        case .reverseMix:
            return "Blends in a backwards copy of the loop. Affects only what you hear, not what is recorded."
        case .stereoWidth:
            return "Spreads the loop around the room. At 0 the loop sits exactly where you played it, panning and all; turned up, it fills the space around your direct sound."
        case .dryWetMix:
            return "The balance between your live playing (dry) and the loop (wet). At 100% you hear only the loop."
        case .outputGain:
            return "The final volume of everything coming out of the plugin."
        case .freezeLoop:
            return "Holds the loop exactly as it is: nothing new is recorded and nothing fades. Keep playing over the top, then release to carry on layering."
        case .clearLoop:
            return "Erases the tape. The loop fades out and starts again empty."
        default:
            return ""
        }
    }

    /// The defaults declared in Parameters.swift, for double-click-to-reset. Looked
    /// up from the spec rather than duplicated, so the two can never disagree.
    static func defaultValue(for address: AUParameterAddress) -> AUValue? {
        defaults[address]
    }

    private static let defaults: [AUParameterAddress: AUValue] = {
        var result: [AUParameterAddress: AUValue] = [:]
        func walk(_ nodes: [NodeSpec]) {
            for node in nodes {
                if let parameter = node as? ParameterSpec {
                    result[parameter.address] = parameter.defaultValue
                } else if let group = node as? ParameterGroupSpec {
                    walk(group.children)
                }
            }
        }
        walk(SmeartronicsExtensionParameterSpecs.children)
        return result
    }()
}

/// The panel-wide help line. Controls report themselves here on hover and while
/// being dragged; the panel shows whichever control is current, or a general
/// how-to when the pointer is elsewhere.
@MainActor
@Observable
final class PanelHelp {
    struct Topic: Equatable {
        var title: String
        var text: String
        var accent: Color
    }

    private(set) var topic: Topic?

    func show(_ title: String, _ text: String, accent: Color) {
        topic = Topic(title: title, text: text, accent: accent)
    }

    /// Only clears if `title` is still the one showing, so leaving one control does
    /// not wipe the help that the next control has already put up.
    func hide(_ title: String) {
        if topic?.title == title { topic = nil }
    }
}
