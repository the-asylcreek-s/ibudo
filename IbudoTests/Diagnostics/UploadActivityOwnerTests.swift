import IbudoAppShell
import IbudoCore
import IbudoDiagnostics
import UserNotifications
import XCTest

@MainActor
final class UploadActivityOwnerTests: XCTestCase {
  @MainActor
  private final class Fake {
    var status: UNAuthorizationStatus = .authorized
    var requests: [UNNotificationRequest] = []
    let bell = BellStore()
    lazy var service = ImagePasteNotificationService(client: .init(
      authorization: { self.status }, requestAuthorization: { self.status = .denied; return false },
      add: { self.requests.append($0) }), bell: bell)
  }
  private final class TraceLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func append(_ line: String) { lock.lock(); defer { lock.unlock() }; lines.append(line) }
    var text: String { lock.lock(); defer { lock.unlock() }; return lines.joined() }
  }
  private let picker = UUID(), batch = UUID(), file = UUID()
  private func event(_ phase: UploadPickerObservation.Phase, _ attempt: UUID,
                     duration: Double = 0, result: SSHFileUploadResult? = nil,
                     error: SSHFileUploadError? = nil,
                     source: UploadPickerProvenance? = nil,
                     destination: UploadPickerProvenance? = nil) -> UploadPickerObservation {
    .init(phase: phase, pickerID: picker, batchID: batch, fileID: file, attemptID: attempt,
      session: destination?.endpoint.owner.serverID == nil ? PaneContentID(rawValue: "pane") : nil,
      sessionLabel: "Server", originWindowID: "12",
      basename: "notes.txt", expectedBytes: 42, bytesTransferred: 42, batchTotalBytes: 42,
      batchTransferredBytes: 42, batchFileCount: 1, batchCompletedCount: phase == .outcome ? 1 : 0,
      destination: "/remote", result: result, error: error, duration: duration, sourceEndpoint: source, destinationEndpoint: destination)
  }
  private func make(_ fake: Fake, visible: Bool = true,
                    trace: RuntimeTraceRecorder = RuntimeTraceRecorder(lineSink: { _ in }),
                    reveal: @escaping (UUID, UUID, UUID) -> Bool = { _, _, _ in false },
                    activity: @escaping (String?, String) -> Bool = { _, _ in true }) throws
    -> (UploadActivityOwner, InMemoryActivityEventSink) {
    let store = InMemoryActivityEventSink()
    let owner = UploadActivityOwner(store: store, trace: trace,
      notifications: fake.service, resultIsVisible: { _, _ in visible }, reveal: reveal, revealActivity: activity)
    owner.bindNotifications()
    return (owner, store)
  }
  private func drain() async { for _ in 0..<30 { await Task.yield() } }

  func testABatchKeepsOneRowForItsFailuresAndOneForItsSuccesses() async throws {
    let fake = Fake()
    let (owner, _) = try make(fake, visible: false)
    owner.receive(event(.batchStarted, UUID()))
    for error: SSHFileUploadError? in [.idleTimeout, .idleTimeout, nil, nil] {
      let id = UUID()
      owner.receive(event(.attemptStarted, id))
      owner.receive(event(.outcome, id,
        result: error == nil ? .init(outcome: .uploaded, basename: "notes.txt", path: "/remote/notes.txt", bytes: 42) : nil,
        error: error))
    }
    await drain()
    XCTAssertEqual(fake.bell.items.count, 2)
    XCTAssertEqual(fake.bell.items.filter { $0.level == .finished(.failed) }.count, 1)
    XCTAssertEqual(fake.bell.items.compactMap(\.paneID), ["pane", "pane"])
  }

  func testLifecycleRetryIdentityAndBoundedProgress() throws {
    let (owner, store) = try make(Fake())
    let first = UUID(), retry = UUID()
    owner.receive(event(.batchStarted, first))
    owner.receive(event(.attemptStarted, first))
    owner.receive(event(.progress, first, duration: 0.1))
    owner.receive(event(.progress, first, duration: 0.2))
    XCTAssertEqual(try store.event(id: first.uuidString)?.draft.durationMS, 100)
    owner.receive(event(.outcome, first, error: .idleTimeout))
    owner.receive(event(.batchEnded, first))
    owner.receive(event(.batchStarted, retry))
    owner.receive(event(.attemptStarted, retry))
    owner.receive(event(.outcome, retry, result: .init(outcome: .uploaded, basename: "notes.txt", path: "/remote/notes.txt", bytes: 42)))
    owner.receive(event(.batchEnded, retry))
    let records = try store.recent(limit: 10)
    XCTAssertEqual(records.count, 2)
    for record in records {
      XCTAssertEqual(record.draft.metadata["upload_file_id"], .string(file.uuidString))
      XCTAssertEqual(record.draft.metadata["upload_batch_id"], .string(batch.uuidString))
      XCTAssertNotNil(record.draft.traceID)
    }
    let success = try XCTUnwrap(store.event(id: retry.uuidString))
    XCTAssertEqual(ActivityHistoryEntry(record: success).retainedRemotePath, "/remote/notes.txt")
  }

  func testAllCopyDirectionsPersistRedactedEndpointsAndTraceProvenance() throws {
    let sourceProfile = UUID(), destinationProfile = UUID()
    let local = UploadPickerProvenance(endpoint: .local, label: "This Mac", path: "/local/notes.txt")
    let source = UploadPickerProvenance(endpoint: .remote(.init(rawValue: "source-pane")),
      label: "Source token=private-label", profileID: sourceProfile, path: "/source/token=private-path")
    let target = UploadPickerProvenance(endpoint: .remote(.init(rawValue: "target-pane")),
      label: "Target", profileID: destinationProfile, path: "/target")
    let server = UploadPickerProvenance(endpoint: .server("server-x"), label: "Server X", path: "/target")
    for (from, to) in [(local, target), (source, local), (source, target), (local, server)] {
      let lines = TraceLines()
      let (owner, store) = try make(Fake(), trace: RuntimeTraceRecorder(lineSink: lines.append))
      let id = UUID()
      owner.receive(event(.batchStarted, id, source: from, destination: to))
      owner.receive(event(.attemptStarted, id, source: from, destination: to))
      owner.receive(event(.outcome, id,
        result: .init(outcome: .uploaded, basename: "notes.txt", path: "/destination/notes.txt", bytes: 42),
        source: from, destination: to))
      owner.receive(event(.batchEnded, id, source: from, destination: to))
      let record = try XCTUnwrap(store.event(id: id.uuidString))
      let metadata = record.draft.metadata
      if let serverID = to.endpoint.owner.serverID {
        XCTAssertEqual(record.draft.context.scopeType, .host)
        XCTAssertEqual(record.draft.context.scopeID, serverID)
        XCTAssertNil(record.draft.context.paneID)
        XCTAssertEqual(metadata["upload_destination_server_id"], .string(serverID))
      }
      for (side, endpoint) in [("source", from), ("destination", to)] {
        let prefix = "upload_\(side)_"
        XCTAssertEqual(metadata[prefix + "kind"], .string(endpoint.endpoint.kind.rawValue))
        XCTAssertEqual(metadata[prefix + "label"],
          .string(SensitiveDataRedaction().sanitizeNotificationText(endpoint.label)))
        XCTAssertEqual(metadata[prefix + "path"],
          .string(SensitiveDataRedaction().sanitizeNotificationText(endpoint.path)))
        XCTAssertEqual(metadata[prefix + "pane_id"], endpoint.endpoint.paneID.map { .string($0.rawValue) })
        XCTAssertEqual(metadata[prefix + "profile_id"], endpoint.profileID.map { .string($0.uuidString) })
        XCTAssertTrue(lines.text.contains(side + "_kind"))
        XCTAssertTrue(lines.text.contains(side + "_path"))
        if let profile = endpoint.profileID { XCTAssertTrue(lines.text.contains(profile.uuidString)) }
      }
      XCTAssertFalse(lines.text.contains("private-label"))
      XCTAssertFalse(lines.text.contains("private-path"))
      XCTAssertEqual(record.draft.summary, "File copied: notes.txt")
      let entry = ActivityHistoryEntry(record: record)
      XCTAssertEqual(entry.retainedRemotePath, "/destination/notes.txt")
      XCTAssertEqual(entry.retainedPathIsLocal, to.endpoint == .local)
      XCTAssertNil(metadata["upload_remote_path"])
    }
  }

  func testKnownRemoteErrorIsReadableAndUnknownTextIsNotPersisted() throws {
    let lines = TraceLines()
    let (owner, store) = try make(Fake(), trace: RuntimeTraceRecorder(lineSink: lines.append))
    let known = UUID(), unknown = UUID()
    for (id, error) in [(known, SSHFileUploadError.remote("create_failed")),
                        (unknown, .remote("private-command --password top-secret"))] {
      owner.receive(event(.attemptStarted, id))
      owner.receive(event(.outcome, id, error: error))
    }
    let expected = "Could not create a file in this folder. Check write permission."
    XCTAssertEqual(SSHFileUploadError.remote("create_failed").uploadPickerMessage, expected)
    let knownRecord = try XCTUnwrap(store.event(id: known.uuidString)?.draft)
    XCTAssertEqual(knownRecord.message, expected)
    XCTAssertEqual(knownRecord.diagnosticCode, "file_upload_create_failed")
    XCTAssertEqual(knownRecord.metadata["upload_error_code"], .string("create_failed"))
    let unknownRecord = try XCTUnwrap(store.event(id: unknown.uuidString)?.draft)
    XCTAssertEqual(unknownRecord.message, "The copy could not be completed.")
    XCTAssertEqual(unknownRecord.diagnosticCode, "file_upload_remote")
    XCTAssertNil(unknownRecord.metadata["upload_error_code"])
    XCTAssertTrue(lines.text.contains("create_failed"))
    XCTAssertFalse(lines.text.contains("private-command"))
    XCTAssertFalse(lines.text.contains("top-secret"))
    XCTAssertNil(SSHFileUploadError.remote("private-command --password top-secret").uploadProtocolErrorCode)
  }

  func testNotificationPolicyUniqueFailuresAndCancellation() async throws {
    let fake = Fake()
    let (owner, _) = try make(fake)
    for error: SSHFileUploadError? in [nil, .idleTimeout, .protocolFailure, .cancelled, .unconfirmed] {
      let id = UUID()
      owner.receive(event(.attemptStarted, id))
      owner.receive(event(.outcome, id,
        result: error == nil ? .init(outcome: .uploaded, basename: "notes.txt", path: "/remote/notes.txt", bytes: 42) : nil,
        error: error))
    }
    await drain()
    XCTAssertEqual(fake.requests.count, 3)
    XCTAssertTrue(fake.requests.allSatisfy { $0.content.body.hasPrefix("notes.txt\n") })
    XCTAssertEqual(Set(fake.requests.map(\.identifier)).count, 3)
    XCTAssertTrue(fake.requests.contains { $0.content.title == "Copy confirmation unavailable" })
    let background = Fake()
    let (other, _) = try make(background, visible: false)
    let id = UUID()
    other.receive(event(.attemptStarted, id))
    other.receive(event(.outcome, id, result: .init(outcome: .uploaded, basename: "notes.txt", path: "/remote/notes.txt", bytes: 42)))
    await drain()
    XCTAssertEqual(background.requests.count, 1)
    XCTAssertEqual(background.requests.first?.content.title, "File copied")
    XCTAssertFalse(background.requests.first?.content.body.contains("remote path") ?? true)
  }

  func testDeniedPermissionDoesNotBlockActivityAndPreservesImageHandler() async throws {
    let fake = Fake()
    fake.status = .notDetermined
    var imageResponses = 0
    fake.service.bindResponseHandler { _ in imageResponses += 1 }
    let (owner, store) = try make(fake)
    let id = UUID()
    owner.receive(event(.attemptStarted, id))
    owner.receive(event(.outcome, id, error: .unconfirmed))
    await drain()
    let record = try XCTUnwrap(store.event(id: id.uuidString))
    XCTAssertEqual(record.draft.status, .blocked)
    XCTAssertNil(ActivityHistoryEntry(record: record).retainedRemotePath)
    XCTAssertTrue(fake.requests.isEmpty)
    fake.service.receive(.init(eventID: UUID().uuidString, failed: true))
    XCTAssertEqual(imageResponses, 1)
  }

  func testNotificationServiceBuffersBeforeOwnerBinding() {
    let fake = Fake()
    let response = FileUploadNotificationResponse(eventID: UUID().uuidString)
    fake.service.receiveUpload(response)
    var received: [FileUploadNotificationResponse] = []
    fake.service.bindUploadResponseHandler { received.append($0) }
    XCTAssertEqual(received, [response])
    fake.service.bindUploadResponseHandler { received.append($0) }
    XCTAssertEqual(received, [response])
  }

  func testBufferedClickMatchesAttemptThenFallsBackToPersistedOrigin() async throws {
    let fake = Fake()
    let id = UUID()
    var available = false
    var revealed: [String] = []
    let firstAttempt = expectation(description: "Checked persisted origin with window unavailable")
    let retry = expectation(description: "Revealed persisted origin after window became available")
    let (owner, store) = try make(fake, activity: { window, event in
      guard available else { firstAttempt.fulfill(); return false }
      revealed.append("\(window ?? "nil")/\(event)")
      retry.fulfill()
      return true
    })
    owner.receive(event(.attemptStarted, id))
    owner.receive(event(.outcome, id, error: .idleTimeout))
    fake.service.receiveUpload(.init(eventID: id.uuidString))
    await fulfillment(of: [firstAttempt], timeout: 2)
    XCTAssertTrue(revealed.isEmpty)
    available = true
    owner.retryPendingResponses()
    await fulfillment(of: [retry], timeout: 2)
    XCTAssertEqual(revealed, ["12/\(id.uuidString)"])
    var matched = false
    let match = expectation(description: "Reopened picker reveals the matching attempt")
    let reopened = UploadActivityOwner(store: store, trace: RuntimeTraceRecorder(lineSink: { _ in }),
      notifications: fake.service, resultIsVisible: { _, _ in false },
      reveal: { picker, batch, attempt in
        matched = picker == self.picker && batch == self.batch && attempt == id
        match.fulfill()
        return matched
      }, revealActivity: { _, _ in XCTFail("Matching result must be revealed"); return true })
    reopened.bindNotifications()
    fake.service.receiveUpload(.init(eventID: id.uuidString))
    await fulfillment(of: [match], timeout: 2)
    XCTAssertTrue(matched)
  }

  func testRetainedPathDigestRejectsAlteredBytesAndWrongOutcome() throws {
    let store = InMemoryActivityEventSink()
    var metadata = UploadedFileRetainedPath.metadata(path: "/remote/original.txt")
    metadata["upload_outcome"] = .string("uploaded")
    metadata["upload_remote_path"] = .string("/remote/changed.txt")
    let altered = try store.append(.init(category: .ssh, eventType: "ssh.file_upload",
      severity: .info, status: .succeeded, summary: "File uploaded", metadata: metadata))
    XCTAssertNil(ActivityHistoryEntry(record: altered).retainedRemotePath)
    metadata = UploadedFileRetainedPath.metadata(path: "/remote/original.txt")
    metadata["upload_outcome"] = .string("unconfirmed")
    let unknown = try store.append(.init(category: .ssh, eventType: "ssh.file_upload",
      severity: .warning, status: .blocked, summary: "Confirmation unavailable", metadata: metadata))
    XCTAssertNil(ActivityHistoryEntry(record: unknown).retainedRemotePath)
  }

  func testRetainedPathRejectsRedactedTruncatedOrUnconfirmedValues() throws {
    let store = InMemoryActivityEventSink()
    for isLocal: Bool? in [nil, true, false] {
      for path in ["/remote/notes with space.txt", "/remote/token=supersecret.txt", "/remote/" + String(repeating: "x", count: 2100)] {
        var metadata = UploadedFileRetainedPath.metadata(path: path, destinationIsLocal: isLocal)
        metadata["upload_outcome"] = .string("uploaded")
        let record = try store.append(.init(category: .ssh, eventType: "ssh.file_upload",
          severity: .info, status: .succeeded, summary: "File uploaded", metadata: metadata))
        let retained = ActivityHistoryEntry(record: record).retainedRemotePath
        if let retained { XCTAssertEqual(Array(retained.utf8), Array(path.utf8)) }
        if path.count > 2000 || path.contains("token=") { XCTAssertNil(retained) }
      }
    }
  }
}
