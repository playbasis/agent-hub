import AppKit

/// VoiceOver and other assistive clients activate the same target/action
/// as a mouse-up. Do not synthesize a mouse click: the cell's press flash
/// can synchronously display the entire long hosting window before acting.
@MainActor
class HandoverActionButton: NSButton {
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, !isHiddenOrHasHiddenAncestor, window != nil, let action else { return false }
        return sendAction(action, to: target)
    }
}
