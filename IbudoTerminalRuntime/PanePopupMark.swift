import IbudoCore
import Observation

/// Which of one registry's panes is in the popup window.
@MainActor
@Observable
public final class PanePopupMark {
  public var paneID: PaneContentID? {
    // Every pane slot reads this, so one can redraw before the new value is stored.
    didSet { withMutation(keyPath: \.paneID) {} }
  }
  @ObservationIgnored public var putBack: (@MainActor () -> Void)?
  /// Brings the app forward on one of this registry's panes.
  @ObservationIgnored public var show: (@MainActor (PaneContentID) -> Void)?
}
