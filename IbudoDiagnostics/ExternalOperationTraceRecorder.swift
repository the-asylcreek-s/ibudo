import Foundation
import IbudoCore

public struct ExternalOperationTraceRecorder: Sendable {
  public enum OperationCategory: String, Sendable {
    case git
    case github
    case ssh
    case fileTree = "file_tree"
    case browser
  }

  private let traceRecorder: RuntimeTraceRecorder

  public init(traceRecorder: RuntimeTraceRecorder) {
    self.traceRecorder = traceRecorder
  }

  public func recordFailure(
    operation: String,
    category: OperationCategory,
    scopeID: String,
    diagnosticCode: String,
    message: String,
    parent: RuntimeTraceContext? = nil,
    additionalAttributes: [String: RuntimeTraceAttributeValue] = [:]
  ) {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "operation.category": .string(category.rawValue),
      "operation.scope_id": .string(scopeID),
      "diagnostic.code": .string(diagnosticCode),
      "failure.message": .string(message),
    ]
    for (key, value) in additionalAttributes {
      guard Self.reservedAttributeKeys.contains(key) == false else {
        continue
      }
      attributes[key] = value
    }

    let span = traceRecorder.startSpan(
      name: "external.\(operation)",
      category: .externalOperation,
      attributes: attributes,
      parent: parent
    )
    span.finish(status: .failed)
  }

  private static let reservedAttributeKeys: Set<String> = [
    "operation.category",
    "operation.scope_id",
    "diagnostic.code",
    "failure.message",
  ]
}
