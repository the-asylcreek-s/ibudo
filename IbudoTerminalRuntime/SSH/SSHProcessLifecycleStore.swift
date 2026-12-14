import IbudoCore

@MainActor
final class SSHProcessLifecycleStore {
  var transitionHandler: SSHProcessTransitionHandler?

  private var snapshots: [PaneContentID: SSHProcessLifecycleSnapshot] = [:]

  func publishManaged(_ snapshot: ServerSSHConnectionSnapshot, for paneID: PaneContentID) {
    let process = SSHProcessLifecycleSnapshot(managed: snapshot)
    guard snapshots[paneID] != process else { return }
    snapshots[paneID] = process
    transitionHandler?(paneID, process)
  }

  func snapshot(for paneContentID: PaneContentID) -> SSHProcessLifecycleSnapshot? {
    snapshots[paneContentID]
  }

  @discardableResult
  func cancel(
    paneContentID: PaneContentID,
    generation: SSHProcessGeneration
  ) -> SSHProcessLifecycleSnapshot? {
    guard let current = snapshots[paneContentID], current.generation == generation,
      let next = SSHProcessLifecycleReducer.reduce(
        current,
        event: .cancelled(generation: generation)
      )
    else {
      return nil
    }
    snapshots[paneContentID] = next
    transitionHandler?(paneContentID, next)
    return next
  }
}
