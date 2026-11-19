import AppKit
import IbudoCore

public typealias FilePreviewSyntaxHighlighter =
  @Sendable (String, String) async throws -> [NativeSyntaxToken]

@MainActor
final class FilePreviewSyntaxController {
  private struct Request: Equatable {
    let source: String
    let path: String

    // Token offsets are UTF-16, so canonically equivalent sources still need a new highlight.
    static func == (lhs: Request, rhs: Request) -> Bool {
      lhs.path == rhs.path && lhs.source.hasSameUTF8(as: rhs.source)
    }
  }

  private let drawing = NativeSyntaxDrawing()
  private weak var textView: NSTextView?
  private var request: Request?
  private var generation = UUID()
  private(set) var task: Task<Void, Never>?

  deinit {
    task?.cancel()
  }

  func update(
    textView: NSTextView,
    source: String,
    filePath: String?,
    highlight: FilePreviewSyntaxHighlighter?
  ) {
    self.textView = textView
    textView.layoutManager?.delegate = drawing
    guard let highlight, let filePath else {
      stop()
      return
    }
    let next = Request(source: source, path: filePath)
    guard request != next else { return }
    stop()
    request = next
    let current = generation
    let path = filePath as NSString
    let language = (path.pathExtension.isEmpty ? path.lastPathComponent : path.pathExtension)
      .lowercased()
    task = Task { [weak self] in
      do {
        let tokens = try await highlight(source, language)
        try Task.checkCancellation()
        guard let self, self.generation == current else { return }
        let length = source.utf16.count
        let ranges = tokens.compactMap { token -> (NSRange, String)? in
          guard token.offset >= 0, token.length > 0, token.offset <= length - token.length else {
            return nil
          }
          return (NSRange(location: token.offset, length: token.length), token.color)
        }
        self.drawing.update(ranges, textLength: length)
        self.invalidateDisplay()
      } catch {
        // Highlighting is optional; the source remains readable after failure or cancellation.
      }
    }
  }

  func stop() {
    task?.cancel()
    task = nil
    generation = UUID()
    request = nil
    drawing.update([], textLength: 0)
    invalidateDisplay()
  }

  private func invalidateDisplay() {
    guard let textView else { return }
    textView.layoutManager?.invalidateDisplay(
      forCharacterRange: NSRange(location: 0, length: (textView.string as NSString).length))
    textView.needsDisplay = true
  }
}
