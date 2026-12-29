import IbudoServices

extension ForwardedWorkspaceGraph {
  func observeTerminalNotifications(replacing previous: ForwardedWorkspaceGraph?) {
    guard handshake.info.methods.contains("activity.history"),
      handshake.info.methods.contains("changes.wait")
    else { return }
    terminalMetadata.observeNotifications(
      service: ServerActivityService(client: serviceClient, owner: handshake.cursor.identity),
      ownerID: serverID, workspaceStore: workspaceStore,
      isDisplayed: { [weak self] in
        self.map { $0.isDisplayed && $0.floatingPane()?.coversWindow != true } ?? false
      },
      replacing: previous?.serverID == serverID ? previous?.terminalMetadata : nil)
  }

  func retryPendingTerminalNotifications() {
    terminalMetadata.retryPendingNotifications()
  }
}
