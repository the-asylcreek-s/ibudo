import Foundation
import IbudoStorage
import Testing

@Suite("Session server interoperability")
struct SessionServerInteropSwiftPMTests {
  static func seed(_ database: AppDatabase, at date: Date) throws {
    try SessionStore(database: database).replaceCurrentSession(
      SessionRowSnapshot(
        windows: [
          .init(
            id: "window", selectedWorkspaceID: "other",
            payload: #"{"version":2,"isMiniaturized":true}"#, updatedAt: date)
        ],
        workspaces: [
          .init(id: "other", windowID: "window", position: 1, payload: "{}", updatedAt: date),
          .init(id: "base", windowID: "window", position: 0, payload: "{}", updatedAt: date),
        ],
        workspaceTabs: [
          .init(
            id: "tab", windowID: "window", workspaceID: "other", position: 0,
            payload: #"{"focusHistory":["browser","terminal"]}"#, updatedAt: date)
        ],
        paneTabs: [
          .init(
            id: "browser", workspaceTabID: "tab", position: 1, kind: "browser",
            payload: #"{"url":"https://example.invalid"}"#, updatedAt: date),
          .init(
            id: "terminal", workspaceTabID: "tab", position: 0, kind: "terminal",
            payload: "{}", updatedAt: date),
        ],
        layoutSnapshots: [
          .init(workspaceTabID: "tab", layoutVersion: 2, payload: "{}", updatedAt: date)
        ],
        updatedAt: date
      ), updatedAt: date)
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["IBUDO_SESSION_INTEROP_RESULT"] != nil))
  func verifyServerRead() throws {
    let path = try #require(ProcessInfo.processInfo.environment["IBUDO_SESSION_INTEROP_RESULT"])
    let response = try #require(
      JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path)))
        as? [String: Any])
    let snapshot = try #require(response["snapshot"] as? [String: [[String: Any]]])
    #expect((response["sessionRevision"] as? String)?.isEmpty == false)
    #expect(snapshot["windows"]?.first?["selectedWorkspaceID"] as? String == "other")
    #expect(snapshot["workspaces"]?.compactMap { $0["id"] as? String } == ["base", "other"])
    #expect(snapshot["workspaceTabs"]?.first?["workspaceID"] as? String == "other")
    #expect(snapshot["paneTabs"]?.compactMap { $0["kind"] as? String } == ["terminal", "browser"])
    #expect(snapshot["paneTabs"]?.last?["payload"] as? String == #"{"url":"https://example.invalid"}"#)
    #expect(snapshot["layoutSnapshots"]?.first?["layoutVersion"] as? Int == 2)
  }
}
