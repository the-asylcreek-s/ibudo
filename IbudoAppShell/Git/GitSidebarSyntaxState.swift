import Foundation
import IbudoCore
import Observation

struct GitSidebarSyntaxRequest: Equatable {
  let file: DiffFile
  /// Highest old/new line number currently shown (including any locally expanded context).
  let neededOldLines: Int
  let neededNewLines: Int
  let presentation: GitSidebarDiffPresentationIdentity
  /// Nil for a local target, which is the folder whichever pane shows it.
  let source: PaneContentID?
  let generation: Int
  /// Moves when a watcher names this file as changed, so same-size edits colour again; a refresh
  /// that left the file alone does not.
  let contentVersion: Int
  /// Native providers reject reads for any other request, so a load they rejected must rerun under the next one.
  let requestID: GitRequestID
  /// Colours from another syntax theme are stale even for the same source.
  let syntaxRevision: Int

  @MainActor
  init(file: DiffFile, displayedFile: DiffFile? = nil, context: GitFocusedRepoContext) {
    self.file = file
    let needed = GitSidebarSyntaxState.neededLines(in: displayedFile ?? file)
    neededOldLines = needed.old
    neededNewLines = needed.new
    let revision = GitSidebarDiffRevision(context)
    presentation = revision.presentation
    source = revision.source
    generation = revision.generation
    contentVersion = context.contentChanges?.lastChange(of: file.displayPath) ?? 0
    requestID = context.requestID
    syntaxRevision = ThemeState.shared.syntaxRevision
  }
}

@MainActor @Observable
final class GitSidebarSyntaxState {
  private(set) var highlights: DiffSyntaxHighlights?
  private var request: GitSidebarSyntaxRequest?
  private var generation = UUID()
  private var highlightedSource: DiffSyntaxSource?
  private var highlightedLanguage: String?
  private var highlightedSyntaxRevision: Int?
  private var highlightedNeededLines: (old: Int, new: Int)?
  private var hasReportedFailure = false

  /// The last old/new source line the visible hunks read colors for (see `DiffSyntaxHighlights.tokens(for:)`).
  static func neededLines(in file: DiffFile) -> (old: Int, new: Int) {
    var old = 0
    var new = 0
    for line in file.hunks?.flatMap(\.lines) ?? [] {
      switch line.kind {
      case .deletion: old = max(old, line.oldLineNumber ?? 0)
      case .context, .addition: new = max(new, line.newLineNumber ?? 0)
      case .noNewline: break
      }
    }
    return (old, new)
  }

  func load(
    file: DiffFile, displayedFile: DiffFile? = nil, context: GitFocusedRepoContext,
    provider: GitSidebarDiffProvider
  ) async {
    let next = GitSidebarSyntaxRequest(file: file, displayedFile: displayedFile, context: context)
    if request?.file != file || request?.presentation != next.presentation
      || request?.syntaxRevision != next.syntaxRevision
    {
      highlights = nil
      highlightedSource = nil
      highlightedNeededLines = nil
      hasReportedFailure = false
    }
    request = next
    generation = UUID()
    let current = generation
    guard let path = RepositoryRelativePath(rawValue: file.displayPath), !file.isBinary, file.fallback == nil else { return }
    var diagnostic = GitSidebarDiagnostic(.syntax, lane: file.lane, path: file.displayPath)
    guard let expand = provider.contextFile, let highlight = provider.syntaxHighlight else {
      diagnostic.reason = "syntax_provider_unavailable"
      provider.diagnose(context, diagnostic)
      return
    }
    diagnostic.retainedStaleData = highlights != nil
    defer { provider.diagnose(context, diagnostic) }
    // Only lines the displayed diff shows (including expanded gaps) need colors, so tokenizing stops right after the last one.
    let needed = (old: next.neededOldLines, new: next.neededNewLines)
    func measuredHighlight(
      _ side: String, _ text: String, _ language: String, lines: Int
    ) async throws -> [NativeSyntaxToken] {
      let recorder = NativeSyntaxTimingRecorder()
      let started = ContinuousClock.now
      defer {
        diagnostic.syntaxSides.append(.init(
          name: side, lines: text.utf8.lazy.filter { $0 == UInt8(ascii: "\n") }.count + 1,
          totalMilliseconds: GitSidebarDiagnostic.milliseconds(since: started), timing: recorder.timing))
      }
      return try await NativeSyntaxTimingRecorder.$current.withValue(recorder) {
        try await NativeSyntaxLineLimit.$current.withValue(lines) {
          try await highlight(text, language)
        }
      }
    }
    do {
      // Fetch context without revealing it. Missing source prefixes must never be guessed by the tokenizer.
      let fetchStarted = ContinuousClock.now
      let expanded = try await expand(context, path, file.lane ?? .unstaged, 10_000)
      diagnostic.fetchMilliseconds = GitSidebarDiagnostic.milliseconds(since: fetchStarted)
      try Task.checkCancellation()
      guard generation == current, ThemeState.shared.syntaxRevision == next.syntaxRevision else {
        diagnostic.outcome = .stale
        return
      }
      let source = try DiffSyntaxSource(visible: file, expanded: expanded)
      let language = file.language ?? (file.displayPath as NSString).lastPathComponent
      let covered = highlightedNeededLines.map { $0.old >= needed.old && $0.new >= needed.new } ?? false
      if highlights != nil, covered, highlightedSource == source, highlightedLanguage == language,
        highlightedSyntaxRevision == next.syntaxRevision
      {
        diagnostic.outcome = .reused
        diagnostic.cacheHit = true
        hasReportedFailure = false
        return
      }
      // Keep existing colors while extending coverage on an unchanged source; clear them when the source changed.
      if highlightedSource != source || highlightedLanguage != language
        || highlightedSyntaxRevision != next.syntaxRevision
      {
        highlights = nil
        highlightedSource = nil
        highlightedNeededLines = nil
      }
      let old = try await measuredHighlight("old", source.oldText, language, lines: needed.old)
      try Task.checkCancellation()
      let new = try await measuredHighlight("new", source.newText, language, lines: needed.new)
      try Task.checkCancellation()
      guard generation == current, ThemeState.shared.syntaxRevision == next.syntaxRevision else {
        diagnostic.outcome = .stale
        return
      }
      highlights = source.highlights(old: old, new: new)
      highlightedSource = source
      highlightedLanguage = language
      highlightedSyntaxRevision = next.syntaxRevision
      highlightedNeededLines = needed
      diagnostic.outcome = .succeeded
      hasReportedFailure = false
      diagnostic.count = old.count + new.count
    } catch {
      // The error type only; descriptions can carry source paths.
      diagnostic.reason = String(describing: type(of: error))
      guard !Task.isCancelled, !(error is CancellationError), generation == current else {
        diagnostic.outcome = Task.isCancelled || error is CancellationError ? .cancelled : .stale
        return
      }
      diagnostic.outcome = error is DiffContextExpansion.Failure ? .fallback : .failed
      diagnostic.needsAttention = diagnostic.outcome == .failed && !hasReportedFailure
      hasReportedFailure = diagnostic.outcome == .failed
      if error is DiffContextExpansion.Failure {
        highlights = nil
        highlightedSource = nil
        highlightedNeededLines = nil
      }
    }
  }

  func cancel() {
    generation = UUID()
  }

  func stop() {
    cancel()
    highlights = nil
    request = nil
    hasReportedFailure = false
    highlightedSource = nil
    highlightedLanguage = nil
    highlightedSyntaxRevision = nil
    highlightedNeededLines = nil
  }
}
