import Foundation
import IbudoAppShell
import IbudoCore
import IbudoServices
import Observation

/// The Files panel's search of one SSH folder, on the Mac that owns the SSH pane and on a viewer
/// alike: each supplies the focused folder and the authorised request for its index, the one the
/// palette searches too.
@MainActor @Observable
final class SSHPanelSearch {
  /// The focused remote folder; nil when it cannot be read now or the panel is hidden.
  @ObservationIgnored var folder: @MainActor () -> SSHPaletteFolder? = { nil }
  @ObservationIgnored var requestIndex:
    @MainActor (SSHPaletteFolder, Int) -> SSHPaletteFileSource.IndexRequest? = { _, _ in nil }

  /// The search in progress; nil while the field is empty.
  private var current: FileTreePanelSearchSnapshot?
  @ObservationIgnored private var askedFolder: SSHPaletteFolder?
  @ObservationIgnored private var host: SSHFileSearchIndexHost?
  /// Counts down, clear of the palette's small ids and the host's negative ones.
  @ObservationIgnored private var sessionID = Int.max
  @ObservationIgnored private var asking: Task<Void, Never>?
  @ObservationIgnored private var ranking: Task<Void, Never>?

  func snapshot(for identity: FileTreePanelSearchIdentity) -> FileTreePanelSearchSnapshot {
    if let current, current.identity == identity { return current }
    return FileTreePanelSearchSnapshot(
      identity: identity, status: .idle, query: FileSearchQuery(rawText: ""), results: [])
  }

  func update(_ query: FileSearchQuery, identity: FileTreePanelSearchIdentity) {
    guard !query.normalizedText.isEmpty else { return end() }
    // A panel that reappears sends its query again; the results shown stay.
    if current?.identity == identity, current?.query == query, !hasFailed { return ask() }
    // A session never retries a failed index.
    if current == nil || hasFailed { sessionID -= 1 }
    let held = current?.identity == identity && !hasFailed ? current?.status : nil
    // The view sends its query again when the folder gets a new identity.
    let again = current.flatMap { $0.identity == identity && $0.query == query ? $0 : nil }
    current = FileTreePanelSearchSnapshot(
      identity: identity, status: held ?? .queued, query: query, results: again?.results ?? [],
      hasAcceptedQueryPresentation: again?.hasAcceptedQueryPresentation ?? false, isSearching: true)
    ask()
  }

  /// The tree reconciled. Asks again only when the reads are authorised differently now: asking
  /// after every reconcile would hammer a helper that keeps failing.
  func revalidate() {
    guard current != nil, folder() != askedFolder else { return }
    if hasFailed { sessionID -= 1 }
    ask()
  }

  /// A reconnect reopens the same folder under a new identity.
  func follow(_ previous: FileTreePanelSearchIdentity, to identity: FileTreePanelSearchIdentity) {
    guard let search = current, search.identity == previous else { return }
    current = FileTreePanelSearchSnapshot(
      identity: identity, status: search.status, query: search.query, results: search.results,
      hasAcceptedQueryPresentation: search.hasAcceptedQueryPresentation,
      isSearching: search.isSearching)
  }

  func indexDidChange() {
    rank()
  }

  /// The panel shows its results until the query is cleared, so unlike the palette it asks again
  /// with no keystroke: the feed ends when it idles, and when a click moves the focus revision.
  func followingDidEnd(_ ended: SSHFileSearchIndexHost) {
    if ended === host { ask() }
  }

  func refresh() {
    guard current != nil else { return }
    sessionID -= 1
    ask()
  }

  func end() {
    suspend()
    current = nil
  }

  /// Stops reading and keeps the results; `revalidate` asks again once the folder can be read.
  func suspend() {
    asking?.cancel()
    ranking?.cancel()
    askedFolder = nil
    host = nil
  }

  /// What a row of the results is, so it can be acted on in a folder the tree never listed.
  func resultKind(path: String, root: FileTreeRootContext) -> FileTreeEntryKind? {
    guard let current, current.identity == root.searchIdentity else { return nil }
    return current.results.first {
      SSHRemoteFilesRequest.pathsEqual($0.record.absolutePath, path)
    }?.record.kind
  }

  private var hasFailed: Bool {
    switch current?.status {
    case .failed, .unavailable: true
    default: false
    }
  }

  private func ask(retries: Int = 1) {
    asking?.cancel()
    ranking?.cancel()
    guard let identity = current?.identity else { return }
    let folder = folder()
    askedFolder = folder
    guard let folder, folder.target.paneContentID == identity.sourcePaneContentID,
      SSHRemoteFilesRequest.pathsEqual(folder.root, identity.rootPath),
      let request = requestIndex(folder, sessionID)
    else {
      host = nil
      return fail(.unavailable(.remoteUnavailable))
    }
    let host = request.host
    self.host = host
    if host.revision == 0, let search = current {
      // Results still shown are another index's, such as the one before the noise names changed.
      current = FileTreePanelSearchSnapshot(
        identity: search.identity, status: .queued, query: search.query, results: search.results,
        hasAcceptedQueryPresentation: search.hasAcceptedQueryPresentation, isSearching: true)
    }
    asking = Task { [weak self] in
      if let rebuild = request.rebuild {
        // A refresh ranks the index it holds meanwhile.
        if host.revision > 0 { self?.rank() }
        await rebuild.value
      }
      guard !Task.isCancelled, let self else { return }
      switch host.status {
      case .failed, .unavailable:
        // A read in flight while focus moved is refused: ask once more, as the focus is now.
        guard retries > 0 else { return fail(host.status) }
        sessionID -= 1
        ask(retries: retries - 1)
      default:
        rank()
      }
    }
  }

  /// Ranks the query in the held index. A failed one is left to `ask`.
  private func rank() {
    guard let host, let search = current else { return }
    switch host.status {
    case .idle, .queued, .failed, .unavailable: return
    default: break
    }
    ranking?.cancel()
    ranking = Task { [weak self] in
      let ranked = try? await host.mirror.query(search.query, limit: search.query.limit)
      guard !Task.isCancelled, let self, let identity = current?.identity else { return }
      current = FileTreePanelSearchSnapshot(
        identity: identity, status: host.status, query: search.query,
        results: ranked?.results ?? [], hasAcceptedQueryPresentation: ranked != nil)
    }
  }

  private func fail(_ status: FileSearchIndexStatus) {
    guard let search = current else { return }
    let kept = search.hasAcceptedQueryPresentation
    // A session never retries a failed index, and `.stale` does not say this one failed.
    if kept { sessionID -= 1 }
    current = FileTreePanelSearchSnapshot(
      identity: search.identity, status: kept ? .stale(FileSearchIndexSummary()) : status,
      query: search.query, results: search.results, hasAcceptedQueryPresentation: kept)
  }
}

extension FileTreeRootContext {
  var searchIdentity: FileTreePanelSearchIdentity {
    FileTreePanelSearchIdentity(
      workspaceID: workspaceID, workspaceTabID: workspaceTabID, rootPath: rootPath,
      sourcePaneContentID: sourcePaneContentID, rootGeneration: contextGeneration)
  }
}
