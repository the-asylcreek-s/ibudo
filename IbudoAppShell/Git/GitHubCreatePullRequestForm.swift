import IbudoCore

public struct GitHubCreatePullRequestFormPresentation: Equatable, Sendable {
  public let repositoryTitle: String
  public let headTitle: String
  public let defaultBaseRefName: String
  public let remoteNames: [String]
  public let selectedRemoteName: String?
  public let consequenceTitle: String

  public init(
    repositoryTitle: String, headTitle: String, defaultBaseRefName: String,
    remoteNames: [String] = [], selectedRemoteName: String? = nil,
    consequenceTitle: String = "Create PR"
  ) {
    self.repositoryTitle = repositoryTitle
    self.headTitle = headTitle
    self.defaultBaseRefName = defaultBaseRefName
    self.remoteNames = remoteNames
    self.selectedRemoteName = selectedRemoteName
    self.consequenceTitle = consequenceTitle
  }
}

public struct GitHubCreatePullRequestFormValidation: Equatable, Sendable {
  public let consequenceTitle: String
  public let canSubmit: Bool

  public init(consequenceTitle: String, canSubmit: Bool) {
    self.consequenceTitle = consequenceTitle
    self.canSubmit = canSubmit
  }
}

public struct GitHubCreatePullRequestFormValue: Equatable, Sendable {
  public let title: String
  public let body: String
  public let baseRefName: String
  public let draft: Bool
  public let remoteName: String?

  public init(
    title: String, body: String, baseRefName: String, draft: Bool,
    remoteName: String?
  ) {
    self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    self.body = body
    self.baseRefName = baseRefName.trimmingCharacters(in: .whitespacesAndNewlines)
    self.draft = draft
    self.remoteName = remoteName?.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  public var isValid: Bool {
    !title.isEmpty && !baseRefName.isEmpty
  }
}
