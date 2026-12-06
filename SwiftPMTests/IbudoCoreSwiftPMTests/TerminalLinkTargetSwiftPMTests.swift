import IbudoCore
import Testing

@Suite("TerminalLinkTarget")
struct TerminalLinkTargetSwiftPMTests {
  @Test(
    arguments: [
      ("src/foo.swift", "src/foo.swift", nil, nil),
      ("./foo.swift", "./foo.swift", nil, nil),
      ("../foo.swift", "../foo.swift", nil, nil),
      ("/abs/foo.swift", "/abs/foo.swift", nil, nil),
      ("~/foo.swift", "~/foo.swift", nil, nil),
      ("src/foo.swift:42", "src/foo.swift", 42, nil),
      ("/abs/foo.swift:42:7", "/abs/foo.swift", 42, 7),
      ("foo.swift:42", "foo.swift", 42, nil),
      ("src/foo.swift:", "src/foo.swift:", nil, nil),
      ("src/foo.swift:0", "src/foo.swift:0", nil, nil),
      ("src/foo.swift:a:3", "src/foo.swift:a", 3, nil),
      ("a:1:2:3", "a:1", 2, 3),
    ])
  func parsesFilePaths(text: String, path: String, line: Int?, column: Int?) {
    #expect(TerminalLinkTarget(text) == .file(path: path, line: line, column: column))
  }

  @Test(
    arguments: [
      ("file:///tmp/a%20b.txt", "/tmp/a b.txt", nil),
      ("file:/tmp/a.txt", "/tmp/a.txt", nil),
      ("FILE:///tmp/a.txt", "/tmp/a.txt", nil),
      ("file://localhost/tmp/a.txt", "/tmp/a.txt", nil),
      // `ls --hyperlink` and ripgrep print the machine's own hostname.
      ("file://some-host.local/tmp/a.txt", "/tmp/a.txt", nil),
      ("file:///tmp/a.txt:42", "/tmp/a.txt", 42),
    ])
  func fileURLsAreFilesOnThePanesHost(text: String, path: String, line: Int?) {
    #expect(TerminalLinkTarget(text) == .file(path: path, line: line, column: nil))
  }

  @Test(arguments: ["file:", "file://host", "file:relative.txt"])
  func fileURLsWithoutAnAbsolutePathAreExternal(text: String) {
    #expect(TerminalLinkTarget(text) == .external(text))
  }

  @Test(
    arguments: [
      "http://example.com/a", "https://example.com:8080/a", "HTTPS://example.com", "ftp://host/x",
      "git://host/x", "ssh://host/x", "ipfs://cid", "ipns://name", "gemini://host", "gopher://host",
      "mailto:a@b.c", "MAILTO:a@b.c", "ssh:host", "tel:5551234", "magnet:?xt=urn:btih:abc",
      "news:comp.lang.swift",
    ])
  func urlsAreExternal(text: String) {
    #expect(TerminalLinkTarget(text) == .external(text))
  }

  @Test
  func nameColonNumberStaysAFile() {
    #expect(TerminalLinkTarget("foo:42") == .file(path: "foo", line: 42, column: nil))
    #expect(TerminalLinkTarget("tel.txt:7") == .file(path: "tel.txt", line: 7, column: nil))
  }

  @Test(arguments: ["", "a\u{7}b", ":42"])
  func rejectsUnusableText(text: String) {
    #expect(TerminalLinkTarget(text) == nil)
  }
}
