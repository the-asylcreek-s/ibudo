import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices

/// One observer per app-side owner graph, with a fresh cursor whenever its visible tabs change.
@MainActor
final class ComposerCommentObserver {
  static var retryDelayForTesting: Duration?
  private struct Target: Equatable {
    let workspaceID: WorkspaceID
    let tabID: WorkspaceTabID
    let store: WorkspaceTabStore

    static func == (lhs: Self, rhs: Self) -> Bool {
      lhs.workspaceID == rhs.workspaceID && lhs.tabID == rhs.tabID && lhs.store === rhs.store
    }
  }

  private var service: ServerComposerService
  private let workspaceStore: WorkspaceStore
  private let didChange: @MainActor () -> Void
  private let report: @MainActor (String) -> Void
  private(set) var removalQueue: ComposerCommentRemovalQueue
  private var targets: [Target] = []
  private var listedTargets: [Target] = []
  private var listingFailed = false
  private var generation = 0
  private var observation: Task<Void, Never>?

  init(
    service: ServerComposerService, workspaceStore: WorkspaceStore,
    removalQueue: ComposerCommentRemovalQueue? = nil,
    didChange: @escaping @MainActor () -> Void,
    report: @escaping @MainActor (String) -> Void = ComposerActionHandlers.presentCommentRemovalFailure
  ) {
    self.service = service
    self.workspaceStore = workspaceStore
    self.didChange = didChange
    self.report = report
    self.removalQueue = removalQueue ?? ComposerCommentRemovalQueue(service: service)
    bindRemovalQueue()
  }

  private func bindRemovalQueue() {
    removalQueue.bind(
      service: service,
      didRemove: { [weak self] ids, tabID in
        self?.didRemove(ids, tabID: tabID)
      }, report: report)
  }

  deinit { observation?.cancel() }

  func observe(_ tabIDs: Set<WorkspaceTabID>) {
    let next = tabIDs.sorted { $0.rawValue < $1.rawValue }.compactMap(target(for:))
    guard targets != next || (observation == nil && !next.isEmpty) else { return }
    let previous = targets
    targets = next
    listedTargets.removeAll { !next.contains($0) }
    restart()
    for target in previous where !next.contains(target) {
      target.store.projectComposerSourceComments([], for: target.tabID)
    }
  }

  /// The owner is unreachable: stops reading and keeps the projected comments.
  func pause() {
    observation?.cancel()
    observation = nil
    generation &+= 1
  }

  private func restart() {
    observation?.cancel()
    generation &+= 1
    let captured = generation
    let targets = targets
    let service = service
    observation = nil
    guard !targets.isEmpty else { return }
    observation = Task { [weak self] in
      while !Task.isCancelled {
        do {
          var firstCursor: ServerChangeCursor?
          for target in targets {
            let result = try await service.list(tabID: target.tabID)
            guard self?.apply(result, to: target, generation: captured) == true else { return }
            if firstCursor.map({ result.cursor.revision < $0.revision }) ?? true {
              firstCursor = result.cursor
            }
          }
          guard let cursor = firstCursor else { return }
          while try await service.waitForChanges(after: cursor) == cursor {
            try Task.checkCancellation()
          }
        } catch ServerServiceError.staleIdentity {
          self?.invalidate(generation: captured)
          do {
            if let refreshed = try await service.reconnectLocalOwner() {
              self?.reconnect(refreshed, generation: captured)
            }
            return
          } catch {
            self?.noteListingFailure(generation: captured)
            // A local restart can also interrupt the handshake. Retry from the list.
            do { try await Task.sleep(for: Self.retryDelayForTesting ?? .seconds(1)) } catch { return }
          }
        } catch {
          self?.noteListingFailure(generation: captured)
          // Reconnect by listing again. The old cursor belongs to the previous connection.
          do { try await Task.sleep(for: Self.retryDelayForTesting ?? .seconds(1)) } catch { return }
        }
      }
    }
  }

  private func reconnect(_ service: ServerComposerService, generation: Int) {
    guard !Task.isCancelled, self.generation == generation else { return }
    self.service = service
    removalQueue = ComposerCommentRemovalQueue(service: service)
    bindRemovalQueue()
    restart()
  }

  private func apply(
    _ result: ServerServiceResult<ServerComposerService.ListResult>,
    to target: Target, generation: Int
  ) -> Bool {
    guard !Task.isCancelled, self.generation == generation,
      result.cursor.identity == service.identity, self.target(for: target.tabID) == target
    else { return false }
    let comments = result.value.comments.compactMap { try? $0.sourceComment() }
    listingFailed = false
    let firstList = !listedTargets.contains(target)
    if firstList { listedTargets.append(target) }
    let changed = target.store.projectComposerSourceComments(comments, for: target.tabID)
    if firstList || changed { didChange() }
    return true
  }

