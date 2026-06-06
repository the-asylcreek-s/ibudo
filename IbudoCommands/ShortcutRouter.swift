import Foundation
import IbudoCore

public struct ShortcutKeyEvent: Equatable, Sendable {
  public let shortcut: Shortcut
  public let isTextInput: Bool

  public init(shortcut: Shortcut, isTextInput: Bool) {
    self.shortcut = shortcut
    self.isTextInput = isTextInput
  }
}

public enum ShortcutModalState: Equatable, Sendable {
  case inactive
  case active
}

public enum ShortcutRouteOwner: Equatable, Sendable {
  case shortcutRecorder
  case modal
  case commandPalette
  case composer
}

public struct ShortcutRouteContext: Equatable, Sendable {
  public let activeContexts: [KeymapContext]
  public let shortcutRecorderActive: Bool
  public let modalState: ShortcutModalState
  public let commandPaletteOpen: Bool
  public let composerFocused: Bool
  public let nativeTextInputFocused: Bool
  public let firstResponderHasMarkedText: Bool
  public let terminalFocused: Bool
  public let actionContext: ActionContextSnapshot

  public init(
    activeContexts: [KeymapContext],
    shortcutRecorderActive: Bool = false,
    modalState: ShortcutModalState = .inactive,
    commandPaletteOpen: Bool = false,
    composerFocused: Bool = false,
    nativeTextInputFocused: Bool = false,
    firstResponderHasMarkedText: Bool = false,
    terminalFocused: Bool = false,
    actionContext: ActionContextSnapshot
  ) {
    self.activeContexts = activeContexts
    self.shortcutRecorderActive = shortcutRecorderActive
    self.modalState = modalState
    self.commandPaletteOpen = commandPaletteOpen
    self.composerFocused = composerFocused
    self.nativeTextInputFocused = nativeTextInputFocused
    self.firstResponderHasMarkedText = firstResponderHasMarkedText
    self.terminalFocused = terminalFocused
    self.actionContext = actionContext
  }
}

public enum ShortcutRouteDecision: Equatable, Sendable {
  case handled(ShortcutRouteOwner)
  case dispatch(ActionRequest, ActionContextSnapshot)
  case terminalPassthrough
  case nativeInputPassthrough
  case appKitPassthrough
}

public struct ShortcutRouter: Sendable {
  private let map: EffectiveShortcutMap

  public init(map: EffectiveShortcutMap) {
    self.map = map
  }

  public func route(
    _ event: ShortcutKeyEvent,
    context: ShortcutRouteContext
  ) -> ShortcutRouteDecision {
    if context.shortcutRecorderActive {
      return .handled(.shortcutRecorder)
    }

    if context.modalState == .active {
      if Self.modalHandledShortcuts.contains(event.shortcut) {
        return .handled(.modal)
      }
      return Self.modalPassthroughDecision(event, context: context)
    }

    if context.commandPaletteOpen {
      if context.nativeTextInputFocused
        && (event.isTextInput
          || Self.commandPaletteHandledShortcuts.contains(event.shortcut)
          || Self.nativeInputOwns(event))
      {
        return .nativeInputPassthrough
      }

      if event.isTextInput {
        return .appKitPassthrough
      }

      if Self.commandPaletteOwns(event) {
        return .handled(.commandPalette)
      }
      return .appKitPassthrough
    }

    if context.composerFocused && Self.composerHandledShortcuts.contains(event.shortcut) {
      return .handled(.composer)
    }

    if context.firstResponderHasMarkedText {
      return .nativeInputPassthrough
    }

    if context.nativeTextInputFocused && Self.nativeInputOwns(event) {
      return .nativeInputPassthrough
    }

    if let binding = map.binding(for: event.shortcut, in: context.activeContexts) {
      return .dispatch(binding.request, context.actionContext)
    }

    if context.terminalFocused {
      return .terminalPassthrough
    }

    return .appKitPassthrough
  }

  private static let composerHandledShortcuts: Set<Shortcut> = [
    Shortcut("cmd-return"),
    Shortcut(ShortcutKeyName.escape),
  ]

  private static let commandPaletteHandledShortcuts: Set<Shortcut> = [
    Shortcut("cmd-k"),
    Shortcut(ShortcutKeyName.upArrow),
    Shortcut(ShortcutKeyName.downArrow),
    Shortcut(ShortcutKeyName.returnKey),
    Shortcut(ShortcutKeyName.escape),
  ]

  private static let nativeInputOwnedShortcuts = ShortcutKeyName.nativeTextInputOwnedShortcuts

  private static let modalHandledShortcuts: Set<Shortcut> = [
    Shortcut(ShortcutKeyName.escape),
    Shortcut(ShortcutKeyName.returnKey),
  ]

  private static func modalPassthroughDecision(
    _ event: ShortcutKeyEvent,
    context: ShortcutRouteContext
  ) -> ShortcutRouteDecision {
    if context.firstResponderHasMarkedText {
      return .nativeInputPassthrough
    }
    if context.nativeTextInputFocused && nativeInputOwns(event) {
      return .nativeInputPassthrough
    }
    return .appKitPassthrough
  }

  private static func nativeInputOwns(_ event: ShortcutKeyEvent) -> Bool {
    event.isTextInput
      || nativeInputOwnedShortcuts.contains(event.shortcut)
      || isOptionTextInputShortcut(event.shortcut)
  }

  private static func commandPaletteOwns(_ event: ShortcutKeyEvent) -> Bool {
    commandPaletteHandledShortcuts.contains(event.shortcut)
  }

  private static func isOptionTextInputShortcut(_ shortcut: Shortcut) -> Bool {
    let parts = shortcut.normalized.split(separator: "-").map(String.init)
    guard let key = parts.last else {
      return false
    }

    let modifiers = Array(parts.dropLast())
    guard
      modifiers == [ShortcutModifierName.option]
        || modifiers == [ShortcutModifierName.option, ShortcutModifierName.shift]
    else {
      return false
    }

    return key.count == 1 || key == ShortcutKeyName.space
  }
}
