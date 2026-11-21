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
      descriptors: [rename, try #require(builtIns.descriptor(for: "workspace.delete"))],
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
