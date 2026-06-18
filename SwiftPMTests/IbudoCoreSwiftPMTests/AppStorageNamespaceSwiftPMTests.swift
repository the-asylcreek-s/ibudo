import IbudoCore
import Testing

@Suite("AppStorageNamespace")
struct AppStorageNamespaceSwiftPMTests {
  @Test
  func defaultsToReleaseNamespaceWhenInfoDictionaryValueIsMissing() {
    #expect(AppStorageNamespace.resolve(from: nil) == "Ibudo")
  }

  @Test
  func usesInfoDictionaryNamespaceWhenPresent() {
    #expect(
      AppStorageNamespace.resolve(from: ["IbudoStorageNamespace": "IbudoDebug"]) == "IbudoDebug"
    )
  }

  @Test
  func trimsInvalidInfoDictionaryNamespaceBackToDefault() {
    #expect(AppStorageNamespace.resolve(from: ["IbudoStorageNamespace": " "]) == "Ibudo")
  }
}
