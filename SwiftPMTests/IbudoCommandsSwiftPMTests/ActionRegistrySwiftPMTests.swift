import IbudoCore
import Testing

@testable import IbudoCommands

struct ActionRegistrySwiftPMTests {
  @Test
  func registersAndLooksUpDescriptorByStableID() throws {
    let registry = try ActionRegistry(descriptors: [Self.descriptor(id: "test.run")])

    expectTrue(registry.contains(id: "test.run"))
    expectEqual(registry.descriptor(for: "test.run")?.title, "Test Run")
    expectEqual(registry.allDescriptors().map(\.id), [ActionID("test.run")])
  }

  @Test
  func rejectsDuplicateActionIDs() {
    expectThrowsError(
      try ActionRegistry(descriptors: [
        Self.descriptor(id: "test.run"),
        Self.descriptor(id: "test.run"),
      ])
    ) { error in
      expectEqual(error as? ActionRegistryError, .duplicateActionID("test.run"))
    }
  }

  @Test
  func resolvesDeprecatedAliasToCanonicalID() throws {
    let registry = try ActionRegistry(
      descriptors: [Self.descriptor(id: "pane.split_right")],
      deprecatedAliases: ["pane.split_vertical": "pane.split_right"]
    )

    expectEqual(registry.canonicalID(for: "pane.split_vertical"), "pane.split_right")
    expectEqual(registry.descriptor(for: "pane.split_vertical")?.id, "pane.split_right")
  }

  @Test
  func actionDescriptorContextUsesKeymapContext() {
    let descriptor = Self.descriptor(id: "test.run")
    let context: KeymapContext = descriptor.context

    expectEqual(context, .workspace)
  }

  @Test
  func rejectsAliasThatCollidesWithRegisteredAction() {
    expectThrowsError(
      try ActionRegistry(
        descriptors: [
          Self.descriptor(id: "pane.split_right"),
          Self.descriptor(id: "pane.split_vertical"),
        ],
        deprecatedAliases: ["pane.split_vertical": "pane.split_right"]
      )
    ) { error in
      expectEqual(
        error as? ActionRegistryError, .aliasCollidesWithActionID("pane.split_vertical"))
    }
  }

  @Test
  func rejectsMissingAliasTargetWithAliasAndTarget() {
    expectThrowsError(
      try ActionRegistry(
        descriptors: [],
        deprecatedAliases: [
          "z.missing": "missing.z",
          "a.missing": "missing.a",
        ]
      )
    ) { error in
      expectEqual(
        error as? ActionRegistryError,
        .aliasTargetsMissingAction(alias: "a.missing", target: "missing.a")
      )
    }
  }

  @Test
  func validateAcceptsMatchingPayload() throws {
    let registry = try ActionRegistry(descriptors: [
      Self.descriptor(
        id: "git.discard_selected",
        payloadSchema: ActionPayloadSchema(fields: ["target": ActionPayloadField(.string)])
      )
    ])

    let result = registry.validate(
      ActionRequest(id: "git.discard_selected", payload: ["target": .string("selection")])
    )

    switch result {
    case .valid(let success):
      expectEqual(success.canonicalID, "git.discard_selected")
      expectEqual(success.descriptor.id, "git.discard_selected")
    case .invalid(let failure):
      Issue.record("Expected valid action request, got \(failure)")
    }
  }

  @Test
  func validateRejectsUnknownActionID() throws {
    let registry = try ActionRegistry(descriptors: [Self.descriptor(id: "test.run")])

    let result = registry.validate(ActionRequest(id: "missing.action"))

    Self.assertInvalid(result, .unknownActionID("missing.action"))
  }

  @Test
  func validateRejectsUnknownPayloadKey() throws {
    let registry = try ActionRegistry(descriptors: [
      Self.descriptor(
        id: "git.discard_selected",
        payloadSchema: ActionPayloadSchema(fields: ["target": ActionPayloadField(.string)])
      )
    ])

    let result = registry.validate(
      ActionRequest(id: "git.discard_selected", payload: ["extra": .string("selection")])
    )

    Self.assertInvalid(result, .unknownPayloadKey(actionID: "git.discard_selected", key: "extra"))
  }

  @Test
  func validateRejectsWrongPayloadType() throws {
    let registry = try ActionRegistry(descriptors: [
      Self.descriptor(
        id: "git.discard_selected",
        payloadSchema: ActionPayloadSchema(fields: ["target": ActionPayloadField(.string)])
      )
    ])

    let result = registry.validate(
      ActionRequest(id: "git.discard_selected", payload: ["target": .bool(false)])
    )

    Self.assertInvalid(
      result,
      .wrongPayloadType(actionID: "git.discard_selected", key: "target", expected: .string)
    )
  }

  @Test
  func validateRejectsMissingRequiredPayload() throws {
    let registry = try ActionRegistry(descriptors: [
      Self.descriptor(
        id: "git.discard_selected",
        payloadSchema: ActionPayloadSchema(fields: ["target": ActionPayloadField(.string)])
      )
    ])

    let result = registry.validate(ActionRequest(id: "git.discard_selected"))

    Self.assertInvalid(
      result,
      .missingRequiredPayload(actionID: "git.discard_selected", key: "target")
    )
  }

  private static func assertInvalid(
    _ result: ActionRequestValidationResult,
    _ expected: ActionRequestValidationFailure
  ) {
    switch result {
    case .valid(let success):
      Issue.record("Expected invalid action request, got \(success.canonicalID)")
    case .invalid(let failure):
      expectEqual(failure, expected)
    }
  }

  private static func descriptor(
    id: ActionID,
    payloadSchema: ActionPayloadSchema = .empty
  ) -> ActionDescriptor {
    ActionDescriptor(
      id: id,
      title: "Test Run",
      category: .system,
      context: .workspace,
      payloadSchema: payloadSchema,
      sideEffects: [],
      requiresConfirmation: false,
      recordsActivity: false,
      availability: { _, _ in .available },
      handler: { request, _, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) }
    )
  }
}
