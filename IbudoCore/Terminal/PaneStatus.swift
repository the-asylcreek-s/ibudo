import Foundation

/// Colour role for a status mark. The UI resolves it from the active theme.
public enum PaneStatusTone: Sendable, Equatable {
  case accent
  case warning
  case error
  case success
}

/// What a pane's tab shows in its leading icon slot while a program reports status.
public enum PaneStatusIndicator: Sendable, Equatable {
  case spinner
  case ring(percent: Int, tone: PaneStatusTone)
  case failed
  /// A program finished and the user has not seen it yet.
  case done
  /// A program or notification is waiting on the user.
  case needsYou
}

/// The 2px bar along the top of a pane. Only shown when a percent is known.
public struct PaneProgressBar: Sendable, Equatable {
  public var percent: Int
  public var tone: PaneStatusTone

  public init(percent: Int, tone: PaneStatusTone) {
    self.percent = percent
    self.tone = tone
  }
}

public struct PaneStatus: Sendable, Equatable {
  public var indicator: PaneStatusIndicator?
  public var bar: PaneProgressBar?

  public static let none = PaneStatus()

  public init(indicator: PaneStatusIndicator? = nil, bar: PaneProgressBar? = nil) {
    self.indicator = indicator
    self.bar = bar
  }

  /// Maps an OSC 9;4 report. A paused report without a percent reads as 100%, like Ghostty's bar.
  public init(progress: TerminalProgressMetadata) {
    switch (progress.state, progress.percent) {
    case (.none, _):
      self.init()
    case (.set, let percent?):
      self.init(
        indicator: .ring(percent: percent, tone: .accent),
        bar: PaneProgressBar(percent: percent, tone: .accent))
    case (.set, nil), (.indeterminate, _):
      self.init(indicator: .spinner)
    case (.paused, let percent):
      let percent = percent ?? 100
      self.init(
        indicator: .ring(percent: percent, tone: .warning),
        bar: PaneProgressBar(percent: percent, tone: .warning))
    case (.error, let percent):
      self.init(
        indicator: .failed,
        bar: percent.map { PaneProgressBar(percent: $0, tone: .error) })
    }
  }
}
