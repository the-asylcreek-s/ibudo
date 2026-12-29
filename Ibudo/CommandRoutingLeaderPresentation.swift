import IbudoAppShell
import IbudoCommands
import IbudoCore

extension CommandRoutingRuntime {
  @MainActor
  func leaderKeyPresentation(in windowID: String?, programs: [TerminalProgram])
    -> LeaderKeyPresentation?
  {
    let leader = shortcutMap.configuredLeader.map { Self.keyLabel($0.shortcut.normalized) } ?? "leader"
    if let rejected = leaderRoutingState.rejectedKeys(in: windowID) {
      return LeaderKeyPresentation(keys: [leader] + rejected.map(Self.keyLabel), isRejected: true)
    }
    guard let pending = leaderRoutingState.pendingState(in: windowID) else { return nil }
    var hints: [LeaderKeyPresentation.Hint] = []
    let continuations = router.leaderContinuations(for: pending)
    if leaderRoutingState.hintsVisible {
      hints = continuations.map { hint($0, programs: programs) }.sorted(by: Self.hintOrder)
      if let current = shortcutMap.leaderBinding(
        for: LeaderSequence(keys: pending.enteredStrokes), in: pending.activeContexts),
        let action = descriptor(for: current.request.id),
        !hints.contains(where: { $0.key == Self.keyLabel(ShortcutKeyName.returnKey) })
      {
        hints.insert(
          .init(
            key: "⏎", title: title(current.request, programs: programs),
            icon: Self.icon(action.category), isGroup: false),
          at: 0)
      }
    }
    return LeaderKeyPresentation(
      keys: [leader] + pending.enteredStrokes.map(Self.keyLabel), hints: hints,
      canGoUp: !pending.enteredStrokes.isEmpty
        && !continuations.contains { $0.key == ShortcutKeyName.backspace })
  }

  private func title(_ request: ActionRequest, programs: [TerminalProgram]) -> String {
    KeybindingList.title(
      request.id, payload: request.payload, registry: registry, programs: programs)
  }

  private func hint(_ next: LeaderContinuation, programs: [TerminalProgram])
    -> LeaderKeyPresentation.Hint
  {
    let key = Self.keyLabel(next.key)
    if let request = next.request, let action = descriptor(for: request.id),
      next.followUpActionIDs.isEmpty
    {
      return .init(
        key: key, title: title(request, programs: programs), icon: Self.icon(action.category),
        isGroup: false)
    }
    let actions = ([next.request?.id].compactMap { $0 } + next.followUpActionIDs)
      .compactMap(descriptor(for:))
    let categories = Set(actions.map(\.category))
    return .init(
      key: key, title: "+" + (next.groupName ?? LeaderGroupName.derived(from: actions)),
      icon: categories.count == 1 ? categories.first.map(Self.icon) : "square.stack",
      isGroup: true)
  }

  private static func hintOrder(_ lhs: LeaderKeyPresentation.Hint, _ rhs: LeaderKeyPresentation.Hint)
    -> Bool
  {
    if lhs.isGroup != rhs.isGroup { return !lhs.isGroup }
    if lhs.key.lowercased() != rhs.key.lowercased() { return lhs.key.lowercased() < rhs.key.lowercased() }
    return lhs.key > rhs.key
  }

  private static func icon(_ category: ActionCategory) -> String {
    switch category {
    case .commandPalette: "command"
    case .settings: "gearshape"
    case .workspace: "square.grid.2x2"
    case .workspaceTab: "macwindow"
    case .composer: "pencil.and.scribble"
    case .pane: "rectangle.split.2x1"
    case .terminal: "apple.terminal"
    case .ssh: "network"
    case .browser: "globe"
    case .filePreview: "doc.text"
    case .fileTree: "folder"
    case .snippets: "text.badge.plus"
    case .git: "arrow.triangle.branch"
    case .diagnostics: "waveform.path.ecg"
    case .system: "gearshape.2"
    }
  }

  private static func keyLabel(_ normalized: String) -> String {
    guard let parts = Shortcut.components(from: normalized), !parts.modifiers.isEmpty else {
      return normalized == ShortcutKeyName.space ? "␣" : normalized
    }
    let symbols: [String: String] = [
      ShortcutModifierName.control: "⌃", ShortcutModifierName.option: "⌥",
      ShortcutModifierName.shift: "⇧", ShortcutModifierName.command: "⌘",
    ]
    return parts.modifiers.map { symbols[$0] ?? $0 }.joined() + parts.key
  }
}
