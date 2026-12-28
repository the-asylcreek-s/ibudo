import AppKit
import Foundation
import IbudoCore

@MainActor
final class RemoteFilePreviewRuntime {
  typealias Reader =
    @MainActor @Sendable (
      FilePreviewRuntimeLoadRequest, SSHRemoteFilesRequest
    ) async throws -> SSHRemoteFilesResponse
  typealias WatchPoll =
    @MainActor @Sendable (LocalFilePreviewWatchScope, UInt64) async throws -> SSHFileWatchChanges
  struct Binding {
    let reader: Reader
    let isCurrent: @MainActor () -> Bool
    var readerForLoad: (@MainActor (FilePreviewRuntimeLoadRequest) -> Reader)? = nil
    /// One long poll of the file's folder through the helper's watch.
    var pollWatch: WatchPoll? = nil
  }
  typealias Capture = @MainActor (RemoteFileLocation, TerminalContextTarget) throws -> Binding
  struct RecoveryCandidate {
    let location: RemoteFileLocation
    let target: TerminalContextTarget
  }
  enum Recovery {
    case matched(RemoteFileLocation)
    case unavailable
  }

  private var readers: [RemoteFileLocation: (target: TerminalContextTarget, binding: Binding)] = [:]
  private let contentLoader: RemoteFilePreviewContentLoader
  private let capture: Capture
  private let restoredShellTarget: @MainActor (RemoteFileLocation) -> TerminalContextTarget?
  private let isPreviewVisible: @MainActor (FilePreviewRequestIdentity) -> Bool
  private let recoveryCandidates: @MainActor (RemoteFileLocation) -> [RecoveryCandidate]

