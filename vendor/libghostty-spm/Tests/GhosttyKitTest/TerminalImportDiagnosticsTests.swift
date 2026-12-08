import Foundation
import GhosttyKit
@testable import GhosttyTerminal
import Testing

@MainActor
struct TerminalImportDiagnosticsTests {
    nonisolated private static let badLines = [
        "cursor-style = blok",
        "some-future-key = true",
        "theme = NoSuchTheme-\(UUID().uuidString)",
    ]

    private static let preRecursive = { (path: String) in "config-file = \"\(path)\"\n" }
    private static let postRecursive = "background-opacity = 0\n"

    @Test(arguments: badLines)
    func `initial load keeps an import with a bad line and reports it`(badLine: String) throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let imported = try write(
            "\(badLine)\nfont-size = 19\nbackground = #1d2021\n", named: "import.conf", in: directory
        )
        let source = TerminalController.ConfigSource.generatedSandwich(
            preRecursive: Self.preRecursive(imported.path), postRecursive: Self.postRecursive
        )

        let controller = TerminalController(configSource: source, theme: TerminalTheme())

        #expect(controller.lastConfigurationIssue == nil)
        #expect(controller.configSource == source)
        #expect(controller.configuredFontSize == 19)
        #expect(configColor("background", in: controller.config) == "#1d2021")
        #expect(configFloat("background-opacity", in: controller.config) == 0)
        #expect(!controller.configurationWarnings.isEmpty)
    }

    @Test(arguments: badLines)
    func `reload keeps an import with a bad line and clears warnings once fixed`(badLine: String) throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let imported = try write("font-size = 19\n", named: "import.conf", in: directory)
        let source = TerminalController.ConfigSource.generatedSandwich(
            preRecursive: Self.preRecursive(imported.path), postRecursive: Self.postRecursive
        )
        let controller = TerminalController(configSource: source, theme: TerminalTheme())
        #expect(controller.configurationWarnings.isEmpty)

        try write("\(badLine)\nfont-size = 21\n", named: "import.conf", in: directory)
        #expect(controller.updateConfigSource(source))
        #expect(controller.configuredFontSize == 21)
        #expect(!controller.configurationWarnings.isEmpty)
        #expect(controller.lastConfigurationIssue == nil)

        try write("font-size = 22\n", named: "import.conf", in: directory)
        #expect(controller.updateConfigSource(source))
        #expect(controller.configuredFontSize == 22)
        #expect(controller.configurationWarnings.isEmpty)
    }

    @Test(arguments: badLines)
    func `warnings for a source report the import without applying it`(badLine: String) throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let imported = try write("\(badLine)\n", named: "import.conf", in: directory)
        let source = TerminalController.ConfigSource.generatedSandwich(
            preRecursive: Self.preRecursive(imported.path), postRecursive: Self.postRecursive
        )

        #expect(TerminalController.configurationWarnings(for: source)?.isEmpty == false)

        try write("font-size = 19\n", named: "import.conf", in: directory)
        #expect(TerminalController.configurationWarnings(for: source) == [])
    }

    @Test(arguments: [nil] + badLines.map { Optional($0) })
    func `a generated layer error still rejects the config`(badLine: String?) throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let imported = try write(
            "\(badLine ?? "")\nfont-size = 19\n", named: "import.conf", in: directory
        )
        let badPost = "not-a-real-ghostty-option = true\n"
        let badSource = TerminalController.ConfigSource.generatedSandwich(
            preRecursive: Self.preRecursive(imported.path), postRecursive: badPost
        )

        let rejected = TerminalController(configSource: badSource, theme: TerminalTheme())
        #expect(rejected.lastConfigurationIssue != nil)
        #expect(rejected.configSource == .none)
        #expect(TerminalController.configurationWarnings(for: badSource) == nil)

        let goodSource = TerminalController.ConfigSource.generatedSandwich(
            preRecursive: Self.preRecursive(imported.path), postRecursive: Self.postRecursive
        )
        let controller = TerminalController(configSource: goodSource, theme: TerminalTheme())
        let previousConfig = controller.config
        #expect(!controller.updateConfigSource(badSource))
        #expect(controller.config == previousConfig)
        #expect(controller.configSource == goodSource)
        #expect(controller.lastConfigurationIssue != nil)
    }

    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ibudo-import-diagnostics-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    @discardableResult
    private func write(_ contents: String, named name: String, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}

private func configColor(_ key: String, in config: ghostty_config_t?) -> String? {
    guard let config else { return nil }
    var color = ghostty_config_color_s()
    let didRead = key.withCString { ghostty_config_get(config, &color, $0, UInt(key.utf8.count)) }
    guard didRead else { return nil }
    return String(format: "#%02x%02x%02x", color.r, color.g, color.b)
}

private func configFloat(_ key: String, in config: ghostty_config_t?) -> Double? {
    guard let config else { return nil }
    var value: Double = 0
    let didRead = key.withCString { ghostty_config_get(config, &value, $0, UInt(key.utf8.count)) }
    return didRead ? value : nil
}
