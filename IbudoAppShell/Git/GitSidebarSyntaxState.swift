import Foundation
import IbudoCore
import Observation

struct GitSidebarSyntaxRequest: Equatable {
  let file: DiffFile
  let revision: GitSidebarDiffRevision
}

@MainActor @Observable
final class GitSidebarSyntaxState {
  private(set) var highlights: DiffSyntaxHighlights?
  private var request: GitSidebarSyntaxRequest?
  private var generation = UUID()
  private var highlightedSource: DiffSyntaxSource?
  private var highlightedLanguage: String?
  private var hasReportedFailure = false

  func load(file: DiffFile, context: GitFocusedRepoContext, provider: GitSidebarDiffProvider) async {
    let next = GitSidebarSyntaxRequest(file: file, revision: GitSidebarDiffRevision(context))
    if request?.file != file || request?.revision.repositoryID != next.revision.repositoryID
      || request?.revision.source != next.revision.source || request?.revision.generation != next.revision.generation {
      highlights = nil
      highlightedSource = nil
      hasReportedFailure = false
    }
    request = next
    generation = UUID()
    let current = generation
    guard let expand = provider.contextFile, let highlight = provider.syntaxHighlight,
      let path = RepositoryRelativePath(rawValue: file.displayPath), !file.isBinary, file.fallback == nil else { return }
    var diagnostic = GitSidebarDiagnostic(.syntax, mode: file.lane ?? .unstaged, path: file.displayPath)
    diagnostic.retainedStaleData = highlights != nil
    defer { provider.diagnose(context, diagnostic) }
    do {
      // Fetch context without revealing it. Missing source prefixes must never be guessed by the tokenizer.
      let expanded = try await expand(context, path, file.lane ?? .unstaged, 10_000)
      try Task.checkCancellation()
      guard generation == current else { diagnostic.outcome = .stale; return }
      let source = try DiffSyntaxSource(visible: file, expanded: expanded)
      let language = file.language ?? (file.displayPath as NSString).lastPathComponent
      if highlights != nil, highlightedSource == source, highlightedLanguage == language {
        diagnostic.outcome = .reused
        diagnostic.cacheHit = true
        hasReportedFailure = false
        return
      }
      // Colors are reusable only while the complete source remains unchanged.
      highlights = nil
      highlightedSource = nil
      let old = try await highlight(source.oldText, language)
      try Task.checkCancellation()
      let new = try await highlight(source.newText, language)
      try Task.checkCancellation()
      guard generation == current else { diagnostic.outcome = .stale; return }
      highlights = source.highlights(old: old, new: new)
      highlightedSource = source
      highlightedLanguage = language
      diagnostic.outcome = .succeeded
      hasReportedFailure = false
      diagnostic.count = old.count + new.count
    } catch {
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
  }
}
