import Foundation
import IbudoCore
import Testing

@Suite("ActivityEvents")
struct ActivityEventContractSwiftPMTests {
  @Test
  func activityCategoriesMatchDiagnosticsVocabulary() {
    #expect(ActivityEventCategory.config.rawValue == "config")
    #expect(ActivityEventCategory.keymap.rawValue == "keymap")
    #expect(ActivityEventCategory.storage.rawValue == "storage")
    #expect(ActivityEventCategory.remoteHelper.rawValue == "remote_helper")
    #expect(ActivityEventCategory.fileTree.rawValue == "file_tree")
    #expect(ActivityEventCategory.system.rawValue == "system")
  }

}
