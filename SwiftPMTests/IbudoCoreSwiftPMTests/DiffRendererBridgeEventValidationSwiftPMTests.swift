import Foundation
import IbudoCore
import Testing

@Suite("DiffRendererBridgeEventValidation")
struct DiffRendererBridgeEventValidationSwiftPMTests {
  @Test
  func typedEventsRejectInvalidFocusedTargetsAndSelections() {
    let invalidTargets = [
      DiffFocusedTargetAnchor(fileID: "", hunkID: nil, lineID: nil),
      DiffFocusedTargetAnchor(fileID: "file-1", hunkID: " ", lineID: nil),
      DiffFocusedTargetAnchor(fileID: "file-1", hunkID: nil, lineID: "\n"),
    ]
    let invalidSelections = [
      selection(fileID: "", lineID: "line-1", offset: 0),
      selection(fileID: "file-1", lineID: " ", offset: 0),
      selection(fileID: "file-1", lineID: "line-1", offset: -1),
    ]

    for target in invalidTargets {
      #expect(validate(.restoreHintsChanged, .init(restoreHints: .init(
        focusedTarget: target,
        selection: nil
      ))) == .rejected(.malformedPayload))
      #expect(validate(.focusedTargetChanged, .init(
        focusedTargetChange: .set(target)
      )) == .rejected(.malformedPayload))
    }

    for selection in invalidSelections {
      #expect(validate(.restoreHintsChanged, .init(restoreHints: .init(
        focusedTarget: nil,
        selection: selection
      ))) == .rejected(.malformedPayload))
      #expect(validate(.selectionChanged, .init(
        selectionChange: .set(selection)
      )) == .rejected(.malformedPayload))
    }
  }

  @Test
  func typedEventsPreserveZeroOffsetsOptionalHintsAndClearedChanges() {
    let zeroOffsetSelection = selection(fileID: "file-1", lineID: "line-1", offset: 0)
    let reverseOffsetSelection = DiffSelectionAnchor(
      start: DiffLineAnchor(fileID: "file-1", lineID: "line-1", side: .old, offset: 2),
      end: DiffLineAnchor(fileID: "file-1", lineID: "line-1", side: .old, offset: 0)
    )
    let optionalTarget = DiffFocusedTargetAnchor(fileID: "file-1", hunkID: nil, lineID: nil)
    let events: [(DiffRendererEventKind, DiffRendererEventPayload)] = [
      (.restoreHintsChanged, .init(restoreHints: .init(focusedTarget: nil, selection: nil))),
      (.restoreHintsChanged, .init(restoreHints: .init(
        focusedTarget: optionalTarget,
        selection: zeroOffsetSelection
      ))),
      (.selectionChanged, .init(selectionChange: .set(zeroOffsetSelection))),
      (.selectionChanged, .init(selectionChange: .set(reverseOffsetSelection))),
      (.selectionChanged, .init(selectionChange: .cleared)),
      (.focusedTargetChanged, .init(focusedTargetChange: .set(optionalTarget))),
      (.focusedTargetChanged, .init(focusedTargetChange: .cleared)),
    ]

    for (kind, payload) in events {
      #expect(validate(kind, payload) == .accepted)
    }
  }

  @Test
  func rawEventsRejectBlankIdentifiersAndNegativeOffsets() {
    let invalidPayloads = [
      ("restoreHintsChanged", "\"restoreHints\":{\"focusedTarget\":{\"fileID\":\" \"}}"),
      ("restoreHintsChanged", "\"restoreHints\":{\"selection\":\(rawSelection(lineID: ""))}"),
      ("restoreHintsChanged", "\"restoreHints\":{\"selection\":\(rawSelection(offset: -1))}"),
      ("selectionChanged", "\"selectionChange\":{\"state\":\"set\",\"selection\":\(rawSelection(fileID: ""))}"),
      ("selectionChanged", "\"selectionChange\":{\"state\":\"set\",\"selection\":\(rawSelection(lineID: " "))}"),
      ("selectionChanged", "\"selectionChange\":{\"state\":\"set\",\"selection\":\(rawSelection(offset: -1))}"),
      ("focusedTargetChanged", "\"focusedTargetChange\":{\"state\":\"set\",\"focusedTarget\":{\"fileID\":\"\"}}"),
      ("focusedTargetChanged", "\"focusedTargetChange\":{\"state\":\"set\",\"focusedTarget\":{\"fileID\":\"file-1\",\"lineID\":\" \"}}"),
    ]

    for (kind, payload) in invalidPayloads {
      #expect(decode(rawEvent(kind: kind, payload: payload)) == .rejected(.malformedPayload))
    }
  }

  @Test
  func rawEventsPreserveZeroOffsetsNullHintsAndClearedChanges() {
    let validPayloads = [
      ("restoreHintsChanged", "\"restoreHints\":{}"),
      ("restoreHintsChanged", "\"restoreHints\":{\"focusedTarget\":null,\"selection\":null}"),
      ("restoreHintsChanged", "\"restoreHints\":{\"focusedTarget\":{\"fileID\":\"file-1\",\"hunkID\":null,\"lineID\":null},\"selection\":\(rawSelection(offset: 0))}"),
      ("selectionChanged", "\"selectionChange\":{\"state\":\"set\",\"selection\":\(rawSelection(offset: 0))}"),
      ("selectionChanged", "\"selectionChange\":{\"state\":\"cleared\"}"),
      ("focusedTargetChanged", "\"focusedTargetChange\":{\"state\":\"set\",\"focusedTarget\":{\"fileID\":\"file-1\"}}"),
      ("focusedTargetChanged", "\"focusedTargetChange\":{\"state\":\"cleared\"}"),
    ]

    for (kind, payload) in validPayloads {
      #expect(isAccepted(rawEvent(kind: kind, payload: payload)))
    }
  }

  private func selection(fileID: String, lineID: String, offset: Int) -> DiffSelectionAnchor {
    let anchor = DiffLineAnchor(fileID: fileID, lineID: lineID, side: .old, offset: offset)
    return DiffSelectionAnchor(start: anchor, end: anchor)
  }

  private func validate(
    _ kind: DiffRendererEventKind,
    _ payload: DiffRendererEventPayload
  ) -> DiffBridgeValidationOutcome {
    DiffBridgeValidator.validate(event(kind, payload), isMainFrame: true, current: identity())
  }

  private func event(
    _ kind: DiffRendererEventKind,
    _ payload: DiffRendererEventPayload
  ) -> DiffRendererEventEnvelope {
    DiffRendererEventEnvelope(
      protocolVersion: .current,
      requestID: "request-1",
      paneID: "pane-1",
      documentID: "document-1",
      generation: 1,
      eventID: "event-1",
      event: kind,
      payload: payload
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

  private func rawSelection(
    fileID: String = "file-1",
    lineID: String = "line-1",
    offset: Int = 0
  ) -> String {
    "{\"start\":{\"fileID\":\"\(fileID)\",\"lineID\":\"\(lineID)\",\"side\":\"old\",\"offset\":\(offset)},\"end\":{\"fileID\":\"file-1\",\"lineID\":\"line-2\",\"side\":\"new\",\"offset\":0}}"
  }

  private func rawEvent(kind: String, payload: String) -> String {
    "{\"protocolVersion\":1,\"requestID\":\"request-1\",\"paneID\":\"pane-1\",\"documentID\":\"document-1\",\"generation\":1,\"eventID\":\"event-1\",\"event\":\"\(kind)\",\"payload\":{\(payload)}}"
  }

  private func decode(_ event: String) -> DiffRendererEventDecodingOutcome {
    DiffBridgeValidator.decodeRendererEvent(
      Data(event.utf8),
      isMainFrame: true,
      current: identity()
    )
  }

  private func isAccepted(_ event: String) -> Bool {
    if case .accepted = decode(event) { return true }
    return false
  }
}
