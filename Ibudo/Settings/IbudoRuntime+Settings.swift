import Foundation

extension IbudoRuntime {
  func openSettings() {
    guard let settingsConfiguration else { return }
    CommandRoutingLaunchBootstrap.cancelPendingLeader(
      runtime: commandRoutingRuntime, because: .keyWindowChanged)
    if settingsWindowController == nil {
      settingsWindowController = SettingsWindowController(
        configuration: settingsConfiguration, remoteServers: remoteServers)
    }
    settingsWindowController?.present()
  }
}
