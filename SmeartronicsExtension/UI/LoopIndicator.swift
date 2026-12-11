//
//  LoopIndicator.swift
//  SmeartronicsExtension
//
//  The tape machine at the centre of the panel. Two reels turn as the loop plays,
//  a bar shows where the playback head is within the loop, and a status line says
//  what the machine is doing. On a looper with a 15 second cycle you otherwise
//  have no way to tell where you are in the loop, which makes it very hard to place
//  a note deliberately.
//

import SwiftUI

struct LoopIndicator: View {
    enum Status {
        case recording, frozen, playbackOnly

        var label: String {
            switch self {
            case .recording:    return "RECORDING"
            case .frozen:       return "FROZEN"
            case .playbackOnly: return "PLAYBACK ONLY"
            }
        }

        var detail: String {
            switch self {
            case .recording:    return "what you play is added"
            case .frozen:       return "play freely over it"
            case .playbackOnly: return "Record Level is at 0"
            }
        }
    }

    /// Playback head position within the loop, 0..1.
    var phase: Double
    /// Tape playback level, roughly 0..1, driving the glow on the tape path.
    var level: Double
    /// Loop length actually in effect. Lags the knob while varispeed is gliding,
    /// which is exactly the feedback you want while making that move.
    var seconds: Double
    var status: Status

    private var accent: Color { status == .frozen ? Theme.freeze : Theme.tape }

    /// Whole turns per loop pass. An integer, so the reels do not jump when the
    /// phase wraps from 1 back to 0.
    private let turnsPerPass = 3.0

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                tapePath
                HStack {
                    Reel(angle: .degrees(360 * turnsPerPass * phase), accent: accent)
                    Spacer()
                    Reel(angle: .degrees(360 * turnsPerPass * phase + 40), accent: accent)
                }
                .padding(.horizontal, 6)

                VStack(spacing: 0) {
                    Text(String(format: "%.1f", seconds))
                        .font(.system(size: 22, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.text)
                        .contentTransition(.numericText())
                    Text("SECOND LOOP")
                        .font(.system(size: 7.5, weight: .bold, design: .rounded))
                        .tracking(1.3)
                        .foregroundStyle(Theme.dimText)
                }
                .offset(y: -8)
            }
            .frame(height: 76)

            progressBar

            HStack(spacing: 6) {
                Circle()
                    .fill(status == .recording ? Theme.clear : accent)
                    .frame(width: 6, height: 6)
                    .shadow(color: (status == .recording ? Theme.clear : accent).opacity(0.8), radius: 3)
                Text(status.label)
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .tracking(1.2)
                    .foregroundStyle(Theme.text)
                Text(status.detail)
                    .font(.system(size: 9.5))
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 0)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Theme.well)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.white.opacity(0.05), lineWidth: 1)
                )
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Tape loop")
        .accessibilityValue(String(format: "%.1f second loop, ", seconds) + status.label.lowercased())
    }

    /// Tape running from reel to reel past the head, glowing with the loop level.
    private var tapePath: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let reelRadius = h / 2
            Path { path in
                path.move(to: CGPoint(x: 6 + reelRadius, y: h - 2))
                path.addLine(to: CGPoint(x: w * 0.5 - 14, y: h - 2))
                path.move(to: CGPoint(x: w * 0.5 + 14, y: h - 2))
                path.addLine(to: CGPoint(x: w - 6 - reelRadius, y: h - 2))
            }
            .stroke(accent.opacity(0.25 + 0.6 * min(level, 1)), lineWidth: 2)
            .shadow(color: accent.opacity(0.6 * min(level, 1)), radius: 4)

            // The record/playback head the tape passes over.
            RoundedRectangle(cornerRadius: 3)
                .fill(LinearGradient(colors: [Color(white: 0.35), Color(white: 0.18)],
                                     startPoint: .top, endPoint: .bottom))
                .frame(width: 28, height: 10)
                .position(x: w / 2, y: h - 4)
        }
    }

    private var progressBar: some View {
        GeometryReader { geo in
            let fraction = max(0, min(phase, 1))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.07))
                Capsule()
                    .fill(LinearGradient(colors: [accent.opacity(0.4), accent],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(4, geo.size.width * fraction))
                Circle()
                    .fill(accent)
                    .frame(width: 8, height: 8)
                    .shadow(color: accent, radius: 4)
                    .offset(x: max(0, geo.size.width * fraction - 4))
            }
        }
        .frame(height: 5)
    }
}

/// A tape reel: hub, three spokes and a wound pack of tape.
private struct Reel: View {
    var angle: Angle
    var accent: Color

    var body: some View {
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [Color(white: 0.16), Color(white: 0.09)],
                                     center: .center, startRadius: 4, endRadius: 38))
            Circle()
                .stroke(Color.white.opacity(0.12), lineWidth: 1)
            // Wound tape.
            Circle()
                .stroke(Color(red: 0.25, green: 0.18, blue: 0.12), lineWidth: 9)
                .padding(13)
            // Spokes.
            ForEach(0..<3) { i in
                Capsule()
                    .fill(Color(white: 0.32))
                    .frame(width: 4, height: 26)
                    .offset(y: -13)
                    .rotationEffect(.degrees(Double(i) * 120))
            }
            .rotationEffect(angle)
            Circle()
                .fill(accent)
                .frame(width: 7, height: 7)
        }
        .frame(width: 70, height: 70)
    }
}
