import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoTerminalRuntime
import SwiftUI

/// Owns one retained native sheet and its captured transport, independently of terminal focus.
@MainActor
final class UploadPickerCoordinator: NSObject, NSWindowDelegate {
  private let registry: TerminalRuntimeRegistry
  private var session: SSHCapturedUploadSession?
  private(set) var model: UploadPickerModel?
  private(set) var panel: NSPanel?
  private weak var parent: NSWindow?
  private weak var previousResponder: NSResponder?
  private var parentCloseObserver: NSObjectProtocol?
  private var closing = false
  private var finishFocus: (@MainActor () -> Void)?
  var observation: (@MainActor (UploadPickerObservation) -> Void)?
  var isVisible: Bool { panel?.isVisible == true && panel?.sheetParent != nil }

  init(registry: TerminalRuntimeRegistry) { self.registry = registry }

  func present(
    context: ActionContextSnapshot, parent: NSWindow?,
    target: UploadPickerTarget? = nil, finishFocus: (@MainActor () -> Void)? = nil
  ) {
    guard panel == nil, let parent, parent.attachedSheet == nil else {
      finishFocus?()
      return
    }
    if let target, !registry.uploadSessionOptions().contains(where: {
      $0.id == target.paneID && $0.profileID == target.profileID
    }) {
      finishFocus?()
      return
    }
    self.parent = parent
    previousResponder = parent.firstResponder
    self.finishFocus = finishFocus
    let files = UploadPickerLocalFiles()
    let model = UploadPickerModel(
      originWindowID: context.focusedWindowID,
      listLocal: { path in try await files.list(path) },
      resetLocalSources: { await files.reset() },
      selectSession: { [weak self] pane in
        guard let self else { throw SSHFileUploadError.staleSession }
        let captured: SSHCapturedUploadSession
        if let existing = session, existing.option.paneContentID == pane {
          try registry.validateUploadSession(existing)
          captured = existing
        } else {
          do { captured = try registry.captureUploadSession(pane) } catch SSHFileUploadError
            .helperUnavailable
          {
            _ = registry.retrySSHRemoteCapability(for: pane)
            throw SSHFileUploadError.helperUnavailable
          }
          session = captured
        }
        return try await registry.uploadRemoteHome(captured)
      },
      listRemote: { [weak self] path in
        guard let self, let session else { throw SSHFileUploadError.staleSession }
        let response = try await registry.listUploadRemoteFolder(path, session: session)
        guard case .list(let entries) = response else { throw SSHFileUploadError.protocolFailure }
        return entries.filter { $0.kind == .directory || $0.kind == .file }.map {
          UploadPickerEntry(
            path: (path as NSString).appendingPathComponent($0.name), name: $0.name,
            isDirectory: $0.kind == .directory, size: $0.size)
        }
      },
      transfer: { [weak self] entry, destination, attempt, policy, progress, finalizing in
        guard let self, let session else { throw SSHFileUploadError.staleSession }
        let source = try await files.source(entry.path)
        let progressGate = UploadPickerProgressGate(deliver: progress)
        return try await registry.uploadFile(
          source, destination: destination, session: session,
          operationID: attempt, collisionPolicy: policy,
          progress: { bytes in await progressGate.update(bytes) }, finalizing: finalizing)
      })
    model.sessions = registry.uploadSessionOptions().map {
      UploadPickerSession(id: $0.id, label: $0.label)
    }
    model.observation = { [weak self] in self?.observation?($0) }
    model.close = { [weak self] in self?.close() }
    self.model = model
    let panel = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 920, height: 620),
      styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    panel.title = "Upload files"
    panel.isReleasedWhenClosed = false
    panel.delegate = self
    panel.contentViewController = NSHostingController(rootView: UploadPickerView(model: model))
    self.panel = panel
    parentCloseObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.willCloseNotification, object: parent, queue: .main
    ) { [weak self] _ in
      Task { @MainActor in await self?.shutdown() }
    }
    parent.beginSheet(panel) { [weak self] _ in
      MainActor.assumeIsolated { self?.didClose() }
    }
    if let origin = target?.paneID ?? context.commandDeliveryTargetPane?.id ?? context.selectedPane?.id,
      model.sessions.contains(where: { $0.id == origin })
    {
      model.chooseSession(origin, initialDestination: target?.destination)
    }
  }

  func resultIsVisible(pickerID: UUID, batchID: UUID) -> Bool {
    isVisible && NSApp.isActive && (panel?.isKeyWindow == true || parent?.isKeyWindow == true)
      && model?.id == pickerID && model?.batchID == batchID
  }

  func reveal(pickerID: UUID, batchID: UUID? = nil, attemptID: UUID? = nil) -> Bool {
    guard isVisible, let model, model.id == pickerID, let panel,
      batchID == nil || model.batchID == batchID
    else { return false }
    if let attemptID {
      guard model.results.contains(where: { $0.attemptID == attemptID }) else { return false }
      model.revealedAttemptID = attemptID
    }
    NSApp.activate()
    if parent?.isMiniaturized == true { parent?.deminiaturize(nil) }
    parent?.makeKeyAndOrderFront(nil)
    panel.makeKeyAndOrderFront(nil)
    return true
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    guard model?.running != true else { return false }
    close()
    return false
  }
  func close() {
    guard model?.running != true, let panel else { return }
    if let parent, parent.attachedSheet === panel { parent.endSheet(panel) } else { didClose() }
  }
  func shutdown() async {
    await model?.shutdown()
    close()
  }
  private func didClose() {
    guard !closing else { return }
    closing = true
    if model?.running == true {
      Task { [weak self] in
        await self?.model?.shutdown()
        self?.completeClose()
      }
    } else {
      completeClose()
    }
  }
  private func completeClose() {
    if let parentCloseObserver {
      NotificationCenter.default.removeObserver(parentCloseObserver)
      self.parentCloseObserver = nil
    }
    panel?.orderOut(nil)
    if let finishFocus {
      finishFocus()
    } else if let previousResponder {
      parent?.makeFirstResponder(previousResponder)
    }
    closing = false
    self.finishFocus = nil
    previousResponder = nil
    parent = nil
    panel = nil
    model = nil
    session = nil
  }
}

