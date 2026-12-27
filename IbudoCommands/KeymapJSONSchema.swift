import Foundation
import IbudoCore

/// Editor assistance for the static keymap contract. Runtime routing still validates shortcuts and availability.
public enum KeymapJSONSchema {
  public static func data(registry: ActionRegistry) throws -> Data {
    let descriptors = registry.allDescriptors()
      .filter { ShortcutKeymapEligibility.allows($0.id) }
      .sorted { $0.id.rawValue < $1.id.rawValue }
    let simpleActions = descriptors.filter { descriptor in
      !descriptor.payloadSchema.fields.values.contains(where: \.isRequired)
    }
    let tuple: [String: Any] = [
      "type": "array",
      "minItems": 2,
      "maxItems": 2,
      "additionalItems": false,
      "items": [actionChoices(descriptors), ["type": "object"]],
      // A shared action slot keeps incomplete tuples discoverable in JSON language servers.
      "allOf": descriptors.map { descriptor -> [String: Any] in
        [
          "if": ["items": [["const": descriptor.id.rawValue]], "minItems": 1],
          "then": ["items": [[:], payload(descriptor.payloadSchema)]],
        ]
      },
    ]
    let groups: [String: Any] = [
      "type": "array",
      "items": [
        "type": "object",
        "required": ["context", "bindings"],
        "properties": [
          "context": [
            "type": "string",
            "enum": KeymapContext.allCases.map(\.rawValue),
            "description": "Where the keybindings in this group work.",
          ],
          "bindings": [
            "type": "object",
            "description": "Map keys to an action, [action, payload], or null to disable them. "
              + "Name a leader prefix with {\"group\": \"name\"}. "
              + "Examples: cmd-p, ctrl-shift-t, <leader> w c. ibùdó checks the key names.",
            "propertyNames": ["minLength": 1],
            "additionalProperties": [
              "oneOf": [
                actionChoices(simpleActions),
                tuple,
                ["type": "null", "description": "Disable these keys in this context."],
                [
                  "type": "object",
                  "description": "Name a leader prefix in the next-key hints, "
                    + "e.g. \"<leader> p\": {\"group\": \"New Pane\"}.",
                  "required": ["group"],
                  "properties": ["group": ["type": "string", "minLength": 1]],
                  "additionalProperties": false,
                ],
              ]
            ],
          ],
        ],
      ],
    ]
    let schema: [String: Any] = [
      "$schema": "http://json-schema.org/draft-07/schema#",
      "title": "ibùdó keymap",
      "description": "The complete keymap. Groups contain a context and its keybindings. "
        + "ibùdó checks key names, conflicts and action availability when it applies them.",
      "definitions": ["groups": groups],
      "oneOf": [
        ["$ref": "#/definitions/groups"],
        [
          "type": "object",
          "required": ["keymap"],
          "properties": [
            "$schema": [
              "type": "string",
              "description": "Schema location for your editor. ibùdó does not fetch this resource.",
            ],
            "keymap": ["$ref": "#/definitions/groups"],
          ],
        ],
      ],
    ]
    var data = try JSONSerialization.data(
      withJSONObject: schema, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    data.append(0x0A)
    return data
  }

  private static func actionChoices(_ descriptors: [ActionDescriptor]) -> Any {
    guard !descriptors.isEmpty else { return false }
    return [
      "type": "string",
      "oneOf": descriptors.map { ["const": $0.id.rawValue, "description": $0.title] },
    ] as [String: Any]
  }

  private static func payload(_ schema: ActionPayloadSchema) -> [String: Any] {
    let additionalProperties: Any =
      schema.allowsUnknownFields
      ? ["type": ["string", "number", "boolean", "null"]] : false
    return [
      "type": "object",
      "properties": schema.fields.mapValues { ["type": jsonType($0.valueType)] },
      "required": schema.fields.filter { $0.value.isRequired }.keys.sorted(),
      "additionalProperties": additionalProperties,
    ]
  }

  private static func jsonType(_ type: ActionPayloadValueType) -> Any {
    switch type {
    case .string: "string"
    case .number: "number"
    case .bool: "boolean"
    case .null: "null"
    case .scalar: ["string", "number", "boolean"]
    }
  }
}
