import Foundation
import IbudoCore
import Testing

/// The Diff pane contexts the app sends in `diff.open`, as the server's tests read them from
/// TerminalServer/testdata/diff. A change to how `DiffPaneContext` encodes fails here, so the
/// fixtures and the server's reuse key stay in step with the app.
@Suite("DiffPaneContextWire")
struct DiffPaneContextWireSwiftPMTests {
  private static let launchIdentity = """
    {"kind":"profile","profileID":"9AE01BE0-9527-4A9C-A1B1-EA9895319DE3","profileRevision":1,\
    "snapshot":{"address":"owner.example","authenticationMode":"agent_or_default",\
    "identityFileReferences":[],"supportedOptions":{"setEnv":[]}}}
    """

  @Test
  func fixturesAreWhatTheAppEncodes() throws {
    let ssh = try JSONDecoder().decode(
      SSHPaneLaunchIdentity.self, from: Data(Self.launchIdentity.utf8))
    let commit = try GitObjectID(String(repeating: "11", count: 20))
    let stash = try GitObjectID(String(repeating: "ab", count: 20))
    func local(_ source: CapturedDiffSource, file: String? = nil) -> DiffPaneContext {
      DiffPaneContext(
        repoRoot: "/work", repositoryID: GitRepositoryID(serverCanonicalRoot: "/work"),
        sourceWorkspaceID: "ws", sourceWorkspaceTabID: "t1", sourcePaneContentID: "p1",
        selectedFile: file, capturedSource: source)
    }
    let cases: [(String, DiffPaneContext)] = [
      ("uncommitted", local(.uncommitted, file: "main.go")),
      ("commit", local(.commit(objectID: commit))),
      ("stash", local(.stash(ref: "stash@{0}", objectID: stash))),
      ("branch", local(.branch(GitBranchScopeRefs(base: "refs/heads/feature")))),
      (
        "stash-ssh",
        DiffPaneContext(
          repoRoot: "/srv/app",
          repositoryID: GitRepositoryID(root: "/srv/app", endpoint: .ssh(ssh)),
          sourceWorkspaceID: "ws", sourceWorkspaceTabID: "t2", sourcePaneContentID: "ssh1",
          capturedSource: .stash(ref: "stash@{1}", objectID: stash))
      ),
    ]
    let directory = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("TerminalServer/testdata/diff")
    for (name, context) in cases {
      let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(context))
      let fixture = try JSONSerialization.jsonObject(
        with: Data(contentsOf: directory.appendingPathComponent("\(name).json")))
      #expect(
        (encoded as? NSDictionary) == (fixture as? NSDictionary), "\(name): \(encoded)")
    }
  }
}
