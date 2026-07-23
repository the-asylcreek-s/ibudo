import Foundation
import IbudoCore
import Testing

@testable import IbudoCommands

@MainActor
@Suite("SSHProfileRemoteCWDSetupActionSwiftPMTests")
struct SSHProfileRemoteCWDSetupActionSwiftPMTests {
  private let profileID = UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")!

  @Test
  func presentsImmutableProfileSnapshotWithoutMutation() throws {
    let profile = try SSHProfileActionSwiftPMTests.profile(id: profileID, revision: 7)
    let recorder = try SSHProfileActionRecorder(profile: profile)
    let dispatcher = try SSHProfileActionSwiftPMTests.dispatcher(recorder)

    #expect(
      dispatcher.dispatch(
        ActionRequest(
          id: "ssh.view_remote_cwd_setup_guide",
          payload: ["profile_id": .string(profileID.uuidString)]
        ),
        context: ActionContextSnapshot()
      ).setupGuideSucceeded
    )
    #expect(
      recorder.presentations
        == [.remoteCWDSetup(SSHRemoteCWDSetupProfileSnapshot(profile: profile))]
    )
    #expect(recorder.totalMutationCount == 0)
  }

  @Test
  func rejectsMissingOrInvalidProfile() throws {
    let recorder = try SSHProfileActionRecorder(profile: nil)
    let dispatcher = try SSHProfileActionSwiftPMTests.dispatcher(recorder)
    let request = ActionRequest(
      id: "ssh.view_remote_cwd_setup_guide",
      payload: ["profile_id": .string(profileID.uuidString)]
    )
    #expect(!dispatcher.dispatch(request, context: ActionContextSnapshot()).setupGuideSucceeded)
    #expect(recorder.presentations.isEmpty)
    recorder.readResult = .invalid(
      try SSHProfileInvalidResult(profileID: profileID, reasonCodes: [.emptyAddress])
    )
    #expect(!dispatcher.dispatch(request, context: ActionContextSnapshot()).setupGuideSucceeded)
    #expect(recorder.presentations.isEmpty)
  }
}

extension ActionDispatchResult {
  fileprivate var setupGuideSucceeded: Bool {
    guard case .succeeded = self else { return false }
    return true
  }
}
