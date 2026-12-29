import IbudoCore
import Observation

/// Which of one registry's panes are in popup windows.
@MainActor
@Observable
public final class PanePopupMark {
  public var paneIDs: Set<PaneContentID> = [] {
    // Every pane slot reads this, so one can redraw before the new value is stored.
    didSet { withMutation(keyPath: \.paneIDs) {} }
  }
  @ObservationIgnored public var putBack: (@MainActor (PaneContentID) -> Void)?
  /// Brings the app forward on one of this registry's panes.
  @ObservationIgnored public var show: (@MainActor (PaneContentID) -> Void)?
}
