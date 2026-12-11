import Foundation

/// Colour role for a status glyph. Resolved from the chrome colours.
public enum TabStatusTone: Sendable, Hashable {
    case accent
    case warning
    case error
    case success
    /// Between warning and error: something is broken, but not the main thing.
    case caution
}

/// Transient status mark shown in a tab's leading icon slot, in place of its icon.
public enum TabStatusGlyph: Sendable, Hashable {
    /// Busy without a known percent.
    case spinner
    /// Ring filled to `percent` (0...100).
    case ring(percent: Int, tone: TabStatusTone)
    case failed
    /// A program finished and has not been looked at yet.
    case done
    /// Something is waiting on the user.
    case needsYou
}