  init(
    capture: @escaping Capture,
    restoredShellTarget: @escaping @MainActor (RemoteFileLocation) -> TerminalContextTarget?,
    recoveryCandidates: @escaping @MainActor (RemoteFileLocation) -> [RecoveryCandidate] = { _ in []
    },
    isPreviewVisible: @escaping @MainActor (FilePreviewRequestIdentity) -> Bool = { _ in true },
    limits: LocalFilePreviewLimits = LocalFilePreviewLimits(),
    cacheRoot: URL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "IbudoRemotePreviews")
  ) {
    self.contentLoader = RemoteFilePreviewContentLoader(limits: limits, cacheRoot: cacheRoot)
    self.capture = capture
    self.restoredShellTarget = restoredShellTarget
    self.recoveryCandidates = recoveryCandidates
    self.isPreviewVisible = isPreviewVisible
  }

  func capture(_ location: RemoteFileLocation, target: TerminalContextTarget) throws {
    guard !isCurrent(location) else { return }
    readers[location] = (target, try capture(location, target))
  }

  func bindComment(_ location: RemoteFileLocation, target: TerminalContextTarget) throws {
    if commentTarget(for: location) == target { return }
    let binding = try capture(location, target)
    guard binding.isCurrent() else { throw SSHRemoteFilesError.staleContext }
    readers[location] = (target, binding)
  }

  func retainLocations(_ locations: Set<RemoteFileLocation>) {
    readers = readers.filter { locations.contains($0.key) }
  }

  func isCurrent(_ location: RemoteFileLocation) -> Bool {
    readers[location]?.binding.isCurrent() ?? false
  }

  func commentTarget(for location: RemoteFileLocation) -> TerminalContextTarget? {
    guard let captured = readers[location], captured.binding.isCurrent() else { return nil }
    return captured.target
  }

  func pollWatch(_ scope: LocalFilePreviewWatchScope, after: UInt64) async throws
    -> SSHFileWatchChanges
  {
    guard let location = scope.context.location.remote,
      let captured = readers[location], captured.binding.isCurrent(),
      let pollWatch = captured.binding.pollWatch
    else { throw SSHRemoteFilesError.staleContext }
    return try await pollWatch(scope, after)
  }

  func hasInvalidBinding(_ location: RemoteFileLocation) -> Bool {
    guard let binding = readers[location]?.binding else { return false }
    return !binding.isCurrent()
  }

  /// Binds a preview to its own source pane again. True only when it was not bound and now is, so a
  /// read that keeps failing is not repeated.
  func rebind(_ location: RemoteFileLocation) -> Bool {
    guard !isCurrent(location), let target = restoredShellTarget(location),
      target.remoteTool == nil, target.cwdSource == .sshRemote,
      (try? capture(location, target: target)) != nil
    else { return false }
    return isCurrent(location)
  }

  @discardableResult
  func prepareRecovery(_ location: RemoteFileLocation) -> Recovery {
    if isCurrent(location) { return .matched(location) }
    readers[location] = nil
    if let target = restoredShellTarget(location), target.remoteTool == nil,
      target.cwdSource == .sshRemote,
      let binding = try? capture(location, target), binding.isCurrent()
    {
      readers[location] = (target, binding)
      return .matched(location)
    }
    let matches = recoveryCandidates(location).compactMap {
      candidate -> (RecoveryCandidate, Binding)? in
      guard candidate.target.locality == .remote, candidate.target.remoteTool == nil,
        candidate.target.cwdSource == .sshRemote,
        candidate.target.paneContentID == candidate.location.sourcePaneContentID,
        candidate.location.rootPath == location.rootPath,
        location.reconnecting(
          sourcePaneContentID: candidate.location.sourcePaneContentID,
          launchIdentity: candidate.location.launchIdentity, rootPath: location.rootPath)
          == candidate.location
      else { return nil }
      if let existing = readers[candidate.location] {
        if existing.binding.isCurrent() {
          return (
            RecoveryCandidate(location: candidate.location, target: existing.target),
            existing.binding
          )
        }
      }
      guard let binding = try? capture(candidate.location, candidate.target), binding.isCurrent()
      else { return nil }
      return (candidate, binding)
    }
    let originalSource = matches.filter {
      $0.0.location.sourcePaneContentID == location.sourcePaneContentID
    }
    let eligible = (originalSource.isEmpty ? matches : originalSource).sorted {
      $0.0.location.sourcePaneContentID.rawValue < $1.0.location.sourcePaneContentID.rawValue
    }
    guard let (candidate, binding) = eligible.first else { return .unavailable }
    readers[candidate.location] = (candidate.target, binding)
    return .matched(candidate.location)
  }

  func readForTree(
    target: TerminalContextTarget, request: SSHRemoteFilesRequest,
    previewRequest: FilePreviewRuntimeLoadRequest
  ) async throws -> SSHRemoteFilesResponse {
    guard request.method == .list || request.method == .resolve,
      let location = previewRequest.identity.location.remote,
      let captured = readers[location],
      captured.target.paneContentID == target.paneContentID,
      captured.target.remoteConnectionGeneration == target.remoteConnectionGeneration,
      captured.target.remoteCapabilitySessionID == target.remoteCapabilitySessionID,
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
          target.cwdSource == .sshRemote
        else { throw SSHRemoteFilesError.unavailable }
        try capture(location, target: target)
      }
      guard let binding = readers[location]?.binding else { throw SSHRemoteFilesError.unavailable }
      let (resolution, byteCount, content, revision) = try await contentLoader.load(
        request, location: location,
        binding: Binding(
          reader: binding.readerForLoad?(request) ?? binding.reader, isCurrent: binding.isCurrent))
      return result(
        request, resolution: resolution, byteCount: byteCount, content: content,
        contentRevision: revision)
    } catch {
      if error as? SSHRemoteFilesError == .staleContext,
        isCurrent(location), !isPreviewVisible(request.identity)
      {
        var interrupted = result(request, resolution: .remoteUnavailable)
        interrupted.interrupted = true
        return interrupted
      }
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

  /// Loads an image that a markdown preview links to, from the same host and through the same
  /// captured session as the markdown file. `request` is the markdown pane's current request.
  func loadLinkedImage(path: String, for request: FilePreviewRuntimeLoadRequest) async -> NSImage? {
    guard let markdown = request.identity.location.remote, let captured = readers[markdown],
      captured.binding.isCurrent(),
      let sibling = markdown.sibling(at: path)
    else { return nil }
    let binding = Binding(
      reader: captured.binding.readerForLoad?(request) ?? captured.binding.reader,
      isCurrent: captured.binding.isCurrent)
    // Its own scratch, so the image neither supersedes the pane's file nor outlives this call.
    var linkedRequest = request
    linkedRequest.scratchTicket = FilePreviewScratch().issueTicket()
    guard
      let loaded = try? await contentLoader.load(linkedRequest, location: sibling, binding: binding)
    else { return nil }
    return loaded.2.decodedLinkedImage
  }

  private func result(
    _ request: FilePreviewRuntimeLoadRequest, resolution: FilePreviewResolution,
    byteCount: Int? = nil, content: LocalFilePreviewContent = .empty, contentRevision: String? = nil
  ) -> FilePreviewRuntimeLoadResult {
    FilePreviewRuntimeLoadResult(
      request: request, resolution: resolution,
      metadata: FilePreviewPersistedMetadata(
        displayName: String(request.identity.location.path.split(separator: "/").last ?? ""),
        detectedType: resolution.detectedType, byteCount: byteCount),
      content: content, contentRevision: contentRevision)
  }
}
