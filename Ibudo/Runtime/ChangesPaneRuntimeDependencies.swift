import AppKit
import IbudoCore
import IbudoServices

struct ChangesPaneRuntimeDependencies: Sendable {
  typealias StatusRefresh =
    @Sendable (String, GitOperationID?) async throws -> GitRepositorySnapshot
  typealias DiffAcquisition =
    @Sendable (GitChangesDiffRequest) async throws -> GitChangesDiffSnapshot
  typealias FileDiffAcquisition =
    @Sendable (GitChangesDiffRequest, RepositoryRelativePath) async throws -> DiffFile
  typealias FileMutation =
    @Sendable (GitChangesFileAction, GitOperationID, GitRequestID) async throws -> Void
  typealias CopyText = @Sendable (String) -> Bool
  typealias RecordFileActionFailure = @Sendable () -> Void
  typealias RecordAcquisitionFailure = @Sendable () -> Void
  typealias RecordDiagnostic = @Sendable (ChangesPaneRuntimeDiagnostic) -> Void

  let refreshStatus: StatusRefresh
  let acquireDiff: DiffAcquisition
  let acquireFileDiff: FileDiffAcquisition
  let mutateFile: FileMutation
  let copyText: CopyText
  let recordFileActionFailure: RecordFileActionFailure
  let recordAcquisitionFailure: RecordAcquisitionFailure
  let recordDiagnostic: RecordDiagnostic

  init(
    refreshStatus: @escaping StatusRefresh,
    acquireDiff: @escaping DiffAcquisition,
    acquireFileDiff: @escaping FileDiffAcquisition = { _, _ in
      throw GitChangesDiffError.commandFailed
    },
    mutateFile: @escaping FileMutation,
    copyText: @escaping CopyText = { text in
      NSPasteboard.general.clearContents()
      return NSPasteboard.general.setString(text, forType: .string)
    },
    recordFileActionFailure: @escaping RecordFileActionFailure = {},
    recordAcquisitionFailure: @escaping RecordAcquisitionFailure = {},
    recordDiagnostic: @escaping RecordDiagnostic = { _ in }
  ) {
    self.refreshStatus = refreshStatus
    self.acquireDiff = acquireDiff
    self.acquireFileDiff = acquireFileDiff
    self.mutateFile = mutateFile
    self.copyText = copyText
    self.recordFileActionFailure = recordFileActionFailure
    self.recordAcquisitionFailure = recordAcquisitionFailure
    self.recordDiagnostic = recordDiagnostic
  }
}
