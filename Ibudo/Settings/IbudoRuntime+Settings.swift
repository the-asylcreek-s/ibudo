import Foundation
import IbudoAppShell

extension IbudoRuntime {
  func openSettings(addServer: Bool = false, showsServers: Bool = false) {
    guard let settingsConfiguration else { return }
    CommandRoutingLaunchBootstrap.cancelPendingLeader(
      runtime: commandRoutingRuntime, because: .keyWindowChanged)
    if settingsWindowController == nil {
      settingsWindowController = SettingsWindowController(
        configuration: settingsConfiguration, remoteServers: remoteServers,
        routing: commandRoutingRuntime)
      // Opening Settings from the palette parks the palette's focus until Settings closes.
      settingsWindowController?.didClose = { [weak self] in
        guard let palette = self?.commandPaletteController,
          let claim = palette.claimTransferredFocus()
        else { return }
        palette.finishTransferredFocus(claim)
      }
    }
    settingsWindowController?.present(addServer: addServer, showsServers: showsServers)
  }

  func openProgramSettings(_ program: String?) {
    openSettings()
    guard let settingsConfiguration else { return }
    settingsWindowController?.model.revealProgram(program, configuration: settingsConfiguration)
  }
}
