import IbudoCore
import Testing

@Suite("UsageRecordingPolicy")
struct UsageRecordingPolicySwiftPMTests {
  @Test
  func onlyTheProductionAppOutsideTestsRecords() {
    #expect(UsageRecordingPolicy.isEnabled(namespace: "Ibudo", underXCTest: false))
    #expect(!UsageRecordingPolicy.isEnabled(namespace: "IbudoDebug", underXCTest: false))
    #expect(!UsageRecordingPolicy.isEnabled(namespace: "IbudoXCTest", underXCTest: false))
    // Unhosted tests resolve the production namespace, so the test flag must win.
    #expect(!UsageRecordingPolicy.isEnabled(namespace: "Ibudo", underXCTest: true))
  }
}
