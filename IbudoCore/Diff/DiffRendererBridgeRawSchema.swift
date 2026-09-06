import CoreFoundation
import Foundation

enum DiffBridgeRawSchemaError: Error {
  case unknownField
  case invalidValue
}

enum DiffBridgeRawSchemaValidator {
  static func validateRequest(_ object: [String: Any]) throws {
    try validateKeys(
      object,
      allowed: [
        "protocolVersion", "requestID", "paneID", "documentID", "generation", "sequence",
        "operation", "payload",
      ]
    )
    try validateObject(
      object["payload"],
      allowed: ["documentMetadata", "items", "options", "restoreHints", "changesPane", "fileID"]
    ) {
      try validateDocumentMetadata($0["documentMetadata"])
      try validateArray($0["items"], element: validateFile)
      try validateOptions($0["options"])
      try validateRestoreHints($0["restoreHints"])
      try validateChangesPane($0["changesPane"])
      if $0["fileID"] != nil { try validateIdentifier($0["fileID"]) }
    }
  }

  static func validateEvent(_ object: [String: Any]) throws {
    try validateKeys(
      object,
      allowed: [
        "protocolVersion", "requestID", "paneID", "documentID", "generation", "eventID",
        "event", "payload",
      ]
    )
    try validateObject(
      object["payload"],
      allowed: [
        "progress", "restoreHints", "selectionChange", "focusedTargetChange", "degradedCode",
        "failure", "intent",
      ]
    ) {
      try validateProgress($0["progress"])
      try validateRestoreHints($0["restoreHints"])
      try validateSelectionChange($0["selectionChange"])
      try validateFocusedTargetChange($0["focusedTargetChange"])
      try validateObject($0["failure"], allowed: ["code", "message"])
      try validateIntent($0["intent"])
    }
  }

  private static func validateDocumentMetadata(_ value: Any?) throws {
    try validateObject(
      value,
      allowed: [
        "documentID", "sourceKey", "generation", "summary", "options", "fallback", "fileRail",
        "changesPane",
      ]
    ) {
      try validateObject($0["summary"], allowed: ["filesChanged", "additions", "deletions"])
      try validateOptions($0["options"])
      try validateFallback($0["fallback"])
      try validateFileRail($0["fileRail"])
      try validateChangesPane($0["changesPane"])
    }
  }

  private static func validateOptions(_ value: Any?) throws {
    try validateObject(value, allowed: ["renderPolicy", "capabilities", "contentState"]) {
      try validateRenderPolicy($0["renderPolicy"])
      try validateCapabilities($0["capabilities"])
    }
  }

  private static func validateRenderPolicy(_ value: Any?) throws {
    try validateObject(value, allowed: ["boundedFallbackBytes"])
  }

  private static func validateCapabilities(_ value: Any?) throws {
    try validateObject(
      value,
      allowed: ["navigation", "copy", "fileAction", "discardHunk", "commentChip"]
    )
  }

  private static func validateFile(_ object: [String: Any]) throws {
    try validateKeys(
      object,
      allowed: [
        "fileID", "displayPath", "oldDisplayPath", "status", "stats", "language", "isBinary",
        "isGenerated", "sizeClass", "sizeReasons", "hunks", "fallback", "lane",
        "loadState",
      ]
    )
    try validateObject(object["stats"], allowed: ["additions", "deletions"])
    try validateArray(object["hunks"], element: validateHunk)
    try validateFallback(object["fallback"])
    if let lane = object["lane"] {
      guard let lane = lane as? String, DiffLaneIdentity(rawValue: lane) != nil else {
        throw DiffBridgeRawSchemaError.invalidValue
      }
    }
    if let loadState = object["loadState"], !(loadState is NSNull) {
      guard let loadState = loadState as? String,
        DiffFileLoadState(rawValue: loadState) != nil
      else { throw DiffBridgeRawSchemaError.invalidValue }
    }
  }