  /// Retries go on; until one works, the composer says so instead of "Loading comments…".
  private func noteListingFailure(generation: Int) {
    guard !Task.isCancelled, self.generation == generation, !listingFailed else { return }
    listingFailed = true
    didChange()
  }

  private func invalidate(generation: Int) {
    guard !Task.isCancelled, self.generation == generation else { return }
    var changed = !listedTargets.isEmpty
    listedTargets.removeAll()
    for target in targets where self.target(for: target.tabID) == target {
      if target.store.projectComposerSourceComments([], for: target.tabID) { changed = true }
    }
    if changed { didChange() }
  }

  private func target(for tabID: WorkspaceTabID) -> Target? {
    guard let owner = workspaceStore.workspace(containingTabID: tabID) else { return nil }
    return Target(workspaceID: owner.workspaceID, tabID: tabID, store: owner.tabStore)
  }

  func isRemoving(from tabID: WorkspaceTabID) -> Bool { removalQueue.isRemoving(from: tabID) }

  func hasListedComments(for tabID: WorkspaceTabID) -> Bool {
    guard let target = target(for: tabID) else { return false }
    return listedTargets.contains(target)
  }

  func updatingCommentReadiness(
    _ projection: WorkspaceTabComposerProjection
  ) -> WorkspaceTabComposerProjection {
    var projection = projection
    projection.commentsReady = hasListedComments(for: projection.workspaceTabID)
    projection.commentsFailed = !projection.commentsReady && listingFailed
    return projection
  }

  @discardableResult
  func remove(
    _ ids: [ComposerSourceCommentID], tabID: WorkspaceTabID, afterPaste: Bool = false
  ) -> Bool {
    guard target(for: tabID) != nil else { return false }
    removalQueue.remove(ids, tabID: tabID, afterPaste: afterPaste)
    return true
  }

  private func didRemove(_ ids: [ComposerSourceCommentID], tabID: WorkspaceTabID) {
    guard let target = target(for: tabID),
      let tab = target.store.tabs.first(where: { $0.id == tabID })
    else { return }
    let removed = Set(ids)
    let comments = tab.composerState.composerDraft.sourceComments.filter {
      !removed.contains($0.id)
    }
    let changed = target.store.projectComposerSourceComments(comments, for: tabID)
    if !isRemoving(from: tabID),
      tab.composerState.presentation.sendError
        == .deliveryUnavailable(diagnosticCode: .commentRemovalPending)
    {
      var presentation = tab.composerState.presentation
      presentation.sendError = nil
      target.store.updateComposerPresentation(presentation, for: tabID)
      didChange()
    } else if changed {
      didChange()
    }
    if targets.contains(target) { restart() }
  }
}

/// Keep acknowledged paste cleanup across reconnects to the same server process.
@MainActor
final class ComposerCommentRemovalQueue {
  private var service: ServerComposerService
  private var didRemove: ([ComposerSourceCommentID], WorkspaceTabID) -> Void = { _, _ in }
  private var report: (String) -> Void = { _ in }
  private var pending: [WorkspaceTabID: Int] = [:]

  init(service: ServerComposerService) { self.service = service }

  func bind(
    service: ServerComposerService,
    didRemove: @escaping ([ComposerSourceCommentID], WorkspaceTabID) -> Void,
    report: @escaping (String) -> Void
  ) {
    precondition(service.identity == self.service.identity)
    self.service = service
    self.didRemove = didRemove
    self.report = report
  }

  func isRemoving(from tabID: WorkspaceTabID) -> Bool { pending[tabID] != nil }

  func remove(_ ids: [ComposerSourceCommentID], tabID: WorkspaceTabID, afterPaste: Bool) {
    guard !ids.isEmpty else { return }
    pending[tabID, default: 0] += 1
    Task { [weak self] in
      var reported = false
      while let service = self?.service {
        let comments = SharedComposerComments(service: service)
        do {
          try await comments.remove(ids: ids, tabID: tabID)
          break
        } catch ServerServiceError.remote(code: "tab_not_found", message: _) {
          break  // Deleting the tab prunes all of its comments.
        } catch ServerServiceError.staleIdentity {
          self?.finish(tabID)
          return
        } catch {
          if !reported {
            self?.report(
              afterPaste
                ? "Paste was delivered. Retrying removal of the sent comments."
                : "Could not remove the composer comments. Retrying.")
            reported = true
          }
          do { try await Task.sleep(for: ComposerCommentObserver.retryDelayForTesting ?? .seconds(1)) } catch {
            self?.finish(tabID)
            return
          }
        }
      }
      self?.finish(tabID)
      self?.didRemove(ids, tabID)
    }
  }

  private func finish(_ tabID: WorkspaceTabID) {
    if let count = pending[tabID], count > 1 {
      pending[tabID] = count - 1
    } else {
      pending[tabID] = nil
    }
  }
}
