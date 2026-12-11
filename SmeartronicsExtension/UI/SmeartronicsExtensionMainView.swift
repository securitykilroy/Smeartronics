//
//  SmeartronicsExtensionMainView.swift
//  SmeartronicsExtension
//
//  Created by Ric Messier on 9/11/26.
//
//  The panel is laid out in signal order, left to right: Smear softens the input,
//  the Tape Loop records and repeats it, Ageing is what each pass loses, and Output
//  is what you hear. Each stage is numbered and says in one line what it is for; a
//  help line along the bottom explains whichever control the pointer is on.
//

import AudioToolbox
import Combine
import SwiftUI

struct SmeartronicsExtensionMainView: View {
    var parameterTree: ObservableAUParameterGroup

    /// Supplied so the panel can poll the render thread's loop position and offer
    /// the factory presets. Optional so the view still builds and previews without
    /// a live Audio Unit behind it.
    var audioUnit: SmeartronicsExtensionAudioUnit?

    @State private var help: PanelHelp
    @State private var loopPhase: Double = 0
    @State private var loopLevel: Double = 0
    @State private var liveLoopSeconds: Double = 0
    @State private var presetName: String?

    init(parameterTree: ObservableAUParameterGroup,
         audioUnit: SmeartronicsExtensionAudioUnit? = nil,
         help: PanelHelp? = nil) {
        self.parameterTree = parameterTree
        self.audioUnit = audioUnit
        // Optional rather than defaulted: a default argument is evaluated outside
        // the main actor, where PanelHelp cannot be created.
        _help = State(initialValue: help ?? PanelHelp())
    }

    private let meterTimer = Timer.publish(every: 1.0 / 30.0, on: .main, in: .common).autoconnect()

    private var smear: ObservableAUParameterGroup { parameterTree.smear }
    private var tape: ObservableAUParameterGroup { parameterTree.tape }
    private var tone: ObservableAUParameterGroup { parameterTree.tone }
    private var output: ObservableAUParameterGroup { parameterTree.output }
    private var transport: ObservableAUParameterGroup { parameterTree.transport }

    // Typed, because a chained lookup such as `tape.loopTime.value` resolves
    // `value` as a child node name through @dynamicMemberLookup and traps.
    private var smearAmountParam: ObservableAUParameter { smear.smearAmount }
    private var smearSizeParam: ObservableAUParameter { smear.smearSize }
    private var loopTimeParam: ObservableAUParameter { tape.loopTime }
    private var loopFeedbackParam: ObservableAUParameter { tape.loopFeedback }
    private var recordLevelParam: ObservableAUParameter { tape.recordLevel }
    private var feedbackHighPassParam: ObservableAUParameter { tone.feedbackHighPass }
    private var feedbackLowPassParam: ObservableAUParameter { tone.feedbackLowPass }
    private var dryWetMixParam: ObservableAUParameter { output.dryWetMix }
    private var reverseMixParam: ObservableAUParameter { output.reverseMix }
    private var stereoWidthParam: ObservableAUParameter { output.stereoWidth }
    private var freezeLoopParam: ObservableAUParameter { transport.freezeLoop }

    private var isFrozen: Bool { freezeLoopParam.value >= 0.5 }

    /// The loop length the render thread is actually using, which lags the knob
    /// during a varispeed glide. Falls back to the knob before audio has started.
    private var loopSeconds: Double {
        liveLoopSeconds > 0 ? liveLoopSeconds : Double(loopTimeParam.value)
    }

    /// Size at which all four stages sit in one row with nothing clipped. Derived
    /// from the control metrics rather than guessed, so it stays correct if a knob
    /// is added or the spacing changes.
    static let preferredSize = CGSize(
        width: Metrics.singleRowContentWidth + Metrics.rootPadding * 2,
        height: Metrics.singleRowHeight
    )

    enum Metrics {
        static let knobSpacing: CGFloat = 6
        static let flowGap: CGFloat = 16
        static let sectionGap: CGFloat = 12
        static let rootPadding: CGFloat = 16

        static let smallKnob = Knob.Size.small.cellWidth
        static let largeKnob = Knob.Size.large.cellWidth

        static func sectionWidth(content: CGFloat) -> CGFloat {
            content + ControlSection<EmptyView>.horizontalPadding * 2
        }

