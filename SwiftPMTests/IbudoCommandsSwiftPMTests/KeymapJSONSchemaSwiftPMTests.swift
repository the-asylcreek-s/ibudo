import Foundation
@testable import IbudoCommands
import IbudoCore
import IbudoStorage
import Testing

struct KeymapJSONSchemaSwiftPMTests {
  @Test
  func shippedSchemaMatchesCurrentCatalogAndDefaultBindings() throws {
    let registry = try ActionRegistry.builtIns(
      shellActions: .unavailable,
      remoteToolDescriptors: RemoteToolActions.descriptors { _ in })
    let generated = try KeymapJSONSchema.data(registry: registry)
    let root = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    #expect(
      try Data(contentsOf: root.appendingPathComponent("Ibudo/schemas/keymap.schema.json"))
        == generated)

    let schema = try #require(JSONSerialization.jsonObject(with: generated) as? [String: Any])
    let branches = try bindingBranches(schema)
    let tuple = try #require(branches[1] as? [String: Any])
    let items = try #require(tuple["items"] as? [[String: Any]])
    let choices = try #require(items[0]["oneOf"] as? [[String: String]])
    let ids = Set(choices.compactMap { $0["const"] })
    #expect(ids.contains("tool.remote.tmux.select"))
    #expect(ids.contains("tool.remote.nvim.open"))
    #expect(!ids.contains("diagnostics.reset_session_restore"))
    for id in ["settings.get", "settings.set", "settings.reset"] {
      #expect(!ids.contains(id))
      #expect(!ShortcutKeymapEligibility.allows(ActionID(id)))
    }
    #expect(
      ids
        == Set(
          registry.allDescriptors().filter { ShortcutKeymapEligibility.allows($0.id) }.map {
            $0.id.rawValue
          }))

    let simple = try #require(branches[0] as? [String: Any])
    let simpleChoices = try #require(simple["oneOf"] as? [[String: String]])
    let simpleIDs = Set(simpleChoices.compactMap { $0["const"] })
    #expect(!simpleIDs.contains("pane.rename"))
    #expect(simpleIDs.contains("command_palette.open"))

    for binding in IbudoKeymap.defaults.bindings {
      guard case .action(let id, let payload) = binding.value else { continue }
      #expect(ids.contains(id.rawValue))
      if payload.isEmpty { #expect(simpleIDs.contains(id.rawValue)) }
      if case .invalid(let failure) = registry.validate(ActionRequest(id: id, payload: payload)) {
        Issue.record("Default binding rejected: \(failure)")
      }
    }
  }

  @Test
  func preservesScalarTypesRequiredFieldsAndOpenPayloadPolicy() throws {
    let descriptor = descriptor(
      id: "test.payload",
      schema: ActionPayloadSchema(
        fields: [
          "text": ActionPayloadField(.string),
          "number": ActionPayloadField(.number),
          "flag": ActionPayloadField(.bool, required: false),
          "nothing": ActionPayloadField(.null),
        ], allowsUnknownFields: true))
    let registry = try ActionRegistry(descriptors: [descriptor])
    let schema = try #require(
      JSONSerialization.jsonObject(with: KeymapJSONSchema.data(registry: registry))
        as? [String: Any])
    let branches = try bindingBranches(schema)
    #expect(branches[0] as? Bool == false)
    let tuple = try #require(branches[1] as? [String: Any])
    let conditions = try #require(tuple["allOf"] as? [[String: Any]])
    let then = try #require(conditions[0]["then"] as? [String: Any])
    let payload = try #require((then["items"] as? [[String: Any]])?.last)
    #expect(payload["required"] as? [String] == ["nothing", "number", "text"])
    #expect(
      payload["properties"] as? [String: [String: String]] == [
        "text": ["type": "string"], "number": ["type": "number"],
        "flag": ["type": "boolean"], "nothing": ["type": "null"],
      ])
    #expect(
      payload["additionalProperties"] as? [String: [String]] == [
        "type": ["string", "number", "boolean", "null"]
      ])
  }

  @Test
  func outputDoesNotDependOnRegistrationOrderOrEvaluateAvailability() throws {
    let first = descriptor(id: "test.first", schema: .empty)
    let second = descriptor(id: "test.second", schema: .empty)
    let forward = try ActionRegistry(descriptors: [first, second])
    let reverse = try ActionRegistry(descriptors: [second, first])
    #expect(
      try KeymapJSONSchema.data(registry: forward) == KeymapJSONSchema.data(registry: reverse))
  }

  private func bindingBranches(_ schema: [String: Any]) throws -> [Any] {
    let definitions = try #require(schema["definitions"] as? [String: [String: Any]])
    let group = try #require(definitions["groups"]?["items"] as? [String: Any])
    // Unknown group fields remain accepted, independently of the payload policy.
    #expect(group["additionalProperties"] == nil)
    let properties = try #require(group["properties"] as? [String: [String: Any]])
    #expect(properties["context"]?["enum"] as? [String] == KeymapContext.allCases.map(\.rawValue))
    let value = try #require(properties["bindings"]?["additionalProperties"] as? [String: Any])
    return try #require(value["oneOf"] as? [Any])
  }

  private func descriptor(id: ActionID, schema: ActionPayloadSchema) -> ActionDescriptor {
    ActionDescriptor(
      id: id, title: id.rawValue, category: .system, context: .terminalPane,
      payloadSchema: schema, sideEffects: [], requiresConfirmation: false, recordsActivity: false,
      availability: { _, _ in
        Issue.record("Schema generation must not evaluate live availability")
        return .hidden(ActionUnavailable(reason: "Test", diagnosticCode: "test"))
      },
      handler: { _, _, _ in
        Issue.record("Schema generation must not dispatch actions")
        return .unavailable(ActionUnavailable(reason: "Test", diagnosticCode: "test"))
      })
  }
}