  private static func validateHunk(_ object: [String: Any]) throws {
    try validateKeys(
      object,
      allowed: ["hunkID", "header", "oldRange", "newRange", "lines"]
    )
    try validateRange(object["oldRange"])
    try validateRange(object["newRange"])
    try validateArray(object["lines"]) {
      try validateKeys(
        $0,
        allowed: ["lineID", "kind", "oldLineNumber", "newLineNumber", "content"]
      )
    }
  }

  private static func validateRange(_ value: Any?) throws {
    try validateObject(value, allowed: ["start", "count"])
  }

  private static func validateFallback(_ value: Any?) throws {
    guard let object = value as? [String: Any], let type = object["type"] as? String else { return }
    let allowed: Set<String>
    switch type {
    case "metadataOnly", "unavailable":
      allowed = ["type", "reason"]
    case "boundedRawPatch":
      allowed = ["type", "content", "availableBytes", "totalBytes", "isTruncated"]
    default:
      return
    }
    try validateKeys(object, allowed: allowed)
  }

  private static func validateRestoreHints(_ value: Any?) throws {
    guard let value, !(value is NSNull) else { return }
    guard let object = value as? [String: Any] else {
      throw DiffBridgeRawSchemaError.invalidValue
    }
    try validateKeys(object, allowed: ["focusedTarget", "selection"])
    if let focusedTarget = object["focusedTarget"], !(focusedTarget is NSNull) {
      try validateFocusedTarget(focusedTarget)
    }
    if let selection = object["selection"], !(selection is NSNull) {
      try validateSelection(selection)
    }
  }

  private static func validateFocusedTarget(_ value: Any?) throws {
    guard let object = value as? [String: Any] else {
      throw DiffBridgeRawSchemaError.invalidValue
    }
    try validateKeys(object, allowed: ["fileID", "hunkID", "lineID"])
    try validateIdentifier(object["fileID"])
    try validateOptionalIdentifier(object["hunkID"])
    try validateOptionalIdentifier(object["lineID"])
  }

  private static func validateSelection(_ value: Any?) throws {
    guard let object = value as? [String: Any] else {
      throw DiffBridgeRawSchemaError.invalidValue
    }
    try validateKeys(object, allowed: ["start", "end"])
    try validateLineAnchor(object["start"])
    try validateLineAnchor(object["end"])
  }

  private static func validateLineAnchor(_ value: Any?) throws {
    guard let object = value as? [String: Any] else {
      throw DiffBridgeRawSchemaError.invalidValue
    }
    try validateKeys(object, allowed: ["fileID", "lineID", "side", "offset"])
    try validateIdentifier(object["fileID"])
    try validateIdentifier(object["lineID"])
    guard let side = object["side"] as? String, ["old", "new"].contains(side) else {
      throw DiffBridgeRawSchemaError.invalidValue
    }
    try validateNonnegativeInteger(object["offset"])
  }

  private static func validateProgress(_ value: Any?) throws {
    try validateObject(value, allowed: ["phase", "completedItems", "totalItems"]) {
      guard let completedItems = $0["completedItems"] as? NSNumber,
        completedItems.compare(0) != .orderedAscending
      else {
        throw DiffBridgeRawSchemaError.invalidValue
      }
      if let totalItems = $0["totalItems"], !(totalItems is NSNull) {
        guard let totalItems = totalItems as? NSNumber,
          totalItems.compare(0) != .orderedAscending
        else {
          throw DiffBridgeRawSchemaError.invalidValue
        }
      }
    }
  }

  private static func validateSelectionChange(_ value: Any?) throws {
    guard let value else { return }
    guard let object = value as? [String: Any], let state = object["state"] as? String,
      ["set", "cleared"].contains(state)
    else {
      throw DiffBridgeRawSchemaError.invalidValue
    }
    try validateKeys(object, allowed: state == "set" ? ["state", "selection"] : ["state"])
    if state == "set" {
      try validateSelection(object["selection"])
    }
  }

  private static func validateFocusedTargetChange(_ value: Any?) throws {
    guard let value else { return }
    guard let object = value as? [String: Any], let state = object["state"] as? String,
      ["set", "cleared"].contains(state)
    else {
      throw DiffBridgeRawSchemaError.invalidValue
    }
    try validateKeys(object, allowed: state == "set" ? ["state", "focusedTarget"] : ["state"])
    if state == "set" {
      try validateFocusedTarget(object["focusedTarget"])
    }
  }

