import AppKit
@testable import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class GitSidebarCommentTests: XCTestCase {
  func testGutterDragCrossesHunkViewsInBothDirectionsAndSkipsGapControls() throws {
    let ranges = [1...2, 8...9]
    let hunks = ranges.map { range in
      DiffHunk(hunkID: "h\(range.lowerBound)", header: "@@ metadata @@",
        oldRange: DiffRange(start: range.lowerBound, count: range.count),
        newRange: DiffRange(start: range.lowerBound, count: range.count), lines: range.map {
          DiffLine(lineID: "l\($0)", kind: .context, oldLineNumber: $0, newLineNumber: $0, content: "line \($0)")
        })
    }
    let file = DiffFile(fileID: "f", displayPath: "f.swift", oldDisplayPath: nil, status: .modified,
      stats: DiffStats(additions: 1, deletions: 1), language: nil, isBinary: false, isGenerated: false,
      sizeClass: .renderable, sizeReasons: [], hunks: hunks, fallback: nil, lane: .unstaged)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 400),
      styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let group = GitSidebarGutterSelection()
    var selected: GitSidebarCommentSelection?
    let views = hunks.enumerated().map { index, hunk in
      let view = GitSidebarDiffTextView()
      view.configureComments(fileID: "f", comments: [], allowsComments: true) { selected = $0 }
      view.update(hunks: [hunk])
      view.setFrameSize(view.size(for: 500))
      view.setFrameOrigin(NSPoint(x: 0, y: index == 0 ? 200 : 0))
      window.contentView?.addSubview(view)
      view.selectionGroup = group
      group.register(view, file: file, context: nil)
      return view
    }
    for reverse in [false, true] {
      let origin = views[reverse ? 1 : 0]
      let destination = views[reverse ? 0 : 1]
      let first = try point(reverse ? "line 8" : "line 2", in: origin)
      let last = try point(reverse ? "line 2" : "line 8", in: destination)
      origin.beginComment(at: first)
      group.drag(to: NSPoint(x: 21, y: 100))
      XCTAssertTrue(group.isDragging, "The hidden-section row must not end the drag")
      let end = destination.convert(last, to: nil)
      group.drag(to: end)
      XCTAssertEqual(views[0].groupSelection, ["l2", "l8"])
      XCTAssertEqual(views[1].groupSelection, ["l2", "l8"])
      origin.finishComment(at: origin.convert(end, from: nil))
      XCTAssertEqual(selected?.anchor.start.lineID, "l2")
      XCTAssertEqual(selected?.anchor.end.lineID, "l8")
      XCTAssertFalse(group.isDragging)
      group.clear()
      XCTAssertNil(views[0].groupSelection)
    }
    selected = nil
    views[0].beginComment(at: try point("line 2", in: views[0]))
    group.register(views[0], file: file, context: ChangesPaneContext(repoRoot: "/other",
      sourceWorkspaceID: "w", sourceWorkspaceTabID: "t", sourcePaneContentID: "p"))
    views[0].finishComment(at: views[0].convert(views[1].convert(try point("line 8", in: views[1]), to: nil), from: nil))
    XCTAssertNil(selected, "A changed source must cancel an in-flight cross-hunk gesture")
  }

  func testMixedCrossGapDragNormalizesBothDirectionsAndRestoresComment() throws {
    func makeFile(complete: Bool) -> DiffFile {
      func hunk(_ range: ClosedRange<Int>) -> DiffHunk {
        let lines = range.flatMap { number -> [DiffLine] in
          if number == 2 || number == 9 {
            return [
              DiffLine(lineID: "old\(number)", kind: .deletion, oldLineNumber: number,
                newLineNumber: nil, content: "removed \(number)"),
              DiffLine(lineID: "new\(number)", kind: .addition, oldLineNumber: nil,
                newLineNumber: number, content: "added \(number)")
            ]
          }
          return [DiffLine(lineID: "context\(number)", kind: .context, oldLineNumber: number,
            newLineNumber: number, content: "context \(number)")]
        }
        return DiffHunk(hunkID: "h\(range.lowerBound)", header: "metadata",
          oldRange: DiffRange(start: range.lowerBound, count: range.count),
          newRange: DiffRange(start: range.lowerBound, count: range.count), lines: lines)
      }
      return DiffFile(fileID: "f", displayPath: "f.swift", oldDisplayPath: nil, status: .modified,
        stats: DiffStats(additions: 2, deletions: 2), language: nil, isBinary: false, isGenerated: false,
        sizeClass: .renderable, sizeReasons: [], hunks: complete ? [hunk(1...10)] : [hunk(1...3), hunk(8...10)],
        fallback: nil, lane: .unstaged)
    }
    let file = makeFile(complete: false)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 400),
      styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let group = GitSidebarGutterSelection()
    var selected: GitSidebarCommentSelection?
    let views = file.hunks!.enumerated().map { index, hunk in
      let view = GitSidebarDiffTextView()
      view.configureComments(fileID: "f", comments: [], allowsComments: true) { selected = $0 }
      view.update(hunks: [hunk])
      view.setFrameSize(view.size(for: 500))
      view.setFrameOrigin(NSPoint(x: 0, y: index == 0 ? 200 : 0))
      window.contentView?.addSubview(view)
      view.selectionGroup = group
      group.register(view, file: file, context: nil)
      return view
    }
    for reverse in [false, true] {
      let origin = views[reverse ? 1 : 0], destination = views[reverse ? 0 : 1]
      origin.beginComment(at: try point(reverse ? "added 9" : "removed 2", in: origin))
      group.drag(to: NSPoint(x: 21, y: 150))
      XCTAssertTrue(group.isDragging)
      let end = destination.convert(try point(reverse ? "removed 2" : "added 9", in: destination), to: nil)
      group.drag(to: end)
      XCTAssertEqual(origin.groupSelection, ["old2", "new2", "context3", "context8", "old9", "new9"])
      origin.finishComment(at: origin.convert(end, from: nil))
      let anchor = try XCTUnwrap(selected?.anchor)
      XCTAssertEqual(anchor.start.lineID, "new2")
      XCTAssertEqual(anchor.end.lineID, "new9")
      XCTAssertNil(GitSidebarCommentSource(context: context(), file: file, remoteTarget: nil).resolve(anchor))
      let complete = makeFile(complete: true)
      let remapped = try DiffContextExpansion(file: file).remapSelection(anchor, to: complete)
      let source = GitSidebarCommentSource(context: context(), file: complete, remoteTarget: nil)
      let comment = try XCTUnwrap(source.comment(anchor: remapped, text: "Across gap"))
      XCTAssertEqual(comment.lineRange, try ComposerSourceLineRange(startLine: 2, endLine: 9))
      XCTAssertEqual(comment.selectedText, (["added 2"] + (3...8).map { "context \($0)" } + ["added 9"]).joined(separator: "\n"))
      XCTAssertEqual(source.project(comment)?.startLine, 2)
      XCTAssertEqual(source.project(comment)?.endLine, 9)
      group.clear()
    }
    let lines = file.hunks!.flatMap(\.lines)
    let throughDeletion = try XCTUnwrap(GitSidebarGutterSelection.commentAnchor(fileID: "f", lines: Array(lines[2...5])))
    XCTAssertEqual(throughDeletion.start.lineID, "new2")
    XCTAssertEqual(throughDeletion.end.lineID, "context8", "A trailing deletion does not invent a new-side line")
    let sentinel = DiffLine(lineID: "sentinel", kind: .noNewline, oldLineNumber: nil, newLineNumber: nil, content: "No newline")
    XCTAssertNotNil(GitSidebarGutterSelection.commentAnchor(fileID: "f", lines: [lines[1], sentinel, lines[2]]))
  }

  func testOpenTextContextMenuCannotCommentAfterContentChanges() throws {
    let file = file()
    let view = GitSidebarDiffTextView()
    var selected: GitSidebarCommentSelection?
    view.configureComments(fileID: file.fileID, comments: [], allowsComments: true) { selected = $0 }
    view.update(hunks: file.hunks!)
    view.setFrameSize(view.size(for: 500))
    view.setSelectedRange((view.string as NSString).range(of: "old value"))
    let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero,
      modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
      eventNumber: 1, clickCount: 1, pressure: 1))
    let menu = try XCTUnwrap(view.menu(for: event))
    let index = menu.indexOfItem(withTitle: "Add comment")
    XCTAssertGreaterThanOrEqual(index, 0)
    view.update(hunks: self.file(old: "refreshed").hunks!)
    menu.performActionForItem(at: index)
    XCTAssertNil(selected)
  }

  func testWrappedReverseGutterSelectionCapturesWholeLogicalLines() throws {
    let file = file()
    let view = GitSidebarDiffTextView()
    var selected: GitSidebarCommentSelection?
    view.configureComments(fileID: file.fileID, comments: [], allowsComments: true) { selected = $0 }
    view.update(hunks: file.hunks!)
    view.setFrameSize(view.size(for: 220))
    let first = try point("new value", in: view)
    let last = try point("long wrapped", in: view, lastFragment: true)
    view.beginComment(at: last)
    view.finishComment(at: first)
    let anchor = try XCTUnwrap(selected?.anchor)
    let source = GitSidebarCommentSource(context: context(), file: file, remoteTarget: nil)
    let selection = try XCTUnwrap(source.resolve(anchor))
    XCTAssertEqual(selection.lineRange, try ComposerSourceLineRange(startLine: 2, endLine: 4))
    XCTAssertEqual(selection.selectedText, file.hunks![0].lines[2...4].map(\.content).joined(separator: "\n"))
    XCTAssertEqual(anchor.end.offset, file.hunks![0].lines[4].content.utf16.count)
    XCTAssertEqual(selection.side, .new)
  }

  func testDeletedLineUsesOldSideAndMixedSelectionUsesNewLines() throws {
    let file = file()
    let view = GitSidebarDiffTextView()
    var selected: GitSidebarCommentSelection?
    view.configureComments(fileID: file.fileID, comments: [], allowsComments: true) { selected = $0 }
    view.update(hunks: file.hunks!)
    view.setFrameSize(view.size(for: 500))
    let old = try point("old value", in: view)
    view.beginComment(at: old)
    view.finishComment(at: old)
    let source = GitSidebarCommentSource(context: context(), file: file, remoteTarget: nil)
    let comment = try XCTUnwrap(source.comment(anchor: XCTUnwrap(selected?.anchor), text: "Keep this"))
    XCTAssertEqual(comment.diffSide, .old)
    XCTAssertEqual(comment.selectedText, "old value")
    XCTAssertEqual(comment.location.path, "/repo/old-name.swift")
    view.beginComment(at: try point("unchanged", in: view))
    view.finishComment(at: old)
    let contextAndDeletion = try XCTUnwrap(source.resolve(XCTUnwrap(selected?.anchor)))
    XCTAssertEqual(contextAndDeletion.side, .old)
    XCTAssertEqual(contextAndDeletion.selectedText, "unchanged\nold value")
    selected = nil
    view.beginComment(at: old)
    view.finishComment(at: try point("new value", in: view))
    let mixed = try XCTUnwrap(source.comment(anchor: XCTUnwrap(selected?.anchor), text: "Review replacement"))
    XCTAssertEqual(mixed.diffSide, .new)
    XCTAssertEqual(mixed.lineRange, try ComposerSourceLineRange(startLine: 2, endLine: 2))
    XCTAssertEqual(mixed.selectedText, "new value")
    XCTAssertEqual(mixed.location.path, "/repo/new-name.swift")
    XCTAssertEqual(source.project(mixed)?.startLine, 2)
    XCTAssertEqual(ComposerDraft(sourceComments: [mixed]).renderableText,
      "Comments:\n- /repo/new-name.swift:new:L2\n  Review replacement")
    XCTAssertFalse(view.string.contains("@@"), "Hunk metadata must not appear in native content")
  }

  func testMarkerReopensMatchingSideAndChangedContentDoesNotProject() throws {
    let file = file()
    let source = GitSidebarCommentSource(context: context(), file: file, remoteTarget: nil)
    let anchor = anchor(file.hunks![0].lines[1], side: .old)
    let comment = try XCTUnwrap(source.comment(anchor: anchor, text: "Old side note"))
    let projection = try XCTUnwrap(source.project(comment))
    let view = GitSidebarDiffTextView()
    var selected: GitSidebarCommentSelection?
    view.configureComments(fileID: file.fileID, comments: [projection], allowsComments: true) { selected = $0 }
    view.update(hunks: file.hunks!)
    view.setFrameSize(view.size(for: 500))
    var point = try point("old value", in: view)
    view.beginComment(at: point)
    view.finishComment(at: point)
    XCTAssertEqual(selected?.opensExisting, false, "The add column must allow another comment on a marked line")
    selected = nil
    point.x = 5
    view.beginComment(at: point)
    view.finishComment(at: point)
    XCTAssertEqual(selected?.opensExisting, true)
    XCTAssertEqual(selected?.anchor.start.side, .old)
    let changed = GitSidebarCommentSource(context: context(), file: self.file(old: "changed"), remoteTarget: nil)
    XCTAssertNil(changed.project(comment))
    let staged = GitSidebarCommentSource(context: context(), file: self.file(lane: .staged), remoteTarget: nil)
    XCTAssertNil(staged.project(comment))
  }

  func testRemoteCommentRetainsConnectionAndCannotProjectOntoLocalOrAnotherConnection() throws {
    let launch = try SSHPaneLaunchIdentity(profile: SSHProfile(id: UUID(), displayName: "mini", address: "mini",
      createdAt: .distantPast, updatedAt: .distantPast))
    let remoteContext = context(endpoint: .ssh(launch))
    func target() -> TerminalContextTarget {
      TerminalContextTarget(locality: .remote, paneContentID: "pane", cwdSource: .sshRemote,
        path: "/repo", remoteConnectionGeneration: .init(), remoteCapabilitySessionID: UUID().uuidString,
        remoteSession: nil, remoteTool: nil, registrationGeneration: nil, localToolInstanceID: nil)
    }
    let capturedTarget = target()
    let file = file(lane: .staged)
    let source = GitSidebarCommentSource(context: remoteContext, file: file, remoteTarget: capturedTarget)
    let comment = try XCTUnwrap(source.comment(anchor: anchor(file.hunks![0].lines[2]), text: "Remote note"))
    XCTAssertEqual(comment.remoteTarget, capturedTarget)
    XCTAssertEqual(comment.location.remote?.launchIdentity, launch)
    XCTAssertEqual(comment.diffProvenance?.changesContext?.diffMode, .staged)
    XCTAssertNotNil(source.project(comment))
    XCTAssertNil(GitSidebarCommentSource(context: context(), file: file, remoteTarget: nil).project(comment))
    XCTAssertNil(GitSidebarCommentSource(context: remoteContext, file: file, remoteTarget: target()).project(comment))
    XCTAssertNil(GitSidebarCommentSource(context: remoteContext, file: file, remoteTarget: nil)
      .comment(anchor: anchor(file.hunks![0].lines[2]), text: "Missing connection"))
  }

  private func point(_ text: String, in view: GitSidebarDiffTextView, lastFragment: Bool = false) throws -> NSPoint {
    let layout = try XCTUnwrap(view.layoutManager)
    let range = (view.string as NSString).range(of: text)
    XCTAssertNotEqual(range.location, NSNotFound)
    let character = lastFragment ? NSMaxRange((view.string as NSString).lineRange(for: range)) - 1 : range.location
    let glyph = layout.glyphIndexForCharacter(at: character)
    let rect = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
    return NSPoint(x: 21, y: rect.minY + view.textContainerOrigin.y + 3)
  }

  private func anchor(_ line: DiffLine, side: DiffLineSide = .new) -> DiffSelectionAnchor {
    DiffSelectionAnchor(start: DiffLineAnchor(fileID: "file", lineID: line.lineID, side: side, offset: 0),
      end: DiffLineAnchor(fileID: "file", lineID: line.lineID, side: side, offset: line.content.utf16.count))
  }

  private func context(endpoint: GitRepositoryEndpoint = .local) -> GitFocusedRepoContext {
    GitFocusedRepoContext(workspaceID: "workspace", workspaceTabID: "tab", sourcePaneContentID: "pane",
      sourcePaneTitle: "Terminal", sourcePaneIndex: 0, localCWD: "/repo", cwdSource: .shellReported,
      repositoryID: GitRepositoryID(root: "/repo", endpoint: endpoint), repoRoot: "/repo", resolvedAt: .distantPast,
      requestID: GitRequestID("request"), contextGeneration: 1)
  }

  private func file(old: String = "old value", lane: DiffLaneIdentity = .unstaged) -> DiffFile {
    let lines = [
      DiffLine(lineID: "context", kind: .context, oldLineNumber: 1, newLineNumber: 1, content: "unchanged"),
      DiffLine(lineID: "old", kind: .deletion, oldLineNumber: 2, newLineNumber: nil, content: old),
      DiffLine(lineID: "new", kind: .addition, oldLineNumber: nil, newLineNumber: 2, content: "new value"),
      DiffLine(lineID: "unicode", kind: .addition, oldLineNumber: nil, newLineNumber: 3, content: "Unicode 👩🏽‍💻 é"),
      DiffLine(lineID: "wrapped", kind: .addition, oldLineNumber: nil, newLineNumber: 4,
        content: String(repeating: "long wrapped code ", count: 12))
    ]
    return DiffFile(fileID: "file", displayPath: "new-name.swift", oldDisplayPath: "old-name.swift", status: .renamed,
      stats: DiffStats(additions: 3, deletions: 1), language: nil, isBinary: false, isGenerated: false,
      sizeClass: .renderable, sizeReasons: [], hunks: [DiffHunk(hunkID: "hunk", header: "@@ -1,2 +1,4 @@",
        oldRange: DiffRange(start: 1, count: 2), newRange: DiffRange(start: 1, count: 4), lines: lines)],
      fallback: nil, lane: lane)
  }
}
