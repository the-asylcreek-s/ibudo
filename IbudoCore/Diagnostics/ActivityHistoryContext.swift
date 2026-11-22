import Foundation

/// Target labels are visible only in Activity history, never in copied diagnostic reports.
public struct ActivityHistoryContext: Equatable, Sendable {
  public struct Detail: Equatable, Sendable {
    public let label: String
    public let value: String
  }

  public let details: [Detail]
  public let summary: String?

  public init(draft: ActivityEventDraft) {
    let redaction = SensitiveDataRedaction()
    func text(_ value: String?) -> String? {
      guard let value else { return nil }
      let sanitized = redaction.sanitizeActivityContext(value)
      return sanitized.isEmpty ? nil : sanitized
    }
    func metadata(_ key: String) -> String? {
      guard case .string(let value) = draft.metadata[key] else { return nil }
      return text(value)
    }
    let host = text(draft.context.hostAlias)
    let pane = text(draft.context.paneTitle)
    let repository = text(draft.context.repoPath)
    let directory = text(draft.context.cwd)
    let name = metadata("display_name")
    var values: [Detail] = []
    func append(_ label: String, _ value: String?) {
      if let value { values.append(Detail(label: label, value: value)) }
    }
    append("Host", host)
    append("Terminal", pane)
    append("Repository", repository)
    if directory != repository { append("Directory", directory) }
    append("Target", name)
    append("From", metadata("source_name"))
    append("To", metadata("destination_name"))
    details = values
    // Keep the full path in details so equally named repositories can be distinguished.
    let path = repository ?? directory
    let shortPath = path.map { value in
      let component = (value as NSString).lastPathComponent
      return component.isEmpty ? value : component
    }
    var labels: [String] = []
    for value in [host, name, pane, shortPath].compactMap({ $0 }) where !labels.contains(value) {
      labels.append(value)
    }
    summary = labels.isEmpty ? nil : labels.joined(separator: " · ")
  }
}
