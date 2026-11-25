import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import SwiftUI

#if !IBUDO_COMPONENT_TESTS
  extension IbudoApp {
    static func shouldRefreshViewMenuAvailability(after actionID: ActionID) -> Bool {
      actionID.rawValue.hasPrefix("pane.") || actionID.rawValue.hasPrefix("workspace.")
        || actionID.rawValue.hasPrefix("workspace_tab.")
        || actionID.rawValue.hasPrefix("browser.")
        || actionID == "terminal.new_pane"
    }

    struct NativeMenuShortcutDescriptor: Equatable {
      let key: Key
      let modifiers: EventModifiers

      enum Key: Equatable {
        case character(Character)
        case leftArrow
        case rightArrow
        case upArrow
        case downArrow
        case tab
        case returnKey
        case escape
        case delete
        case space

        var keyEquivalent: KeyEquivalent {
          switch self {
          case .character(let key):
            KeyEquivalent(key)
          case .leftArrow:
            .leftArrow
          case .rightArrow:
            .rightArrow
          case .upArrow:
            .upArrow
          case .downArrow:
            .downArrow
          case .tab:
            .tab
          case .returnKey:
            .return
          case .escape:
            .escape
          case .delete:
            .delete
          case .space:
            KeyEquivalent(" ")
          }
        }
      }
    }

    struct KeyboardMenuShortcutEvent {
      let event: NSEvent
      let keyEvent: ShortcutKeyEvent
    }

    static func keyboardMenuShortcutEvent(from event: NSEvent?) -> KeyboardMenuShortcutEvent? {
      guard let event, event.type == .keyDown else {
        return nil
      }

      guard let keyEvent = ShortcutEventAdapter.keyEvent(from: event) else {
        return nil
      }

      return KeyboardMenuShortcutEvent(event: event, keyEvent: keyEvent)
    }

    static func nativeMenuShortcutDescriptor(
      for actionID: ActionID,
      shortcutMap: EffectiveShortcutMap?
    ) -> NativeMenuShortcutDescriptor? {
      guard let shortcut = shortcutMap?.primaryShortcut(for: actionID)?.shortcut else {
        return nil
      }
      return nativeMenuShortcutDescriptor(for: shortcut)
    }

    static func nativeMenuShortcutDescriptor(
      for request: ActionRequest,
      shortcutMap: EffectiveShortcutMap?
    ) -> NativeMenuShortcutDescriptor? {
      guard let shortcut = shortcutMap?.primaryShortcut(for: request)?.shortcut else {
        return nil
      }
      return nativeMenuShortcutDescriptor(for: shortcut)
    }

    static func nativeMenuShortcutDescriptor(for shortcut: Shortcut)
      -> NativeMenuShortcutDescriptor?
    {
      guard let components = Shortcut.components(from: shortcut.normalized) else {
        return nil
      }

      var modifiers: EventModifiers = []
      for modifier in components.modifiers {
        switch modifier {
        case ShortcutModifierName.command:
          modifiers.insert(.command)
        case ShortcutModifierName.control:
          modifiers.insert(.control)
        case ShortcutModifierName.option:
          modifiers.insert(.option)
        case ShortcutModifierName.shift:
          modifiers.insert(.shift)
        default:
          return nil
        }
      }

      guard let key = nativeMenuShortcutKey(for: components.key) else {
        return nil
      }
      return NativeMenuShortcutDescriptor(key: key, modifiers: modifiers)
    }

    @ViewBuilder
    static func applyNativeMenuShortcut<V: View>(
      _ view: V,
      descriptor: NativeMenuShortcutDescriptor?
    ) -> some View {
      if let descriptor {
        view.keyboardShortcut(descriptor.key.keyEquivalent, modifiers: descriptor.modifiers)
      } else {
        view
      }
    }

    @ViewBuilder
    var commandPaletteMenuButton: some View {
      let title = Self.menuTitle(
        "Command Palette",
        for: "command_palette.open",
        shortcutMap: runtime?.commandRoutingRuntime.shortcutMap
      )
      let descriptor = Self.nativeMenuShortcutDescriptor(
        for: "command_palette.open",
        shortcutMap: runtime?.commandRoutingRuntime.shortcutMap
      )

      let button = Button(title) {
        dispatchCommandPaletteMenuAction()
      }

      Self.applyNativeMenuShortcut(button, descriptor: descriptor)
    }

    @ViewBuilder
    var settingsMenuButton: some View {
      let descriptor = Self.nativeMenuShortcutDescriptor(
        for: "settings.open", shortcutMap: runtime?.commandRoutingRuntime.shortcutMap)
      let button = Button(Self.menuTitle("Settings…", for: "settings.open",
        shortcutMap: runtime?.commandRoutingRuntime.shortcutMap)) {
          guard let runtime else { return }
          if CommandRoutingLaunchBootstrap.consumeKeyboardMenuFallbackIfHandled(NSApp.currentEvent) { return }
          _ = runtime.actionDispatcher.dispatch(ActionRequest(id: "settings.open"),
            context: AppShellRouteContextProvider.currentActionContext())
        }
      Self.applyNativeMenuShortcut(button, descriptor: descriptor).disabled(runtime == nil)
    }

    @ViewBuilder
    var newTabMenuButton: some View {
      let title = Self.newTabMenuTitle(
        shortcutMap: runtime?.commandRoutingRuntime.shortcutMap
      )
      let descriptor = Self.nativeMenuShortcutDescriptor(
        for: "workspace_tab.create",
        shortcutMap: runtime?.commandRoutingRuntime.shortcutMap
      )
      let button = Button(title) {
        dispatchViewMenuAction("workspace_tab.create")
      }

      Self.applyNativeMenuShortcut(button, descriptor: descriptor)
    }

    @ViewBuilder
    var openBrowserMenuButton: some View {
      let title = Self.menuTitle(
        "New Browser Pane",
        for: "browser.open_url",
        shortcutMap: runtime?.commandRoutingRuntime.shortcutMap
      )
      let descriptor = Self.nativeMenuShortcutDescriptor(
        for: "browser.open_url",
        shortcutMap: runtime?.commandRoutingRuntime.shortcutMap
      )
      let button = Button(title) {
        dispatchNewBrowserPaneMenuAction()
      }

      Self.applyNativeMenuShortcut(button, descriptor: descriptor)
        .disabled(!canOpenBrowserPane)
    }

    private var canOpenBrowserPane: Bool {
      switch runtime?.workspaceServices {
      case .local: true
      case .forwarded(let graph): graph.actionRefusal("browser.open_url") == nil
      case .unavailable, nil: false
      }
    }

    var viewMenuCommands: some View {
      viewMenuCommands(
        availabilityRevision: runtime?.remoteServers.activeGraph?.viewMenuAvailabilityRevision
          ?? workspaceTabActionContextProjection?.viewMenuAvailabilityRevision ?? 0
      )
    }

    @ViewBuilder
    fileprivate func viewMenuCommands(availabilityRevision _: Int) -> some View {
      let availability = Self.viewMenuAvailabilitySnapshot(
        items: AppShellViewMenuDescriptor.paneOperations,
        runtime: runtime?.commandRoutingRuntime,
        currentActionContext: AppShellRouteContextProvider.currentActionContext
      )
      ForEach(
        Array(AppShellViewMenuDescriptor.sections.enumerated()),
        id: \.element.title
      ) { index, section in
        if index > 0 {
          Divider()
        }
        ForEach(section.items) { item in
          viewMenuCommandButton(item, isAvailable: availability[item.id] == true)
        }
      }
    }

    @ViewBuilder
    fileprivate func viewMenuCommandButton(
      _ item: AppShellViewMenuDescriptor.Item,
      isAvailable: Bool
    ) -> some View {
      let descriptor = Self.nativeMenuShortcutDescriptor(
        for: item.request,
        shortcutMap: runtime?.commandRoutingRuntime.shortcutMap
      )
      let button = Button(
        viewMenuTitle(for: item),
        action: {
          dispatchViewMenuAction(item)
        })
      let buttonWithShortcut = Self.applyNativeMenuShortcut(button, descriptor: descriptor)

      buttonWithShortcut.disabled(!isAvailable)
    }

    fileprivate func dispatchCommandPaletteMenuAction() {
      if CommandRoutingLaunchBootstrap.consumeKeyboardMenuFallbackIfHandled(NSApp.currentEvent) {
        return
      }
      if dispatchKeyboardMenuShortcutIfPresent() {
        return
      }

      guard let runtime else {
        return
      }
      let context = AppShellRouteContextProvider.currentActionContext()
      let request = ActionRequest(id: "command_palette.open")
      _ = runtime.commandRoutingRuntime.dispatchSuppressingActionMediatedObservations(request) {
        RuntimeLaunchBootstrap.dispatchWithTrace(
          request,
          context: context,
          runtime: runtime.commandRoutingRuntime,
          source: "menu",
          tracing: ActionDispatchTraceContext(
            runtimeTraceRecorder: runtime.runtimeTraceRecorder,
            recorder: lifecycleRecorder,
            appendActivity: { result, request, context, traceContext in
              ActivityLaunchRecorder.record(
                result,
                request: request,
                context: context,
                store: runtime.activityEventStore,
                traceContext: traceContext,
                runtimeTraceRecorder: runtime.runtimeTraceRecorder,
                recorder: lifecycleRecorder
              )
            }
          )
        )
      }
    }

    fileprivate func dispatchKeyboardMenuShortcutIfPresent() -> Bool {
      if SettingsWindowController.owns(NSApp.keyWindow) { return true }
      if let event = NSApp.currentEvent, event.type == .keyDown,
        CommandPaletteKeyboardInput.owns(event.window),
        ShortcutEventAdapter.keyEvent(from: event) == nil
      { return true }
      guard let runtime else {
        return false
      }
      guard let shortcutEvent = Self.keyboardMenuShortcutEvent(from: NSApp.currentEvent) else {
        return false
      }

      let decision = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
        event: shortcutEvent.event,
        keyEvent: shortcutEvent.keyEvent,
        runtime: runtime.commandRoutingRuntime,
        routeContext: AppShellRouteContextProvider.routeContext(for: shortcutEvent.event),
        runtimeTraceRecorder: runtime.runtimeTraceRecorder,
        recorder: lifecycleRecorder,
        recordActivity: { _ in },
        appendActivity: { result, request, context, traceContext in
          ActivityLaunchRecorder.record(
            result,
            request: request,
            context: context,
            store: runtime.activityEventStore,
            traceContext: traceContext,
            runtimeTraceRecorder: runtime.runtimeTraceRecorder,
            recorder: lifecycleRecorder
          )
        },
        confirmAction: { prompt, _, _ in
          RuntimeLaunchBootstrap.confirmAction(prompt)
        },
        postDispatchObserver: runtime.postDispatchObserver
      )

      return Self.keyboardMenuShortcutSuppressesMenuAction(for: decision)
    }

    static func keyboardMenuShortcutSuppressesMenuAction(
      for decision: ShortcutRouteDecision
    ) -> Bool {
      if case .dispatch = decision {
        return true
      }
      if case .handled = decision {
        return true
      }
      return false
    }

    fileprivate func viewMenuTitle(for item: AppShellViewMenuDescriptor.Item) -> String {
      let shortcutMap = runtime?.commandRoutingRuntime.shortcutMap
      return Self.menuTitle(item.title, for: item.request, shortcutMap: shortcutMap)
    }

    fileprivate func dispatchViewMenuAction(_ actionID: ActionID) {
      if CommandRoutingLaunchBootstrap.consumeKeyboardMenuFallbackIfHandled(NSApp.currentEvent) {
        return
      }
      if dispatchKeyboardMenuShortcutIfPresent() {
        return
      }
      guard let runtime else {
        return
      }
      let context = AppShellRouteContextProvider.currentActionContext()
      let request: ActionRequest
      if actionID == "pane.rename" {
        guard let renameRequest = paneRenameRequest(context: context) else {
          return
        }
        request = renameRequest
      } else {
        request = Self.viewMenuActionRequest(for: actionID, context: context)
      }
      _ = CommandRoutingLaunchBootstrap.dispatchUserActionWithConfirmation(
        request,
        context: context,
        runtime: runtime.commandRoutingRuntime,
        source: "menu",
        tracing: appActionTraceContext(runtime: runtime, recorder: lifecycleRecorder),
        confirmAction: { prompt, _, _ in
          RuntimeLaunchBootstrap.confirmAction(prompt)
        },
        postDispatchObserver: runtime.postDispatchObserver
      )
    }

    fileprivate func dispatchNewBrowserPaneMenuAction() {
      if CommandRoutingLaunchBootstrap.consumeKeyboardMenuFallbackIfHandled(NSApp.currentEvent) {
        return
      }
      if dispatchKeyboardMenuShortcutIfPresent() {
        return
      }
      guard let runtime else {
        return
      }
      let context = AppShellRouteContextProvider.currentActionContext()
      let request = ActionRequest(id: "browser.open_url")
      _ = CommandRoutingLaunchBootstrap.dispatchUserActionWithConfirmation(
        request,
        context: context,
        runtime: runtime.commandRoutingRuntime,
        source: "menu",
        tracing: appActionTraceContext(runtime: runtime, recorder: lifecycleRecorder),
        confirmAction: { prompt, _, _ in
          RuntimeLaunchBootstrap.confirmAction(prompt)
        },
        postDispatchObserver: runtime.postDispatchObserver
      )
    }

    fileprivate func dispatchViewMenuAction(_ item: AppShellViewMenuDescriptor.Item) {
      if CommandRoutingLaunchBootstrap.consumeKeyboardMenuFallbackIfHandled(NSApp.currentEvent) {
        return
      }
      if dispatchKeyboardMenuShortcutIfPresent() {
        return
      }
      guard let runtime else {
        return
      }
      let context = AppShellRouteContextProvider.currentActionContext()
      let request: ActionRequest
      if item.actionID == "pane.rename" {
        guard let renameRequest = paneRenameRequest(context: context) else {
          return
        }
        request = renameRequest
      } else {
        request = Self.viewMenuActionRequest(for: item, context: context)
      }
      if case .forwarded = runtime.workspaceServices,
        dispatchCloseActionIfAsync(
          request, context: context, runtime: runtime, source: "menu",
          tracing: appActionTraceContext(runtime: runtime, recorder: lifecycleRecorder),
          refresh: {}) != nil
      {
        return
      }
      _ = Self.dispatchViewMenuAction(
        request,
        context: context,
        runtime: runtime.commandRoutingRuntime,
        tracing: appActionTraceContext(runtime: runtime, recorder: lifecycleRecorder),
        confirmAction: { prompt, _, _ in
          RuntimeLaunchBootstrap.confirmAction(prompt)
        },
        postDispatchObserver: runtime.postDispatchObserver
      )
    }

    private static func nativeMenuShortcutKey(for key: String) -> NativeMenuShortcutDescriptor.Key?
    {
      switch ShortcutKeyName.canonicalKey(for: key) {
      case ShortcutKeyName.leftArrow:
        return .leftArrow
      case ShortcutKeyName.rightArrow:
        return .rightArrow
      case ShortcutKeyName.upArrow:
        return .upArrow
      case ShortcutKeyName.downArrow:
        return .downArrow
      case ShortcutKeyName.tab:
        return .tab
      case ShortcutKeyName.returnKey:
        return .returnKey
      case ShortcutKeyName.escape:
        return .escape
      case ShortcutKeyName.backspace, ShortcutKeyName.delete:
        return .delete
      case ShortcutKeyName.space:
        return .space
      case let character where character.count == 1:
        guard let first = character.first else {
          return nil
        }
        return NativeMenuShortcutDescriptor.Key.character(first)
      default:
        return nil
      }
    }

    static func viewMenuAvailabilitySnapshot(
      items: [AppShellViewMenuDescriptor.Item],
      runtime: CommandRoutingRuntime?,
      currentActionContext: () -> ActionContextSnapshot
    ) -> [String: Bool] {
      guard let runtime else {
        return Dictionary(uniqueKeysWithValues: items.map { ($0.id, false) })
      }
      let context = currentActionContext()
      return Dictionary(
        uniqueKeysWithValues: items.map { item in
          (
            item.id,
            isViewMenuActionAvailable(item, runtime: runtime, context: context)
          )
        }
      )
    }

    static func isViewMenuActionAvailable(
      _ item: AppShellViewMenuDescriptor.Item,
      runtime: CommandRoutingRuntime,
      context: ActionContextSnapshot
    ) -> Bool {
      runtime.dispatcher.canDispatch(
        viewMenuActionRequest(for: item, context: context),
        context: context
      )
    }

    @discardableResult
    static func dispatchViewMenuAction(
      _ item: AppShellViewMenuDescriptor.Item,
      context: ActionContextSnapshot,
      runtime: CommandRoutingRuntime,
      tracing: ActionDispatchTraceContext = ActionDispatchTraceContext(),
      confirmAction: CommandRoutingConfirmationRequester = { _, _, _ in false },
      postDispatchObserver: ActionPostDispatchObserver? = nil
    ) -> ActionDispatchResult {
      dispatchViewMenuAction(
        viewMenuActionRequest(for: item, context: context),
        context: context,
        runtime: runtime,
        tracing: tracing,
        confirmAction: confirmAction,
        postDispatchObserver: postDispatchObserver
      )
    }

    @discardableResult
    private static func dispatchViewMenuAction(
      _ request: ActionRequest,
      context: ActionContextSnapshot,
      runtime: CommandRoutingRuntime,
      tracing: ActionDispatchTraceContext,
      confirmAction: CommandRoutingConfirmationRequester,
      postDispatchObserver: ActionPostDispatchObserver?
    ) -> ActionDispatchResult {
      CommandRoutingLaunchBootstrap.dispatchUserActionWithConfirmation(
        request,
        context: context,
        runtime: runtime,
        source: "menu",
        tracing: tracing,
        confirmAction: confirmAction,
        postDispatchObserver: postDispatchObserver
      )
    }

    static func viewMenuActionRequest(
      for item: AppShellViewMenuDescriptor.Item,
      context: ActionContextSnapshot
    ) -> ActionRequest {
      guard item.payload.isEmpty else {
        return item.request
      }
      return viewMenuActionRequest(for: item.actionID, context: context)
    }

    static func viewMenuActionRequest(
      for actionID: ActionID,
      context: ActionContextSnapshot
    ) -> ActionRequest {
      if actionID.rawValue.hasPrefix("browser.") {
        guard
          let tabID = context.workspaceTab?.id,
          let pane = context.keyboardOwnerPane,
          pane.kind == .browser
        else {
          return ActionRequest(id: actionID)
        }
        return ActionRequest(
          id: actionID,
          payload: [
            "workspace_tab_id": .string(tabID.rawValue),
            "pane_id": .string(pane.id.rawValue),
          ])
      }
      guard actionID.rawValue.hasPrefix("pane.") else {
        return ActionRequest(id: actionID)
      }

      var payload: [String: ActionPayload] = [:]
      if let tabID = context.workspaceTab?.id {
        payload["workspace_tab_id"] = .string(tabID.rawValue)
      }
      if let paneID = context.selectedOrCurrentPane?.id {
        payload["pane_id"] = .string(paneID.rawValue)
      }
      if actionID == "pane.rename" {
        payload["title"] = .string(context.selectedOrCurrentPane?.title ?? "")
      }
      return ActionRequest(id: actionID, payload: payload)
    }

    fileprivate func paneRenameRequest(context: ActionContextSnapshot) -> ActionRequest? {
      guard let pane = context.selectedOrCurrentPane else {
        return nil
      }
      let alert = NSAlert()
      alert.messageText = "Rename Pane"
      alert.informativeText = "Enter a pane title."
      alert.addButton(withTitle: "Rename")
      alert.addButton(withTitle: "Cancel")
      let field = NSTextField(string: pane.title)
      field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
      alert.accessoryView = field
      guard alert.runModal() == .alertFirstButtonReturn else {
        return nil
      }
      let title = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !title.isEmpty else {
        return nil
      }
      var payload: [String: ActionPayload] = [
        "pane_id": .string(pane.id.rawValue),
        "title": .string(title),
      ]
      if let tabID = context.workspaceTab?.id {
        payload["workspace_tab_id"] = .string(tabID.rawValue)
      }
      return ActionRequest(id: "pane.rename", payload: payload)
    }

    static func menuShortcutSuffix(
      for actionID: ActionID,
      shortcutMap: EffectiveShortcutMap?
    ) -> String? {
      guard let shortcutMap else {
        return nil
      }
      guard let binding = shortcutMap.primaryBinding(for: actionID) else {
        return nil
      }
      return ShortcutDisplayLabel.label(for: binding, regularShortcutLabel: Self.displayLabel)
    }

    static func menuShortcutSuffix(
      for request: ActionRequest,
      shortcutMap: EffectiveShortcutMap?
    ) -> String? {
      guard let shortcutMap else {
        return nil
      }
      guard let binding = shortcutMap.primaryBinding(for: request) else {
        return nil
      }
      return ShortcutDisplayLabel.label(for: binding, regularShortcutLabel: Self.displayLabel)
    }

    static func menuTitle(
      _ title: String,
      for actionID: ActionID,
      shortcutMap: EffectiveShortcutMap?
    ) -> String {
      guard nativeMenuShortcutDescriptor(for: actionID, shortcutMap: shortcutMap) == nil else {
        return title
      }
      guard let suffix = menuShortcutSuffix(for: actionID, shortcutMap: shortcutMap) else {
        return title
      }
      return "\(title)\t\(suffix)"
    }

    static func menuTitle(
      _ title: String,
      for request: ActionRequest,
      shortcutMap: EffectiveShortcutMap?
    ) -> String {
      guard nativeMenuShortcutDescriptor(for: request, shortcutMap: shortcutMap) == nil else {
        return title
      }
      guard let suffix = menuShortcutSuffix(for: request, shortcutMap: shortcutMap) else {
        return title
      }
      return "\(title)\t\(suffix)"
    }

    static func newTabMenuTitle(shortcutMap: EffectiveShortcutMap?) -> String {
      menuTitle("New Tab", for: "workspace_tab.create", shortcutMap: shortcutMap)
    }

    static func displayLabel(for shortcut: Shortcut) -> String {
      guard let components = Shortcut.components(from: shortcut.normalized) else {
        return shortcut.normalized
      }

      let rankedModifiers = components.modifiers.enumerated().map { index, modifier in
        (
          index: index,
          modifier: modifier,
          rank: Self.modifierDisplayRank(modifier)
        )
      }.sorted {
        if $0.rank != $1.rank {
          return $0.rank < $1.rank
        }
        return $0.index < $1.index
      }

      let modifiers = rankedModifiers.map(\.modifier).map { modifier in
        switch modifier {
        case ShortcutModifierName.command:
          "⌘"
        case ShortcutModifierName.control:
          "⌃"
        case ShortcutModifierName.option:
          "⌥"
        case ShortcutModifierName.shift:
          "⇧"
        default:
          modifier
        }
      }.joined()

      let key: String
      switch components.key {
      case ShortcutKeyName.leftArrow:
        key = "←"
      case ShortcutKeyName.rightArrow:
        key = "→"
      case ShortcutKeyName.upArrow:
        key = "↑"
      case ShortcutKeyName.downArrow:
        key = "↓"
      case ShortcutKeyName.returnKey:
        key = "↩"
      case ShortcutKeyName.tab:
        key = "⇥"
      default:
        key = components.key.uppercased()
      }

      return modifiers + key
    }

    private static func modifierDisplayRank(_ modifier: String) -> Int {
      switch modifier {
      case ShortcutModifierName.control:
        0
      case ShortcutModifierName.option:
        1
      case ShortcutModifierName.shift:
        2
      case ShortcutModifierName.command:
        3
      default:
        4
      }
    }
  }
#endif
