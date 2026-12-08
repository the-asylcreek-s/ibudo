import Foundation
import IbudoCore
import IbudoPaneRuntime
import Testing

/// Writes the layout payloads the Go server model (`TerminalServer/internal/layout/model.go`) must read and
/// write byte for byte. Run with `IBUDO_LAYOUT_FIXTURE_DIR=$PWD/TerminalServer/testdata/layout`.
///
/// `SessionLayoutPayloadV1` and `SessionViewStateRows` live in the app target, which SwiftPM cannot
/// import, so this test mirrors them: the envelope below and the per-Mac key stripping.
struct LayoutFixtureExportSwiftPMTests {
  private struct Envelope: Codable {
    var version: Int
    var workspaceTabID: String
    var layoutState: WorkspaceTabLayoutState
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["IBUDO_LAYOUT_FIXTURE_DIR"] != nil))
  func exportLayoutFixtures() throws {
    let directory = try #require(ProcessInfo.processInfo.environment["IBUDO_LAYOUT_FIXTURE_DIR"])
    try FileManager.default.createDirectory(
      atPath: directory, withIntermediateDirectories: true)

    for (name, state) in Self.cases {
      let envelope = Envelope(version: 1, workspaceTabID: "tab-\(name)", layoutState: state)
      let encoder = JSONEncoder()
      encoder.dateEncodingStrategy = .iso8601
      encoder.outputFormatting = [.sortedKeys]
      let encoded = try encoder.encode(envelope)
      try write(encoded, to: "\(directory)/\(name).encoded.json")
      try write(try Self.stored(encoded), to: "\(directory)/\(name).stored.json")
    }
  }

  private func write(_ data: Data, to path: String) throws {
    try data.write(to: URL(fileURLWithPath: path))
  }

  /// What the server holds: the encoded payload re-serialised with `JSONSerialization` after the
  /// three per-Mac keys are removed.
  private static func stored(_ encoded: Data) throws -> Data {
    var json = try #require(
      try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    var layout = try #require(json["layoutState"] as? [String: Any])
    layout["selectedSlotID"] = nil
    layout["lastGeometrySnapshot"] = nil
    layout["slotRecords"] = (layout["slotRecords"] as? [[String: Any]])?.map { slot in
      var slot = slot
      slot["selectedContentID"] = nil
      return slot
    }
    json["layoutState"] = layout
    return try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
  }

  private static let created = Date(timeIntervalSince1970: 1_800_000_000)
  private static let updated = Date(timeIntervalSince1970: 1_800_000_600)

  private static func slot(_ id: String, _ contents: [String], selected: String?)
    -> PaneSlotRecord
  {
    PaneSlotRecord(
      id: PaneSlotID(id), contentIDs: contents.map { PaneContentID($0) },
      selectedContentID: selected.map { PaneContentID($0) }, createdAt: created,
      updatedAt: updated)
  }

  private static func frame(_ slot: String, _ x: Double) -> LayoutFrame {
    LayoutFrame(slotID: PaneSlotID(slot), x: x, y: 0, width: 400, height: 300)
  }

  private static var cases: [(String, WorkspaceTabLayoutState)] {
    [
      (
        "single-leaf",
        WorkspaceTabLayoutState(
          root: .leaf(slotID: "slot-1"), selectedSlotID: "slot-1",
          slotRecords: [slot("slot-1", ["pane-1"], selected: "pane-1")],
          lastGeometrySnapshot: LayoutGeometrySnapshot(
            frames: [frame("slot-1", 0)], capturedAt: updated))
      ),
      (
        "nested-split",
        WorkspaceTabLayoutState(
          root: .split(
            SerializedSplitLayoutBranch(
              id: "6F1A0E52-0C0B-4F4B-9E43-1D2B7A5C8E01", axis: .horizontal, ratio: 0.5,
              first: .split(
                SerializedSplitLayoutBranch(
                  id: "A3C4D5E6-1F20-4B31-8C42-5D6E7F809A12", axis: .vertical,
                  ratio: 1.0 / 3.0, first: .leaf(slotID: "slot-1"),
                  second: .leaf(slotID: "slot-2"))),
              second: .leaf(slotID: "slot-3"))),
          selectedSlotID: "slot-2",
          slotRecords: [
            slot("slot-1", ["pane-1"], selected: "pane-1"),
            slot("slot-2", ["pane-2"], selected: "pane-2"),
            slot("slot-3", ["pane-3"], selected: "pane-3"),
          ],
          lastGeometrySnapshot: LayoutGeometrySnapshot(
            frames: [frame("slot-1", 0), frame("slot-2", 200), frame("slot-3", 400)],
            capturedAt: updated))
      ),
      (
        "multi-pane-slots",
        WorkspaceTabLayoutState(
          root: .split(
            SerializedSplitLayoutBranch(
              id: "0B8E4C7A-3D55-4E1F-A6B2-9C0D1E2F3A44", axis: .vertical, ratio: 0.7,
              first: .leaf(slotID: "slot-1"), second: .leaf(slotID: "slot-2"))),
          selectedSlotID: "slot-1",
          slotRecords: [
            slot("slot-1", ["pane-1", "pane-2", "pane-3"], selected: "pane-2"),
            slot("slot-2", ["pane-4", "pane-5"], selected: nil),
          ])
      ),
    ]
  }
}
