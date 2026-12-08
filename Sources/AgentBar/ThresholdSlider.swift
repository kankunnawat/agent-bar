import SwiftUI

/// Alert-mark slider drawn as the menu's meter: a 0–100 track with a handle
/// at the chosen percent, so the mark set here sits exactly
/// where the menu prints it. Drag or click to set; snaps to 5.
struct ThresholdSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>

    private static let step = 5.0

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 132, alignment: .leading)
            track
            Text("\(Int(value))%")
                .monospacedDigit().fontWeight(.medium)
                .frame(width: 38, alignment: .trailing)
        }
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityValue("\(Int(value)) percent")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: set(value + Self.step)
            case .decrement: set(value - Self.step)
            @unknown default: break
            }
        }
    }

    private var track: some View {
        GeometryReader { geo in
            let x = geo.size.width * value / 100
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2).fill(.quaternary)
                    .frame(height: 5)
                RoundedRectangle(cornerRadius: 2).fill(.secondary)
                    .frame(width: max(2, x), height: 5)
                ForEach([0.25, 0.5, 0.75], id: \.self) { tick in
                    Rectangle().fill(Color.black.opacity(0.3))
                        .frame(width: 1, height: 5)
                        .offset(x: geo.size.width * tick - 0.5)
                }
                RoundedRectangle(cornerRadius: 1.5).fill(.primary)
                    .frame(width: 3, height: 13)
                    .offset(x: x - 1.5)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                set(Double(drag.location.x / geo.size.width) * 100)
            })
        }
        .frame(height: 16)
    }

    private func set(_ raw: Double) {
        let snapped = (raw / Self.step).rounded() * Self.step
        let clamped = min(max(snapped, range.lowerBound), range.upperBound)
        if clamped != value { value = clamped }
    }
}
