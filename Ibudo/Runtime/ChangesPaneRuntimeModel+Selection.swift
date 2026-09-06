import Foundation
import IbudoCore

extension ChangesPaneRuntimeModel {
  func copiedText(in selection: DiffSelectionAnchor) -> String? {
    guard let document = lastSafeDocument else { return nil }
    let lines = document.files.flatMap { file in
      (file.hunks ?? []).flatMap { hunk in
        hunk.lines.map { (fileID: file.fileID, line: $0) }
      }
    }
    guard
      let start = lines.firstIndex(where: {
        $0.fileID == selection.start.fileID && $0.line.lineID == selection.start.lineID
      }),
      let end = lines.firstIndex(where: {
        $0.fileID == selection.end.fileID && $0.line.lineID == selection.end.lineID
      }), end >= start,
      anchor(selection.start, isValidFor: lines[start].line),
      anchor(selection.end, isValidFor: lines[end].line),
      selection.start.offset <= lines[start].line.content.utf16.count,
      selection.end.offset <= lines[end].line.content.utf16.count,
      start != end || selection.start.offset <= selection.end.offset
    else { return nil }
    return lines[start...end].enumerated().map { index, item in
      let lower = index == 0 ? selection.start.offset : 0
      let upper = index == end - start ? selection.end.offset : item.line.content.utf16.count
      let units = Array(item.line.content.utf16)
      return String(decoding: units[lower..<upper], as: UTF16.self)
    }.joined(separator: "\n")
  }

  private func anchor(_ anchor: DiffLineAnchor, isValidFor line: DiffLine) -> Bool {
    guard anchor.offset >= 0 else { return false }
    switch anchor.side {
    case .old: return line.oldLineNumber != nil
    case .new: return line.newLineNumber != nil
    }
  }

}
