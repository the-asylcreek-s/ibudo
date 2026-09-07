import Foundation
import IbudoCore

internal enum RemoteToolSnapshotWireValidation {
  static func accepts(_ data: Data) -> Bool {
    guard data.count <= 64 * 1_024,
      (try? containsDuplicateKeys(data)) == false,
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      hasKeys(object, required: ["method", "address", "revision", "registrations"]),
      validAddress(object["address"], tool: false),
      let registrations = object["registrations"] as? [[String: Any]],
      registrations.count <= 32
    else { return false }
    return registrations.allSatisfy { registration in
      guard
        hasKeys(
          registration,
          required: [
            "address", "registrationID", "registrationGeneration", "capabilityID", "capabilities",
            "buffers", "isCurrent",
          ],
          optional: ["cwd", "tmux", "currentFile", "tmuxPaneID"]),
        validAddress(registration["address"], tool: true)
      else { return false }
      guard let tmuxValue = registration["tmux"], !(tmuxValue is NSNull) else { return true }
      guard let tmux = tmuxValue as? [String: Any],
        hasKeys(tmux, required: ["serverID", "sessionID", "windowID", "paneID", "targets"]),
        let targets = tmux["targets"] as? [[String: Any]], targets.count <= 64
      else { return false }
      return targets.allSatisfy {
        hasKeys($0, required: ["kind", "id", "name"], optional: ["subtitle"])
      }
    }
  }

  private static func validAddress(_ value: Any?, tool: Bool) -> Bool {
    guard let object = value as? [String: Any] else { return false }
    var keys: Set<String> = ["remoteCapabilitySessionID", "paneContentID", "connectionGeneration"]
    if tool { keys.formUnion(["toolKind", "toolInstanceID", "toolGeneration"]) }
    return hasKeys(object, required: keys)
  }

  private static func hasKeys(
    _ object: [String: Any], required: Set<String>, optional: Set<String> = []
  ) -> Bool {
    let keys = Set(object.keys)
    return required.isSubset(of: keys) && keys.isSubset(of: required.union(optional))
  }

  private static func containsDuplicateKeys(_ data: Data) throws -> Bool {
    let bytes = [UInt8](data)
    var objects: [Set<String>?] = []
    var index = 0
    while index < bytes.count {
      switch bytes[index] {
      case 0x7b:
        objects.append([])
        guard objects.count <= 8 else { return true }
        index += 1
      case 0x5b:
        objects.append(nil)
        guard objects.count <= 8 else { return true }
        index += 1
      case 0x7d, 0x5d:
        guard !objects.isEmpty else { return true }
        objects.removeLast()
        index += 1
      case 0x22:
        let start = index
        index += 1
        while index < bytes.count && bytes[index] != 0x22 {
          index += bytes[index] == 0x5c ? 2 : 1
        }
        guard index < bytes.count else { return true }
        let end = index
        index += 1
        while index < bytes.count && [0x20, 0x09, 0x0a, 0x0d].contains(bytes[index]) { index += 1 }
        if index < bytes.count, bytes[index] == 0x3a {
          guard !objects.isEmpty, var keys = objects[objects.count - 1] else { return true }
          let key = try JSONDecoder().decode(String.self, from: Data(bytes[start...end]))
          guard keys.insert(key).inserted else { return true }
          objects[objects.count - 1] = keys
        }
      default:
        index += 1
      }
    }
    return false
  }
}
