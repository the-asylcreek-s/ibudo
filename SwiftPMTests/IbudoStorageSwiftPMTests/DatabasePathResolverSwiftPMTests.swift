import Foundation
import Testing

@testable import IbudoStorage

@Suite("DatabasePathResolver")
struct DatabasePathResolverSwiftPMTests {
  @Test
  func productionPathUsesApplicationSupportIbudoFolder() throws {
    let resolver = DatabasePathResolver.production()
    let url = try resolver.databaseURL()

    #expect(url.lastPathComponent == "server.sqlite")
    #expect(url.deletingLastPathComponent().lastPathComponent == "Ibudo")
    #expect(url.path.contains("/Library/Application Support/"))
  }

  @Test
  func productionPathUsesInjectedStorageNamespace() throws {
    let resolver = DatabasePathResolver.production(storageNamespace: "IbudoDebug")
    let url = try resolver.databaseURL()

    #expect(url.lastPathComponent == "server.sqlite")
    #expect(url.deletingLastPathComponent().lastPathComponent == "IbudoDebug")
    #expect(url.path.contains("/Library/Application Support/"))
  }
}
