import IbudoCore
import IbudoServices

extension GitRepositoryServiceBundle {
  func execute(_ mutation: GitFocusedRepoMutation) async throws -> GitOperationCompletion {
    switch mutation {
    case .hunk(let value):
      return try await self.mutation.applyHunk(repoRoot: repositoryID.root, file: value.file, hunk: value.hunk,
        operationID: value.operationID, requestID: value.requestID, anchorLine: value.anchorLine)
    case .revert(let value):
      return try await self.mutation.discardFiles(repoRoot: repositoryID.root, files: value.files,
        operationID: value.operationID, requestID: value.requestID, repositoryFiles: files)
    case .file(let value):
      if value.operation == .stage {
        return try await self.mutation.stageFile(repoRoot: repositoryID.root, file: value.row,
          operationID: value.operationID, requestID: value.requestID)
      }
      return try await self.mutation.unstageFile(repoRoot: repositoryID.root, file: value.row,
        operationID: value.operationID, requestID: value.requestID)
    case .fileBatch(let value):
      if value.operation == .stage {
        return try await self.mutation.stageFiles(repoRoot: repositoryID.root, files: value.rows,
          operationID: value.operationID, requestID: value.requestID)
      }
      return try await self.mutation.unstageFiles(repoRoot: repositoryID.root, files: value.rows,
        operationID: value.operationID, requestID: value.requestID)
    case .bulk(let value):
      if value.operation == .stage {
        return try await self.mutation.stageAll(repoRoot: repositoryID.root,
          operationID: value.operationID, requestID: value.requestID, repositoryFiles: files)
      }
      return try await self.mutation.unstageAll(repoRoot: repositoryID.root,
        operationID: value.operationID, requestID: value.requestID)
    case .commit(let value):
      return try await self.mutation.commit(repoRoot: repositoryID.root, message: value.message,
        operationID: value.operationID, requestID: value.requestID, amend: value.amend, expectedHead: value.expectedHead, expectedBranch: value.expectedBranch)
    }
  }
}
