@testable import GhosttyTerminal
import Foundation
import Testing

@MainActor
struct TerminalResolvedAppearanceTests {
    @Test
    func `exports imported palette and follows config reload`() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ibudo-appearance-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let imported = directory.appendingPathComponent("colors.conf")
        try """
        foreground = #abcdef
        background = #123456
        palette = 42=#112233
        cursor-style = bar
        cursor-style-blink = false
        """.write(to: imported, atomically: true, encoding: .utf8)
        let state = TerminalViewState(
            configSource: .generated("config-file = \(imported.path)"),
            theme: TerminalTheme()
        )
        let appearance = try #require(state.controller.resolvedAppearance)
        #expect(appearance.colors["foreground"] == "#abcdef")
        #expect(appearance.colors["background"] == "#123456")
        #expect(appearance.colors["cursor-color"] == nil)
        #expect(appearance.palette["42"] == "#112233")
        #expect(appearance.palette.count == 256)
        #expect(appearance.cursorStyle == "bar")
        #expect(!appearance.cursorBlink)
        #expect(state.controller.updateConfigSource(.generated("foreground = #aabbcc\ncursor-style = underline")))
        #expect(state.controller.resolvedAppearance?.colors["foreground"] == "#aabbcc")
        #expect(state.controller.resolvedAppearance?.cursorStyle == "underline")
    }
}
