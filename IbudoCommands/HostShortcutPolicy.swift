import IbudoCore

public struct HostShortcutPolicy: Sendable {
  public init() {}

  public func resolve(_ request: HostShortcutRequest) -> HostShortcutDecision {
    switch request.routeDecision {
    case .handled(let owner):
      return .consume(HostShortcutOwner(owner))
    case .dispatch(let actionRequest, let context):
      return .dispatch(actionRequest, context)
    case .nativeInputPassthrough:
      return .nativeInput
    case .appKitPassthrough:
      return .appKit(nil)
    case .terminalPassthrough:
      if let command = StandardMacCommand(shortcut: request.keyEvent.shortcut) {
        return .appKit(.standardMacCommand(command))
      }
      return .terminalInput
    }
  }
}

public struct HostShortcutRequest: Equatable, Sendable {
  public let keyEvent: ShortcutKeyEvent
  public let routeContext: ShortcutRouteContext
  public let routeDecision: ShortcutRouteDecision
  public let source: HostShortcutSource

  public init(
    keyEvent: ShortcutKeyEvent,
    routeContext: ShortcutRouteContext,
    routeDecision: ShortcutRouteDecision,
    source: HostShortcutSource
  ) {
    self.keyEvent = keyEvent
    self.routeContext = routeContext
    self.routeDecision = routeDecision
    self.source = source
  }
}

public enum HostShortcutSource: Equatable, Sendable {
  case localKeyDownMonitor
  case nativeKeyEquivalent
  case terminalKeyEquivalentQuery
}

public enum HostShortcutDecision: Equatable, Sendable {
  case dispatch(ActionRequest, ActionContextSnapshot)
  case consume(HostShortcutOwner)
  case appKit(HostShortcutOwner?)
  case nativeInput
  case terminalInput
}

public enum HostShortcutOwner: Equatable, Sendable {
  case shortcutRecorder
  case modal
  case commandPalette
  case composer
  case leader
  case popup
  case floatingPane
  case standardMacCommand(StandardMacCommand)
}

public enum StandardMacCommand: Equatable, Sendable {
  case quit
  case hide
  case hideOthers
  case minimize

  public init?(shortcut: Shortcut) {
    switch shortcut.normalized {
    case "cmd-q":
      self = .quit
    case "cmd-h":
      self = .hide
    case "cmd-option-h":
      self = .hideOthers
    case "cmd-m":
      self = .minimize
    default:
      return nil
    }
  }
}

extension HostShortcutOwner {
  fileprivate init(_ owner: ShortcutRouteOwner) {
    switch owner {
    case .shortcutRecorder:
      self = .shortcutRecorder
    case .modal:
      self = .modal
    case .commandPalette:
      self = .commandPalette
    case .composer:
      self = .composer
    case .leader:
      self = .leader
    case .popup:
      self = .popup
    case .floatingPane, .floatingPaneClose:
      self = .floatingPane
    }
  }
}
