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

  @Test func handledFilePathsSkipTheExternalOpener() {
    let (adapter, recorder) = makeAdapter()
    adapter.openPathHandler = { pane, text in
      recorder.opened.append((pane, text))
      return true
    }
    adapter.openTerminalLink("src/a.swift:42", in: pane, ghosttyFile: false)
    #expect(recorder.opened.map(\.1) == ["src/a.swift:42"])
    #expect(recorder.opened.map(\.0) == [pane])
    #expect(recorder.external.isEmpty)
  }

  @Test func unhandledFilePathsFallBackToTheExternalOpener() {
    let (adapter, recorder) = makeAdapter()
    adapter.openPathHandler = { _, _ in false }
    adapter.openTerminalLink("/tmp/dir", in: pane, ghosttyFile: false)
    #expect(recorder.external.map(\.0) == ["/tmp/dir"])
    #expect(recorder.external.map(\.1) == [false])
  }

  @Test func filePathsWithoutAHandlerFallBackToTheExternalOpener() {
    let (adapter, recorder) = makeAdapter()
    adapter.openTerminalLink("/tmp/a.txt", in: pane, ghosttyFile: false)
    #expect(recorder.external.map(\.0) == ["/tmp/a.txt"])
  }

  @Test func urlsKeepTheExternalOpener() {
    let (adapter, recorder) = makeAdapter()
    adapter.openPathHandler = { _, _ in
      recorder.opened.append((PaneContentID("unexpected"), ""))
      return true
    }
    for url in ["https://example.com/a", "mailto:a@b.c", "file://other-host/x"] {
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

  @Test func registryBindsAndClearsTheHandler() {
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath)
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    var seen: [String] = []
    registry.bindOpenPathHandler { _, text in
      seen.append(text)
      return true
    }
    #expect(adapter.openPathHandler?(pane, "a.txt") == true)
    #expect(seen == ["a.txt"])
    registry.bindOpenPathHandler(nil)
    #expect(adapter.openPathHandler == nil)
  }

  @MainActor
  private final class Recorder {
    var opened: [(PaneContentID, String)] = []
    var external: [(String, Bool)] = []
  }
}
