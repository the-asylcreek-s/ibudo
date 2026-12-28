import IbudoCore

public enum LocalControlActionCatalog {
  public static func response(requestID: String?, registry: ActionRegistry) -> LocalControlResponse
  {
    let actions = registry.allDescriptors()
      .filter { LocalControlActionAllowlist.allows(actionID: $0.id, registry: registry) }
      .sorted { $0.id.rawValue < $1.id.rawValue }
      .map { entry(for: $0, registry: registry) }
    return .success(requestID: requestID, data: ["actions": .array(actions)])
  }

  private static func entry(
    for descriptor: ActionDescriptor,
    registry: ActionRegistry
  ) -> LocalControlJSONValue {
    let schema = descriptor.payloadSchema
    // With a required server the payload names the target, and the address never fills it in.
    let takesTargetFromAddress = schema.fields["server"]?.isRequired != true
    let fields: [LocalControlJSONValue] = schema.fields.sorted { $0.key < $1.key }.map {
      name, field in
      let fromAddress =
        takesTargetFromAddress && LocalControlAddress.payloadFieldNames.contains(name)
      var metadata: [String: LocalControlJSONValue] = [
        "field": .string(name),
        "type": .string(wireType(field.valueType)),
        "required": .bool(field.isRequired && !fromAddress),
      ]
      if fromAddress {
        metadata["from_address"] = .bool(true)
      }
      switch (descriptor.id.rawValue, name) {
      case (_, "target_index")
      where PaneActionPayloadConstraints.slotTargetIndexActions.contains(descriptor.id):
        metadata["type"] = .string("integer")
      case ("pane.focus_in_slot", "index"):
        let range = PaneActionPayloadConstraints.focusInSlotIndices
        metadata["type"] = .string("integer")
        metadata["minimum"] = .number(Double(range.lowerBound))
        metadata["maximum"] = .number(Double(range.upperBound))
      case ("pane.split_with_pane", "edge"):
        metadata["enum"] = .array(PaneSplitDropEdge.allCases.map { .string($0.rawValue) })
      default:
        break
      }
      return .object(metadata)
    }
    let effects: [(ActionSideEffects, String)] = [
      (.mutatesSession, "mutates_session"),
      (.mutatesConfig, "mutates_config"),
      (.mutatesExternalState, "mutates_external_state"),
    ]
    return .object([
      "id": .string(descriptor.id.rawValue),
      "aliases": .array(registry.aliases(for: descriptor.id).map { .string($0.rawValue) }),
      "title": .string(descriptor.title),
      "category": .string(descriptor.category.rawValue),
      "context": .string(descriptor.context.rawValue),
      "payload_schema": .object([
        "fields": .array(fields),
        "allows_unknown_fields": .bool(schema.allowsUnknownFields),
      ]),
      "side_effects": .array(
        effects.filter { descriptor.sideEffects.contains($0.0) }.map { .string($0.1) }),
      "requires_confirmation": .bool(
        LocalControlActionAllowlist.requiresConfirmation(
          actionID: descriptor.id, registry: registry)
      ),
    ])
  }

  private static func wireType(_ type: ActionPayloadValueType) -> String {
    switch type {
    case .string: "string"
    case .number: "number"
    case .bool: "boolean"
    case .null: "null"
    case .scalar: "scalar"
    }
  }
}
