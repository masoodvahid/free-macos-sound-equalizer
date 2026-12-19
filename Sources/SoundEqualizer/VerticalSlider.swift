import SwiftUI

/// Compact vertical slider for EQ bands (0.5 dB steps, keyboard/VoiceOver adjustable).
struct VerticalSlider: View {
    @Binding var value: Float
    let range: ClosedRange<Float>
    var step: Float = 0.5

    static let thumbSize: CGFloat = 14
    private var thumbSize: CGFloat { Self.thumbSize }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let track = max(geo.size.height - thumbSize, 1)
            let fraction = CGFloat((value - range.lowerBound) / (range.upperBound - range.lowerBound))
            let thumbY = thumbSize / 2 + (1 - fraction) * track
            let zeroFraction = CGFloat((0 - range.lowerBound) / (range.upperBound - range.lowerBound))
            let zeroY = thumbSize / 2 + (1 - zeroFraction) * track

            ZStack {
                Capsule()
                    .fill(Color.secondary.opacity(0.25))
                    .frame(width: 4, height: track)
                    .position(x: width / 2, y: geo.size.height / 2)

                // Active segment between 0 dB and the current value.
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: 4, height: abs(zeroY - thumbY))
                    .position(x: width / 2, y: (zeroY + thumbY) / 2)

                Rectangle()
                    .fill(Color.secondary.opacity(0.5))
                    .frame(width: 12, height: 1)
                    .position(x: width / 2, y: zeroY)

                Circle()
                    .fill(Color.white)
                    .overlay(Circle().stroke(Color.accentColor, lineWidth: 2))
                    .shadow(color: .black.opacity(0.15), radius: 1, y: 0.5)
                    .frame(width: thumbSize, height: thumbSize)
                    .position(x: width / 2, y: thumbY)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let y = min(max(drag.location.y - thumbSize / 2, 0), track)
                        let raw = range.lowerBound + Float(1 - y / track) * (range.upperBound - range.lowerBound)
                        value = snapped(raw)
                    }
            )
        }
        .accessibilityElement()
        .accessibilityValue(String(format: "%+.1f dB", value))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: value = snapped(value + 1)
            case .decrement: value = snapped(value - 1)
            @unknown default: break
            }
        }
    }

    private func snapped(_ v: Float) -> Float {
        let s = (v / step).rounded() * step
        return min(max(s, range.lowerBound), range.upperBound)
    }
}
