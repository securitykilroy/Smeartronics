//
//  Knob.swift
//  SmeartronicsExtension
//
//  Rotary control and transport buttons bound to ObservableAUParameters.
//

import AudioToolbox
import SwiftUI

#if os(macOS)
import AppKit
#endif

/// Vertical-drag rotary knob.
///
///  - Drag up or down to turn it; hold Shift for fine adjustment (macOS).
///  - Double-click to return to the default.
///  - Hovering or turning it puts a full explanation in the panel's help line.
///  - VoiceOver can read and adjust it like a slider.
///
/// Frequency parameters are given a logarithmic taper: a linear Low Cut knob would
/// spend four fifths of its travel above 400 Hz, where nothing useful happens, and
/// cram the entire musical range into the first few degrees.
struct Knob: View {
    enum Size {
        case large, small

        var dial: CGFloat { self == .large ? 58 : 42 }
        var cellWidth: CGFloat { self == .large ? 84 : 66 }
        var stroke: CGFloat { self == .large ? 4.5 : 3.5 }
    }

    @Bindable var param: ObservableAUParameter
    var accent: Color
    var size: Size = .small
    /// Optional plain-language consequence of the current setting, shown under the
    /// value: "½ in ~41 s" under Feedback, for instance.
    var readout: String? = nil

    @Environment(PanelHelp.self) private var help: PanelHelp?

    /// Points of vertical drag required to sweep the knob end to end.
    private let dragTravel: CGFloat = 180

    @State private var dragStartNormalized: Double? = nil
    @State private var isDragging = false
    @State private var isHovering = false

    private var explanation: String { ControlInfo.explanation(for: param.address) }

    private var isLogarithmic: Bool {
        param.unit == .hertz && param.min > 0
    }

    private var normalized: Double {
        let lo = Double(param.min)
        let hi = Double(param.max)
        guard hi > lo else { return 0 }
        let v = Double(param.value)

        if isLogarithmic {
            return (log(max(v, lo)) - log(lo)) / (log(hi) - log(lo))
        }
        return (v - lo) / (hi - lo)
    }

    private func value(fromNormalized n: Double) -> AUValue {
        let lo = Double(param.min)
        let hi = Double(param.max)
        let clamped = min(max(n, 0), 1)

        if isLogarithmic {
            return AUValue(exp(log(lo) + clamped * (log(hi) - log(lo))))
        }
        return AUValue(lo + clamped * (hi - lo))
    }

