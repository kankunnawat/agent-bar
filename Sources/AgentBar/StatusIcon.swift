import AgentBarCore
import AppKit

enum StatusIcon {
    @MainActor
    static func image(state: IconState, isOffline: Bool) -> NSImage {
        let text = switch state {
        case .normal(let percent, _, let isWeekly):
            isWeekly ? "◆ W\(Int(percent))%" : "◆ \(Int(percent))%"
        case .allErrored: "◆ !"
        case .noAccounts: "◆ ?"
        }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: color(state: state, isOffline: isOffline),
            .kern: 0.2,
        ]
        let string = NSAttributedString(string: text, attributes: attributes)
        let size = string.size()
        let image = NSImage(size: NSSize(width: ceil(size.width), height: 18), flipped: false) { rect in
            string.draw(at: NSPoint(x: 0, y: ((rect.height - size.height) / 2).rounded()))
            return true
        }
        image.isTemplate = false
        return image
    }

    static func color(state: IconState, isOffline: Bool) -> NSColor {
        // Offline the percent is an old reading, so it drops its live color.
        if isOffline { return .secondaryLabelColor }
        return switch state {
        case .normal(_, .normal, _): .labelColor
        case .normal(_, .warning, _): .systemOrange
        case .normal(_, .critical, _), .allErrored: .systemRed
        case .noAccounts: .secondaryLabelColor
        }
    }
}
