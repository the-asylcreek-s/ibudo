import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@MainActor
struct TerminalLinkRoutingSwiftPMTests {
  private let pane = PaneContentID("link-pane")

  private func makeAdapter() -> (GhosttyTerminalRuntimeAdapter, Recorder) {
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath)
    let recorder = Recorder()
    adapter.openExternalURL = { text, ghosttyFile in recorder.external.append((text, ghosttyFile)) }
    return (adapter, recorder)
  }

  /// The handler runs in a task the click starts.
  private func settle(_ done: () -> Bool) async {
    for _ in 0..<1_000 where !done() { await Task.yield() }
  }

  @Test func handledFilePathsSkipTheExternalOpener() async {
    let (adapter, recorder) = makeAdapter()
    adapter.openPathHandler = { pane, text in
      recorder.opened.append((pane, text))
      return true
    }
    adapter.openTerminalLink("src/a.swift:42", in: pane, ghosttyFile: false)
    await settle { !recorder.opened.isEmpty }
    for _ in 0..<20 { await Task.yield() }
    #expect(recorder.opened.map(\.1) == ["src/a.swift:42"])
    #expect(recorder.opened.map(\.0) == [pane])
    #expect(recorder.external.isEmpty)
  }

  @Test func unhandledFilePathsFallBackToTheExternalOpener() async {
    let (adapter, recorder) = makeAdapter()
    adapter.openPathHandler = { _, _ in false }
    adapter.openTerminalLink("/tmp/dir", in: pane, ghosttyFile: false)
    await settle { !recorder.external.isEmpty }
    #expect(recorder.external.map(\.0) == ["/tmp/dir"])
    #expect(recorder.external.map(\.1) == [false])
  }

  @Test func unhandledFilePathsFallBackThroughTheURLRewrite() async {
    let (adapter, recorder) = makeAdapter()
    adapter.openPathHandler = { _, _ in false }
    adapter.openURLRewriteHandler = { _, text in "rewritten:" + text }
    adapter.openTerminalLink("/tmp/dir", in: pane, ghosttyFile: false)
    await settle { !recorder.external.isEmpty }
    #expect(recorder.external.map(\.0) == ["rewritten:/tmp/dir"])
  }

  @Test func aRewriteToNilOpensNothing() async {
    let (adapter, recorder) = makeAdapter()
    var asked: [String] = []
    adapter.openPathHandler = { _, _ in false }
    adapter.openURLRewriteHandler = { _, text in
      asked.append(text)
      return nil
    }
    adapter.openTerminalLink("http://localhost:3000/", in: pane, ghosttyFile: false)
    adapter.openTerminalLink("/tmp/dir", in: pane, ghosttyFile: false)
    await settle { asked.count == 2 }
    #expect(asked == ["http://localhost:3000/", "/tmp/dir"])
    #expect(recorder.external.isEmpty)
  }

  @Test func urlsKeepTheExternalOpener() {
    let (adapter, recorder) = makeAdapter()
    adapter.openPathHandler = { _, _ in
      recorder.opened.append((PaneContentID("unexpected"), ""))
      return true
    }
    for url in ["https://example.com/a", "mailto:a@b.c", "tel:5551234"] {
      adapter.openTerminalLink(url, in: pane, ghosttyFile: false)
    }
    #expect(recorder.opened.isEmpty)
    #expect(recorder.external.count == 3)
  }

  @Test func filesGhosttyWroteKeepTheExternalOpener() {
    let (adapter, recorder) = makeAdapter()
    adapter.openPathHandler = { _, _ in
      recorder.opened.append((PaneContentID("unexpected"), ""))
      return true
    }
    adapter.openTerminalLink("/tmp/screen.txt", in: pane, ghosttyFile: true)
    #expect(recorder.opened.isEmpty)
    #expect(recorder.external.map(\.1) == [true])
  }

  @MainActor
  private final class Recorder {
    var opened: [(PaneContentID, String)] = []
    var external: [(String, Bool)] = []
  }
}
