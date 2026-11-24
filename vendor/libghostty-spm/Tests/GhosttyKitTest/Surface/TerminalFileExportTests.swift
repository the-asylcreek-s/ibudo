#if os(macOS) && GHOSTTY_HOST_CONFIGURATION
import AppKit
import Darwin
import Foundation
@testable import GhosttyTerminal
import Testing

@MainActor
struct TerminalFileExportTests {
    @Test(arguments: [false, true])
    func screenFilePaste(suppressed: Bool) async throws {
        let harness = await GhosttySurfaceHarness.make(suppressFileExportPaste: suppressed)
        defer { harness.tearDown() }
        let surface = try #require(harness.surface)
        harness.receive("screen export marker")

        #expect(surface.performBindingAction("write_screen_file:paste"))
        let input = await harness.takeOutbound()
        #expect(input.isEmpty == suppressed)
        if !input.isEmpty {
            let path = try #require(String(data: input, encoding: .utf8))
            try checkExport(at: path)
        }
    }

    @Test
    func screenFileCopyStillWorksWhenPasteIsSuppressed() async throws {
        let harness = await GhosttySurfaceHarness.make(suppressFileExportPaste: true)
        defer { harness.tearDown() }
        let surface = try #require(harness.surface)
        harness.receive("screen export marker")

        let clipboard = NSPasteboard.general
        let original = (clipboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
        defer {
            clipboard.clearContents()
            if !original.isEmpty { clipboard.writeObjects(original) }
        }
        let changeCount = clipboard.changeCount
        #expect(surface.performBindingAction("write_screen_file:copy"))
        try #require(clipboard.changeCount != changeCount)
        let path = try #require(clipboard.string(forType: .string))
        try checkExport(at: path)
    }

    private func checkExport(at path: String) throws {
        let file = URL(fileURLWithPath: path)
        let directory = file.deletingLastPathComponent()
        let environment = ProcessInfo.processInfo.environment
        let temporaryDirectory = URL(fileURLWithPath: environment["TMPDIR"] ?? environment["TMP"] ?? "/tmp")
            .resolvingSymlinksInPath().standardizedFileURL
        let exportParent = directory.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        try #require(exportParent.path == temporaryDirectory.path)
        try #require(file.lastPathComponent == "screen.txt")
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.contains("screen export marker"))
        try FileManager.default.removeItem(at: file)
        _ = rmdir(directory.path)
    }
}
#endif
