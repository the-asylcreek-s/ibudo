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
  /// Reads every lane of a path for the viewed fingerprint.
  public let reviewFile: (@MainActor (RepositoryRelativePath) async throws -> [DiffFile])?
  /// Stages everything while anything is unstaged; otherwise unstages everything.
  public let stageOrUnstageAll: @MainActor () -> String?

  public init(context: GitFocusedRepoContext, provider: GitSidebarDiffProvider,
    sourceComments: [ComposerSourceComment], canMutate: Bool, pendingFilePaths: Set<String> = [],
    isBulkOperationPending: Bool = false, sourceLabel: String? = nil,
    connectionLabel: String? = nil, connectionTooltip: String? = nil,
    reviewFile: (@MainActor (RepositoryRelativePath) async throws -> [DiffFile])? = nil,
    stageOrUnstageAll: @escaping @MainActor () -> String?) {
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
