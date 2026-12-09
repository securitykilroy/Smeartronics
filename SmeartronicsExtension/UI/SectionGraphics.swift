//
//  SectionGraphics.swift
//  SmeartronicsExtension
//
//  Small live pictures that show what a section's knobs are doing, so the effect of
//  a setting can be seen as well as heard.
//

import SwiftUI

/// Smear: the shape of one note's attack, as played and as it lands on the tape.
struct SmearShapeView: View {
    /// Smear amount, 0..1.
    var amount: Double
    /// Smear length, 0..1.
    var length: Double
    var accent: Color

    var body: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height
            let baseline = h - 12
            let top: CGFloat = 6

            // As played: an instant attack, then a slow decay.
            let onset = w * 0.12
            var played = Path()
            played.move(to: CGPoint(x: 0, y: baseline))
            played.addLine(to: CGPoint(x: onset, y: baseline))
            played.addLine(to: CGPoint(x: onset, y: top))
            played.addCurve(to: CGPoint(x: w, y: baseline - (baseline - top) * 0.35),
                            control1: CGPoint(x: onset + w * 0.3, y: top + 4),
                            control2: CGPoint(x: w * 0.75, y: baseline - (baseline - top) * 0.4))
            context.stroke(played, with: .color(Theme.dimText.opacity(0.7)),
                           style: StrokeStyle(lineWidth: 1, dash: [3, 3]))

            // On tape: the same note with its attack stretched into a swell. The
            // stretch follows the diffuser: amount sets how much, length how long.
            let swell = amount * (0.25 + 0.75 * length)
            let peakX = onset + (w * 0.62) * swell
            let peakY = top + (baseline - top) * 0.18 * swell
            var smeared = Path()
            smeared.move(to: CGPoint(x: 0, y: baseline))
            smeared.addLine(to: CGPoint(x: onset, y: baseline))
            smeared.addCurve(to: CGPoint(x: max(onset + 1, peakX), y: peakY),
                             control1: CGPoint(x: onset + (peakX - onset) * 0.55, y: baseline),
                             control2: CGPoint(x: onset + (peakX - onset) * 0.6, y: peakY))
            smeared.addCurve(to: CGPoint(x: w, y: baseline - (baseline - top) * 0.35),
                             control1: CGPoint(x: peakX + (w - peakX) * 0.4, y: peakY + 2),
                             control2: CGPoint(x: w * 0.85, y: baseline - (baseline - top) * 0.4))

            var fill = smeared
            fill.addLine(to: CGPoint(x: w, y: baseline))
            fill.closeSubpath()
            context.fill(fill, with: .linearGradient(
                Gradient(colors: [accent.opacity(0.28), accent.opacity(0.02)]),
                startPoint: CGPoint(x: 0, y: top), endPoint: CGPoint(x: 0, y: baseline)))
            context.stroke(smeared, with: .color(accent), lineWidth: 1.8)

            context.draw(Text("as played").font(.system(size: 8)).foregroundStyle(Theme.dimText),
                         at: CGPoint(x: w - 2, y: h - 3), anchor: .bottomTrailing)
            context.draw(Text("on tape").font(.system(size: 8, weight: .semibold)).foregroundStyle(accent),
                         at: CGPoint(x: 2, y: h - 3), anchor: .bottomLeading)
        }
        .frame(height: 54)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.well))
        // Past this width the picture just stretches without saying anything more.
        .frame(maxWidth: 300)
        .accessibilityHidden(true)
    }
}

/// Ageing: the band of frequencies the feedback filters keep on every pass. What
/// falls outside it is what older layers lose as they go round.
struct FilterBandView: View {
    var lowCut: Double
    var highCut: Double
    var accent: Color

    private let minHz = 20.0
    private let maxHz = 20000.0

    private func x(_ hz: Double, _ width: CGFloat) -> CGFloat {
        CGFloat((log(hz) - log(minHz)) / (log(maxHz) - log(minHz))) * width
    }

    /// Magnitude of the two 12 dB/octave Butterworth sections, in dB.
    private func responseDB(_ hz: Double) -> Double {
        let hp = pow(hz / lowCut, 4) / (1 + pow(hz / lowCut, 4))
        let lp = 1 / (1 + pow(hz / highCut, 4))
        return 10 * log10(max(hp * lp, 1e-6))
    }

    var body: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height - 11
            // A strip along the top is kept clear for the label, so it never sits
            // on the curve however narrow the band is made.
            let curveTop: CGFloat = 13
            let floorDB = -24.0

            // Frequency guides.
            for hz in [100.0, 1000.0, 10000.0] {
                let gx = x(hz, w)
                var guide = Path()
                guide.move(to: CGPoint(x: gx, y: 0))
                guide.addLine(to: CGPoint(x: gx, y: h))
                context.stroke(guide, with: .color(Color.white.opacity(0.06)), lineWidth: 1)
                let label = hz >= 1000 ? "\(Int(hz / 1000))k" : "\(Int(hz))"
                context.draw(Text(label).font(.system(size: 7.5, design: .monospaced))
                                .foregroundStyle(Theme.dimText),
                             at: CGPoint(x: gx, y: size.height), anchor: .bottom)
            }

            var curve = Path()
            let steps = 90
            for i in 0...steps {
                let hz = exp(log(minHz) + Double(i) / Double(steps) * (log(maxHz) - log(minHz)))
                let db = max(floorDB, responseDB(hz))
                let point = CGPoint(x: x(hz, w), y: CGFloat(db / floorDB) * (h - curveTop) + curveTop)
                if i == 0 { curve.move(to: point) } else { curve.addLine(to: point) }
            }

            var fill = curve
            fill.addLine(to: CGPoint(x: w, y: h))
            fill.addLine(to: CGPoint(x: 0, y: h))
            fill.closeSubpath()
            context.fill(fill, with: .linearGradient(
                Gradient(colors: [accent.opacity(0.32), accent.opacity(0.04)]),
                startPoint: .zero, endPoint: CGPoint(x: 0, y: h)))
            context.stroke(curve, with: .color(accent), lineWidth: 1.8)

            let centre = (x(lowCut, w) + x(highCut, w)) / 2
            context.draw(Text("kept each pass").font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(accent),
                         at: CGPoint(x: min(max(centre, 34), w - 34), y: 0), anchor: .top)
        }
        .frame(height: 54)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.well))
        // Past this width the picture just stretches without saying anything more.
        .frame(maxWidth: 300)
        .accessibilityHidden(true)
    }
}
