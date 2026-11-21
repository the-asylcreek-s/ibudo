import Foundation
import IbudoCore

public enum ActionRegistryError: Error, Equatable, Sendable {
  case duplicateActionID(ActionID)
  case aliasCollidesWithActionID(ActionID)
  case aliasTargetsMissingAction(alias: ActionID, target: ActionID)
}

public struct ActionRequestValidationSuccess: Sendable {
  public let canonicalID: ActionID
  public let descriptor: ActionDescriptor

  public init(canonicalID: ActionID, descriptor: ActionDescriptor) {
    self.canonicalID = canonicalID
    self.descriptor = descriptor
  }
}

public enum ActionRequestValidationResult: Sendable {
  case valid(ActionRequestValidationSuccess)
  case invalid(ActionRequestValidationFailure)
}

public enum ActionRequestValidationFailure: Equatable, Sendable {
  case unknownActionID(ActionID)
  case unknownPayloadKey(actionID: ActionID, key: String)
  case wrongPayloadType(actionID: ActionID, key: String, expected: ActionPayloadValueType)
  case missingRequiredPayload(actionID: ActionID, key: String)
}

public struct ActionRegistry: Sendable {
  private let descriptorsByID: [ActionID: ActionDescriptor]
  private let orderedIDs: [ActionID]
  private let deprecatedAliases: [ActionID: ActionID]

  public init(
    descriptors: [ActionDescriptor],
    deprecatedAliases: [ActionID: ActionID] = [:]
  ) throws {
    var descriptorsByID: [ActionID: ActionDescriptor] = [:]
    var orderedIDs: [ActionID] = []

    for descriptor in descriptors {
      if descriptorsByID[descriptor.id] != nil {
        throw ActionRegistryError.duplicateActionID(descriptor.id)
      }
      descriptorsByID[descriptor.id] = descriptor
      orderedIDs.append(descriptor.id)
    }

    for alias in deprecatedAliases.keys where descriptorsByID[alias] != nil {
      throw ActionRegistryError.aliasCollidesWithActionID(alias)
    }

    let aliasesByID = deprecatedAliases.sorted { left, right in
      left.key.rawValue < right.key.rawValue
    }

    for (alias, target) in aliasesByID where descriptorsByID[target] == nil {
      throw ActionRegistryError.aliasTargetsMissingAction(alias: alias, target: target)
    }

    self.descriptorsByID = descriptorsByID
    self.orderedIDs = orderedIDs
    self.deprecatedAliases = deprecatedAliases
  }

  public func contains(id: ActionID) -> Bool {
    descriptor(for: id) != nil
  }

  public func descriptor(for id: ActionID) -> ActionDescriptor? {
    descriptorsByID[canonicalID(for: id)]
  }

  public func allDescriptors() -> [ActionDescriptor] {
    orderedIDs.compactMap { descriptorsByID[$0] }
  }

  public func canonicalID(for id: ActionID) -> ActionID {
    deprecatedAliases[id] ?? id
  }

  func aliases(for canonicalID: ActionID) -> [ActionID] {
    deprecatedAliases.keys.filter { deprecatedAliases[$0] == canonicalID }
      .sorted { $0.rawValue < $1.rawValue }
  }

  public func validate(_ request: ActionRequest) -> ActionRequestValidationResult {
    let canonicalID = canonicalID(for: request.id)
    guard let descriptor = descriptorsByID[canonicalID] else {
      return .invalid(.unknownActionID(request.id))
    }

    if !descriptor.payloadSchema.allowsUnknownFields {
      for key in request.payload.keys.sorted() where descriptor.payloadSchema.fields[key] == nil {
        return .invalid(.unknownPayloadKey(actionID: canonicalID, key: key))
      }
    }

    for key in descriptor.payloadSchema.fields.keys.sorted() {
      guard let field = descriptor.payloadSchema.fields[key] else {
        continue
      }

      guard let value = request.payload[key] else {
        if field.isRequired {
          return .invalid(.missingRequiredPayload(actionID: canonicalID, key: key))
        }
        continue
      }

      if !field.valueType.matches(value) {
        return .invalid(
          .wrongPayloadType(actionID: canonicalID, key: key, expected: field.valueType))
      }
    }

    return .valid(ActionRequestValidationSuccess(canonicalID: canonicalID, descriptor: descriptor))
  }
}

extension ActionPayloadValueType {
  func matches(_ value: ActionPayload) -> Bool {
    switch (self, value) {
    case (.string, .string), (.number, .number), (.bool, .bool), (.null, .null):
      return true
    case (.scalar, .string), (.scalar, .number), (.scalar, .bool):
      return true
    case (.scalar, .null), (.string, _), (.number, _), (.bool, _), (.null, _):
      return false
    }
  }
}
