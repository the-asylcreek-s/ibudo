import AppKit
import Foundation
import IbudoCore

public struct GitSidebarConflictPresentation: Sendable, Equatable {
  public let snapshot: GitConflictFileSnapshot
  public let canUndo: Bool
  public let notice: String?
  public let isBlocked: Bool

  var canStage: Bool { !isBlocked && snapshot.document.regions.isEmpty }

  public init(snapshot: GitConflictFileSnapshot, canUndo: Bool,
    notice: String? = nil, isBlocked: Bool = false) {
    self.snapshot = snapshot
    self.canUndo = canUndo
    self.notice = notice
    self.isBlocked = isBlocked
  }
}

public enum GitSidebarConflictAction: Sendable {
  case accept(regionID: Int, choice: GitConflictResolutionAction)
  case undo
  case stage
}

/// Presentation uses current content only. Accepted regions have no representation here.
struct GitSidebarConflictSection: Identifiable {
  let id: String
  let region: GitConflictRegion?
  let hunks: [DiffHunk]

  static func sections(snapshot: GitConflictFileSnapshot) -> [Self] {
    let regions = snapshot.document.regions
    guard !regions.isEmpty else {
      return [.init(id: "text", region: nil, hunks: snapshot.diff.hunks ?? [])]
    }
    var result: [Self] = []
    var ordinary: [DiffLine] = []
    var emitted: Set<Int> = []
    func flush() {
      guard !ordinary.isEmpty else { return }
      let id = "text-\(result.count)"
      result.append(.init(id: id, region: nil, hunks: [hunk(ordinary, id: id)]))
      ordinary.removeAll()
    }
    for line in snapshot.diff.hunks?.flatMap(\.lines) ?? [] {
      if let number = line.newLineNumber,
        let region = regions.first(where: { $0.lineRange.contains(number) }) {
        flush()
        if emitted.insert(region.id).inserted {
          let content = lines(snapshot.document.data.subdata(in: region.byteRange),
            start: region.lineRange.lowerBound, prefix: "conflict-\(region.id)")
          result.append(.init(id: "conflict-\(region.id)", region: region,
            hunks: [hunk(content, id: "conflict-\(region.id)")]))
        }
      } else {
        ordinary.append(line)
      }
    }
    flush()
    return result
  }

  private static func lines(_ data: Data, start: Int, prefix: String) -> [DiffLine] {
    guard !data.isEmpty else { return [] }
    var values = String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
    if values.last == "" { values.removeLast() }
    return values.enumerated().map { index, value in
      DiffLine(lineID: "\(prefix)-\(index)", kind: .context,
        oldLineNumber: nil, newLineNumber: start + index,
        content: value.hasSuffix("\r") ? String(value.dropLast()) : value)
    }
  }

  private static func hunk(_ lines: [DiffLine], id: String) -> DiffHunk {
    DiffHunk(hunkID: id, header: "",
      oldRange: DiffRange(start: lines.compactMap(\.oldLineNumber).first ?? 0,
        count: lines.filter { $0.oldLineNumber != nil }.count),
      newRange: DiffRange(start: lines.compactMap(\.newLineNumber).first ?? 0,
        count: lines.filter { $0.newLineNumber != nil }.count), lines: lines)
  }
}


extension GitSidebarConflictPresentation {
  @MainActor static func backgroundColor(line: Int, region: GitConflictRegion) -> NSColor? {
    let opening = region.lineRange.lowerBound
    let closing = region.lineRange.upperBound - 1
    if line == opening || region.currentLineRange.contains(line) {
      return NSColor(hex: IbudoTheme.paletteHex(at: 14)).withAlphaComponent(line == opening ? 0.24 : 0.10)
    }
    if line == closing || region.incomingLineRange.contains(line) {
      return NSColor(hex: IbudoTheme.paletteHex(at: 12)).withAlphaComponent(line == closing ? 0.24 : 0.10)
    }
    if region.baseRange != nil, line >= region.currentLineRange.upperBound,
      line < region.incomingLineRange.lowerBound - 1 {
      return IbudoTheme.nsForeground.withAlphaComponent(line == region.currentLineRange.upperBound ? 0.12 : 0.05)
    }
    return nil
  }
}
