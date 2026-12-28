import Foundation
import IbudoCore
import Testing

@testable import IbudoCommands

struct LocalControlActionCatalogSwiftPMTests {
  @Test
  func catalogPublishesCanonicalDescriptorsAndWireSchema() throws {
    let builtIns = try ActionRegistry.builtIns()
    let rename = try #require(builtIns.descriptor(for: "workspace.rename"))
    let registry = try ActionRegistry(
      descriptors: [rename, try #require(builtIns.descriptor(for: "git.refresh"))],
      deprecatedAliases: ["workspace.set_name": rename.id]
    )

    let response = LocalControlActionCatalog.response(requestID: "catalog", registry: registry)
    let decoded = try JSONDecoder().decode(LocalControlResponse.self, from: response.encoded())

    #expect(decoded.ok)
    #expect(decoded.requestID == "catalog")
    #expect(
      decoded.data?["actions"]
        == .array([
          .object([
            "id": .string("workspace.rename"),
            "aliases": .array([.string("workspace.set_name")]),
            "title": .string("Rename Workspace"),
            "category": .string("Workspace"),
            "context": .string("Workspace"),
            "payload_schema": .object([
              "fields": .array([
                .object([
                  "field": .string("name"), "type": .string("string"), "required": .bool(true),
                ]),
                .object([
                  "field": .string("server"), "type": .string("string"), "required": .bool(false),
                ]),
                .object([
                  "field": .string("workspace_id"), "type": .string("string"),
                  "required": .bool(false), "from_address": .bool(true),
                ]),
              ]),
              "allows_unknown_fields": .bool(false),
            ]),
            "side_effects": .array([.string("mutates_session")]),
            "requires_confirmation": .bool(false),
          ])
        ]))
  }

  @Test
  func catalogDescribesPaneArrangementConstraints() throws {
    let response = LocalControlActionCatalog.response(
      requestID: nil, registry: try ActionRegistry.builtIns())
    let data = try #require(response.data?["actions"])
    guard case .array(let actions) = data else {
      Issue.record("Expected actions array")
      return
    }

    func field(_ id: String, _ name: String) -> LocalControlJSONValue? {
      for action in actions {
        guard case .object(let entry) = action, entry["id"] == .string(id),
          case .object(let schema)? = entry["payload_schema"],
          case .array(let fields)? = schema["fields"]
        else { continue }
        return fields.first { field in
          guard case .object(let entry) = field else { return false }
          return entry["field"] == .string(name)
        }
      }
      return nil
    }

    #expect(
      field("pane.focus_in_slot", "index")
        == .object([
          "field": .string("index"), "type": .string("integer"), "required": .bool(true),
          "minimum": .number(1), "maximum": .number(9),
        ]))
    #expect(
      field("pane.move_to_slot", "target_index")
        == .object([
          "field": .string("target_index"), "type": .string("integer"), "required": .bool(false),
        ]))
    #expect(
      field("pane.reorder_in_slot", "target_index")
        == .object([
          "field": .string("target_index"), "type": .string("integer"), "required": .bool(true),
        ]))
    #expect(
      field("pane.split_with_pane", "edge")
        == .object([
          "field": .string("edge"), "type": .string("string"), "required": .bool(true),
          "enum": .array(["left", "right", "up", "down"].map { .string($0) }),
        ]))
    #expect(
      field("pane.reveal", "pane_id")
        == .object([
          "field": .string("pane_id"), "type": .string("string"), "required": .bool(true),
        ]))
  }

  @Test
  func sharedUIActionsKeepDescriptorConfirmationAndPayloadMetadata() throws {
    let registry = try ActionRegistry.builtIns()
    let response = LocalControlActionCatalog.response(requestID: nil, registry: registry)
    guard case .array(let entries)? = response.data?["actions"] else {
      Issue.record("Expected the catalog to be an array")
      return
    }
    let rows = entries.compactMap { entry -> [String: LocalControlJSONValue]? in
      guard case .object(let row) = entry else { return nil }
      return row
    }
    for id in ["composer.set_draft", "ssh.import_openssh_config.apply", "transfer.cancel",
               "settings.set", "settings.reset"] {
      let row = try #require(rows.first { $0["id"] == .string(id) })
      #expect(!LocalControlActionAllowlist.requiresConfirmation(actionID: ActionID(id), registry: registry))
      #expect(row["requires_confirmation"] == .bool(false))
    }
    for id in ["transfer.start", "transfer.start_replace"] {
      let row = try #require(rows.first { $0["id"] == .string(id) })
      #expect(row["requires_confirmation"] == .bool(true))
    }
    let settings = try #require(rows.first { $0["id"] == .string("settings.set") })
    guard case .object(let schema)? = settings["payload_schema"],
      case .array(let fields)? = schema["fields"]
    else {
      Issue.record("Expected settings payload fields")
      return
    }
    #expect(fields.contains(.object([
      "field": .string("value"), "type": .string("scalar"), "required": .bool(true),
    ])))
  }

  @Test
  func catalogIncludesEveryAllowlistedBuiltIn() throws {
    let registry = try ActionRegistry.builtIns()
    let response = LocalControlActionCatalog.response(requestID: nil, registry: registry)
    let actions = try #require(response.data?["actions"])
    guard case .array(let entries) = actions else {
      Issue.record("Expected the catalog to be an array")
      return
    }
    let ids = entries.compactMap { entry -> LocalControlJSONValue? in
      guard case .object(let fields) = entry else { return nil }
      return fields["id"]
    }
    #expect(
      ids
        == LocalControlActionAllowlist.allowedActionIDs.map(\.rawValue).sorted().map {
          .string($0)
        })
  }
}