actor UploadPickerLocalFiles {
  private var captured: [String: SSHLocalUploadFile] = [:]
  func reset() { captured = [:] }
  func list(_ path: String) throws -> [UploadPickerEntry] {
    let urls = try FileManager.default.contentsOfDirectory(
      at: URL(fileURLWithPath: path),
      includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
      options: [])
    return urls.compactMap { url in
      guard
        let values = try? url.resourceValues(forKeys: [
          .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
        ]),
        values.isSymbolicLink != true
      else { return nil }
      if values.isDirectory == true {
        return UploadPickerEntry(
          path: url.path, name: url.lastPathComponent, isDirectory: true, size: 0)
      }
      guard values.isRegularFile == true, let file = try? SSHLocalUploadFile.capture(url) else {
        return nil
      }
      // Preserve metadata already selected/listed so a changed source cannot be silently accepted.
      if captured[url.path] == nil { captured[url.path] = file }
      return UploadPickerEntry(
        path: url.path, name: file.basename, isDirectory: false, size: file.size)
    }.sorted { lhs, rhs in
      if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
      return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }
  }
  func source(_ path: String) throws -> SSHLocalUploadFile {
    guard let source = captured[path] else { throw SSHFileUploadError.sourceUnavailable }
    return source
  }
}

private actor UploadPickerProgressGate {
  private var lastUpdate = Date.distantPast
  private let deliver: @Sendable (Int64) async -> Void
  init(deliver: @escaping @Sendable (Int64) async -> Void) { self.deliver = deliver }
  func update(_ bytes: Int64) async {
    let now = Date()
    guard now.timeIntervalSince(lastUpdate) >= 0.1 else { return }
    lastUpdate = now
    await deliver(bytes)
  }
}
