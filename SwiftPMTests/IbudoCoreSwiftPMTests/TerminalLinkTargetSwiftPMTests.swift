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

@Suite("TerminalLinkPath")
struct TerminalLinkPathSwiftPMTests {
  @Test
  func absolutePathsAreNormalised() {
    #expect(TerminalLinkPath.resolve("/a/./b/../c//d/", cwd: nil, home: nil) == "/a/c/d")
    #expect(TerminalLinkPath.resolve("/../a", cwd: nil, home: nil) == "/a")
  }

  @Test
  func relativePathsJoinTheCWD() {
    #expect(TerminalLinkPath.resolve("src/a.swift", cwd: "/p", home: nil) == "/p/src/a.swift")
    #expect(TerminalLinkPath.resolve("./a.swift", cwd: "/p/q", home: nil) == "/p/q/a.swift")
    #expect(TerminalLinkPath.resolve("../a.swift", cwd: "/p/q", home: nil) == "/p/a.swift")
  }

  @Test
  func relativePathsNeedAnAbsoluteCWD() {
    #expect(TerminalLinkPath.resolve("a.swift", cwd: nil, home: nil) == nil)
    #expect(TerminalLinkPath.resolve("a.swift", cwd: "p", home: nil) == nil)
  }

  @Test
  func tildeExpandsOnlyWithAHome() {
    #expect(TerminalLinkPath.resolve("~/a", cwd: "/p", home: "/Users/me") == "/Users/me/a")
    #expect(TerminalLinkPath.resolve("~", cwd: "/p", home: "/Users/me") == "/Users/me")
    #expect(TerminalLinkPath.resolve("~/a", cwd: "/p", home: nil) == nil)
    #expect(TerminalLinkPath.resolve("~other/a", cwd: "/p", home: "/Users/me") == nil)
  }

  @Test
  func variablesStayUnresolved() {
    #expect(TerminalLinkPath.resolve("$HOME/a", cwd: "/p", home: "/Users/me") == nil)
  }

  @Test
  func resolvedPathsAreValidRemotePaths() throws {
    let path = try #require(TerminalLinkPath.resolve("../x/./y.txt", cwd: "/a/b", home: nil))
    #expect((try? SSHRemoteFilesRequest(method: .stat, root: "/a", path: path)) != nil)
  }

  @Test
  func rootIsTheCWDWhenItContainsTheFile() {
    #expect(TerminalLinkPath.root(for: "/p/src/a.swift", cwd: "/p") == "/p")
    #expect(TerminalLinkPath.root(for: "/p/a.swift", cwd: "/p/") == "/p")
    #expect(TerminalLinkPath.root(for: "/a.swift", cwd: "/") == "/")
  }

  @Test
  func rootIsTheFilesFolderOtherwise() {
    #expect(TerminalLinkPath.root(for: "/other/a.swift", cwd: "/p") == "/other")
    #expect(TerminalLinkPath.root(for: "/pq/a.swift", cwd: "/p") == "/pq")
    #expect(TerminalLinkPath.root(for: "/p", cwd: "/p") == "/")
    #expect(TerminalLinkPath.root(for: "/p/a.swift", cwd: nil) == "/p")
  }
}
