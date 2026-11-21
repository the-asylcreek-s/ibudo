@testable import GhosttyTerminal
import Foundation
import Testing

#if GHOSTTY_HOST_CONFIGURATION
@MainActor
struct TerminalResolvedHostConfigurationTests {
    @Test
    func `reloaded source remains authoritative after appearance changes`() throws {
        let controller = TerminalController(
            configSource: .generated("cursor-color = #12abef"), theme: TerminalTheme()
        )
        #expect(controller.updateConfigSource(.generated("cursor-color = #fedcba")))
        controller.setColorScheme(.dark)
        #expect(controller.resolvedHostConfiguration?.cursorColor == "#fedcba")
    }

    @Test
    func `explicit reload rereads unchanged import paths`() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("ibudo-reload-\(UUID().uuidString).conf")
        defer { try? FileManager.default.removeItem(at: path) }
        try "cursor-color = #12abef".write(to: path, atomically: true, encoding: .utf8)
        let source = TerminalController.ConfigSource.generatedSandwich(
            preRecursive: "config-file = \(path.path)", postRecursive: ""
        )
        let controller = TerminalController(configSource: source, theme: TerminalTheme())
        #expect(controller.resolvedHostConfiguration?.cursorColor == "#12abef")
        try "cursor-color = #fedcba".write(to: path, atomically: true, encoding: .utf8)
        #expect(controller.updateConfigSource(source))
        #expect(controller.resolvedHostConfiguration?.cursorColor == "#fedcba")
    }

    @Test
    func `exports native command environment and dynamic cursor settings`() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ibudo-host-config-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let imported = directory.appendingPathComponent("import.conf")
        try """
        command = shell:printf '%s' "$IBUDO_CONFIG_VALUE"; exec /bin/zsh -f
        env = IBUDO_CONFIG_VALUE=imported value=with equals
        env = IBUDO_REMOVED=discard
        cursor-color = #12abef
        cursor-text = cell-background
        scrollback-limit = 123456
        scrollback-limit-lines = 2000
        """.write(to: imported, atomically: true, encoding: .utf8)
        let controller = TerminalController(
            configSource: .generatedSandwich(
                preRecursive: "config-file = \(imported.path)",
                postRecursive: "env = IBUDO_CONFIG_VALUE=runtime value\nenv = IBUDO_REMOVED="
            ), theme: TerminalTheme()
        )
        let config = try #require(controller.resolvedHostConfiguration)
        #expect(config.command?.kind == "shell")
        #expect(config.command?.value == "printf '%s' \"$IBUDO_CONFIG_VALUE\"; exec /bin/zsh -f")
        #expect(config.environment["IBUDO_CONFIG_VALUE"] == "runtime value")
        #expect(config.environment["IBUDO_REMOVED"] == nil)
        #expect(config.cursorColor == "#12abef")
        #expect(config.cursorText == "cell-background")
        #expect(config.scrollbackLimit == 123_456)
        #expect(config.scrollbackLimitLines == 2000)
        #expect(controller.resolvedAppearance?.colors["cursor-color"] == "#12abef")

        #expect(controller.updateConfigSource(.generated("""
        command = direct:/bin/echo two  spaces
        env = FIRST=discard
        env =
        env = LAST=literal 'quote' $dollar=equals
        cursor-color = cell-foreground
        cursor-text = #abcdef
        """)))
        let reloaded = try #require(controller.resolvedHostConfiguration)
        #expect(reloaded.command?.kind == "direct")
        #expect(reloaded.command?.arguments == ["/bin/echo", "two", "spaces"])
        #expect(reloaded.environment == ["LAST": "literal 'quote' $dollar=equals"])
        #expect(reloaded.cursorColor == "cell-foreground")
        #expect(reloaded.cursorText == "#abcdef")
        // Ghostty 1.4 default for scrollback-limit-bytes.
        #expect(reloaded.scrollbackLimit == 50_000_000)
        #expect(reloaded.scrollbackLimitLines == nil)
        #expect(controller.resolvedAppearance?.colors["cursor-color"] == "cell-foreground")
    }
}
#endif
