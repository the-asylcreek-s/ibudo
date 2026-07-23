import Foundation
import IbudoCore

@MainActor
public final class DiffRendererRuntimeStore {
  public typealias HandleFactory = @MainActor (String) -> DiffRendererRuntimeHandle
  public typealias ProviderHandleFactory =
    @MainActor (String, any DiffDocumentProviding) -> DiffRendererRuntimeHandle

  public var count: Int { handles.count }
  private let handleFactory: HandleFactory?
  private let providerHandleFactory: ProviderHandleFactory?
  private var handles: [String: DiffRendererRuntimeHandle] = [:]
  private var pendingFocusRequest: (paneID: String, intendedWindowID: String?)?

  public init(handleFactory: @escaping HandleFactory) {
    self.handleFactory = handleFactory
    providerHandleFactory = nil
  }

  public init(providerHandleFactory: @escaping ProviderHandleFactory) {
    handleFactory = nil
    self.providerHandleFactory = providerHandleFactory
  }

  public func prepareHandle(for paneID: String) -> DiffRendererRuntimeHandle {
    if let handle = handles[paneID] { return handle }
    guard let handleFactory else {
      preconditionFailure("A document provider is required to prepare this runtime handle")
    }
    let handle = handleFactory(paneID)
    handles[paneID] = handle
    attachPendingFocus(to: handle, for: paneID)
    return handle
  }

  public func prepareHandle(
    for paneID: String,
    documentProvider: any DiffDocumentProviding
  ) -> DiffRendererRuntimeHandle {
    if let handle = handles[paneID] { return handle }
    let handle = providerHandleFactory?(paneID, documentProvider) ?? handleFactory!(paneID)
    handles[paneID] = handle
    attachPendingFocus(to: handle, for: paneID)
    return handle
  }

  public func handle(for paneID: String) -> DiffRendererRuntimeHandle? {
    handles[paneID]
  }

  @discardableResult
  public func setVisible(_ isVisible: Bool, for paneID: String) -> Bool {
    guard let handle = handles[paneID] else { return false }
    handle.setVisible(isVisible)
    return true
  }

  @discardableResult
  public func focus(_ paneID: String) -> Bool {
    handles[paneID]?.requestFocus() ?? false
  }

  public func realizeFocus(_ paneID: String, intendedWindowID: String?) -> Bool {
    guard let handle = handles[paneID] else {
      pendingFocusRequest = (paneID, intendedWindowID)
      return false
    }
    return handle.realizeFocus(intendedWindowID: intendedWindowID)
  }

  public func isFocusRealized(_ paneID: String, intendedWindowID: String?) -> Bool {
    handles[paneID]?.isFocusRealized(intendedWindowID: intendedWindowID) ?? false
  }

  public func cancelPendingFocus() {
    pendingFocusRequest = nil
    handles.values.forEach { $0.cancelPendingFocus() }
  }

  public func releaseHandle(for paneID: String) async {
    if pendingFocusRequest?.paneID == paneID {
      pendingFocusRequest = nil
    }
    guard let handle = handles.removeValue(forKey: paneID) else { return }
    await handle.release()
  }

  public func reconcile(livePaneIDs: Set<String>) async {
    if let paneID = pendingFocusRequest?.paneID, !livePaneIDs.contains(paneID) {
      pendingFocusRequest = nil
    }
    let orphanedPaneIDs = Set(handles.keys).subtracting(livePaneIDs).sorted()
    let orphanedHandles = orphanedPaneIDs.compactMap { handles.removeValue(forKey: $0) }
    for handle in orphanedHandles {
      await handle.releaseAfterReconciliation()
    }
  }

  public func releaseAll() async {
    await reconcile(livePaneIDs: [])
  }

  private func attachPendingFocus(to handle: DiffRendererRuntimeHandle, for paneID: String) {
    guard let request = pendingFocusRequest, request.paneID == paneID else { return }
    pendingFocusRequest = nil
    _ = handle.realizeFocus(intendedWindowID: request.intendedWindowID)
  }
}
