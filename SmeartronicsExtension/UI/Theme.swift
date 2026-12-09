//
//  Theme.swift
//  SmeartronicsExtension
//
//  Palette and shared chrome for the plugin panel. Each stage of the signal chain
//  gets its own accent colour so that a glance at the panel tells you which part of
//  the sound a control belongs to.
//

import AudioToolbox
import SwiftUI

enum Theme {
    static let background    = Color(red: 0.055, green: 0.058, blue: 0.068)
    static let backgroundTop = Color(red: 0.085, green: 0.088, blue: 0.102)
    static let panel         = Color(red: 0.105, green: 0.110, blue: 0.126)
    static let panelRaised   = Color(red: 0.128, green: 0.134, blue: 0.152)
    static let panelEdge     = Color.white.opacity(0.07)
    static let well          = Color(red: 0.040, green: 0.042, blue: 0.050)
    static let text          = Color(white: 0.90)
    static let secondaryText = Color(white: 0.66)
    static let dimText       = Color(white: 0.48)

    static let smear  = Color(red: 0.56, green: 0.71, blue: 0.96)
    static let tape   = Color(red: 0.96, green: 0.67, blue: 0.32)
    static let tone   = Color(red: 0.50, green: 0.85, blue: 0.68)
    static let output = Color(red: 0.84, green: 0.56, blue: 0.88)
    static let freeze = Color(red: 0.44, green: 0.80, blue: 0.96)
    static let clear  = Color(red: 0.93, green: 0.42, blue: 0.42)

    static let cornerRadius: CGFloat = 12
}

/// One numbered stage of the signal chain: a badge, a plain-language title and a
/// one-line description that is always on screen, so nobody has to hover to find
/// out what a group of controls is for.
struct ControlSection<Content: View>: View {
    let number: Int
    let title: String
    let subtitle: String
    let accent: Color
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("\(number)")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.black.opacity(0.8))
                        .frame(width: 17, height: 17)
                        .background(Circle().fill(accent))
                    Text(title.uppercased())
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .tracking(1.6)
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                }
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(2, reservesSpace: true)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            content
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, ControlSection.horizontalPadding)
        .padding(.vertical, 14)
        // Filling happens here, inside the background, so that a section which is
        // narrower than its column paints its panel across the whole column instead
        // of drawing a short box floating in the middle of it.
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(PanelBackground(accent: accent))
    }

    static var horizontalPadding: CGFloat { 16 }
}

/// Raised panel with a faint wash of the stage colour along its top edge.
struct PanelBackground: View {
    var accent: Color

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous)
        shape
            .fill(LinearGradient(colors: [Theme.panelRaised, Theme.panel],
                                 startPoint: .top, endPoint: .bottom))
            .overlay(
                shape.fill(LinearGradient(colors: [accent.opacity(0.10), .clear],
                                          startPoint: .top, endPoint: .init(x: 0.5, y: 0.35)))
            )
            .overlay(shape.stroke(Theme.panelEdge, lineWidth: 1))
    }
}

/// Formats a parameter value the way the panel shows it: always with its unit, so a
/// number on its own never has to be decoded.
enum ParameterFormat {
    static func short(_ value: AUValue, unit: AudioUnitParameterUnit) -> String {
        switch unit {
        case .boolean:
            return value >= 0.5 ? "On" : "Off"
        case .seconds:
            return String(format: "%.2f s", value)
        case .hertz:
            return value >= 1000
                ? String(format: "%.1f kHz", value / 1000)
                : String(format: "%.0f Hz", value)
        case .percent:
            return String(format: "%.0f%%", value)
        case .linearGain:
            if value <= 0.0001 { return "−∞ dB" }
            return String(format: "%+.1f dB", 20 * log10(value))
        default:
            return String(format: "%.2f", value)
        }
    }

    /// Spoken form for VoiceOver, which reads "%" and "dB" awkwardly.
    static func spoken(_ value: AUValue, unit: AudioUnitParameterUnit) -> String {
        switch unit {
        case .seconds:    return String(format: "%.2f seconds", value)
        case .hertz:      return String(format: "%.0f hertz", value)
        case .percent:    return String(format: "%.0f percent", value)
        case .linearGain:
            if value <= 0.0001 { return "silent" }
            return String(format: "%+.1f decibels", 20 * log10(value))
        default:          return short(value, unit: unit)
        }
    }

    /// "41 s", "3.2 min": durations for the Feedback readout.
    static func duration(_ seconds: Double) -> String {
        if seconds < 60 { return String(format: "%.0f s", seconds) }
        return String(format: "%.1f min", seconds / 60)
    }
}
