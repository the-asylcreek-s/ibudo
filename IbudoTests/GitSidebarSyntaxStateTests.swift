import Foundation
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class GitSidebarSyntaxStateTests: XCTestCase {
  func testPaneSwitchRetainsColorsWhileRevalidatingSource() async {
    let state = GitSidebarSyntaxState()
    let original = file()
    var provider = GitSidebarDiffProvider.unavailable
    provider.contextFile = { _, _, _, _ in original }
    provider.syntaxHighlight = { text, _ in
      text.isEmpty ? [] : [NativeSyntaxToken(offset: 0, length: 3, color: "#ff0000")]
    }
    await state.load(file: original, context: context(), provider: provider)
    let started = expectation(description: "new pane source revalidation")
    var pending: CheckedContinuation<DiffFile, Never>?
    provider.contextFile = { _, _, _, _ in
      await withCheckedContinuation { pending = $0; started.fulfill() }
    }
    let refresh = Task {
      await state.load(file: original, context: context(pane: "other-pane", generation: 2), provider: provider)
    }
    await fulfillment(of: [started], timeout: 2)
    XCTAssertNotNil(state.highlights, "A pane switch must not flash uncolored text")
    pending?.resume(returning: original)
    await refresh.value
    XCTAssertNotNil(state.highlights)
  }

  func testSyntaxFailuresReportOnceAndCancellationStaysQuiet() async {
    let state = GitSidebarSyntaxState()
    let original = file()
    var events: [GitSidebarDiagnostic] = []
    var provider = GitSidebarDiffProvider.unavailable
    provider.diagnose = { _, event in events.append(event) }
    provider.contextFile = { _, _, _, _ in original }
    provider.syntaxHighlight = { _, _ in throw CocoaError(.fileReadCorruptFile) }
    await state.load(file: original, context: context(), provider: provider)
    await state.load(file: original, context: context(), provider: provider)
    XCTAssertEqual(events.map(\.outcome), [.failed, .failed])
    XCTAssertEqual(events.map(\.needsAttention), [true, false])
    provider.syntaxHighlight = { _, _ in throw CancellationError() }
    await state.load(file: original, context: context(), provider: provider)
    XCTAssertEqual(events.last?.outcome, .cancelled)
    XCTAssertFalse(events.last!.needsAttention)
  }

  func testRequestIgnoresRefreshTimeAndFollowsTheFilesContentVersion() {
    let source = file()
    var log = GitContentChangeLog()
    let before = GitSidebarSyntaxRequest(file: source, context: context(contentChanges: log))
    let later = GitSidebarSyntaxRequest(
      file: source, context: context(resolvedAt: Date(timeIntervalSince1970: 99), contentChanges: log))
    XCTAssertEqual(before, later, "A refresh that left the file alone must not start another read")
    log.record(.paths(["other.swift"]))
    XCTAssertEqual(before, GitSidebarSyntaxRequest(file: source, context: context(contentChanges: log)))
    log.record(.paths(["file.swift"]))
    XCTAssertNotEqual(before, GitSidebarSyntaxRequest(file: source, context: context(contentChanges: log)))
  }

  func testSyntaxThemeChangeRehighlightsUnchangedSource() async {
    actor Counter {
      var calls = 0
      func record() { calls += 1 }
    }
    let counter = Counter()
    let state = GitSidebarSyntaxState()
    let original = file()
    var provider = GitSidebarDiffProvider.unavailable
    provider.contextFile = { _, _, _, _ in original }
    provider.syntaxHighlight = { _, _ in
      await counter.record()
      return [NativeSyntaxToken(offset: 0, length: 3, color: "#ff0000")]
    }
    await state.load(file: original, context: context(), provider: provider)
    let first = await counter.calls
    var themed = ThemeDefinition.gruvboxDark
    themed.id = "syntax-revision-test"
    themed.syntax = [.init(scopes: ["comment"], foreground: ThemeColor(hex: "#112233"))]
    ThemeState.shared.apply(themed)
    defer { ThemeState.shared.apply(.gruvboxDark) }
    await state.load(file: original, context: context(), provider: provider)
    let second = await counter.calls
    XCTAssertEqual(second, first * 2, "A new syntax revision must tokenize the same source again")
    XCTAssertNotNil(state.highlights)
  }

  func testUnchangedValidatedSourceReusesColorsButChangedSourceRecolors() async {
    actor Counter {
      var calls = 0
      func record() { calls += 1 }
    }
    let counter = Counter()
    var diagnostics: [GitSidebarDiagnostic] = []
    let state = GitSidebarSyntaxState()
    let original = file()
    var provider = GitSidebarDiffProvider.unavailable
    provider.diagnose = { _, event in diagnostics.append(event) }
    provider.contextFile = { _, _, _, _ in original }
    provider.syntaxHighlight = { text, _ in
      await counter.record()
      return text.isEmpty ? [] : [NativeSyntaxToken(offset: 0, length: 3, color: "#ff0000")]
    }
    await state.load(file: original, context: context(), provider: provider)
    await state.load(file: original, context: context(), provider: provider)
    let unchangedCalls = await counter.calls
    XCTAssertEqual(diagnostics.map(\.outcome), [.succeeded, .reused])
    XCTAssertTrue(diagnostics.last?.cacheHit == true)
    XCTAssertTrue(diagnostics.allSatisfy { $0.durationMilliseconds >= 0 })
    XCTAssertEqual(unchangedCalls, 2, "A refresh still validates source but need not tokenize it again")
    let changed = file(content: "let changed = 2")
    provider.contextFile = { _, _, _, _ in changed }
    await state.load(file: changed, context: context(), provider: provider)
    let changedCalls = await counter.calls
    XCTAssertEqual(changedCalls, 4)
    XCTAssertNotNil(state.highlights)
  }

  func testRetainsColorsDuringRefreshAndRejectsLateRepositoryResult() async {
    let state = GitSidebarSyntaxState()
    let file = file()
    var immediate = GitSidebarDiffProvider.unavailable
    immediate.contextFile = { _, _, _, count in
      XCTAssertEqual(count, 10_000)
      return file
    }
    immediate.syntaxHighlight = { text, _ in
      text.isEmpty ? [] : [NativeSyntaxToken(offset: 0, length: 3, color: "#ff0000")]
    }
    await state.load(file: file, context: context(), provider: immediate)
    XCTAssertEqual(state.highlights?.tokens(for: file.hunks!)["new"]?.first?.color, "#ff0000")
    let started = expectation(description: "refresh started")
    var pending: CheckedContinuation<DiffFile, Never>?
    var deferred = immediate
    deferred.contextFile = { _, _, _, _ in
      await withCheckedContinuation { pending = $0; started.fulfill() }
    }
    let refresh = Task { await state.load(file: file, context: context(), provider: deferred) }
    await fulfillment(of: [started], timeout: 2)
    XCTAssertNotNil(state.highlights, "A same-source refresh should keep existing colors until replacement")
    var next = immediate
    next.syntaxHighlight = { text, _ in
      text.isEmpty ? [] : [NativeSyntaxToken(offset: 0, length: 3, color: "#00ff00")]
    }
    await state.load(file: file, context: context(root: "/other"), provider: next)
    pending?.resume(returning: file)
    await refresh.value
    XCTAssertEqual(state.highlights?.tokens(for: file.hunks!)["new"]?.first?.color, "#00ff00")
  }

  func testChangedSourceAndCollapseDiscardColors() async {
    let state = GitSidebarSyntaxState()
    let original = file()
    var provider = GitSidebarDiffProvider.unavailable
    provider.syntaxHighlight = { text, _ in
      text.isEmpty ? [] : [NativeSyntaxToken(offset: 0, length: 3, color: "#ff0000")]
    }
    provider.contextFile = { _, _, _, _ in original }
    await state.load(file: original, context: context(), provider: provider)
    XCTAssertNotNil(state.highlights)
    let changed = file(content: "let changed = 2")
    provider.contextFile = { _, _, _, _ in changed }
    await state.load(file: original, context: context(), provider: provider)
    XCTAssertNil(state.highlights)

    let started = expectation(description: "request started")
    var pending: CheckedContinuation<DiffFile, Never>?
    provider.contextFile = { _, _, _, _ in
      await withCheckedContinuation { pending = $0; started.fulfill() }
    }
    let load = Task { await state.load(file: original, context: context(), provider: provider) }
    await fulfillment(of: [started], timeout: 2)
    state.stop()
    pending?.resume(returning: original)
    await load.value
    XCTAssertNil(state.highlights)
  }

  func testReopeningUsesCachedColorsBeforeSourceRevalidation() async {
    actor Counter {
      var calls = 0
      func record() { calls += 1 }
    }
    let counter = Counter()
    let sidebar = GitSidebarDiffState()
    let original = file()
    var provider = GitSidebarDiffProvider.unavailable
    provider.contextFile = { _, _, _, _ in original }
    provider.syntaxHighlight = { text, _ in
      await counter.record()
      return text.isEmpty ? [] : [NativeSyntaxToken(offset: 0, length: 3, color: "#ff0000")]
    }
    let state = sidebar.syntaxState(for: original.displayPath)
    await state.load(file: original, context: context(), provider: provider)
    state.cancel()
    let reopened = sidebar.syntaxState(for: original.displayPath)
    XCTAssertTrue(reopened === state)
    XCTAssertNotNil(reopened.highlights, "Colors must be available before the reopened view starts its task")
    let started = expectation(description: "source revalidation")
    var pending: CheckedContinuation<DiffFile, Error>?
    provider.contextFile = { _, _, _, _ in
      try await withCheckedThrowingContinuation { pending = $0; started.fulfill() }
    }
    let refresh = Task { await reopened.load(file: original, context: context(), provider: provider) }
    await fulfillment(of: [started], timeout: 2)
    XCTAssertNotNil(reopened.highlights)
    pending?.resume(returning: original)
    await refresh.value
    let calls = await counter.calls
    XCTAssertEqual(calls, 2, "Unchanged complete source must reuse both revisions without tokenization")
    sidebar.stop()
    XCTAssertNil(reopened.highlights)
    XCTAssertFalse(sidebar.syntaxState(for: original.displayPath) === state)
  }

  func testFailedRevalidationRetainsColorsAndCancelRejectsLateResult() async {
    let state = GitSidebarSyntaxState()
    let original = file()
    var provider = GitSidebarDiffProvider.unavailable
    provider.contextFile = { _, _, _, _ in original }
    provider.syntaxHighlight = { text, _ in
      text.isEmpty ? [] : [NativeSyntaxToken(offset: 0, length: 3, color: "#ff0000")]
    }
    await state.load(file: original, context: context(), provider: provider)
    provider.contextFile = { _, _, _, _ in throw CocoaError(.fileReadUnknown) }
    await state.load(file: original, context: context(), provider: provider)
    XCTAssertNotNil(state.highlights)
    let started = expectation(description: "pending source")
    var pending: CheckedContinuation<DiffFile, Never>?
    provider.contextFile = { _, _, _, _ in
      await withCheckedContinuation { pending = $0; started.fulfill() }
    }
    let refresh = Task { await state.load(file: original, context: context(), provider: provider) }
    await fulfillment(of: [started], timeout: 2)
    state.cancel()
    pending?.resume(returning: file(content: "changed while closed"))
    await refresh.value
    XCTAssertNotNil(state.highlights, "Cancelled work must not invalidate a completed cache entry")
  }

  func testTokenizingStopsAfterTheLastVisibleLineAndWiderViewsRehighlight() async {
    actor Limits {
      var seen: [Int?] = []
      func record(_ limit: Int?) { seen.append(limit) }
    }
    let limits = Limits()
    let state = GitSidebarSyntaxState()
    let full = editedFile(visible: 17...23)
    var provider = GitSidebarDiffProvider.unavailable
    provider.contextFile = { _, _, _, _ in full.expanded }
    provider.syntaxHighlight = { _, _ in
      await limits.record(NativeSyntaxLineLimit.current)
      return []
    }
    await state.load(file: full.visible, context: context(), provider: provider)
    var seen = await limits.seen
    XCTAssertEqual(seen, [20, 23], "Old side needs the deletion at line 20; new side the context through line 23")

    await state.load(file: full.visible, context: context(), provider: provider)
    seen = await limits.seen
    XCTAssertEqual(seen.count, 2, "Unchanged source and coverage reuses the colors")

    let wider = editedFile(visible: 14...26)
    provider.contextFile = { _, _, _, _ in wider.expanded }
    await state.load(file: wider.visible, context: context(), provider: provider)
    seen = await limits.seen
    XCTAssertEqual(seen.suffix(2), [20, 26], "Revealing more lines must tokenize further than the earlier highlight covered")
  }

  func testLocalTrailingContextExpansionExtendsLineLimitWithoutFlashing() async {
    actor Limits {
      var seen: [Int?] = []
      func record(_ limit: Int?) { seen.append(limit) }
    }
    let limits = Limits()
    let state = GitSidebarSyntaxState()
    let base = editedFile(visible: 17...23)
    let locallyExpanded = editedFile(visible: 17...29).visible
    var provider = GitSidebarDiffProvider.unavailable
    provider.contextFile = { _, _, _, _ in base.expanded }
    provider.syntaxHighlight = { text, _ in
      await limits.record(NativeSyntaxLineLimit.current)
      let limit = NativeSyntaxLineLimit.current ?? Int.max
      var tokens: [NativeSyntaxToken] = []
      var offset = 0
      for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
        if index + 1 <= limit, line.count >= 3 {
          tokens.append(NativeSyntaxToken(offset: offset, length: 3, color: "#ff0000"))
        }
        offset += line.utf16.count + 1
      }
      return tokens
    }
    await state.load(file: base.visible, displayedFile: base.visible, context: context(), provider: provider)
    XCTAssertEqual(state.highlights?.tokens(for: locallyExpanded.hunks!)["c28"] ?? [], [])

    // Expanding trailing context keeps `file` identical while `displayedFile` grows past line 23.
    XCTAssertNotEqual(
      GitSidebarSyntaxRequest(file: base.visible, displayedFile: base.visible, context: context()),
      GitSidebarSyntaxRequest(file: base.visible, displayedFile: locallyExpanded, context: context()))
    await state.load(file: base.visible, displayedFile: locallyExpanded, context: context(), provider: provider)
    let seen = await limits.seen
    XCTAssertEqual(seen, [20, 23, 20, 29])
    XCTAssertEqual(state.highlights?.tokens(for: locallyExpanded.hunks!)["c28"]?.first?.color, "#ff0000")
  }

  /// A 30-line file whose line 20 changed, with the hunk showing `visible` old/new line numbers.
  private func editedFile(visible: ClosedRange<Int>) -> (visible: DiffFile, expanded: DiffFile) {
    func lines(_ range: ClosedRange<Int>) -> [DiffLine] {
      range.flatMap { number -> [DiffLine] in
        guard number == 20 else {
          return [DiffLine(lineID: "c\(number)", kind: .context, oldLineNumber: number, newLineNumber: number,
            content: "let line\(number) = \(number)")]
        }
        return [
          DiffLine(lineID: "old", kind: .deletion, oldLineNumber: 20, newLineNumber: nil, content: "let line20 = 0"),
          DiffLine(lineID: "new", kind: .addition, oldLineNumber: nil, newLineNumber: 20, content: "let line20 = 1"),
        ]
      }
    }
    func file(_ range: ClosedRange<Int>) -> DiffFile {
      let hunkRange = DiffRange(start: range.lowerBound, count: range.count)
      return DiffFile(fileID: "f", displayPath: "file.swift", oldDisplayPath: nil, status: .modified,
        stats: DiffStats(additions: 1, deletions: 1), language: "swift", isBinary: false, isGenerated: false,
        sizeClass: .renderable, sizeReasons: [], hunks: [DiffHunk(hunkID: "h", header: "", oldRange: hunkRange,
          newRange: hunkRange, lines: lines(range))], fallback: nil, lane: .unstaged)
    }
    return (file(visible), file(1...30))
  }

  private func file(content: String = "let value = 1") -> DiffFile {
    DiffFile(fileID: "f", displayPath: "file.swift", oldDisplayPath: nil, status: .added,
      stats: DiffStats(additions: 1, deletions: 0), language: "swift", isBinary: false, isGenerated: false,
      sizeClass: .renderable, sizeReasons: [], hunks: [DiffHunk(hunkID: "h", header: "",
        oldRange: DiffRange(start: 0, count: 0), newRange: DiffRange(start: 1, count: 1), lines: [
          DiffLine(lineID: "new", kind: .addition, oldLineNumber: nil, newLineNumber: 1, content: content)
        ])], fallback: nil, lane: .unstaged)
  }

  private func context(
    root: String = "/test", pane: PaneContentID = "pane", generation: Int = 1,
    resolvedAt: Date = Date(timeIntervalSince1970: 1), contentChanges: GitContentChangeLog? = nil
  ) -> GitFocusedRepoContext {
    GitFocusedRepoContext(workspaceID: "workspace", workspaceTabID: "tab", sourcePaneContentID: pane,
      sourcePaneTitle: "Terminal", sourcePaneIndex: 0, localCWD: root, cwdSource: .shellReported,
      terminalProviderGeneration: 1, repositoryID: GitRepositoryID(root: root), repoRoot: root,
      pathKind: .directory, snapshot: nil, resolvedAt: resolvedAt,
      requestID: GitRequestID("request"), contextGeneration: generation, contentChanges: contentChanges)
  }
}