    var body: some View {
        VStack(spacing: 4) {
            dial
                .frame(width: size.dial, height: size.dial)
                .padding(.bottom, 2)
                .contentShape(Circle())
                .gesture(drag)
                .onTapGesture(count: 2, perform: resetToDefault)

            Text(param.displayName)
                .font(.system(size: size == .large ? 11 : 10, weight: .semibold, design: .rounded))
                .foregroundStyle(isHovering || isDragging ? Theme.text : Theme.secondaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.75)

            Text(ParameterFormat.short(param.value, unit: param.unit))
                .font(.system(size: size == .large ? 12 : 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(isDragging ? accent : Theme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(Theme.well))

            if let readout {
                Text(readout)
                    .font(.system(size: 9, weight: .medium, design: .rounded))
                    .foregroundStyle(accent.opacity(0.85))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .frame(width: size.cellWidth)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovering = hovering
            if hovering {
                help?.show(param.displayName, explanation, accent: accent)
            } else if !isDragging {
                help?.hide(param.displayName)
            }
        }
        .help(explanation)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(param.displayName)
        .accessibilityValue(ParameterFormat.spoken(param.value, unit: param.unit)
                            + (readout.map { ", \($0)" } ?? ""))
        .accessibilityHint(explanation)
        .accessibilityAdjustableAction { direction in
            let step = 0.05
            let target = normalized + (direction == .increment ? step : -step)
            param.onEditingChanged(true)
            param.value = value(fromNormalized: target)
            param.onEditingChanged(false)
        }
    }

    private var dial: some View {
        ZStack {
            // Unfilled travel.
            Circle()
                .trim(from: 0, to: 0.75)
                .stroke(Color.white.opacity(0.09), style: StrokeStyle(lineWidth: size.stroke, lineCap: .round))
                .rotationEffect(.degrees(135))

            // Filled travel.
            Circle()
                .trim(from: 0, to: max(0.0001, 0.75 * normalized))
                .stroke(accent, style: StrokeStyle(lineWidth: size.stroke, lineCap: .round))
                .rotationEffect(.degrees(135))
                .shadow(color: accent.opacity(isDragging ? 0.75 : 0.35), radius: isDragging ? 6 : 3)

            // Cap.
            Circle()
                .fill(
                    LinearGradient(
                        colors: [Color(white: isHovering ? 0.27 : 0.23), Color(white: 0.12)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .overlay(Circle().stroke(Color.white.opacity(0.12), lineWidth: 1))
                .shadow(color: .black.opacity(0.5), radius: 3, y: 2)
                .padding(size == .large ? 11 : 9)

            // Pointer.
            GeometryReader { geo in
                let side = min(geo.size.width, geo.size.height)
                Capsule()
                    .fill(accent)
                    .frame(width: size == .large ? 3 : 2, height: side * 0.2)
                    .offset(y: -side * 0.19)
                    .frame(width: side, height: side)
                    .rotationEffect(.degrees(-135 + 270 * normalized))
            }
        }
    }

    private var drag: some Gesture {
        // A minimum distance of 1 lets a double-click through to the reset gesture
        // instead of being swallowed as a zero-length drag.
        DragGesture(minimumDistance: 1)
            .onChanged { gesture in
                if dragStartNormalized == nil {
                    dragStartNormalized = normalized
                    isDragging = true
                    help?.show(param.displayName, explanation, accent: accent)
                    // Tells the host a gesture has begun, so automation records a
                    // touch rather than a stream of unrelated value writes.
                    param.onEditingChanged(true)
                }

                // Holding shift slows the knob for fine adjustment. There is no
                // modifier key to consult on touch platforms, so the whole
                // expression is compiled out rather than left as a dead branch.
                #if os(macOS)
                let travel = NSEvent.modifierFlags.contains(.shift) ? dragTravel * 5 : dragTravel
                #else
                let travel = dragTravel
                #endif

                let delta = -gesture.translation.height / travel
                param.value = value(fromNormalized: (dragStartNormalized ?? 0) + Double(delta))
            }
            .onEnded { _ in
                dragStartNormalized = nil
                isDragging = false
                param.onEditingChanged(false)
                if !isHovering { help?.hide(param.displayName) }
            }
    }

    private func resetToDefault() {
        guard let defaultValue = ControlInfo.defaultValue(for: param.address) else { return }
        param.onEditingChanged(true)
        param.value = defaultValue
        param.onEditingChanged(false)
    }
}

/// Large latching or momentary button bound to a boolean parameter, with a short
/// line saying what it does underneath its name.
struct TransportButton: View {
    @Bindable var param: ObservableAUParameter
    var accent: Color
    var momentary: Bool = false
    var systemImage: String
    var caption: String

    @Environment(PanelHelp.self) private var help: PanelHelp?
    @State private var isPressed = false

    private var isOn: Bool { param.value >= 0.5 }
    private var isLit: Bool { isOn || isPressed }
    private var explanation: String { ControlInfo.explanation(for: param.address) }

    var body: some View {
        Group {
            if momentary {
                // A momentary control sends 1 then 0, because the kernel fires on the
                // rising edge. Holding it down must not wipe the tape over and over.
                label.gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { _ in
                            guard !isPressed else { return }
                            isPressed = true
                            param.onEditingChanged(true)
                            param.value = 1
                        }
                        .onEnded { _ in
                            isPressed = false
                            param.value = 0
                            param.onEditingChanged(false)
                        }
                )
            } else {
                Button(action: toggle) { label }
                    .buttonStyle(.plain)
            }
        }
        .onHover { hovering in
            if hovering {
                help?.show(param.displayName, explanation, accent: accent)
            } else {
                help?.hide(param.displayName)
            }
        }
        .help(explanation)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(param.displayName)
        .accessibilityValue(momentary ? "" : (isOn ? "on" : "off"))
        .accessibilityHint(explanation)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { momentary ? fireMomentary() : toggle() }
    }

    private func toggle() {
        param.onEditingChanged(true)
        param.value = isOn ? 0 : 1
        param.onEditingChanged(false)
    }

    private func fireMomentary() {
        param.onEditingChanged(true)
        param.value = 1
        param.value = 0
        param.onEditingChanged(false)
    }

    private var label: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .medium))
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(param.displayName.uppercased())
                    .font(.system(size: 10.5, weight: .bold, design: .rounded))
                    .tracking(1.2)
                Text(caption)
                    .font(.system(size: 9.5))
                    .opacity(0.75)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(isLit ? Color.black.opacity(0.85) : Theme.text)
        .padding(.horizontal, 12)
        .frame(width: TransportButton.width, height: 44)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isLit ? accent : Color.white.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(isLit ? accent : Theme.panelEdge, lineWidth: 1)
        )
        .shadow(color: accent.opacity(isLit ? 0.55 : 0), radius: 8)
        .contentShape(Rectangle())
    }

    static let width: CGFloat = 136
}
