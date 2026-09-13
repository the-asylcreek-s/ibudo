import Foundation
import IbudoCore

@MainActor
final class RemoteFilePreviewRuntime {
  typealias Reader =
    @MainActor @Sendable (
      FilePreviewRuntimeLoadRequest, SSHRemoteFilesRequest
    ) async throws -> SSHRemoteFilesResponse
  struct Binding {
    let reader: Reader
    let isCurrent: @MainActor () -> Bool
    var readerForLoad: (@MainActor (FilePreviewRuntimeLoadRequest) -> Reader)? = nil
  }
  typealias Capture = @MainActor (RemoteFileLocation, TerminalContextTarget) throws -> Binding

  private var readers: [RemoteFileLocation: (target: TerminalContextTarget, binding: Binding)] = [:]
  private let contentLoader: RemoteFilePreviewContentLoader
  private let capture: Capture
  private let restoredShellTarget: @MainActor (RemoteFileLocation) -> TerminalContextTarget?

  init(
    capture: @escaping Capture,
    restoredShellTarget: @escaping @MainActor (RemoteFileLocation) -> TerminalContextTarget?,
    limits: LocalFilePreviewLimits = LocalFilePreviewLimits(),
    cacheRoot: URL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "IbudoRemotePreviews")
  ) {
    self.contentLoader = RemoteFilePreviewContentLoader(limits: limits, cacheRoot: cacheRoot)
    self.capture = capture
    self.restoredShellTarget = restoredShellTarget
  }

  func capture(_ location: RemoteFileLocation, target: TerminalContextTarget) throws {
    guard readers[location] == nil else { return }
    readers[location] = (target, try capture(location, target))
  }

  func retainLocations(_ locations: Set<RemoteFileLocation>) {
    readers = readers.filter { locations.contains($0.key) }
  }

  func isCurrent(_ location: RemoteFileLocation) -> Bool {
    readers[location]?.binding.isCurrent() ?? false
  }

  func hasInvalidBinding(_ location: RemoteFileLocation) -> Bool {
    guard let binding = readers[location]?.binding else { return false }
    return !binding.isCurrent()
  }

  func prepareRecovery(_ location: RemoteFileLocation) {
    if !isCurrent(location) { readers[location] = nil }
  }

  func readForTree(
    target: TerminalContextTarget, request: SSHRemoteFilesRequest,
    previewRequest: FilePreviewRuntimeLoadRequest
  ) async throws -> SSHRemoteFilesResponse {
    guard request.method == .list,
      let location = previewRequest.identity.location.remote,
      let captured = readers[location], captured.target == target,
      captured.binding.isCurrent(),
      location.sourcePaneContentID == target.paneContentID,
      SSHRemoteFilesRequest.pathsEqual(location.rootPath, request.root)
    else { throw SSHRemoteFilesError.staleContext }
    return try await captured.binding.reader(previewRequest, request)
  }

  func load(_ request: FilePreviewRuntimeLoadRequest) async -> FilePreviewRuntimeLoadResult {
    guard let location = request.identity.location.remote else {
      return result(request, resolution: .unsupported)
    }
    do {
      if readers[location] == nil {
        guard let target = restoredShellTarget(location), target.remoteTool == nil,
          target.cwdSource == .sshRemote, target.path == location.rootPath
        else { throw SSHRemoteFilesError.unavailable }
        try capture(location, target: target)
      }
      guard let binding = readers[location]?.binding else { throw SSHRemoteFilesError.unavailable }
      let (resolution, byteCount, content) = try await contentLoader.load(
        request, location: location,
        binding: Binding(
          reader: binding.readerForLoad?(request) ?? binding.reader, isCurrent: binding.isCurrent))
      return result(request, resolution: resolution, byteCount: byteCount, content: content)
    } catch {
      let resolution: FilePreviewResolution
      switch error as? SSHRemoteFilesError {
      case .unavailable, .staleContext, .cancelled: resolution = .remoteUnavailable
      case .readFailure(.notFound): resolution = .missing
      case .readFailure(.permissionDenied): resolution = .unreadable
      case .readFailure(.isDirectory): resolution = .directory
      case .readFailure(.tooLarge):
        resolution = .oversized(
          byteCount: SSHRemoteFilesLimits.maximumReadBytes + 1,
          limit: SSHRemoteFilesLimits.maximumReadBytes)
      default: resolution = error is CancellationError ? .remoteUnavailable : .remoteError
      }
      return result(request, resolution: resolution)
    }
  }

  private func result(
    _ request: FilePreviewRuntimeLoadRequest, resolution: FilePreviewResolution,
    byteCount: Int? = nil, content: LocalFilePreviewContent = .empty
  ) -> FilePreviewRuntimeLoadResult {
    FilePreviewRuntimeLoadResult(
      request: request, resolution: resolution,
      metadata: FilePreviewPersistedMetadata(
        displayName: String(request.identity.location.path.split(separator: "/").last ?? ""),
        detectedType: resolution.detectedType, byteCount: byteCount),
      content: content)
  }
}
