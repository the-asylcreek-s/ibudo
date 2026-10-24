import IbudoCore

@MainActor
public struct NativeChangesPaneSupport {
  public let context: GitFocusedRepoContext
  public let provider: GitSidebarDiffProvider
  public let sourceComments: [ComposerSourceComment]
  public let sourceLabel: String?
  public let connectionLabel: String?
  public let connectionTooltip: String?
  public let canMutate: Bool
  public let pendingFilePaths: Set<String>
  public let isBulkOperationPending: Bool
  public let reviewFile: (@MainActor (RepositoryRelativePath, DiffLaneIdentity) async throws -> DiffFile)?
  public let stageOrUnstageAll: @MainActor (DiffLaneIdentity) -> String?

  public init(context: GitFocusedRepoContext, provider: GitSidebarDiffProvider,
    sourceComments: [ComposerSourceComment], canMutate: Bool, pendingFilePaths: Set<String> = [],
    isBulkOperationPending: Bool = false, sourceLabel: String? = nil,
    connectionLabel: String? = nil, connectionTooltip: String? = nil,
    reviewFile: (@MainActor (RepositoryRelativePath, DiffLaneIdentity) async throws -> DiffFile)? = nil,
    stageOrUnstageAll: @escaping @MainActor (DiffLaneIdentity) -> String?) {
    self.context = context
    self.provider = provider
    self.sourceComments = sourceComments
    self.sourceLabel = sourceLabel
    self.connectionLabel = connectionLabel
    self.connectionTooltip = connectionTooltip
    self.canMutate = canMutate
    self.pendingFilePaths = pendingFilePaths
    self.isBulkOperationPending = isBulkOperationPending
    self.reviewFile = reviewFile
    self.stageOrUnstageAll = stageOrUnstageAll
  }
}
