import Foundation
import IbudoCore
import Testing

@Suite("DiffRendererBridgeContract")
struct DiffRendererBridgeContractSwiftPMTests {
  @Test
  func requestAndAcknowledgementCarryMatchingSequenceIdentity() throws {
    let envelope = DiffRendererRequestEnvelope(
      protocolVersion: .current,
      requestID: "request-1",
      paneID: "pane-1",
      documentID: "document-1",
      generation: 4,
      sequence: 8,
      operation: .appendItems,
      payload: .items([])
    )
    let acknowledgement = DiffRendererAcknowledgement(
      protocolVersion: .current,
      requestID: envelope.requestID,
      paneID: envelope.paneID,
      documentID: envelope.documentID,
      generation: envelope.generation,
      sequence: envelope.sequence
    )

    #expect(try roundTrip(envelope) == envelope)
    #expect(DiffBridgeValidator.validate(acknowledgement, matching: envelope) == .accepted)
  }

  @Test
  func requestOperationsAndRendererEventsAreClosedSets() throws {
    #expect(
      DiffRendererRequestOperation.allCases
        == [
          .beginDocument,
          .appendItems,
          .completeDocument,
          .updateChangesPane,
          .beginFileUpdate,
          .appendFileUpdate,
          .completeFileUpdate,
          .activateFile,
          .updateOptions,
          .restoreHints,
          .cancelRequest,
          .release,
        ]
    )
    #expect(
      DiffRendererEventKind.allCases
        == [
          .ready,
          .renderProgress,
          .renderCompleted,
          .renderFailed,
          .restoreHintsChanged,
          .selectionChanged,
          .focusedTargetChanged,
          .actionRequested,
        ]
    )
    #expect(
      DiffRendererDegradedCode.allCases
        == [.boundedFallback, .highlightingUnavailable, .staleContent, .fileRailUnavailable]
    )

    let unknown = Data(
      """
      {"protocolVersion":1,"requestID":"request-1","paneID":"pane-1","documentID":"document-1","generation":1,"eventID":"event-1","event":"futureEvent"}
      """.utf8
    )
    #expect(
      DiffBridgeValidator.decodeRendererEvent(unknown, isMainFrame: true, current: identity())
        == .rejected(.unknownEvent)
    )

    let unknownOperation = Data(
      """
      {"protocolVersion":1,"requestID":"request-1","paneID":"pane-1","documentID":"document-1","generation":1,"sequence":1,"operation":"futureOperation"}
      """.utf8
    )
    #expect(
      DiffBridgeValidator.decodeRendererRequest(unknownOperation)
        == .rejected(.unknownOperation)
    )
    let retiredContinuationEvent = Data(
      """
      {"protocolVersion":1,"requestID":"request-1","paneID":"pane-1","documentID":"document-1","generation":1,"eventID":"event-1","event":"requestMoreContent","payload":{"continuationID":"next-1"}}
      """.utf8
    )
    #expect(
      DiffBridgeValidator.decodeRendererEvent(
        retiredContinuationEvent,
        isMainFrame: true,
        current: identity()
      ) == .rejected(.unknownEvent)
    )
  }

  @Test
  func rendererOptionsCarryStableExplicitContentState() throws {
    let current = DiffRendererOptions(renderPolicy: renderPolicy())
    let stale = DiffRendererOptions(renderPolicy: renderPolicy(), contentState: .stale)

    #expect(current.contentState == .current)
    #expect(DiffRendererContentState.current.rawValue == "current")
    #expect(DiffRendererContentState.stale.rawValue == "stale")
    #expect(try roundTrip(current) == current)
    #expect(try roundTrip(stale) == stale)
    #expect(try sortedJSON(current).contains("\"contentState\":\"current\""))
    #expect(
      try sortedJSON(stale)
        == "{\"capabilities\":{\"commentChip\":false,\"copy\":false,\"discardHunk\":false,\"fileAction\":false,\"navigation\":false},\"contentState\":\"stale\",\"renderPolicy\":{\"boundedFallbackBytes\":5}}"
    )

    let unknownState = Data(
      """
      {"renderPolicy":{"boundedFallbackBytes":5},"capabilities":{"navigation":false,"copy":false,"fileAction":false,"discardHunk":false,"commentChip":false},"contentState":"future"}
      """.utf8
    )
    #expect(throws: (any Error).self) {
      try JSONDecoder().decode(DiffRendererOptions.self, from: unknownState)
    }
    let missingState = Data(
      """
      {"renderPolicy":{"boundedFallbackBytes":5},"capabilities":{"navigation":false,"copy":false,"fileAction":false,"discardHunk":false,"commentChip":false}}
      """.utf8
    )
    #expect(throws: (any Error).self) {
      try JSONDecoder().decode(DiffRendererOptions.self, from: missingState)
    }

    let update = request(operation: .updateOptions, payload: .options(current))
    let unknownStateRequest = try replacingFirstValue(
      in: JSONEncoder().encode(update),
      forKey: "contentState",
      with: "future"
    )
    #expect(
      DiffBridgeValidator.decodeRendererRequest(unknownStateRequest)
        == .rejected(.malformedPayload)
    )
  }

  @Test
  func hunkMutationIntentsAreNotRendererAuthority() {
    for type in ["stageHunk", "unstageHunk"] {
      let data = Data(
        "{\"type\":\"\(type)\",\"fileID\":\"file-1\",\"hunkID\":\"hunk-1\"}".utf8
      )

      #expect(throws: (any Error).self) {
        try JSONDecoder().decode(DiffRendererIntent.self, from: data)
      }
    }
  }

  @Test
  func structuredRequestPayloadsRoundTripAndRejectOperationMismatches() throws {
    let metadata = requestMetadata(contentState: .stale)
    let requests = [
      request(operation: .beginDocument, payload: .documentMetadata(metadata)),
      request(operation: .appendItems, payload: .items([])),
      request(
        operation: .updateOptions,
        payload: .options(metadata.options)
      ),
      request(
        operation: .restoreHints,
        payload: .restoreHints(DiffRestoreHints(focusedTarget: nil, selection: nil))
      ),
    ]

    for request in requests {
      #expect(try roundTrip(request) == request)
      #expect(DiffBridgeValidator.validate(request) == .accepted)
    }
    #expect(metadata.options.contentState == .stale)
    #expect(requests[2].payload?.options?.contentState == .stale)
    let beginData = try JSONEncoder().encode(requests[0])
    let beginJSON = String(decoding: beginData, as: UTF8.self)
    #expect(beginJSON.contains("\"options\""))
    #expect(beginJSON.contains("\"contentState\":\"stale\""))
    #expect(!beginJSON.contains("\"files\""))
    #expect(!beginJSON.contains("\"hunks\""))
    #expect(!beginJSON.contains("\"lines\""))
    #expect(
      try JSONDecoder().decode(DiffRendererRequestEnvelope.self, from: beginData) == requests[0])
    #expect(
      DiffBridgeValidator.validate(
        request(
          operation: .beginDocument,
          payload: .items([requestFile()])
        )
      )
        == .rejected(.malformedPayload)
    )
    #expect(
      DiffBridgeValidator.validate(request(operation: .completeDocument, payload: .items([])))
        == .rejected(.malformedPayload)
    )
  }

  @Test
  func fileRailSelectionRoundTripsAndMustReferenceARow() throws {
    let path = try RepositoryRelativePath("Sources/App.swift")
    let row = try DiffFileRailRow(
      rowID: "app", path: path, status: .modified, stagedState: .unstaged,
      additions: 1, deletions: 0, isConflicted: false, isPending: false,
      contentState: .current, stageActionID: nil, unstageActionID: nil)
    let rail = try DiffFileRailSnapshot(rows: [row], selectedPath: path)
    let begin = request(
      operation: .beginDocument,
      payload: .documentMetadata(requestMetadata(fileRail: rail)))
    let encoded = try JSONEncoder().encode(begin)

    #expect(try roundTrip(begin) == begin)
    #expect(DiffBridgeValidator.decodeRendererRequest(encoded) == .accepted(begin))
    for invalid in ["Sources/Missing.swift", "../escape.swift"] {
      let data = try replacingFirstValue(
        in: encoded, forKey: "selectedPath", with: invalid)
      #expect(DiffBridgeValidator.decodeRendererRequest(data) == .rejected(.malformedPayload))
    }
  }

  @Test
  func eventEnvelopeHasEventIdentityWithoutGeneralSequenceField() throws {
    let envelope = DiffRendererEventEnvelope(
      protocolVersion: .current,
      requestID: "request-1",
      paneID: "pane-1",
      documentID: "document-1",
      generation: 1,
      eventID: "event-1",
      event: .ready
    )

    let data = try JSONEncoder().encode(envelope)
    let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])

    #expect(json["eventID"] as? String == "event-1")
    #expect(json["sequence"] == nil)
  }

  @Test
  func validationRejectsVersionIdentityStalenessAcknowledgementsAndSubframes() {
    let current = identity()
    let valid = event()

    #expect(DiffBridgeValidator.validate(valid, isMainFrame: true, current: current) == .accepted)
    #expect(
      DiffBridgeValidator.validate(
        event(protocolVersion: DiffRendererEventProtocolVersion(rawValue: 2)),
        isMainFrame: true,
        current: current
      ) == .rejected(.incompatibleProtocolVersion)
    )
    #expect(
      DiffBridgeValidator.validate(event(eventID: ""), isMainFrame: true, current: current)
        == .rejected(.malformedIdentity)
    )
    #expect(
      DiffBridgeValidator.validate(
        event(requestID: "request-2"), isMainFrame: true, current: current)
        == .rejected(.staleRequest)
    )
    #expect(
      DiffBridgeValidator.validate(event(generation: 2), isMainFrame: true, current: current)
        == .rejected(.staleGeneration)
    )
    #expect(
      DiffBridgeValidator.validate(valid, isMainFrame: false, current: current)
        == .rejected(.subframeEvent)
    )

    let request = DiffRendererRequestEnvelope(
      protocolVersion: .current,
      requestID: "request-1",
      paneID: "pane-1",
      documentID: "document-1",
      generation: 1,
      sequence: 3,
      operation: .completeDocument
    )
    let mismatch = DiffRendererAcknowledgement(
      protocolVersion: .current,
      requestID: "request-1",
      paneID: "pane-1",
      documentID: "document-1",
      generation: 1,
      sequence: 4
    )
    #expect(
      DiffBridgeValidator.validate(mismatch, matching: request)
        == .rejected(.mismatchedAcknowledgement)
    )
  }

  @Test
  func eventValidationRequiresThePayloadOwnedByEachEvent() throws {
    let current = identity()
    let actionWithoutIntent = event(event: .actionRequested, payload: nil)
    #expect(
      DiffBridgeValidator.validate(
        actionWithoutIntent,
        isMainFrame: true,
        current: current
      ) == .rejected(.malformedPayload)
    )
    #expect(
      DiffBridgeValidator.decodeRendererEvent(
        try JSONEncoder().encode(actionWithoutIntent),
        isMainFrame: true,
        current: current
      ) == .rejected(.malformedPayload)
    )
    #expect(
      DiffBridgeValidator.validate(
        event(
          event: .renderFailed,
          payload: DiffRendererEventPayload(
            failure: DiffRendererFailure(code: .renderFailed, message: "failed"),
            intent: .copy(DiffCopyIntent(range: nil))
          )
        ),
        isMainFrame: true,
        current: current
      ) == .rejected(.malformedPayload)
    )
    #expect(
      DiffBridgeValidator.validate(
        event(
          event: .actionRequested,
          payload: DiffRendererEventPayload(intent: .copy(DiffCopyIntent(range: nil)))
        ),
        isMainFrame: true,
        current: current
      ) == .accepted
    )
  }

  @Test
  func selectionAndFocusedTargetEventsDistinguishSetClearedAndMissingPayload() {
    let current = identity()
    let selection = DiffSelectionAnchor(
      start: DiffLineAnchor(fileID: "file-1", lineID: "line-1", side: .old, offset: 0),
      end: DiffLineAnchor(fileID: "file-1", lineID: "line-1", side: .new, offset: 2)
    )
    let target = DiffFocusedTargetAnchor(fileID: "file-1", hunkID: "hunk-1", lineID: nil)
    let events = [
      event(
        event: .selectionChanged,
        payload: DiffRendererEventPayload(selectionChange: .set(selection))
      ),
      event(
        event: .selectionChanged,
        payload: DiffRendererEventPayload(selectionChange: .cleared)
      ),
      event(
        event: .focusedTargetChanged,
        payload: DiffRendererEventPayload(focusedTargetChange: .set(target))
      ),
      event(
        event: .focusedTargetChanged,
        payload: DiffRendererEventPayload(focusedTargetChange: .cleared)
      ),
    ]

    for event in events {
      #expect(DiffBridgeValidator.validate(event, isMainFrame: true, current: current) == .accepted)
    }
    #expect(
      DiffBridgeValidator.validate(
        event(event: .selectionChanged, payload: nil),
        isMainFrame: true,
        current: current
      ) == .rejected(.malformedPayload)
    )
    #expect(
      DiffBridgeValidator.validate(
        event(event: .focusedTargetChanged, payload: nil),
        isMainFrame: true,
        current: current
      ) == .rejected(.malformedPayload)
    )
  }

  @Test
  func bridgeSupportValuesRoundTrip() throws {
    let values = DiffRendererEventPayload(
      progress: DiffRenderProgress(phase: .rendering, completedItems: 3, totalItems: 10),
      restoreHints: DiffRestoreHints(
        focusedTarget: DiffFocusedTargetAnchor(fileID: "file-1", hunkID: "hunk-1", lineID: nil),
        selection: DiffSelectionAnchor(
          start: DiffLineAnchor(fileID: "file-1", lineID: "line-1", side: .old, offset: 0),
          end: DiffLineAnchor(fileID: "file-2", lineID: "line-2", side: .new, offset: 4)
        )
      ),
      degradedCode: .boundedFallback,
      failure: DiffRendererFailure(code: .renderFailed, message: "render unavailable"),
      intent: .navigate(DiffNavigationIntent(target: .nextHunk))
    )

    #expect(try roundTrip(values) == values)
    #expect(values.restoreHints?.selection?.start.fileID == "file-1")
    #expect(values.restoreHints?.selection?.end.side == .new)
    #expect(try roundTrip(DiffRendererDegradedCode.boundedFallback) == .boundedFallback)
    #expect(try roundTrip(DiffRendererDegradedCode.fileRailUnavailable) == .fileRailUnavailable)
    let retiredContinuationPayload = Data("{\"continuationID\":\"next-1\"}".utf8)
    #expect(throws: (any Error).self) {
      try JSONDecoder().decode(DiffRendererEventPayload.self, from: retiredContinuationPayload)
    }
  }

  @Test
  func fileRailIntentsAreStrictOriginTaggedAndCurrent() throws {
    let actionID = try DiffOpaqueActionID("action-1")
    let selection = try DiffRendererIntent.selectFile(
      DiffFileSelectionIntent(path: RepositoryRelativePath("Sources/App.swift"), origin: .tree)
    )
    let filter = try DiffRendererIntent.changeFileRailFilter(
      DiffFileRailFilterState(filterText: "App", origin: .tree)
    )
    let action = DiffRendererIntent.invokeFileAction(DiffFileActionIntent(actionID: actionID))
    let fileDiff = try DiffRendererIntent.requestFileDiff(
      DiffFileDiffRequestIntent(path: RepositoryRelativePath("Sources/App.swift"))
    )

    for intent in [selection, filter, action, fileDiff] {
      #expect(try roundTrip(intent) == intent)
    }

    let selectionEvent = event(
      event: .actionRequested,
      payload: DiffRendererEventPayload(intent: selection)
    )
    let filterEvent = event(
      event: .actionRequested,
      payload: DiffRendererEventPayload(intent: filter)
    )
    let actionEvent = event(
      event: .actionRequested,
      payload: DiffRendererEventPayload(intent: action)
    )
    let fileDiffEvent = event(
      event: .actionRequested,
      payload: DiffRendererEventPayload(intent: fileDiff)
    )

    #expect(
      DiffBridgeValidator.validate(selectionEvent, isMainFrame: true, current: identity())
        == .accepted)
    #expect(
      DiffBridgeValidator.validate(filterEvent, isMainFrame: true, current: identity()) == .accepted
    )
    #expect(
      DiffBridgeValidator.validate(
        actionEvent,
        isMainFrame: true,
        current: identity(),
        currentFileActionIDs: [actionID]
      ) == .accepted
    )
    #expect(
      DiffBridgeValidator.validate(actionEvent, isMainFrame: true, current: identity())
        == .rejected(.malformedPayload)
    )
    #expect(
      DiffBridgeValidator.validate(fileDiffEvent, isMainFrame: true, current: identity())
        == .accepted
    )
    #expect(
      DiffBridgeValidator.validate(
        event(
          event: .actionRequested,
          payload: DiffRendererEventPayload(
            intent: try .selectFile(
              DiffFileSelectionIntent(
                path: RepositoryRelativePath("Sources/App.swift"), origin: .native
              )
            )
          )
        ),
        isMainFrame: true,
        current: identity()
      ) == .rejected(.malformedPayload)
    )
  }

  @Test
  func discardRemainsVersionedButUnavailable() {
    let intents: [DiffRendererIntent] = [
      .discardHunk(DiffHunkIntent(fileID: "file-1", hunkID: "hunk-1"))
    ]

    for intent in intents {
      #expect(
        DiffBridgeValidator.validate(
          event(event: .actionRequested, payload: DiffRendererEventPayload(intent: intent)),
          isMainFrame: true,
          current: identity()
        ) == .rejected(.malformedPayload)
      )
    }
  }

  @Test
  func fileRailIntentDecodingRejectsMalformedPathsUnknownOriginsAndSubframes() {
    let malformedPath = Data(
      """
      {"protocolVersion":1,"requestID":"request-1","paneID":"pane-1","documentID":"document-1","generation":1,"eventID":"event-1","event":"actionRequested","payload":{"intent":{"type":"selectFile","path":"../escape","origin":"tree"}}}
      """.utf8
    )
    let unknownOrigin = Data(
      """
      {"protocolVersion":1,"requestID":"request-1","paneID":"pane-1","documentID":"document-1","generation":1,"eventID":"event-1","event":"actionRequested","payload":{"intent":{"type":"selectFile","path":"Sources/App.swift","origin":"future"}}}
      """.utf8
    )
    let malformedFileDiffPath = Data(
      """
      {"protocolVersion":1,"requestID":"request-1","paneID":"pane-1","documentID":"document-1","generation":1,"eventID":"event-1","event":"actionRequested","payload":{"intent":{"type":"requestFileDiff","path":"../escape"}}}
      """.utf8
    )

    #expect(
      DiffBridgeValidator.decodeRendererEvent(
        malformedPath, isMainFrame: true, current: identity()) == .rejected(.malformedPayload)
    )
    #expect(
      DiffBridgeValidator.decodeRendererEvent(
        unknownOrigin, isMainFrame: true, current: identity()) == .rejected(.malformedPayload)
    )
    #expect(
      DiffBridgeValidator.decodeRendererEvent(
        unknownOrigin, isMainFrame: false, current: identity()) == .rejected(.subframeEvent)
    )
    #expect(
      DiffBridgeValidator.decodeRendererEvent(
        malformedFileDiffPath, isMainFrame: true, current: identity())
        == .rejected(.malformedPayload)
    )
  }

  @Test
  func progressCountsMatchRendererNonnegativeContract() {
    for progress in [
      DiffRenderProgress(phase: .receiving, completedItems: 0, totalItems: nil),
      DiffRenderProgress(phase: .rendering, completedItems: 0, totalItems: 0),
      DiffRenderProgress(phase: .ready, completedItems: 4, totalItems: 4),
      DiffRenderProgress(phase: .ready, completedItems: 5, totalItems: 4),
    ] {
      #expect(
        DiffBridgeValidator.validate(
          event(event: .renderProgress, payload: DiffRendererEventPayload(progress: progress)),
          isMainFrame: true,
          current: identity()
        ) == .accepted
      )
    }

    for progress in [
      DiffRenderProgress(phase: .rendering, completedItems: -1, totalItems: nil),
      DiffRenderProgress(phase: .rendering, completedItems: 0, totalItems: -1),
    ] {
      #expect(
        DiffBridgeValidator.validate(
          event(event: .renderProgress, payload: DiffRendererEventPayload(progress: progress)),
          isMainFrame: true,
          current: identity()
        ) == .rejected(.malformedPayload)
      )
    }

    for json in [
      rawProgressJSON(completedItems: -1, totalItems: "null"),
      rawProgressJSON(completedItems: 0, totalItems: "-1"),
    ] {
      #expect(
        DiffBridgeValidator.decodeRendererEvent(
          Data(json.utf8), isMainFrame: true, current: identity()
        ) == .rejected(.malformedPayload)
      )
    }

    for json in [
      rawProgressJSON(completedItems: 0, totalItems: "null"),
      rawProgressJSON(completedItems: 0, totalItems: "0"),
      rawProgressJSON(completedItems: 4, totalItems: "4"),
      rawProgressJSON(completedItems: 5, totalItems: "4"),
    ] {
      guard
        case .accepted = DiffBridgeValidator.decodeRendererEvent(
          Data(json.utf8), isMainFrame: true, current: identity()
        )
      else {
        Issue.record("Expected valid nonnegative progress")
        continue
      }
    }
  }

  @Test
  func payloadDecodingRejectsUnknownRequestAndEventAuthorityFields() {
    let requestData = Data(
      """
      {"protocolVersion":1,"requestID":"request-1","paneID":"pane-1","documentID":"document-1","generation":1,"sequence":1,"operation":"appendItems","payload":{"items":[],"futureAuthority":true}}
      """.utf8
    )
    let eventData = Data(
      """
      {"protocolVersion":1,"requestID":"request-1","paneID":"pane-1","documentID":"document-1","generation":1,"eventID":"event-1","event":"actionRequested","payload":{"intent":{"type":"copy"},"futureAuthority":true}}
      """.utf8
    )

    #expect(DiffBridgeValidator.decodeRendererRequest(requestData) == .rejected(.malformedPayload))
    #expect(
      DiffBridgeValidator.decodeRendererEvent(eventData, isMainFrame: true, current: identity())
        == .rejected(.malformedPayload)
    )
  }

  @Test
  func deepNestedRequestFieldsAreRejectedAcrossDocumentItemsOptionsAndRestoreHints() throws {
    let begin = request(operation: .beginDocument, payload: .documentMetadata(requestMetadata()))
    let beginWithFallback = request(
      operation: .beginDocument,
      payload: .documentMetadata(requestMetadata(fallback: .metadataOnly(reason: "binary")))
    )
    let append = request(operation: .appendItems, payload: .items([requestFile()]))
    let update = request(
      operation: .updateOptions,
      payload: .options(DiffRendererOptions(renderPolicy: renderPolicy()))
    )
    let anchor = DiffLineAnchor(fileID: "file-1", lineID: "line-1", side: .old, offset: 0)
    let restore = request(
      operation: .restoreHints,
      payload: .restoreHints(
        DiffRestoreHints(
          focusedTarget: nil,
          selection: DiffSelectionAnchor(start: anchor, end: anchor)
        ))
    )
    let fixtures = [
      (begin, "sourceKey"),
      (begin, "filesChanged"),
      (begin, "contentState"),
      (begin, "boundedFallbackBytes"),
      (begin, "commentChip"),
      (beginWithFallback, "reason"),
      (append, "displayPath"),
      (update, "contentState"),
      (restore, "offset"),
    ]

    for (request, marker) in fixtures {
      let malformed = try addingAuthority(
        to: JSONEncoder().encode(request),
        objectContaining: marker
      )
      #expect(
        DiffBridgeValidator.decodeRendererRequest(malformed)
          == .rejected(.malformedPayload)
      )
    }
  }

  @Test
  func deepNestedEventFieldsAreRejectedAcrossProgressRestoreFailureAndFocus() {
    let events = [
      """
      {"protocolVersion":1,"requestID":"request-1","paneID":"pane-1","documentID":"document-1","generation":1,"eventID":"event-1","event":"renderProgress","payload":{"progress":{"phase":"rendering","completedItems":1,"totalItems":2,"futureAuthority":true}}}
      """,
      """
      {"protocolVersion":1,"requestID":"request-1","paneID":"pane-1","documentID":"document-1","generation":1,"eventID":"event-1","event":"restoreHintsChanged","payload":{"restoreHints":{"focusedTarget":{"fileID":"file-1","hunkID":"hunk-1","futureAuthority":true}}}}
      """,
      """
      {"protocolVersion":1,"requestID":"request-1","paneID":"pane-1","documentID":"document-1","generation":1,"eventID":"event-1","event":"selectionChanged","payload":{"selectionChange":{"state":"set","selection":{"start":{"fileID":"file-1","lineID":"line-1","side":"old","offset":0},"end":{"fileID":"file-1","lineID":"line-1","side":"new","offset":1,"futureAuthority":true}}}}}
      """,
      """
      {"protocolVersion":1,"requestID":"request-1","paneID":"pane-1","documentID":"document-1","generation":1,"eventID":"event-1","event":"focusedTargetChanged","payload":{"focusedTargetChange":{"state":"set","focusedTarget":{"fileID":"file-1","hunkID":"hunk-1","futureAuthority":true}}}}
      """,
      """
      {"protocolVersion":1,"requestID":"request-1","paneID":"pane-1","documentID":"document-1","generation":1,"eventID":"event-1","event":"renderFailed","payload":{"failure":{"code":"renderFailed","message":"failed","futureAuthority":true}}}
      """,
    ]

    for event in events {
      #expect(
        DiffBridgeValidator.decodeRendererEvent(
          Data(event.utf8),
          isMainFrame: true,
          current: identity()
        ) == .rejected(.malformedPayload)
      )
    }
  }

  @Test
  func acknowledgementAndValidationOutcomeUseStrictStableJSON() throws {
    let acknowledgementWithAuthority = Data(
      """
      {"protocolVersion":1,"requestID":"request-1","paneID":"pane-1","documentID":"document-1","generation":1,"sequence":1,"futureAuthority":true}
      """.utf8
    )
    #expect(throws: (any Error).self) {
      try JSONDecoder().decode(DiffRendererAcknowledgement.self, from: acknowledgementWithAuthority)
    }

    let outcome = DiffBridgeValidationOutcome.rejected(.malformedPayload)
    #expect(
      try sortedJSON(outcome)
        == "{\"reason\":\"malformedPayload\",\"status\":\"rejected\"}"
    )
    #expect(try roundTrip(outcome) == outcome)
    #expect(try sortedJSON(DiffBridgeValidationOutcome.accepted) == "{\"status\":\"accepted\"}")
  }

  @Test
  func everyIntentUsesStableDiscriminatedJSON() throws {
    let range = DiffSelectionAnchor(
      start: DiffLineAnchor(fileID: "file-1", lineID: "line-1", side: .old, offset: 0),
      end: DiffLineAnchor(fileID: "file-1", lineID: "line-2", side: .new, offset: 3)
    )
    let fixtures: [(DiffRendererIntent, String)] = [
      (
        .navigate(DiffNavigationIntent(target: .nextHunk)),
        "{\"target\":\"nextHunk\",\"type\":\"navigate\"}"
      ),
      (
        .copy(DiffCopyIntent(range: range)),
        "{\"range\":{\"end\":{\"fileID\":\"file-1\",\"lineID\":\"line-2\",\"offset\":3,\"side\":\"new\"},\"start\":{\"fileID\":\"file-1\",\"lineID\":\"line-1\",\"offset\":0,\"side\":\"old\"}},\"type\":\"copy\"}"
      ),
      (
        .discardHunk(DiffHunkIntent(fileID: "file-1", hunkID: "hunk-1")),
        "{\"fileID\":\"file-1\",\"hunkID\":\"hunk-1\",\"type\":\"discardHunk\"}"
      ),
      (
        .requestCommentChip(
          DiffCommentChipIntent(
            mutationID: "mutation-1", commentID: "comment-1", range: range, commentText: "note")),
        "{\"commentID\":\"comment-1\",\"commentText\":\"note\",\"mutationID\":\"mutation-1\",\"range\":{\"end\":{\"fileID\":\"file-1\",\"lineID\":\"line-2\",\"offset\":3,\"side\":\"new\"},\"start\":{\"fileID\":\"file-1\",\"lineID\":\"line-1\",\"offset\":0,\"side\":\"old\"}},\"type\":\"requestCommentChip\"}"
      ),
    ]

    for (intent, fixture) in fixtures {
      #expect(try sortedJSON(intent) == fixture)
      #expect(try roundTrip(intent) == intent)
    }
    #expect(try sortedJSON(DiffSelectionChange.cleared) == "{\"state\":\"cleared\"}")
    #expect(try sortedJSON(DiffFocusedTargetChange.cleared) == "{\"state\":\"cleared\"}")
  }

  @Test
  func intentValidationRejectsMalformedIdentityInEveryIntentFamily() {
    let current = identity()
    let invalidRange = DiffSelectionAnchor(
      start: DiffLineAnchor(fileID: "", lineID: "line-1", side: .old, offset: -1),
      end: DiffLineAnchor(fileID: "file-1", lineID: "line-1", side: .old, offset: 0)
    )
    let reversedRange = DiffSelectionAnchor(
      start: DiffLineAnchor(fileID: "file-1", lineID: "line-1", side: .new, offset: 4),
      end: DiffLineAnchor(fileID: "file-1", lineID: "line-1", side: .new, offset: 2)
    )
    let intents: [DiffRendererIntent] = [
      .copy(DiffCopyIntent(range: invalidRange)),
      .copy(DiffCopyIntent(range: reversedRange)),
      .discardHunk(DiffHunkIntent(fileID: " ", hunkID: "hunk-1")),
      .requestCommentChip(
        DiffCommentChipIntent(
          mutationID: "mutation-1", commentID: "comment-1", range: invalidRange, commentText: "note"
        )),
    ]

    for intent in intents {
      #expect(
        DiffBridgeValidator.validate(
          event(event: .actionRequested, payload: DiffRendererEventPayload(intent: intent)),
          isMainFrame: true,
          current: current
        ) == .rejected(.malformedPayload)
      )
    }

    let invalidNavigation = Data(
      """
      {"protocolVersion":1,"requestID":"request-1","paneID":"pane-1","documentID":"document-1","generation":1,"eventID":"event-1","event":"actionRequested","payload":{"intent":{"type":"navigate","target":""}}}
      """.utf8
    )
    #expect(
      DiffBridgeValidator.decodeRendererEvent(
        invalidNavigation,
        isMainFrame: true,
        current: current
      ) == .rejected(.malformedPayload)
    )
  }

  @Test
  func acknowledgementValidationRejectsMatchingButStructurallyInvalidIdentity() {
    let incompatible = request(protocolVersion: DiffRequestProtocolVersion(rawValue: 2))
    #expect(
      DiffBridgeValidator.validate(acknowledgement(matching: incompatible), matching: incompatible)
        == .rejected(.incompatibleProtocolVersion)
    )

    let emptyIdentity = request(requestID: "")
    #expect(
      DiffBridgeValidator.validate(
        acknowledgement(matching: emptyIdentity), matching: emptyIdentity)
        == .rejected(.malformedIdentity)
    )

    let negativeGeneration = request(generation: -1)
    #expect(
      DiffBridgeValidator.validate(
        acknowledgement(matching: negativeGeneration),
        matching: negativeGeneration
      ) == .rejected(.malformedIdentity)
    )

    let negativeSequence = request(sequence: -1)
    #expect(
      DiffBridgeValidator.validate(
        acknowledgement(matching: negativeSequence),
        matching: negativeSequence
      ) == .rejected(.malformedIdentity)
    )
  }

  private func identity() -> DiffRendererIdentity {
    DiffRendererIdentity(
      requestID: "request-1",
      paneID: "pane-1",
      documentID: "document-1",
      generation: 1
    )
  }

  private func rawProgressJSON(completedItems: Int, totalItems: String) -> String {
    """
    {"protocolVersion":1,"requestID":"request-1","paneID":"pane-1","documentID":"document-1","generation":1,"eventID":"event-1","event":"renderProgress","payload":{"progress":{"phase":"rendering","completedItems":\(completedItems),"totalItems":\(totalItems)}}}
    """
  }

  private func event(
    protocolVersion: DiffRendererEventProtocolVersion = .current,
    requestID: String = "request-1",
    generation: Int = 1,
    eventID: String = "event-1",
    event: DiffRendererEventKind = .ready,
    payload: DiffRendererEventPayload? = nil
  ) -> DiffRendererEventEnvelope {
    DiffRendererEventEnvelope(
      protocolVersion: protocolVersion,
      requestID: requestID,
      paneID: "pane-1",
      documentID: "document-1",
      generation: generation,
      eventID: eventID,
      event: event,
      payload: payload
    )
  }

  private func request(
    operation: DiffRendererRequestOperation,
    payload: DiffRendererRequestPayload?
  ) -> DiffRendererRequestEnvelope {
    DiffRendererRequestEnvelope(
      protocolVersion: .current,
      requestID: "request-1",
      paneID: "pane-1",
      documentID: "document-1",
      generation: 1,
      sequence: 1,
      operation: operation,
      payload: payload
    )
  }

  private func request(
    protocolVersion: DiffRequestProtocolVersion = .current,
    requestID: String = "request-1",
    generation: Int = 1,
    sequence: Int = 1
  ) -> DiffRendererRequestEnvelope {
    DiffRendererRequestEnvelope(
      protocolVersion: protocolVersion,
      requestID: requestID,
      paneID: "pane-1",
      documentID: "document-1",
      generation: generation,
      sequence: sequence,
      operation: .completeDocument
    )
  }

  private func acknowledgement(
    matching request: DiffRendererRequestEnvelope
  ) -> DiffRendererAcknowledgement {
    DiffRendererAcknowledgement(
      protocolVersion: request.protocolVersion,
      requestID: request.requestID,
      paneID: request.paneID,
      documentID: request.documentID,
      generation: request.generation,
      sequence: request.sequence
    )
  }

  private func renderPolicy() -> DiffRenderPolicy {
    DiffRenderPolicy(boundedFallbackBytes: 5)
  }

  private func requestMetadata(
    contentState: DiffRendererContentState = .current,
    fallback: DiffFallback? = nil,
    fileRail: DiffFileRailSnapshot? = nil
  ) -> DiffRendererDocumentMetadata {
    return DiffRendererDocumentMetadata(
      documentID: "document-1",
      sourceKey: "source-1",
      generation: 1,
      summary: DiffDocumentSummary(filesChanged: 0, additions: 0, deletions: 0),
      options: DiffRendererOptions(renderPolicy: renderPolicy(), contentState: contentState),
      fallback: fallback,
      fileRail: fileRail
    )
  }

}
