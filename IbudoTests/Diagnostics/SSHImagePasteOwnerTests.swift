import AppKit
import IbudoAppShell
import IbudoCore
import IbudoDiagnostics
import IbudoStorage
import IbudoTerminalRuntime
import UserNotifications
import XCTest

@MainActor
final class SSHImagePasteOwnerTests: XCTestCase {
  @MainActor
  private final class NotificationFake {
    var status: UNAuthorizationStatus = .authorized
    var permissionRequests = 0
    var requests: [UNNotificationRequest] = []
    var failSend = false
    enum Failure: Error { case send }
    lazy var service = ImagePasteNotificationService(client: ImagePasteNotificationClient(
      authorization: { self.status },
      requestAuthorization: { self.permissionRequests += 1; self.status = .denied; return false },
      add: { request in
        if self.failSend { throw Failure.send }
        self.requests.append(request)
      }))
  }

  private final class TraceLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func append(_ line: String) { lock.lock(); defer { lock.unlock() }; lines.append(line) }
    var snapshot: [String] { lock.lock(); defer { lock.unlock() }; return lines }
  }

  func testClipboardMetadataSurvivesActivityAndTraceSerializationForSuccessAndRejection() throws {
    for conversion in [SSHImagePasteClipboardMetadata.Conversion.convertedToPNG, .unsupported] {
      let store = try makeStore()
      let lines = TraceLines()
      let owner = makeOwner(store: store, fake: NotificationFake(),
        trace: RuntimeTraceRecorder(lineSink: lines.append))
      let captured = event(UUID(), .captured)
      let metadata = SSHImagePasteClipboardMetadata(offeredTypes: ["public.tiff"],
        sourceType: conversion == .convertedToPNG ? "public.tiff" : nil, conversion: conversion)
      for phase: SSHImagePastePhase in [.captured, conversion == .unsupported ? .failed : .succeeded] {
        owner.receive(SSHImagePasteEvent(operationID: captured.operationID, origin: captured.origin,
          phase: phase, byteCount: 0, capturedAt: captured.capturedAt, occurredAt: Date(),
          diagnosticCode: conversion == .unsupported ? "image_paste_unsupported_image" : nil,
          clipboardMetadata: metadata))
      }
      let draft = try XCTUnwrap(store.recent(limit: 1).first?.draft)
      XCTAssertEqual(draft.metadata["image_paste_offered_types"], .string("public.tiff"))
      XCTAssertEqual(draft.metadata["image_paste_conversion"], .string(conversion.rawValue))
      let records = try lines.snapshot.map {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
      }
      XCTAssertEqual(records.count, 3)
      for record in records {
        let attributes = try XCTUnwrap(record["attributes"] as? [String: Any])
        XCTAssertEqual(attributes["clipboard_offered_types"] as? String, "public.tiff")
        XCTAssertEqual(attributes["clipboard_conversion"] as? String, conversion.rawValue)
        XCTAssertEqual(attributes["clipboard_source_type"] as? String, metadata.sourceType)
      }
    }
  }

  func testActivityPresentationConsumesOnlyTheHandledRequest() {
    let state = ImagePastePresentation()
    let first = ImagePasteActivityRequest(eventID: "same-event")
    let second = ImagePasteActivityRequest(eventID: "same-event")
    state.activityEvent["1"] = second
    state.consumeActivityRequest(first, windowID: "1")
    XCTAssertEqual(state.activityEvent["1"], second)
    state.consumeActivityRequest(second, windowID: "1")
    XCTAssertNil(state.activityEvent["1"])
    state.activityEvent["1"] = first
    XCTAssertNotNil(state.activityEvent["1"], "An explicit second click can reveal the same event again")
  }

  func testUnsupportedImageFailureExplainsConversionFailure() throws {
    let store = try makeStore()
    let owner = makeOwner(store: store, fake: NotificationFake())
    let captured = event(UUID(), .captured)
    owner.receive(captured)
    owner.receive(SSHImagePasteEvent(operationID: captured.operationID, origin: captured.origin,
      phase: .failed, byteCount: 0, capturedAt: captured.capturedAt, occurredAt: Date(),
      diagnosticCode: "image_paste_unsupported_image"))
    let draft = try XCTUnwrap(store.recent(limit: 1).first?.draft)
    XCTAssertEqual(draft.summary, "Image paste failed")
    XCTAssertEqual(draft.message, "Clipboard image could not be decoded or converted to PNG.")
  }

  func testSuccessPolicyUsesWindowAndTabButNotPane() {
    XCTAssertFalse(SSHImagePasteOwner.shouldNotifySuccess(appActive: true, windowVisible: true,
      windowSelected: true, tabSelected: true))
    for flags in [(false, true, true, true), (true, false, true, true),
                  (true, true, false, true), (true, true, true, false)] {
      XCTAssertTrue(SSHImagePasteOwner.shouldNotifySuccess(appActive: flags.0,
        windowVisible: flags.1, windowSelected: flags.2, tabSelected: flags.3))
    }
  }

  func testPaneSpinnerStaysUntilItsLastPasteEnds() throws {
    var calls: [(String?, Bool)] = []
    let owner = makeOwner(store: try makeStore(), fake: NotificationFake(),
      setPaneLoading: { calls.append(($0.workspaceTabID?.rawValue, $1)) })
    let first = UUID(), second = UUID(), other = UUID()
    owner.receive(event(first, .captured))
    owner.receive(event(first, .uploading))
    owner.receive(event(second, .captured))
    owner.receive(event(other, .captured, tab: "tab-b"))
    XCTAssertEqual(calls.map(\.0), ["tab-a", "tab-b"])
    XCTAssertEqual(calls.map(\.1), [true, true])
    owner.receive(event(first, .succeeded))
    XCTAssertEqual(calls.count, 2, "A second paste into the same pane keeps the spinner")
    owner.receive(event(second, .cancelled))
    owner.receive(event(other, .failed, tab: "tab-b"))
    XCTAssertEqual(calls.dropFirst(2).map(\.0), ["tab-a", "tab-b"])
    XCTAssertEqual(calls.dropFirst(2).map(\.1), [false, false])
    XCTAssertTrue(owner.pasteTargets.isEmpty)
  }

  func testActivityKeepsOneRowWithTimingsCorrelationAndRetainedPathOnlyOnFailure() throws {
    let store = try makeStore()
    let owner = makeOwner(store: store, fake: NotificationFake())
    let id = UUID()
    for phase: SSHImagePastePhase in [.captured, .queued, .uploading, .acknowledged, .delivering, .failed] {
      owner.receive(event(id, phase, path: [.acknowledged, .delivering, .failed].contains(phase) ? path : nil))
    }
    let records = try store.recent(limit: 100)
    XCTAssertEqual(records.count, 1)
    let draft = try XCTUnwrap(records.first?.draft)
    XCTAssertEqual(draft.id, id.uuidString)
    XCTAssertEqual(draft.summary, "Image uploaded; path could not be pasted")
    XCTAssertEqual(draft.context.paneID?.rawValue, "pane-a")
    XCTAssertEqual(draft.context.workspaceTabID?.rawValue, "tab-a")
    XCTAssertEqual(draft.context.workspaceID?.rawValue, "workspace-a")
    XCTAssertEqual(draft.metadata["image_paste_bytes"], .number(123))
    XCTAssertEqual(draft.metadata["image_paste_offered_types"], .string("public.tiff"))
    XCTAssertEqual(draft.metadata["image_paste_source_type"], .string("public.tiff"))
    XCTAssertEqual(draft.metadata["image_paste_conversion"], .string("converted_to_png"))
    XCTAssertNotNil(draft.metadata["image_paste_uploading_ms"])
    XCTAssertNotNil(draft.metadata["image_paste_process_generation"])
    XCTAssertNotNil(draft.traceID)
    XCTAssertNotNil(draft.durationMS)
    XCTAssertEqual(ActivityHistoryEntry(record: records[0]).retainedRemotePath, path)

    let success = UUID()
    owner.receive(event(success, .captured))
    owner.receive(event(success, .succeeded, path: path))
    let successRow = try XCTUnwrap(store.recent(limit: 100).first { $0.draft.id == success.uuidString })
    XCTAssertNil(successRow.draft.metadata["image_paste_remote_path"])
    XCTAssertEqual(successRow.draft.status, .succeeded)
    XCTAssertEqual(successRow.draft.metadata["image_paste_conversion"], .string("converted_to_png"))
  }

  func testPermissionDenialDoesNotDelayActivityOrProgressAndLaterAllowWorks() async throws {
    let fake = NotificationFake()
    fake.status = .notDetermined
    let store = try makeStore()
    let owner = makeOwner(store: store, fake: fake)
    let id = UUID()
    owner.receive(event(id, .captured))
    owner.receive(event(id, .failed))
    XCTAssertTrue(owner.pasteTargets.isEmpty)
    XCTAssertEqual(try store.recent(limit: 1).first?.draft.status, .failed)
    await fake.service.notify(eventID: id.uuidString, failed: true, uploaded: false)
    XCTAssertEqual(fake.permissionRequests, 1)
    XCTAssertTrue(fake.requests.isEmpty)
    fake.status = .authorized
    await fake.service.notify(eventID: UUID().uuidString, failed: true, uploaded: false)
    XCTAssertEqual(fake.requests.count, 1)
    XCTAssertEqual(fake.permissionRequests, 1)
  }

  func testFailuresHaveDistinctNativeRequestsAndMinimalIdentifiers() async {
    let fake = NotificationFake()
    let first = UUID().uuidString, second = UUID().uuidString
    await fake.service.notify(eventID: first, failed: true, uploaded: true)
    await fake.service.notify(eventID: second, failed: true, uploaded: false)
    XCTAssertEqual(Set(fake.requests.map(\.identifier)).count, 2)
    XCTAssertNil(fake.requests.first?.trigger)
    XCTAssertEqual(fake.requests.first?.content.userInfo["image_paste_event_id"] as? String, first)
    XCTAssertEqual(fake.requests.first?.content.userInfo.count, 2)
    XCTAssertTrue(fake.requests.first?.content.body.contains("path could not be pasted") == true)
  }

  func testEarlyResponseWaitsForOwnerBindingAndWindowReadiness() throws {
    let fake = NotificationFake()
    let id = UUID().uuidString
    fake.service.receive(.init(eventID: id, failed: true))
    var navigated: [String] = []
    var ready = false
    let owner = makeOwner(store: try makeStore(), fake: fake, navigate: { origin, eventID, failed in
      XCTAssertNil(origin, "A notification from a previous launch must use Activity fallback")
      XCTAssertTrue(failed)
      guard ready else { return false }
      navigated.append(eventID)
      return true
    })
    XCTAssertTrue(navigated.isEmpty)
    owner.bindNotifications()
    XCTAssertTrue(navigated.isEmpty)
    ready = true
    owner.retryPendingResponses()
    owner.retryPendingResponses()
    XCTAssertEqual(navigated, [id])
  }

  func testResponsePreservesCapturedOriginAfterSelectionChanges() throws {
    let fake = NotificationFake()
    let window: NSWindow? = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
    window?.isReleasedWhenClosed = false
    let captured = SSHImagePasteOwner.Origin(window: window, workspaceID: WorkspaceID(rawValue: "original"),
      eventOrigin: event(UUID(), .captured).origin)
    var navigated: SSHImagePasteOwner.Origin?
    let owner = SSHImagePasteOwner(store: try makeStore(), trace: RuntimeTraceRecorder(lineSink: { _ in }),
      notifications: fake.service, capture: { _ in captured }, isOriginSelected: { _ in false },
      navigate: { origin, _, _ in navigated = origin; return true })
    owner.bindNotifications()
    let id = UUID()
    owner.receive(event(id, .captured))
    owner.receive(event(id, .failed))
    fake.service.receive(.init(eventID: id.uuidString, failed: true))
    XCTAssertTrue(navigated === captured)
    XCTAssertTrue(navigated?.window === window)
    window?.close()
  }

  func testClosedOriginFallsBackToRegisteredWindowAndExactActivityController() throws {
    let runtime = try RuntimeLaunchBootstrapTests.runtime()
    let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    runtime.registerImagePasteWindow(window)
    let eventID = UUID().uuidString
    let captured = SSHImagePasteOwner.Origin(window: nil, workspaceID: WorkspaceID(rawValue: "closed"),
      eventOrigin: event(UUID(), .captured).origin)
    var refreshed = false
    XCTAssertTrue(runtime.revealImagePaste(origin: captured, eventID: eventID, failed: true,
      refreshSelection: { refreshed = true }))
    XCTAssertFalse(refreshed, "A closed origin must not select another pane")
    let controller = runtime.imagePasteActivityPanel(windowID: String(window.windowNumber))
    XCTAssertEqual(controller.revealedEventID, eventID)
    XCTAssertTrue(controller.expandedEventIDs.contains(eventID))
    XCTAssertFalse(controller === runtime.imagePasteActivityPanel(windowID: "another-window"))
  }

  func testNotificationDeliveryFailureIsObservable() async {
    let fake = NotificationFake()
    fake.failSend = true
    var outcomes: [String] = []
    fake.service.recordOutcome = { outcome, _ in outcomes.append(outcome) }
    await fake.service.notify(eventID: UUID().uuidString, failed: true, uploaded: false)
    XCTAssertTrue(outcomes.contains("notification_failed"))
  }

  func testFileBatchUsesFileNounsMetadataAndExactRecoveryWithoutLoggingPaths() async throws {
    let store = try makeStore()
    let fake = NotificationFake()
    let lines = TraceLines()
    let owner = makeOwner(store: store, fake: fake,
      trace: RuntimeTraceRecorder(lineSink: lines.append))
    let captured = event(UUID(), .captured)
    let paths = ["/tmp/ibudo-paste-20261012-120000-0123456789/a file.pdf",
      "/tmp/ibudo-paste-20261012-120000-0123456789/quote'$().zip"]
    for phase: SSHImagePastePhase in [.captured, .failed] {
      owner.receive(SSHImagePasteEvent(operationID: captured.operationID, origin: captured.origin,
        phase: phase, byteCount: 42, capturedAt: captured.capturedAt, occurredAt: Date(),
        remotePath: phase == .failed ? paths[0] : nil,
        diagnosticCode: phase == .failed ? "image_paste_delivery_failed" : nil,
        clipboardMetadata: .init(offeredTypes: ["public.file-url"], conversion: .originalFiles),
        remotePaths: phase == .failed ? paths : [], fileCount: 2))
    }
    for _ in 0..<100 { await Task.yield() }
    let record = try XCTUnwrap(store.recent(limit: 1).first)
    XCTAssertEqual(record.draft.summary, "Files uploaded; paths could not be pasted")
    XCTAssertEqual(record.draft.metadata["paste_content_kind"], .string("files"))
    XCTAssertEqual(record.draft.metadata["paste_file_count"], .number(2))
    XCTAssertEqual(record.draft.metadata["image_paste_bytes"], .number(42))
    XCTAssertEqual(ActivityHistoryEntry(record: record).retainedRemotePath,
      "'" + paths[0] + "' '/tmp/ibudo-paste-20261012-120000-0123456789/quote'\"'\"'$().zip'")
    XCTAssertFalse(lines.snapshot.joined().contains("a file.pdf"))
    XCTAssertEqual(fake.requests.first?.content.title, "Files paste failed")
    await fake.service.notify(eventID: UUID().uuidString, failed: false, uploaded: false, fileCount: 1)
    XCTAssertEqual(fake.requests.last?.content.title, "File pasted")
  }

  func testSuccessfulFileActivityHasNoFailureMessageAndLargeRecoveryKeepsDirectory() throws {
    let directory = "/tmp/ibudo-paste-20261012-120000-0123456789"
    let paths = (0..<30).map { directory + "/" + String(repeating: "long", count: 30) + "\($0).pdf" }
    for phase: SSHImagePastePhase in [.succeeded, .failed] {
      let store = try makeStore()
      let owner = makeOwner(store: store, fake: NotificationFake())
      let captured = event(UUID(), .captured)
      for current in [SSHImagePastePhase.captured, phase] {
        owner.receive(SSHImagePasteEvent(operationID: captured.operationID, origin: captured.origin,
          phase: current, byteCount: 42, capturedAt: captured.capturedAt, occurredAt: Date(),
          remotePath: current == .failed ? paths[0] : nil,
          clipboardMetadata: .init(offeredTypes: ["public.file-url"], conversion: .originalFiles),
          remotePaths: current == .failed ? paths : [], fileCount: paths.count))
      }
      let record = try XCTUnwrap(store.recent(limit: 1).first)
      let entry = ActivityHistoryEntry(record: record)
      if phase == .succeeded {
        XCTAssertNil(record.draft.message)
        XCTAssertNil(entry.retainedRemotePath)
      } else {
        XCTAssertEqual(entry.retainedRemotePath, directory)
        XCTAssertTrue(entry.retainedPathIsDirectory)
      }
    }
  }

  private let path = "/tmp/ibudo-paste-20261009-123456-Ab12Cd34Ef/image.png"
  private let generation = SSHProcessGeneration()
  private func event(_ id: UUID, _ phase: SSHImagePastePhase, window: String = "1",
                     tab: String = "tab-a", path: String? = nil) -> SSHImagePasteEvent {
    SSHImagePasteEvent(operationID: id,
      origin: SSHImagePasteOrigin(paneContentID: PaneContentID(rawValue: "pane-a"),
        processGeneration: generation, workspaceTabID: WorkspaceTabID(rawValue: tab), windowID: window),
      phase: phase, byteCount: 123, capturedAt: Date().addingTimeInterval(-1), occurredAt: Date(),
      remotePath: path, diagnosticCode: phase == .failed ? "image_paste_delivery_failed" : nil,
      clipboardMetadata: .init(offeredTypes: ["public.tiff"], sourceType: "public.tiff", conversion: .convertedToPNG))
  }
  private func makeStore() throws -> ActivityEventStore {
    ActivityEventStore(database: try RuntimeLaunchBootstrapTests.migratedDatabase())
  }
  private func makeOwner(store: ActivityEventStore, fake: NotificationFake,
                        trace: RuntimeTraceRecorder = RuntimeTraceRecorder(lineSink: { _ in }),
                        navigate: @escaping (SSHImagePasteOwner.Origin?, String, Bool) -> Bool = { _, _, _ in true },
                        setPaneLoading: @escaping (SSHImagePasteOwner.PasteTarget, Bool) -> Void = { _, _ in })
    -> SSHImagePasteOwner {
    SSHImagePasteOwner(store: store, trace: trace,
      notifications: fake.service,
      capture: { SSHImagePasteOwner.Origin(window: nil,
        workspaceID: WorkspaceID(rawValue: "workspace-a"), eventOrigin: $0) },
      isOriginSelected: { _ in true }, navigate: navigate, setPaneLoading: setPaneLoading)
  }
}