        /// Two small knobs side by side: Smear, Ageing and Output (as a 2 × 2 grid).
        static let narrowSection = sectionWidth(content: smallKnob * 2 + knobSpacing)
        /// Two large and three small knobs in a row.
        static let tapeSection = sectionWidth(content: largeKnob * 2 + smallKnob * 3 + knobSpacing * 4)

        static let singleRowContentWidth = narrowSection * 3 + tapeSection + flowGap * 3
        static let twoRowContentWidth = narrowSection + tapeSection + sectionGap
        /// Tape Loop across the top, the three smaller stages side by side under it.
        static let tapeOverThreeContentWidth = max(tapeSection, narrowSection * 3 + sectionGap * 2)
        static let columnContentWidth = tapeSection

        static let minimumWidth = columnContentWidth + rootPadding * 2
        static let minimumHeight: CGFloat = 360

        /// Header, one row of stages, the help line and the gaps between. Taller
        /// windows just leave room below; shorter ones scroll the stages.
        static let singleRowHeight: CGFloat = 480
    }

    // MARK: - Layout

    var body: some View {
        VStack(spacing: Metrics.sectionGap) {
            header

            // Thirteen knobs in one row need about a thousand points. Rather than
            // demand that and spill off the right edge when the host opens something
            // squarer, the arrangement is chosen from the width actually available.
            //
            // GeometryReader rather than ViewThatFits: the sections need to stretch
            // to fill their row, and a greedy child makes every ViewThatFits
            // candidate report that it fits, so the widest would always win.
            //
            // The stages scroll when the window is too short for them, so nothing
            // ever ends up hidden behind the help line or cut off at the bottom.
            GeometryReader { geometry in
                ScrollView(.vertical) {
                    sections(forWidth: geometry.size.width)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: geometry.size.width, alignment: .top)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.automatic)
            }

            helpLine
        }
        .padding(Metrics.rootPadding)
        .frame(minWidth: Metrics.minimumWidth, minHeight: Metrics.minimumHeight)
        .background(
            LinearGradient(colors: [Theme.backgroundTop, Theme.background],
                           startPoint: .top, endPoint: .bottom)
        )
        .environment(help)
        .onAppear { presetName = audioUnit?.currentPreset?.name }
        .onReceive(meterTimer) { _ in
            guard let audioUnit else { return }
            loopPhase = Double(audioUnit.loopPhase)
            loopLevel = Double(audioUnit.loopLevel)
            liveLoopSeconds = Double(audioUnit.loopSeconds)
        }
    }

    @ViewBuilder
    private func sections(forWidth width: CGFloat) -> some View {
        if width >= Metrics.singleRowContentWidth {
            Grid(horizontalSpacing: 0) {
                GridRow {
                    smearSection
                    FlowArrow()
                    tapeSection
                    FlowArrow(returning: true)
                    toneSection
                    FlowArrow()
                    outputSection
                }
            }
        } else if width >= Metrics.twoRowContentWidth {
            // Grid rather than two HStacks: stacks distribute slack per row, so the
            // column boundaries would not line up between the rows.
            Grid(horizontalSpacing: Metrics.sectionGap, verticalSpacing: Metrics.sectionGap) {
                GridRow {
                    smearSection
                    tapeSection
                }
                GridRow {
                    toneSection
                    outputSection
                }
            }
        } else if width >= Metrics.tapeOverThreeContentWidth {
            Grid(horizontalSpacing: Metrics.sectionGap, verticalSpacing: Metrics.sectionGap) {
                GridRow {
                    tapeSection
                        .gridCellColumns(3)
                }
                GridRow {
                    smearSection
                    toneSection
                    outputSection
                }
            }
        } else {
            VStack(spacing: Metrics.sectionGap) {
                smearSection
                tapeSection
                toneSection
                outputSection
            }
        }
    }

    // MARK: - Stages
    //
    // Each stage carries a minimum width. Without it a row probes the Tape Loop at
    // trial widths far below what it will get, where its contents wrap, and sizes
    // the whole row to that: ~90 pt of empty panel at the preferred window size.

    private var smearSection: some View {
        ControlSection(number: 1, title: "Smear",
                       subtitle: "Softens each note's attack before it reaches the tape.",
                       accent: Theme.smear) {
            VStack(spacing: 14) {
                SmearShapeView(amount: Double(smearAmountParam.value) / 100,
                               length: Double(smearSizeParam.value) / 100,
                               accent: Theme.smear)
                HStack(alignment: .top, spacing: Metrics.knobSpacing) {
                    Knob(param: smear.smearAmount, accent: Theme.smear,
                         readout: smearAmountParam.value < 0.5 ? "off" : nil)
                    Knob(param: smear.smearSize, accent: Theme.smear)
                }
            }
        }
        .frame(minWidth: Metrics.narrowSection)
    }

    private var tapeSection: some View {
        ControlSection(number: 2, title: "Tape Loop",
                       subtitle: "Records what you play and repeats it, layer upon layer.",
                       accent: Theme.tape) {
            VStack(spacing: 14) {
                HStack(alignment: .top, spacing: 10) {
                    LoopIndicator(phase: loopPhase,
                                  level: loopLevel,
                                  seconds: loopSeconds,
                                  status: loopStatus)
                    VStack(spacing: 8) {
                        TransportButton(param: transport.freezeLoop, accent: Theme.freeze,
                                        systemImage: "snowflake",
                                        caption: isFrozen ? "click to release" : "hold the loop")
                        TransportButton(param: transport.clearLoop, accent: Theme.clear,
                                        momentary: true, systemImage: "eraser",
                                        caption: "erase the tape")
                    }
                }
                HStack(alignment: .top, spacing: Metrics.knobSpacing) {
                    Knob(param: tape.loopTime, accent: Theme.tape, size: .large,
                         readout: "loop length")
                    Knob(param: tape.loopFeedback, accent: Theme.tape, size: .large,
                         readout: feedbackReadout)
                    Knob(param: tape.recordLevel, accent: Theme.tape,
                         readout: recordReadout)
                    Knob(param: tape.tapeDrive, accent: Theme.tape)
                    Knob(param: tape.wowFlutter, accent: Theme.tape)
                }
            }
        }
        .frame(minWidth: Metrics.tapeSection)
    }

    private var toneSection: some View {
        ControlSection(number: 3, title: "Ageing",
                       subtitle: "What each pass loses, so old layers fade back.",
                       accent: Theme.tone) {
            VStack(spacing: 14) {
                FilterBandView(lowCut: Double(feedbackHighPassParam.value),
                               highCut: Double(feedbackLowPassParam.value),
                               accent: Theme.tone)
                HStack(alignment: .top, spacing: Metrics.knobSpacing) {
                    Knob(param: tone.feedbackHighPass, accent: Theme.tone, readout: "thins lows")
                    Knob(param: tone.feedbackLowPass, accent: Theme.tone, readout: "darkens highs")
                }
            }
        }
        .frame(minWidth: Metrics.narrowSection)
    }

    private var outputSection: some View {
        ControlSection(number: 4, title: "Output",
                       subtitle: "Your live playing blended with the loop.",
                       accent: Theme.output) {
            Grid(alignment: .top, horizontalSpacing: Metrics.knobSpacing, verticalSpacing: 14) {
                GridRow {
                    Knob(param: output.dryWetMix, accent: Theme.output, readout: mixReadout)
                    Knob(param: output.outputGain, accent: Theme.output)
                }
                GridRow {
                    Knob(param: output.reverseMix, accent: Theme.output,
                         readout: reverseMixParam.value < 0.5 ? "off" : "backwards")
                    Knob(param: output.stereoWidth, accent: Theme.output,
                         readout: stereoWidthParam.value < 0.5 ? "as played" : nil)
                }
            }
        }
        .frame(minWidth: Metrics.narrowSection)
    }

    // MARK: - Readouts

    private var loopStatus: LoopIndicator.Status {
        if isFrozen { return .frozen }
        if recordLevelParam.value < 0.5 { return .playbackOnly }
        return .recording
    }

    /// How long a layer takes to fall to half its level. Approximate: the Ageing
    /// filters and the tape saturation take a little more on top of Feedback.
    private var feedbackReadout: String {
        if isFrozen { return "held by Freeze" }
        let feedback = Double(loopFeedbackParam.value) / 100
        if feedback < 0.005 { return "plays once" }
        if feedback > 1.005 { return "keeps building" }
        if feedback >= 0.995 { return "barely fades" }
        let passes = log(0.5) / log(feedback)
        return "halves in ~" + ParameterFormat.duration(max(passes, 1) * Double(loopTimeParam.value))
    }

    private var recordReadout: String? {
        if isFrozen { return "paused" }
        if recordLevelParam.value < 0.5 { return "not recording" }
        return nil
    }

    private var mixReadout: String? {
        let mix = dryWetMixParam.value
        if mix < 0.5 { return "dry only" }
        if mix > 99.5 { return "loop only" }
        return nil
    }

    // MARK: - Chrome

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("SMEARTRONICS")
                    .font(.system(size: 17, weight: .heavy, design: .rounded))
                    .tracking(4)
                    .foregroundStyle(
                        LinearGradient(colors: [Theme.tape, Theme.output],
                                       startPoint: .leading, endPoint: .trailing)
                    )
                    .fixedSize()
                // Dropped rather than truncated when the window is narrow.
                ViewThatFits(in: .horizontal) {
                    Text("tape loops for bowed guitar")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(Theme.dimText)
                        .fixedSize()
                    Color.clear.frame(width: 0, height: 0)
                }
            }
            Spacer(minLength: 0)
            presetMenu
        }
    }

    private var presetMenu: some View {
        Menu {
            ForEach(Array(SmeartronicsFactoryPresets.all.enumerated()), id: \.offset) { index, preset in
                Button(preset.name) { loadPreset(index) }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "square.stack.3d.up")
                Text(presetName ?? "Presets")
                    .lineLimit(1)
            }
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(Theme.text)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .tint(Theme.text)
        .fixedSize()
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Capsule().fill(Color.white.opacity(0.07)))
        .overlay(Capsule().stroke(Theme.panelEdge, lineWidth: 1))
        .disabled(audioUnit == nil)
        .help("Load a factory starting point. Every control is set, so you always start from somewhere coherent.")
        .accessibilityLabel("Presets")
    }

    private func loadPreset(_ index: Int) {
        guard let audioUnit, let preset = audioUnit.factoryPresets?[safe: index] else { return }
        audioUnit.currentPreset = preset
        presetName = preset.name
    }

    private var helpLine: some View {
        let topic = help.topic
        let accent = topic?.accent ?? Theme.dimText
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: topic == nil ? "lightbulb" : "info.circle.fill")
                .font(.system(size: 14))
                .foregroundStyle(accent)
                .frame(width: 18)
            Group {
                if let topic {
                    let title = Text(topic.title).bold().foregroundStyle(Theme.text)
                    let body = Text(topic.text).foregroundStyle(Theme.secondaryText)
                    Text("\(title)  \(body)")
                } else {
                    let lead = Text("Play into it. ").bold().foregroundStyle(Theme.text)
                    let body = Text(String(format: "Each note is recorded and comes back every %.1f s, a little quieter and darker each time, so new phrases layer over fading old ones. ", loopSeconds))
                        .foregroundStyle(Theme.secondaryText)
                    let hint = Text(Self.gestureHint).foregroundStyle(Theme.dimText)
                    Text("\(lead)\(body)\(hint)")
                }
            }
            .font(.system(size: 11))
            .lineLimit(2...4)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .topLeading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Theme.panel)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(accent.opacity(topic == nil ? 0.0 : 0.35), lineWidth: 1)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Theme.panelEdge, lineWidth: 1)
                )
        )
        .accessibilityElement(children: .combine)
    }

    #if os(macOS)
    private static let gestureHint = "Hover over any control to learn what it does · drag knobs up and down · Shift for fine control · double-click to reset."
    #else
    private static let gestureHint = "Touch any control to learn what it does · drag knobs up and down · double-tap to reset."
    #endif
}

/// Chevron in the gap between two stages, showing which way the sound travels.
/// The arrow into Ageing curls back, because that stage acts on the loop's own
/// feedback rather than on the way out.
private struct FlowArrow: View {
    var returning = false

    var body: some View {
        Image(systemName: returning ? "arrow.triangle.2.circlepath" : "chevron.right")
            .font(.system(size: returning ? 9 : 10, weight: .bold))
            .foregroundStyle(Theme.dimText.opacity(0.8))
            .frame(width: SmeartronicsExtensionMainView.Metrics.flowGap)
            .frame(maxHeight: .infinity)
            .accessibilityHidden(true)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
