import IbudoServices

extension ForwardedWorkspaceGraph {
  func observeTerminalNotifications(replacing previous: ForwardedWorkspaceGraph?) {
    terminalMetadata.observeNotifications(
      service: ServerActivityService(client: serviceClient, owner: handshake.cursor.identity),
      ownerID: serverID, workspaceStore: workspaceStore, surfaces: surfaceRegistry,
      isDisplayed: { [weak self] in self?.isDisplayed == true },
      replacing: previous?.serverID == serverID ? previous?.terminalMetadata : nil)
  }

  func retryPendingTerminalNotifications() {
    terminalMetadata.retryPendingNotifications()
  }
}
