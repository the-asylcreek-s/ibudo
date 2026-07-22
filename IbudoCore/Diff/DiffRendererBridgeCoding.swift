extension DiffRendererRequestPayload {
  var containsOnlyDocument: Bool {
    documentMetadata != nil && empty(items, options, restoreHints, changesPane, fileID)
  }

  var containsOnlyItems: Bool {
    items != nil && empty(documentMetadata, options, restoreHints, changesPane, fileID)
  }

  var containsOnlyOptions: Bool {
    options != nil && empty(documentMetadata, items, restoreHints, changesPane, fileID)
  }

  var containsOnlyRestoreHints: Bool {
    restoreHints != nil && empty(documentMetadata, items, options, changesPane, fileID)
  }

  var containsOnlyChangesPane: Bool {
    changesPane != nil && empty(documentMetadata, items, options, restoreHints, fileID)
  }

  var containsOnlyFileID: Bool {
    validFileID && empty(documentMetadata, items, options, restoreHints, changesPane)
  }

  var containsOnlyFileItems: Bool {
    validFileID && items != nil && empty(documentMetadata, options, restoreHints, changesPane)
  }

  private var validFileID: Bool {
    fileID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
  }

  private func empty(_ values: Any?...) -> Bool {
    values.allSatisfy { $0 == nil }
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
