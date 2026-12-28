import Foundation
import IbudoAppShell
import IbudoStorage

extension IbudoRuntime {
  /// Applies keymap, leader, palette hint, noise name and program settings after each config reload. Chains
  /// the owner's existing `didReload` hooks; never replaces them.
  func installLiveSettingsHook(on owner: AppConfigurationOwner) {
    var appliedHintDelay = owner.current.config.keymap.paletteNumberHintDelayMilliseconds
    var appliedNoise = owner.current.config.files.noise
    var appliedPrograms = owner.current.config.terminal.programs
    let previous = owner.didReload
    owner.didReload = { [weak self] configuration in
      previous?(configuration)
      guard let self else { return }
      CommandRoutingLaunchBootstrap.reloadKeymap(
        commandRoutingRuntime, configuration: configuration)
      let delay = configuration.config.keymap.paletteNumberHintDelayMilliseconds
      if delay != appliedHintDelay {
        appliedHintDelay = delay
        CommandPaletteNumberHints.configureShared(delayMilliseconds: delay)
      }
      let noise = configuration.config.files.noise
      if noise != appliedNoise {
        appliedNoise = noise
        applyNoiseNames()
      }
      let programs = configuration.config.terminal.programs
      if programs != appliedPrograms {
        appliedPrograms = programs
        commandPaletteController.refreshResultsIfOpen(whenShowing: [.program])
      }
    }
  }

  func applyNoiseNames() {
    fileTreeRuntimeStore.noiseNamesDidChange()
    fileSearchRuntimeStore.noiseNamesDidChange()
    // A hidden or offline graph reads nothing; its tree catches up when shown or back.
    for graph in remoteServers.liveGraphs where graph.isDisplayed && graph.servicesAvailable {
      graph.files.tree.store.noiseNamesDidChange()
      graph.files.tree.invalidateSearchResults()
    }
    commandPaletteController.refreshResultsIfOpenKeepingRows()
  }
}