  private static func validateIntent(_ value: Any?) throws {
    guard let object = value as? [String: Any], let type = object["type"] as? String else { return }
    switch type {
    case "navigate":
      try validateKeys(object, allowed: ["type", "target"])
    case "copy":
      try validateKeys(object, allowed: ["type", "range"])
      if let range = object["range"], !(range is NSNull) {
        try validateSelection(range)
      }
    case "discardHunk":
      try validateKeys(object, allowed: ["type", "fileID", "hunkID"])
    case "selectFile":
      try validateKeys(object, allowed: ["type", "path", "origin", "revision"])
      try validateRepositoryRelativePath(object["path"])
      try validateOrigin(object["origin"])
    case "changeFileRailFilter":
      try validateKeys(object, allowed: ["type", "filterText", "origin", "revision"])
      try validateFilterText(object["filterText"])
      try validateOrigin(object["origin"])
    case "invokeFileAction":
      try validateKeys(object, allowed: ["type", "actionID"])
      try validateIdentifier(object["actionID"])
    case "requestFileDiff":
      try validateKeys(object, allowed: ["type", "path"])
      try validateRepositoryRelativePath(object["path"])
    case "requestCommentChip":
      try validateKeys(
        object, allowed: ["type", "mutationID", "commentID", "range", "commentText"])
      try validateIdentifier(object["mutationID"])
      try validateIdentifier(object["commentID"])
      guard object["commentText"] is String else { throw DiffBridgeRawSchemaError.invalidValue }
      try validateSelection(object["range"])
    case "updateCommentChip":
      try validateKeys(object, allowed: ["type", "mutationID", "commentID", "commentText"])
      try validateIdentifier(object["mutationID"])
      try validateIdentifier(object["commentID"])
      guard object["commentText"] is String else { throw DiffBridgeRawSchemaError.invalidValue }
    case "removeCommentChip":
      try validateKeys(object, allowed: ["type", "mutationID", "commentID"])
      try validateIdentifier(object["mutationID"])
      try validateIdentifier(object["commentID"])
    case "setCommentEditorFocus":
      try validateKeys(object, allowed: ["type", "isFocused"])
    case "refreshChangesPane", "retryChangesPane":
      try validateKeys(object, allowed: ["type"])
    case "selectChangesPaneSourceMode":
      try validateKeys(object, allowed: ["type", "mode", "revision"])
    case "setChangesPaneFileRailVisibility":
      try validateKeys(object, allowed: ["type", "isVisible", "revision"])
    default:
      return
    }
  }

  private static func validateFileRail(_ value: Any?) throws {
    try validateObject(value, allowed: ["rows", "isVisible", "filterText", "selectedPath"]) {
      if let isVisible = $0["isVisible"], !(isVisible is Bool) {
        throw DiffBridgeRawSchemaError.invalidValue
      }
      if let filterText = $0["filterText"] { try validateFilterText(filterText) }
      if let selectedPath = $0["selectedPath"], !(selectedPath is NSNull) {
        try validateRepositoryRelativePath(selectedPath)
        guard let selectedPath = selectedPath as? String,
          let rows = $0["rows"] as? [[String: Any]],
          rows.contains(where: { $0["path"] as? String == selectedPath })
        else { throw DiffBridgeRawSchemaError.invalidValue }
      }
      try validateArray($0["rows"]) { row in
        try validateKeys(
          row,
          allowed: [
            "rowID", "path", "status", "stagedState", "additions", "deletions",
            "isConflicted", "isPending", "contentState", "stageActionID", "unstageActionID",
          ]
        )
        try validateIdentifier(row["rowID"])
        try validateRepositoryRelativePath(row["path"])
        try validateNonnegativeInteger(row["additions"])
        try validateNonnegativeInteger(row["deletions"])
        try validateOptionalIdentifier(row["stageActionID"])
        try validateOptionalIdentifier(row["unstageActionID"])
      }
    }
  }

