import IbudoCore
import Testing

struct CopySelectionTests {
  private let tree = [
    "/s/docs": [folder("/s/docs/spikes"), file("/s/docs/plan.md")],
    "/s/docs/spikes": [
      file("/s/docs/spikes/a.md"), file("/s/docs/spikes/b.md"), folder("/s/docs/spikes/old"),
    ],
    "/s/docs/spikes/old": [file("/s/docs/spikes/old/c.md"), file("/s/docs/spikes/old/d.md")],
  ]

  @Test func untickingInsideATickedFolderExcludesIt() {
    var selection = CopySelection()
    tick(folder("/s/docs"), in: &selection)
    #expect(selection.state(of: "/s/docs/spikes/a.md") == .on)
    #expect(selection.state(of: "/s/docs-old") == .off)

    selection.untick("/s/docs/spikes/a.md")
    selection.untick("/s/docs/spikes")
    selection.untick("/s/docs/spikes/b.md")
    #expect(selection.excluded == ["/s/docs/spikes"])
    #expect(selection.state(of: "/s/docs") == .mixed)
    #expect(selection.state(of: "/s/docs/spikes") == .off)
    #expect(selection.state(of: "/s/docs/spikes/b.md") == .off)
    #expect(selection.state(of: "/s/docs/plan.md") == .on)

    selection.untick("/s/docs")
    #expect(selection.ticked.isEmpty)
    #expect(selection.excluded.isEmpty)
  }

  @Test func tickingInsideAnExcludedFolderExcludesEverythingBesideIt() {
    var selection = CopySelection()
    tick(folder("/s/docs"), in: &selection)
    selection.untick("/s/docs/spikes")
    tick(file("/s/docs/spikes/a.md"), in: &selection)
    #expect(selection.excluded == ["/s/docs/spikes/b.md", "/s/docs/spikes/old"])
    #expect(selection.state(of: "/s/docs") == .mixed)
    #expect(selection.state(of: "/s/docs/spikes") == .mixed)
    #expect(selection.state(of: "/s/docs/spikes/a.md") == .on)

    selection.untick("/s/docs/spikes")
    tick(file("/s/docs/spikes/old/c.md"), in: &selection)
    #expect(
      selection.excluded == [
        "/s/docs/spikes/a.md", "/s/docs/spikes/b.md", "/s/docs/spikes/old/d.md",
      ])
  }

  @Test func tickingAMixedFolderTurnsItFullyOn() {
    var selection = CopySelection()
    tick(folder("/s/docs"), in: &selection)
    selection.untick("/s/docs/spikes/old")
    tick(folder("/s/docs/spikes"), in: &selection)
    #expect(selection.excluded.isEmpty)
    #expect(selection.state(of: "/s/docs") == .on)
    #expect(selection.ticked.keys.sorted() == ["/s/docs"])
  }

  @Test func tickingAFolderAbsorbsTheTicksInsideIt() {
    var selection = CopySelection()
    tick(folder("/s/docs/spikes"), in: &selection)
    selection.untick("/s/docs/spikes/a.md")
    tick(file("/s/docs/plan.md"), in: &selection)
    tick(file("/s/docs-old"), in: &selection)
    #expect(selection.state(of: "/s/docs") == .off)
    #expect(selection.count(inside: "/s/docs") == 2)

    tick(folder("/s/docs"), in: &selection)
    #expect(selection.ticked.keys.sorted() == ["/s/docs", "/s/docs-old"])
    #expect(selection.excluded.isEmpty)
    #expect(selection.count(inside: "/s/docs") == 0)
  }

  private func tick(_ entry: UploadPickerEntry, in selection: inout CopySelection) {
    selection.tick(entry) { tree[$0] ?? [] }
  }
}

private func folder(_ path: String) -> UploadPickerEntry { entry(path, directory: true) }

private func file(_ path: String) -> UploadPickerEntry { entry(path, directory: false) }

private func entry(_ path: String, directory: Bool) -> UploadPickerEntry {
  UploadPickerEntry(
    path: path, name: String(path.split(separator: "/").last ?? ""), isDirectory: directory,
    size: 1)
}
