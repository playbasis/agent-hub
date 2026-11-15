import Foundation

/// The reading-context rules of one Trace lane, free of any view code.
///
/// While someone is looking at a mark (pointer over it, or keyboard focus on
/// the lane) the lane's time axis is frozen so nothing slides away under them.
/// New records keep arriving and are counted ("Paused · 4 new") until the
/// reader chooses to catch up or looks away. Selection is held by mark id, so
/// new records never change which mark is selected.
public struct TraceInteraction: Equatable, Sendable {
    public enum Direction: Sendable { case older, newer }

    /// The time the lane was frozen at; nil while it follows "now".
    public private(set) var frozenAt: Date?
    public private(set) var hoveredID: String?
    public private(set) var selectedID: String?
    public private(set) var isFocused = false
    /// After "catch up" while the pointer is still over the lane.
    private var keepLive = false

    public init() {}

    /// The mark whose details are shown: the pointer's, else the keyboard's.
    public var shownID: String? { hoveredID ?? selectedID }

    /// The pointer moved over the lane. `markID` is nil over empty space.
    public mutating func pointerMoved(over markID: String?, at date: Date) {
        hoveredID = markID
        if markID != nil, frozenAt == nil, !keepLive { frozenAt = date }
        if markID == nil, !isFocused { frozenAt = nil }
    }

    public mutating func pointerLeft() {
        hoveredID = nil
        keepLive = false
        if !isFocused { frozenAt = nil }
    }

    /// Keyboard focus entered or left the lane. `newestMarkID` is where
    /// stepping starts.
    public mutating func focusChanged(_ focused: Bool, newestMarkID: String?, at date: Date) {
        isFocused = focused
        if focused {
            frozenAt = frozenAt ?? date
            selectedID = selectedID ?? newestMarkID
        } else {
            selectedID = nil
            if hoveredID == nil { frozenAt = nil }
        }
    }

    /// Resume following "now". The pointer may still be over the lane, so it
    /// won't re-freeze until the pointer leaves and returns.
    public mutating func catchUp() {
        frozenAt = nil
        hoveredID = nil
        keepLive = true
    }

    public mutating func select(_ id: String) { selectedID = id }

    /// Moves the keyboard selection one mark, clamped at the ends. With
    /// nothing (or something expired) selected it starts from the newest.
    public mutating func step(_ direction: Direction, among ids: [String]) {
        guard !ids.isEmpty else { return }
        let current = selectedID.flatMap { ids.firstIndex(of: $0) } ?? (ids.count - 1)
        switch direction {
        case .older: selectedID = ids[max(0, current - 1)]
        case .newer: selectedID = ids[min(ids.count - 1, current + 1)]
        }
    }

    /// Records that began after the freeze.
    public func newCount(in moments: [LiveMoment]) -> Int {
        guard let frozenAt else { return 0 }
        return moments.filter { $0.startedAt > frozenAt }.count
    }
}
