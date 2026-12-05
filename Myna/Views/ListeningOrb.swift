import SwiftUI

/// A flat listening disc that pulses with the room's sound while Myna
/// listens, drawn in Omi's neutral greys.
struct ListeningOrb: View {
    var isListening: Bool
    var isComposing: Bool
    /// Microphone energy 0...1.
    var level: Double

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 40.0)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let pulse = isListening ? 1.0 + 0.10 * level + 0.02 * sin(t * 3) : 1.0 + 0.015 * sin(t * 1.4)

            ZStack {
                // Ripples that bloom outward with the voice.
                if isListening {
                    ForEach(0..<3, id: \.self) { ring in
                        let phase = (t * 0.5 + Double(ring) / 3).truncatingRemainder(dividingBy: 1)
                        Circle()
                            .stroke(Omi.accent.opacity((1 - phase) * 0.35 * (0.4 + level)), lineWidth: 1.5)
                            .scaleEffect(1 + phase * 0.45)
                    }
                }

                // Flat Omi body: a card-grey disc with a hairline rim.
                Circle()
                    .fill(Omi.surface1)
                    .overlay { Circle().strokeBorder(Omi.hairline, lineWidth: 1) }
                    .scaleEffect(pulse)

                // Inner waveform ring.
                WaveformRing(time: t, level: isListening ? level : 0.06)
                    .scaleEffect(pulse)

                // Center glyph.
                Image(systemName: isComposing ? "sparkles" : (isListening ? "waveform" : "mic.fill"))
                    .font(.system(size: 40, weight: .regular))
                    .foregroundStyle(Omi.textPrimary)
                    .symbolEffect(.variableColor.iterative, isActive: isListening || isComposing)
            }
        }
        .frame(width: 230, height: 230)
        .accessibilityLabel(isListening ? "Listening" : "Not listening")
    }
}

/// A ring of luminous bars dancing to the microphone level.
private struct WaveformRing: View {
    let time: TimeInterval
    let level: Double

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let baseRadius = min(size.width, size.height) * 0.30
            let bars = 48
            for i in 0..<bars {
                let angle = Double(i) / Double(bars) * 2 * .pi
                let wobble = sin(time * 4 + Double(i) * 0.9) * 0.5 + 0.5
                let length = 4 + (10 + 26 * level) * wobble
                let inner = CGPoint(
                    x: center.x + cos(angle) * baseRadius,
                    y: center.y + sin(angle) * baseRadius
                )
                let outer = CGPoint(
                    x: center.x + cos(angle) * (baseRadius + length),
                    y: center.y + sin(angle) * (baseRadius + length)
                )
                var path = Path()
                path.move(to: inner)
                path.addLine(to: outer)
                context.stroke(path, with: .color(Omi.accent.opacity(0.25 + 0.6 * level)), style: .init(lineWidth: 2, lineCap: .round))
            }
        }
    }
}

#if DEBUG
#Preview {
    ZStack {
        Omi.surface0.ignoresSafeArea()
        ListeningOrb(isListening: true, isComposing: false, level: 0.6)
    }
}
#endif
