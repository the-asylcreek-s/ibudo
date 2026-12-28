import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore
import XCTest

@MainActor
extension RuntimeLaunchBootstrapBrowserTests {
  func testGitHubSystemBrowserHandoffUsesTypedSourceAndDisposition() throws {
    let repositoryID = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repo")
    let url = try XCTUnwrap(URL(string: "https://github.com/owner/repo/pull/42?view=1#diff"))
    var requests: [BrowserExternalOpenRequest] = []
    let handoff = GitHubBrowserHandoff(
      destination: .systemBrowser,
      externalOpen: {
        requests.append($0)
        return .accepted
      },
      embeddedOpen: { _, _ in false })

    XCTAssertEqual(
      handoff.open(url: url, repositoryID: repositoryID, workspaceTabID: "tab-1"),
      .succeeded)
    XCTAssertEqual(
      requests,
      [
        BrowserExternalOpenRequest(
          url: url, source: .action("github.open_pull_request"), disposition: .systemBrowser)
      ])
  }

  func testGitHubEmbeddedBrowserHandoffUsesCapturedTab() throws {
    let repositoryID = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repo")
    let url = try XCTUnwrap(URL(string: "https://github.com/owner/repo/pull/42"))
    var opened: [(URL, WorkspaceTabID)] = []
    let handoff = GitHubBrowserHandoff(
      destination: .embeddedBrowser,
      externalOpen: { _ in .declined },
      embeddedOpen: {
        opened.append(($0, $1))
        return true
      })

    XCTAssertEqual(
      handoff.open(url: url, repositoryID: repositoryID, workspaceTabID: "captured-tab"),
      .succeeded)
    XCTAssertEqual(opened.map(\.0), [url])
    XCTAssertEqual(opened.map(\.1), ["captured-tab"])
  }

  func testGitHubExplicitDestinationOverridesConfiguredDestinationWithoutFallback() throws {
    let repositoryID = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repo")
    let url = try XCTUnwrap(URL(string: "https://github.com/owner/repo/pull/42"))
    var externalOpens = 0
    var embeddedOpens = 0
    let handoff = GitHubBrowserHandoff(
      destination: .systemBrowser,
      externalOpen: { _ in
        externalOpens += 1
        return .accepted
      },
      embeddedOpen: { _, _ in
        embeddedOpens += 1
        return true
      })

    XCTAssertEqual(
      handoff.open(
        url: url, repositoryID: repositoryID, workspaceTabID: "tab-1",
        destination: .embeddedBrowser),
      .succeeded)
    XCTAssertEqual(externalOpens, 0)
    XCTAssertEqual(embeddedOpens, 1)
  }

  func testGitHubCheckLinksOpenOnAnyWebHostWherePullRequestsOpen() throws {
    let url = try XCTUnwrap(URL(string: "https://ci.example.com/run/1"))
    for destination in [WebLinkDestination.systemBrowser, .embeddedBrowser] {
      var external: [URL] = []
      var embedded: [URL] = []
      let handoff = GitHubBrowserHandoff(
        destination: destination,
        externalOpen: {
          external.append($0.url)
          return .accepted
        },
        embeddedOpen: { url, _ in
          embedded.append(url)
          return true
        })

      XCTAssertEqual(handoff.openCheckLink(url, workspaceTabID: "tab-1"), .succeeded)
      XCTAssertEqual(external, destination == .systemBrowser ? [url] : [])
      XCTAssertEqual(embedded, destination == .embeddedBrowser ? [url] : [])
      XCTAssertEqual(
        handoff.openCheckLink(
          try XCTUnwrap(URL(string: "file:///etc/hosts")), workspaceTabID: "tab-1"),
        .unavailable(GitHubBrowserHandoff.invalidURL()))
      XCTAssertEqual(external.count + embedded.count, 1)
    }
  }

  func testGitHubCopyWritesValidatedAbsoluteURLAndReportsPasteboardFailure() throws {
    let repositoryID = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repo")
    let url = try XCTUnwrap(URL(string: "https://github.com/owner/repo/pull/42?view=1#diff"))
    let handoff = GitHubBrowserHandoff(
      destination: .systemBrowser, externalOpen: { _ in .accepted },
      embeddedOpen: { _, _ in true })
    let pasteboard = GitHubPasteboardProbe(result: true)

    XCTAssertEqual(
      handoff.copy(
        url: url, repositoryID: repositoryID,
        copyToPasteboard: pasteboard.copy),
      .succeeded)
    XCTAssertEqual(pasteboard.values, [url.absoluteString])
    XCTAssertEqual(
      handoff.copy(url: url, repositoryID: repositoryID, copyToPasteboard: { _ in false }),
      .failed(GitHubBrowserHandoff.copyFailed()))
  }

  func testGitHubCopyRejectsInvalidHostBeforePasteboardWrite() throws {
    let repositoryID = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repo")
    let url = try XCTUnwrap(URL(string: "https://github.com.evil.test/owner/repo/pull/42"))
    let handoff = GitHubBrowserHandoff(
      destination: .systemBrowser, externalOpen: { _ in .accepted },
      embeddedOpen: { _, _ in true })
    let pasteboard = GitHubPasteboardProbe(result: true)

    XCTAssertEqual(
      handoff.copy(
        url: url, repositoryID: repositoryID,
        copyToPasteboard: pasteboard.copy),
      .unavailable(GitHubBrowserHandoff.invalidURL()))
    XCTAssertTrue(pasteboard.values.isEmpty)
  }

  func testGitHubBrowserHandoffRejectsWrongSchemeAndExactHost() throws {
    let repositoryID = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repo")
    var opens = 0
    let handoff = GitHubBrowserHandoff(
      destination: .systemBrowser,
      externalOpen: { _ in
        opens += 1
        return .accepted
      },
      embeddedOpen: { _, _ in
        opens += 1
        return true
      })

    for string in [
      "httpx://github.com/owner/repo/pull/42",
      "https://github.com.evil.test/owner/repo/pull/42",
      "https://gist.github.com/owner/repo/pull/42",
    ] {
      let url = try XCTUnwrap(URL(string: string))
      XCTAssertEqual(
        handoff.open(url: url, repositoryID: repositoryID, workspaceTabID: "tab-1"),
        .unavailable(GitHubBrowserHandoff.invalidURL()))
    }
    XCTAssertEqual(opens, 0)
  }

  func testGitHubBrowserDiagnosticsStripQueryAndFragment() throws {
    let url = try XCTUnwrap(URL(string: "https://github.com/owner/repo/pull/42?token=secret#diff"))

    XCTAssertEqual(
      GitHubBrowserHandoff.diagnosticURL(url)?.absoluteString,
      "https://github.com/owner/repo/pull/42")
  }

  func testGitHubBrowserDeclineRemainsVisible() throws {
    let repositoryID = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repo")
    let url = try XCTUnwrap(URL(string: "https://github.com/owner/repo/pull/42"))
    let handoff = GitHubBrowserHandoff(
      destination: .systemBrowser,
      externalOpen: { _ in .declined },
      embeddedOpen: { _, _ in false })

    XCTAssertEqual(
      handoff.open(url: url, repositoryID: repositoryID, workspaceTabID: "tab-1"),
      .failed(GitHubBrowserHandoff.openDeclined()))
  }
}

private final class GitHubPasteboardProbe: @unchecked Sendable {
  private let result: Bool
  private(set) var values: [String] = []

  init(result: Bool) {
    self.result = result
  }

  func copy(_ value: String) -> Bool {
    values.append(value)
    return result
  }
}
