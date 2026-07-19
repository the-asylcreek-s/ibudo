extension DiffRendererRequestPayload {
  var containsOnlyDocument: Bool {
    documentMetadata != nil && items == nil && options == nil && restoreHints == nil
  }

  var containsOnlyItems: Bool {
    documentMetadata == nil && items != nil && options == nil && restoreHints == nil
  }

  var containsOnlyOptions: Bool {
    documentMetadata == nil && items == nil && options != nil && restoreHints == nil
  }

  var containsOnlyRestoreHints: Bool {
    documentMetadata == nil && items == nil && options == nil && restoreHints != nil
  }
}

extension DiffRendererEventPayload {
  var containsOnlyProgress: Bool {
    progress != nil && restoreHints == nil && selectionChange == nil && focusedTargetChange == nil
      && failure == nil && intent == nil
  }

  var containsOnlyFailure: Bool {
    progress == nil && restoreHints == nil && selectionChange == nil && focusedTargetChange == nil
      && degradedCode == nil && failure != nil && intent == nil
  }

  var containsOnlyRestoreHints: Bool {
    progress == nil && restoreHints != nil && selectionChange == nil && focusedTargetChange == nil
      && degradedCode == nil && failure == nil && intent == nil
  }

  var containsOnlySelection: Bool {
    progress == nil && restoreHints == nil && selectionChange != nil && focusedTargetChange == nil
      && degradedCode == nil && failure == nil && intent == nil
  }

  var containsOnlyFocusedTarget: Bool {
    progress == nil && restoreHints == nil && selectionChange == nil && focusedTargetChange != nil
      && degradedCode == nil && failure == nil && intent == nil
  }

  var containsOnlyIntent: Bool {
    progress == nil && restoreHints == nil && selectionChange == nil && focusedTargetChange == nil
      && degradedCode == nil && failure == nil && intent != nil
  }
}

enum DiffBridgePayloadCodingError: Error {
  case unknownField
  case invalidPayload
}

private struct DiffBridgeDynamicCodingKey: CodingKey {
  let stringValue: String
  let intValue: Int? = nil

  init?(stringValue: String) {
    self.stringValue = stringValue
  }

  init?(intValue: Int) {
    return nil
  }
}

enum DiffBridgeStrictCoding {
  static func rejectUnknownKeys(from decoder: Decoder, allowed: Set<String>) throws {
    let container = try decoder.container(keyedBy: DiffBridgeDynamicCodingKey.self)
    guard container.allKeys.allSatisfy({ allowed.contains($0.stringValue) }) else {
      throw DiffBridgePayloadCodingError.unknownField
    }
  }
}
