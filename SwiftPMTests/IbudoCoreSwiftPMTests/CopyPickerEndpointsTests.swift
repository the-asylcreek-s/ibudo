import IbudoCore
import Testing

struct CopyPickerEndpointsTests {
  private let mac = CopyPickerEndpointOption(id: .local, label: "This Mac")
  private let x = CopyPickerEndpointOption(id: .server("x"), label: "X")
  private let y = CopyPickerEndpointOption(id: .server("y"), label: "Y")
  private let localSSH = CopyPickerEndpointOption(id: .ssh(.local, "same"), label: "Local SSH")
  private let serverSSH = CopyPickerEndpointOption(id: .ssh(.server("x"), "same"), label: "X SSH")

  @Test func inventoryGroupsFilesystemBeforeSessionsAndPreservesOwnerIdentity() {
    let inventory = CopyPickerEndpoints([serverSSH, y, localSSH, mac, x])
    #expect(inventory.groups.map { $0.options.map(\.id) } == [
      [.local, localSSH.id], [x.id, serverSSH.id], [y.id],
    ])
    #expect(localSSH.id != serverSSH.id)
  }

  @Test func remoteServersAreOnlyThoseOutsideThisMac() {
    #expect(!CopyPickerEndpoints([mac, localSSH]).hasRemoteServers)
    #expect(CopyPickerEndpoints([mac, localSSH, x]).hasRemoteServers)
  }

  @Test func defaultsUseTheInvokingEndpointAndFolder() {
    let inventory = CopyPickerEndpoints([mac, x, localSSH, serverSSH])
    for (endpoint, folder) in [(mac.id, "/mac/cwd"), (x.id, "/server/cwd"), (serverSSH.id, "/ssh/cwd")] {
      let selection = inventory.defaults(owner: endpoint.owner, sshPane: endpoint.paneID, folder: folder)
      #expect(selection?.source == .local)
      #expect(selection?.destination == endpoint)
      #expect(selection?.folder == folder)
    }
    #expect(inventory.defaults(owner: .server("y"), sshPane: nil, folder: "/stale") == nil)
    #expect(inventory.defaults(owner: .server("y"), sshPane: "same", folder: nil) == nil)
  }

  @Test func availabilityExplainsUnsupportedPairs() {
    let inventory = CopyPickerEndpoints([mac, x, y, localSSH, serverSSH])
    #expect(inventory.disabledReason(source: .local, destination: .local)
      == "Choose a source or destination outside This Mac.")
    #expect(inventory.disabledReason(source: x.id, destination: .local) == nil)
    #expect(inventory.disabledReason(source: x.id, destination: y.id) == nil)
    #expect(inventory.disabledReason(source: x.id, destination: x.id) == nil)
    let all = [mac, x, y, localSSH, serverSSH].map(\.id)
    for source in all {
      for target in all where source != .local || target != .local {
        #expect(inventory.disabledReason(source: source, destination: target) == nil)
      }
    }
    let stale = CopyPickerEndpointOption(id: serverSSH.id, label: serverSSH.label, disabledReason: "Session ended")
    #expect(CopyPickerEndpoints([mac, stale]).disabledReason(source: .local, destination: stale.id) == "Session ended")
    #expect(inventory.disabledReason(source: .local, destination: x.id) == nil)
    #expect(inventory.disabledReason(source: localSSH.id, destination: .local) == nil)
    let unsupportedServer = CopyPickerEndpointOption(
      id: y.id, label: y.label, disabledReason: "Update this server")
    #expect(CopyPickerEndpoints([mac, unsupportedServer])
      .disabledReason(source: .local, destination: y.id) == "Update this server")
  }

  @Test func serverCapabilitiesAreCheckedIndependentlyForEachSide() {
    let readOnly = CopyPickerEndpointOption(
      id: x.id, label: x.label, destinationDisabledReason: "No writer")
    let writeOnly = CopyPickerEndpointOption(
      id: y.id, label: y.label, sourceDisabledReason: "No reader")
    let inventory = CopyPickerEndpoints([mac, readOnly, writeOnly])
    #expect(inventory.disabledReason(source: x.id, destination: y.id) == nil)
    #expect(inventory.disabledReason(source: .local, destination: x.id) == "No writer")
    #expect(inventory.disabledReason(source: y.id, destination: .local) == "No reader")
  }

}