  private static func validateChangesPane(_ value: Any?) throws {
    try validateObject(
      value,
      allowed: [
        "protocolVersion", "paneContentID", "repositoryID", "repositoryDisplayLabel",
        "revision", "requestID", "documentID", "generation", "sourceMode",
        "selectedRelativeFile", "phase", "contentState", "summary", "fileRail",
        "capabilities", "pendingOperation", "failure", "restoreValues", "comments",
        "commentMutationResult",
      ]
    ) {
      try validateObject($0["summary"], allowed: ["filesChanged", "additions", "deletions"])
      try validateFileRail($0["fileRail"])
      try validateObject(
        $0["capabilities"],
        allowed: ["availableSourceModes", "canRefresh", "canRetry", "canToggleFileRail"])
      try validateObject($0["pendingOperation"], allowed: ["operationID", "family"])
      try validateObject($0["failure"], allowed: ["message", "diagnosticCode"])
      try validateStringMap($0["restoreValues"])
      try validateArray($0["comments"]) { value in
        try validateObject(
          value, allowed: ["commentID", "fileID", "side", "startLine", "endLine", "commentText"]
        ) {
          try validateIdentifier($0["commentID"])
          try validateIdentifier($0["fileID"])
          try validateNonnegativeInteger($0["startLine"])
          try validateNonnegativeInteger($0["endLine"])
        }
      }
      try validateObject($0["commentMutationResult"], allowed: ["mutationID", "succeeded"]) {
        try validateIdentifier($0["mutationID"])
      }
    }
  }

  private static func validateStringMap(_ value: Any?) throws {
    guard let value else { return }
    guard let values = value as? [String: Any], values.values.allSatisfy({ $0 is String }) else {
      throw DiffBridgeRawSchemaError.invalidValue
    }
  }

  private static func validateRepositoryRelativePath(_ value: Any?) throws {
    guard let value = value as? String, RepositoryRelativePath(rawValue: value) != nil else {
      throw DiffBridgeRawSchemaError.invalidValue
    }
  }

  private static func validateOrigin(_ value: Any?) throws {
    guard let value = value as? String, DiffFileRailSelectionOrigin(rawValue: value) != nil else {
      throw DiffBridgeRawSchemaError.invalidValue
    }
  }

  private static func validateFilterText(_ value: Any?) throws {
    guard let value = value as? String,
      (try? DiffFileRailFilterState(filterText: value, origin: .tree)) != nil
    else {
      throw DiffBridgeRawSchemaError.invalidValue
    }
  }

  private static func validateObject(
    _ value: Any?,
    allowed: Set<String>,
    nestedValidation: ([String: Any]) throws -> Void = { _ in }
  ) throws {
    guard let object = value as? [String: Any] else { return }
    try validateKeys(object, allowed: allowed)
    try nestedValidation(object)
  }

  private static func validateArray(
    _ value: Any?,
    element validation: ([String: Any]) throws -> Void
  ) throws {
    guard let values = value as? [Any] else { return }
    for case let object as [String: Any] in values {
      try validation(object)
    }
  }

  private static func validateKeys(_ object: [String: Any], allowed: Set<String>) throws {
    guard Set(object.keys).isSubset(of: allowed) else {
      throw DiffBridgeRawSchemaError.unknownField
    }
  }

  private static func validateIdentifier(_ value: Any?) throws {
    guard let value = value as? String,
      !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else {
      throw DiffBridgeRawSchemaError.invalidValue
    }
  }

  private static func validateOptionalIdentifier(_ value: Any?) throws {
    guard let value, !(value is NSNull) else { return }
    try validateIdentifier(value)
  }

  private static func validateNonnegativeInteger(_ value: Any?) throws {
    guard let value = value as? NSNumber,
      CFGetTypeID(value) != CFBooleanGetTypeID(),
      value.doubleValue >= 0,
      value.doubleValue.rounded(.towardZero) == value.doubleValue
    else {
      throw DiffBridgeRawSchemaError.invalidValue
    }
  }
}
