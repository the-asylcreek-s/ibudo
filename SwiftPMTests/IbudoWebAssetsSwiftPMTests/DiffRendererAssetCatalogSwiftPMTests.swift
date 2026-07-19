import Foundation
import Testing

@testable import IbudoWebAssets

@Suite("Diff renderer asset catalog")
struct DiffRendererAssetCatalogSwiftPMTests {
  @Test("committed manifest declares valid Bundle.module resources")
  func validatesCommittedBundle() throws {
    let catalog = try DiffRendererAssetCatalog(bundle: IbudoWebAssets.bundle)
    #expect(catalog.manifest.protocolVersion == 1)
    #expect(!catalog.manifest.buildIdentity.isEmpty)
    #expect(catalog.resources.count >= 5)
    #expect(catalog.resources.contains(where: { $0.role == .entry }))
    #expect(catalog.resources.contains(where: { $0.role == .worker }))
    #expect(catalog.resources.contains(where: { $0.role == .license }))
    for resource in catalog.resources {
      let data = try catalog.data(for: resource.path)
      #expect(!data.isEmpty)
      #expect(try catalog.verify(resource: resource, data: data))
    }
  }

  @Test("catalog rejects traversal and undeclared paths")
  func rejectsUnsafePaths() throws {
    let catalog = try DiffRendererAssetCatalog(bundle: IbudoWebAssets.bundle)
    #expect(throws: DiffRendererAssetCatalogError.self) { try catalog.data(for: "../Package.swift") }
    #expect(throws: DiffRendererAssetCatalogError.self) { try catalog.data(for: "not-declared.js") }
  }
}
