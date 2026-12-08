import SwiftUI

/// Instrument word-flag (HOLD, NO SIGNAL) or annunciator (WK, DOWN):
/// engraved uppercase caption in a hairline outline. Neutral by default;
/// annunciators may carry the state hue so a word, never color alone,
/// announces the condition. The design system's replacement for status dots.
struct StateFlag: View {
    let word: String
    var tint: Color?
    /// Point size; nil keeps the system caption2 (Settings).
    var size: CGFloat?

    var body: some View {
        Text(word)
            .font(size.map { .system(size: $0, weight: .semibold) } ?? .caption2.weight(.semibold))
            .tracking(0.8)
            .foregroundStyle(tint.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
            .padding(.horizontal, size == nil ? 5 : 6)
            .padding(.vertical, size == nil ? 1 : 2)
            .overlay(RoundedRectangle(cornerRadius: 3)
                .strokeBorder(tint.map { AnyShapeStyle($0.opacity(0.5)) } ?? AnyShapeStyle(.quaternary),
                              lineWidth: 1))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }
}
