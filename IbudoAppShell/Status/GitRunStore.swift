import Foundation
import IbudoCore
import Observation

/// Fetch, pull, push and publish runs for the bell. They stay out of `PaneStatusStore`: a pane gives
/// the inbox one item, so an agent in the same pane would hide the run, and a ✓ on the tab would no
/// longer mean the agent finished.
@MainActor
@Observable
public final class GitRunStore {
  public static let shared = GitRunStore()

  /// The words beside the bell: what is running, then briefly how it ended.
  struct Caption: Equatable {
    var level: PaneAttentionLevel
    var text: String
  }

  private struct Run {
    let id: String
    let repositoryID: GitRepositoryID
    let paneID: PaneContentID
    var level: PaneAttentionLevel
    var title: String
    var detail: String?
    var updatedAt = Int64(Date().timeIntervalSince1970 * 1000)
  }

  private var runs: [Run] = []
  private var result: Caption?
  @ObservationIgnored private var resultExpiry: Task<Void, Never>?
  /// Called when a row that counts towards the bell comes or goes.
  @ObservationIgnored public var onCountChanged: (@MainActor () -> Void)?

  var caption: Caption? {
    result ?? runs.last { $0.level == .working }.map { Caption(level: $0.level, text: $0.title) }
  }

  public var items: [PaneAttentionItem] {
    runs.map {
      PaneAttentionItem(
        paneID: $0.paneID, level: $0.level, app: $0.title, message: $0.detail,
        updatedAt: $0.updatedAt, gitRunID: $0.id)
    }
  }

  /// A new run replaces what its repository last left in the bell.
  func begin(
    _ operationID: GitOperationID, title: String, repositoryID: GitRepositoryID,
    paneID: PaneContentID
  ) {
    showResult(nil)
    runs.removeAll { $0.repositoryID == repositoryID && $0.level != .working }
    runs.append(
      Run(
        id: operationID.rawValue, repositoryID: repositoryID, paneID: paneID, level: .working,
        title: title))
    onCountChanged?()
  }

  /// `keepsRow` leaves the result in the bell until the user has seen it.
  func finish(
    _ operationID: GitOperationID, title: String, detail: String?, isFailure: Bool, keepsRow: Bool
  ) {
    guard let index = runs.firstIndex(where: { $0.id == operationID.rawValue }) else { return }
    var run = runs.remove(at: index)
    run.level = .finished(isFailure ? .failed : .done)
    run.title = title
    run.detail = detail
    run.updatedAt = Int64(Date().timeIntervalSince1970 * 1000)
    if keepsRow { runs.append(run) }
    showResult(
      Caption(level: run.level, text: title), for: isFailure ? .seconds(4) : .seconds(2))
    onCountChanged?()
  }

  /// The run was cancelled or superseded, so there is nothing to say about it.
  func drop(_ operationID: GitOperationID) {
    runs.removeAll { $0.id == operationID.rawValue }
  }

  /// Nil marks every finished run as seen.
  func markSeen(_ id: String? = nil) {
    runs.removeAll { $0.level != .working && (id == nil || $0.id == id) }
    onCountChanged?()
  }

  private func showResult(_ caption: Caption?, for duration: Duration = .zero) {
    resultExpiry?.cancel()
    result = caption
    guard caption != nil else { return }
    resultExpiry = Task { [weak self] in
      do { try await Task.sleep(for: duration) } catch { return }
      self?.result = nil
    }
  }
}

/// Shows Git runs in the bell and keeps the macOS banner for failures and for results that arrive
/// while the user is in another app.
@MainActor
public struct GitRunPresenter: GitRemoteSyncNotifying {
  let store: GitRunStore
  let banners: any GitRemoteSyncNotifying
  let isAppActive: @MainActor () -> Bool

  public init(
    store: GitRunStore = .shared, banners: any GitRemoteSyncNotifying,
    isAppActive: @escaping @MainActor () -> Bool
  ) {
    self.store = store
    self.banners = banners
    self.isAppActive = isAppActive
  }

  public func began(
    _ title: String, repositoryID: GitRepositoryID, operationID: GitOperationID,
    paneID: PaneContentID
  ) {
    store.begin(operationID, title: title, repositoryID: repositoryID, paneID: paneID)
  }

  public func dropped(operationID: GitOperationID) { store.drop(operationID) }

  public func notify(
    _ notice: GitRemoteSyncNotice, repositoryID: GitRepositoryID, operationID: GitOperationID
  ) async {
    let needsAttention = notice.isFailure || !isAppActive()
    let detail = notice.body.isEmpty && notice.isFailure ? notice.subtitle : notice.body
    store.finish(
      operationID, title: notice.title,
      detail: detail.isEmpty ? nil : SensitiveDataRedaction().sanitizeNotificationText(detail),
      isFailure: notice.isFailure, keepsRow: needsAttention)
    guard needsAttention else { return }
    await banners.notify(notice, repositoryID: repositoryID, operationID: operationID)
  }
}
