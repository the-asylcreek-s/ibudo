import Testing

@testable import IbudoCore

@Suite("Typography pop-ups")
struct FontMenuSwiftPMTests {
  @Test func sizeChoicesAreWholePointsInTheConfigRanges() {
    #expect(FontMenu.uiSizes == Array(12...20))
    #expect(FontMenu.monoSizes == Array(10...18))
  }

  @Test func weightChoicesStepByHundredFromThinToBlack() {
    #expect(FontMenu.weights.map(\.value) == Array(stride(from: 100, through: 900, by: 100)))
    #expect(FontMenu.weights.first?.name == "Thin")
    #expect(FontMenu.weightName(FontResolver.defaultMonoWeight) == "Regular")
    #expect(FontMenu.weights.last?.name == "Black")
  }

  @Test func monoDefaultNamesWhereItComesFrom() {
    let owner = FontResolver.resolve(
      .init(), ghostty: GhosttyFontDefaults(families: ["Maple Mono"], size: 13))
    #expect(FontMenu.defaultMonoFontLabel(owner) == "From Ghostty (Maple Mono)")
    #expect(FontMenu.defaultSizeLabel(owner.monoSize) == "Default (13)")

    let noFont = FontResolver.resolve(.init(), ghostty: GhosttyFontDefaults(families: [], size: 13))
    #expect(FontMenu.defaultMonoFontLabel(noFont) == "System monospace")
    #expect(FontMenu.defaultMonoFontLabel(FontResolver.resolve(.init(), ghostty: nil)) == "System monospace")
  }

  @Test func systemMonoIsOfferedOnlyWhenGhosttySuppliesAFamily() {
    let withGhostty = FontResolver.resolve(
      .init(), ghostty: GhosttyFontDefaults(families: ["Maple Mono"], size: 13))
    let choice = FontMenu.systemMonoChoice(withGhostty)
    #expect(choice?.value == FontResolver.systemMonospacedFamily)
    #expect(choice?.label == "System monospace")
    #expect(FontMenu.systemMonoChoice(FontResolver.resolve(.init(), ghostty: nil)) == nil)
  }

  @Test func monoStyleDefaultSaysWhetherGhosttysStyleStays() {
    let ghostty = GhosttyFontDefaults(families: ["Maple Mono"], size: 13)
    func label(_ preferences: FontPreferences, _ ghostty: GhosttyFontDefaults?) -> String {
      FontMenu.defaultMonoStyleLabel(FontResolver.resolve(preferences, ghostty: ghostty))
    }
    #expect(label(.init(), ghostty) == "From Ghostty")
    #expect(label(.init(monoFamily: "Maple Mono"), ghostty) == "From Ghostty")
    #expect(label(.init(monoFamily: "Menlo"), ghostty) == "Default")
    #expect(label(.init(), .init(families: [], size: 13)) == "Default")
    #expect(label(.init(), nil) == "Default")
  }

  @Test func interfaceStylesDropOnlyTheCondensedFaces() {
    let names = ["Regular", "Regular Italic", "Light", "Condensed Bold", "Condensed Black", "Bold"]
    #expect(FontMenu.uiStyleNames(names) == ["Regular", "Regular Italic", "Light", "Bold"])
    #expect(FontMenu.uiStyleNames([]) == [])
  }

  @Test func fractionalSizesKeepTheirDecimals() {
    #expect(FontMenu.defaultSizeLabel(14.5) == "Default (14.5)")
    #expect(FontMenu.sizeText(15) == "15")
  }
}
