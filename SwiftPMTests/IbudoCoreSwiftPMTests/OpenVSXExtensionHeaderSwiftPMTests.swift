import IbudoCore
import Testing

struct OpenVSXExtensionHeaderSwiftPMTests {
  private func header(license: String?, downloads: Int) -> String {
    OpenVSXExtension(
      namespace: "jdinhlife", name: "gruvbox", version: "1.0.0", displayName: "Gruvbox Material",
      downloadCount: downloads, license: license, variants: []
    ).headerText
  }

  @Test func headerJoinsNamespaceNameLicenceAndDownloads() {
    #expect(header(license: "MIT", downloads: 999) == "jdinhlife · Gruvbox Material · MIT · 999")
  }

  @Test func headerOmitsAMissingLicence() {
    #expect(header(license: nil, downloads: 999) == "jdinhlife · Gruvbox Material · 999")
  }

  @Test func downloadsAreCompactAndLocaleFree() {
    #expect(header(license: nil, downloads: 1_234).hasSuffix(" · 1.2k"))
    #expect(header(license: nil, downloads: 3_400_000).hasSuffix(" · 3.4M"))
    #expect(header(license: nil, downloads: 2_000).hasSuffix(" · 2k"))
    #expect(header(license: nil, downloads: 999_960).hasSuffix(" · 1M"))
  }
}
