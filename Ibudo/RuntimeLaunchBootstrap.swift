import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoStorage

@MainActor
final class IbudoRuntime {
  let configuration: ConfigurationBootstrapResult?
  let database: AppDatabase
  let activityEventStore: ActivityEventStore
  let commandRoutingRuntime: CommandRoutingRuntime
  let commandUsageStore: CommandUsageStore
  let commandPaletteController: CommandPaletteController

  init(
    configuration: ConfigurationBootstrapResult?,
    database: AppDatabase,
    activityEventStore: ActivityEventStore,
    commandRoutingRuntime: CommandRoutingRuntime,
    commandUsageStore: CommandUsageStore,
    commandPaletteController: CommandPaletteController
  ) {
    self.configuration = configuration
    self.database = database
    self.activityEventStore = activityEventStore
    self.commandRoutingRuntime = commandRoutingRuntime
    self.commandUsageStore = commandUsageStore
    self.commandPaletteController = commandPaletteController
  }
}

@MainActor
enum RuntimeLaunchBootstrap {
  static func runtime(
    configuration: ConfigurationBootstrapResult?,
    database: AppDatabase,
    activityEventStore: ActivityEventStore? = nil,
    copyToPasteboard: @escaping @Sendable (String) -> Void = { text in
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
    },
    shellActions: ShellActionHandlers? = nil,
    recorder: AppLifecycleRecording = AppLifecycleLogger.shared,
    usageScores: (@Sendable () throws -> [ActionID: Int])? = nil
  ) throws -> IbudoRuntime {
    let usageStore = CommandUsageStore(database: database)
    let activityEventStore = activityEventStore ?? ActivityEventStore(database: database)
    let loadUsageScores =
      usageScores ?? {
        try usageStore.frecencyScores()
      }
    let usageScoreCache = CommandUsageScoreCache(
      loadScores: loadUsageScores,
      recordUse: { actionID in
        try usageStore.recordUse(actionID: actionID)
      }
    )
    let controllerBox = CommandPaletteControllerBox()
    let shellActions = shellActions ?? ShellActionHandlers(
      openCommandPalette: { context in
        runOnMainActor { controllerBox.controller?.open(context: context) }
        return .succeeded(ActionDispatchReceipt(actionID: "command_palette.open"))
      },
      copyActionContext: { context in
        let text = ShellActionContextFormatter.format(context)
        runOnMainActor { copyToPasteboard(text) }
        return .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context"))
      }
    )

    let registry = try ActionRegistry.builtIns(shellActions: shellActions)
    let commandRoutingRuntime = CommandRoutingLaunchBootstrap.runtime(
      configuration: configuration,
      registry: registry
    )
    CommandRoutingLaunchBootstrap.recordShortcutDiagnostics(
      commandRoutingRuntime, recorder: recorder)
    let source = ActionRootSearchSource(
      registry: registry,
      shortcutLabels: shortcutLabels(from: commandRoutingRuntime.shortcutMap)
    )
    let engine = RootSearchEngine()
    let controller = CommandPaletteController(
      searchRows: { query in
        let capturedContext = controllerBox.controller?.openedContext ?? ActionContextSnapshot()
        let context = RootSearchContext(
          capturedActionContext: capturedContext,
          activeContexts: ActionContextDeriver.activeContexts(for: capturedContext),
          paletteOpen: controllerBox.controller?.isOpen == true
        )
        usageScoreCache.warmIfNeeded()
        let scores = usageScoreCache.scores
        let rows = source.rows(context: context)
        return engine.search(query, rows: rows, usage: scores, context: context, limit: 50).sections
      },
      dispatch: { request, context in
        let result = commandRoutingRuntime.dispatcher.dispatch(request, context: context)
        ActivityLaunchRecorder.record(
          result,
          request: request,
          context: context,
          store: activityEventStore
        )
        return result
      },
      recordUsage: { actionID in
        usageScoreCache.record(actionID)
      }
    )
    controllerBox.controller = controller
    usageScoreCache.onScoresChanged = { [weak controller] in
      controller?.refreshResultsIfOpen()
    }

    return IbudoRuntime(
      configuration: configuration,
      database: database,
      activityEventStore: activityEventStore,
      commandRoutingRuntime: commandRoutingRuntime,
      commandUsageStore: usageStore,
      commandPaletteController: controller
    )
  }

  private static func shortcutLabels(from map: EffectiveShortcutMap) -> [ActionID: String] {
    Dictionary(
      map.allBindings().map { binding in
        (binding.actionID, binding.shortcut.normalized)
      },
      uniquingKeysWith: { existing, _ in existing }
    )
  }

  private nonisolated static func runOnMainActor(
    _ operation: @escaping @MainActor @Sendable () -> Void
  ) {
    if Thread.isMainThread {
      MainActor.assumeIsolated(operation)
    } else {
      Task { @MainActor in
        operation()
      }
    }
  }
}

@MainActor
private final class CommandUsageScoreCache: @unchecked Sendable {
  private let loadScores: @Sendable () throws -> [ActionID: Int]
  private let recordUse: @Sendable (ActionID) throws -> Void
  private var isLoading = false
  private var hasLoaded = false
  private var scoreGeneration = 0
  var onScoresChanged: (@MainActor () -> Void)?
  private(set) var scores: [ActionID: Int] = [:]

  init(
    loadScores: @escaping @Sendable () throws -> [ActionID: Int],
    recordUse: @escaping @Sendable (ActionID) throws -> Void
  ) {
    self.loadScores = loadScores
    self.recordUse = recordUse
  }

  func warmIfNeeded() {
    guard !isLoading && !hasLoaded else {
      return
    }

    isLoading = true
    let loadGeneration = scoreGeneration
    let loadScores = loadScores
    Task.detached(priority: .utility) {
      let loadedScores = (try? loadScores()) ?? [:]
      await MainActor.run {
        self.isLoading = false
        guard self.scoreGeneration == loadGeneration else {
          return
        }
        self.scores = loadedScores
        self.hasLoaded = true
        self.onScoresChanged?()
      }
    }
  }

  func record(_ actionID: ActionID) {
    scoreGeneration += 1
    scores[actionID, default: 0] += 1
    hasLoaded = true
    onScoresChanged?()
    let recordUse = recordUse
    Task.detached(priority: .utility) {
      try? recordUse(actionID)
    }
  }
}

@MainActor
private final class CommandPaletteControllerBox {
  weak var controller: CommandPaletteController?
}
