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
    let inventory = CopyPickerEndpoints([mac, x, localSSH, serverSSH])
    #expect(inventory.disabledReason(source: .local, destination: .local)
      == "Choose a source or destination outside This Mac.")
    #expect(inventory.disabledReason(source: x.id, destination: localSSH.id)
      == "Copying from a server filesystem is unavailable.")
    #expect(inventory.disabledReason(source: .local, destination: serverSSH.id)
      == "Copying through a server-owned SSH session is unavailable.")
    #expect(inventory.disabledReason(source: localSSH.id, destination: x.id)
      == "Copying to a server filesystem currently requires a file on This Mac.")
    #expect(inventory.disabledReason(source: .local, destination: x.id) == nil)
    #expect(inventory.disabledReason(source: localSSH.id, destination: .local) == nil)
    let unsupportedServer = CopyPickerEndpointOption(
      id: y.id, label: y.label, disabledReason: "Update this server")
    #expect(CopyPickerEndpoints([mac, unsupportedServer])
      .disabledReason(source: .local, destination: y.id) == "Update this server")
  }
}
