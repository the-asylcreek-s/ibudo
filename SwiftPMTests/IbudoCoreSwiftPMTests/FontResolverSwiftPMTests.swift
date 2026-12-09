import Testing

@testable import IbudoCore

@Suite("Font resolver")
struct FontResolverSwiftPMTests {
  private let maple = GhosttyFontDefaults(families: ["Maple Mono", "Menlo"], size: 15)

  @Test func interfaceFamilyIsSystemUnlessSet() {
    #expect(FontResolver.resolve(.init(), ghostty: nil).ui == .system)
    #expect(FontResolver.resolve(.init(uiFamily: ""), ghostty: maple).ui == .system)
    #expect(FontResolver.resolve(.init(uiFamily: "Inter"), ghostty: maple).ui == .named("Inter"))
  }

  @Test func interfaceSizeDoesNotFollowGhostty() {
    #expect(FontResolver.resolve(.init(), ghostty: maple).uiSize == 13)
    #expect(FontResolver.resolve(.init(uiSize: 15), ghostty: maple).uiSize == 15)
  }

  @Test func monoFamilyPrefersUserThenGhosttyThenSystem() {
    #expect(
      FontResolver.resolve(.init(monoFamily: "Commit Mono"), ghostty: maple).mono
        == .named("Commit Mono"))
    #expect(FontResolver.resolve(.init(), ghostty: maple).mono == .named("Maple Mono"))
    #expect(FontResolver.resolve(.init(monoFamily: ""), ghostty: maple).mono == .named("Maple Mono"))
    #expect(FontResolver.resolve(.init(), ghostty: .init(families: [], size: 13)).mono == .system)
    #expect(FontResolver.resolve(.init(), ghostty: nil).mono == .system)
  }

  @Test func explicitSystemMonospaceBeatsGhosttyFamily() {
    let family = FontResolver.systemMonospacedFamily
    let fonts = FontResolver.resolve(.init(monoFamily: family), ghostty: maple)
    #expect(fonts.mono == .system)
    #expect(fonts.terminal.family == family)
  }

  @Test func monoSizePrefersUserThenGhosttyThenThirteen() {
    #expect(FontResolver.resolve(.init(monoSize: 18), ghostty: maple).monoSize == 18)
    #expect(FontResolver.resolve(.init(), ghostty: maple).monoSize == 15)
    #expect(FontResolver.resolve(.init(), ghostty: nil).monoSize == 13)
  }

  @Test func weightDefaultsToRegular() {
    #expect(FontResolver.resolve(.init(), ghostty: nil).monoWeight == 400)
    #expect(FontResolver.resolve(.init(monoWeight: 600), ghostty: nil).monoWeight == 600)
  }

  @Test func scalingFollowsTheInterfaceSize() {
    let base = FontResolver.resolve(.init(uiSize: 13), ghostty: nil)
    let large = FontResolver.resolve(.init(uiSize: 15), ghostty: nil)
    let small = FontResolver.resolve(.init(uiSize: 10), ghostty: nil)

    #expect(base.scaledUI(8) == 8)
    #expect(base.scaledUI(22) == 22)
    #expect(large.uiScale == 15.0 / 13.0)
    #expect(abs(large.scaledUI(13) - 15) < 1e-9)
    #expect(abs(large.scaledUI(22) - 22 * 15.0 / 13.0) < 1e-9)
    #expect(abs(small.scaledUI(8) - 8 * 10.0 / 13.0) < 1e-9)
  }

  @Test func terminalPlanInjectsTheUsersFamily() {
    let plan = FontResolver.resolve(.init(monoFamily: "Commit Mono"), ghostty: maple).terminal
    #expect(plan == TerminalFontPlan(family: "Commit Mono", size: nil, weight: nil))
  }

  @Test func terminalPlanSkipsAFamilyGhosttyAlreadyUses() {
    let plan = FontResolver.resolve(.init(monoFamily: "Maple Mono"), ghostty: maple)
    #expect(plan.terminal.family == nil)
    #expect(plan.mono == .named("Maple Mono"))
  }

  @Test func terminalPlanInjectsSystemMonoWhenNothingIsSetAnywhere() {
    let unset = GhosttyFontDefaults(families: [], size: 13)
    #expect(
      FontResolver.resolve(.init(), ghostty: unset).terminal.family
        == FontResolver.systemMonospacedFamily)
    #expect(
      FontResolver.resolve(.init(monoFamily: ""), ghostty: unset).terminal.family
        == ".AppleSystemUIFontMonospaced")
  }

  @Test func terminalPlanLeavesGhosttyFamilyAloneWhenGhosttyHasOne() {
    #expect(FontResolver.resolve(.init(), ghostty: maple).terminal == TerminalFontPlan())
  }

  @Test func terminalPlanInjectsNoFamilyWhenGhosttyCouldNotBeRead() {
    #expect(FontResolver.resolve(.init(), ghostty: nil).terminal.family == nil)
  }

  @Test func terminalPlanInjectsSizeAndWeightOnlyWhenTheUserSetThem() {
    let set = FontResolver.resolve(.init(monoSize: 14, monoWeight: 500), ghostty: maple).terminal
    #expect(set == TerminalFontPlan(family: nil, size: 14, weight: 500))
    let unset = FontResolver.resolve(.init(), ghostty: maple).terminal
    #expect(unset.size == nil)
    #expect(unset.weight == nil)
  }

  @Test func stylesFlowToThePlanAndBothFonts() {
    let fonts = FontResolver.resolve(
      .init(uiStyle: "Light", monoStyle: "Italic"), ghostty: maple)
    #expect(fonts.uiStyle == "Light")
    #expect(fonts.monoStyle == "Italic")
    #expect(fonts.terminal.style == "Italic")
  }

  @Test func emptyOrMissingStylesAreUnset() {
    for preferences in [FontPreferences(), .init(uiStyle: "", monoStyle: "")] {
      let fonts = FontResolver.resolve(preferences, ghostty: maple)
      #expect(fonts.uiStyle == nil)
      #expect(fonts.monoStyle == nil)
      #expect(fonts.terminal.style == nil)
    }
  }

  @Test func ghosttyFamilyListSkipsEmptyEntries() {
    let reset = GhosttyFontDefaults(families: ["", "Maple Mono"], size: 13)
    #expect(FontResolver.resolve(.init(), ghostty: reset).mono == .named("Maple Mono"))
    #expect(FontResolver.resolve(.init(), ghostty: reset).terminal.family == nil)
  }
}
