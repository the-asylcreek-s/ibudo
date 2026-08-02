import IbudoCore

public struct GitHubMergePullRequestFormPresentation: Equatable, Sendable {
  public let targetTitle: String
  public let baseTitle: String
  public let headTitle: String
  public let allowedMethods: [GitHubMergeMethod]
  public let selectedMethod: GitHubMergeMethod?
  public let queueStatusTitle: String?
  public let isSubmissionEnabled: Bool
  public let canDeleteLocalHead: Bool
  public let canDeleteRemoteHead: Bool
  public let requiresSwitchForLocalDeletion: Bool
  public let switchTargets: [String]
  public let selectedSwitchTarget: String?

  public init(
    targetTitle: String, baseTitle: String, headTitle: String,
    allowedMethods: [GitHubMergeMethod], selectedMethod: GitHubMergeMethod?,
    queueStatusTitle: String? = nil, isSubmissionEnabled: Bool = true,
    canDeleteLocalHead: Bool = false,
    canDeleteRemoteHead: Bool = false,
    requiresSwitchForLocalDeletion: Bool = false,
    switchTargets: [String] = [], selectedSwitchTarget: String? = nil
  ) {
    self.targetTitle = targetTitle
    self.baseTitle = baseTitle
    self.headTitle = headTitle
    self.allowedMethods = allowedMethods
    self.selectedMethod = selectedMethod
    self.queueStatusTitle = queueStatusTitle
    self.isSubmissionEnabled = isSubmissionEnabled
    self.canDeleteLocalHead = canDeleteLocalHead
    self.canDeleteRemoteHead = canDeleteRemoteHead
    self.requiresSwitchForLocalDeletion = requiresSwitchForLocalDeletion
    self.switchTargets = switchTargets
    self.selectedSwitchTarget = selectedSwitchTarget
  }
}

public struct GitHubMergePullRequestFormValue: Equatable, Sendable {
  public let method: GitHubMergeMethod?
  public let deleteLocalHead: Bool
  public let deleteRemoteHead: Bool
  public let switchTarget: String?

  public init(
    method: GitHubMergeMethod?, deleteLocalHead: Bool,
    deleteRemoteHead: Bool, switchTarget: String?
  ) {
    self.method = method
    self.deleteLocalHead = deleteLocalHead
    self.deleteRemoteHead = deleteRemoteHead
    self.switchTarget = switchTarget
  }
}
