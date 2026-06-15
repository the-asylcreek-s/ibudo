import IbudoCore
import XCTest

@testable import IbudoCommands

final class ActionRegistryTests: XCTestCase {
  func testRegistersAndLooksUpDescriptorByStableID() throws {
    let registry = try ActionRegistry(descriptors: [Self.descriptor(id: "test.run")])

    XCTAssertTrue(registry.contains(id: "test.run"))
    XCTAssertEqual(registry.descriptor(for: "test.run")?.title, "Test Run")
    XCTAssertEqual(registry.allDescriptors().map(\.id), [ActionID("test.run")])
  }

  func testRejectsDuplicateActionIDs() {
    XCTAssertThrowsError(
      try ActionRegistry(descriptors: [
        Self.descriptor(id: "test.run"),
        Self.descriptor(id: "test.run"),
      ])
    ) { error in
      XCTAssertEqual(error as? ActionRegistryError, .duplicateActionID("test.run"))
    }
  }

  func testResolvesDeprecatedAliasToCanonicalID() throws {
    let registry = try ActionRegistry(
      descriptors: [Self.descriptor(id: "pane.split_right")],
      deprecatedAliases: ["pane.split_vertical": "pane.split_right"]
    )

    XCTAssertEqual(registry.canonicalID(for: "pane.split_vertical"), "pane.split_right")
    XCTAssertEqual(registry.descriptor(for: "pane.split_vertical")?.id, "pane.split_right")
  }

  func testActionDescriptorContextUsesKeymapContext() {
    let descriptor = Self.descriptor(id: "test.run")
    let context: KeymapContext = descriptor.context

    XCTAssertEqual(context, .workspace)
  }

  func testRejectsAliasThatCollidesWithRegisteredAction() {
    XCTAssertThrowsError(
      try ActionRegistry(
        descriptors: [
          Self.descriptor(id: "pane.split_right"),
          Self.descriptor(id: "pane.split_vertical"),
        ],
        deprecatedAliases: ["pane.split_vertical": "pane.split_right"]
      )
    ) { error in
      XCTAssertEqual(
        error as? ActionRegistryError, .aliasCollidesWithActionID("pane.split_vertical"))
    }
  }

  func testRejectsMissingAliasTargetWithAliasAndTarget() {
    XCTAssertThrowsError(
      try ActionRegistry(
        descriptors: [],
        deprecatedAliases: [
          "z.missing": "missing.z",
          "a.missing": "missing.a",
        ]
      )
    ) { error in
      XCTAssertEqual(
        error as? ActionRegistryError,
        .aliasTargetsMissingAction(alias: "a.missing", target: "missing.a")
      )
    }
  }

  func testValidateAcceptsMatchingPayload() throws {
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
      XCTAssertEqual(success.canonicalID, "git.discard_selected")
      XCTAssertEqual(success.descriptor.id, "git.discard_selected")
    case .invalid(let failure):
      XCTFail("Expected valid action request, got \(failure)")
    }
  }

  func testValidateRejectsUnknownActionID() throws {
    let registry = try ActionRegistry(descriptors: [Self.descriptor(id: "test.run")])

    let result = registry.validate(ActionRequest(id: "missing.action"))

    Self.assertInvalid(result, .unknownActionID("missing.action"))
  }

  func testValidateRejectsUnknownPayloadKey() throws {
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

  func testValidateRejectsWrongPayloadType() throws {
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

  func testValidateRejectsMissingRequiredPayload() throws {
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
    _ expected: ActionRequestValidationFailure,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    switch result {
    case .valid(let success):
      XCTFail("Expected invalid action request, got \(success.canonicalID)", file: file, line: line)
    case .invalid(let failure):
      XCTAssertEqual(failure, expected, file: file, line: line)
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
