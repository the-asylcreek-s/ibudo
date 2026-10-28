import AppKit
import GhosttyTerminal

extension TerminalLabApp {
    @objc func verifyAppearanceAction() {
        guard verification == nil else { return }
        verification = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { verification = nil }
            backend = "ghostty"
            connect()
            let attached = await waitFor { self.receivedSnapshot && self.shellPID > 0 }
            let clean = await fidelityCleanShell()
            let directory = evidenceURL.appendingPathComponent("appearance-\(UUID().uuidString)", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let resource = Bundle.main.resourceURL!.appendingPathComponent("fixtures/appearance.py")
                let fixture = try String(contentsOf: resource, encoding: .utf8)
                let config = try JSONSerialization.data(withJSONObject: ["directory": directory.path])
                runPythonFixture(name: "appearance", source: "import json, base64\nCONFIG=json.loads(base64.b64decode('\(config.base64EncodedString())'))\n" + fixture)
                let beforeFile = directory.appendingPathComponent("before.json")
                let afterFile = directory.appendingPathComponent("after.json")
                let ready = await waitFor { self.viewport.contains("APPEARANCE_READY") && FileManager.default.fileExists(atPath: beforeFile.path) }
                let before = viewport
                let initialShell = shellPID
                let initialServer = serverPID
                let initialGeneration = generation
                saveEvidence(name: "appearance-before")
                detach()
                await pause(0.3)
                connect()
                let restored = await waitFor { self.receivedSnapshot }
                try Data().write(to: directory.appendingPathComponent("reconnected"))
                let afterReady = await waitFor { FileManager.default.fileExists(atPath: afterFile.path) }
                saveEvidence(name: "appearance-after")
                let beforeReply = try Data(contentsOf: beforeFile)
                let afterReply = try Data(contentsOf: afterFile)
                let expected = expectedAppearanceReplies()
                let expectedJSON = ["colorsHex": expected.map { String(format: "%02x", $0) }.joined()]
                let checks = ["attached": attached, "cleanShell": clean, "fixtureReady": ready,
                              "snapshotReceived": restored, "nativeSurfaceRecreated": generation > initialGeneration,
                              "sameServer": initialServer == serverPID, "sameShell": initialShell == shellPID,
                              "viewportTextIdentical": before == viewport,
                              "afterQueryCompleted": afterReady,
                              "canonicalColorsBefore": (try JSONSerialization.jsonObject(with: beforeReply) as? [String: String]) == expectedJSON,
                              "canonicalColorsAfter": (try JSONSerialization.jsonObject(with: afterReply) as? [String: String]) == expectedJSON,
                              "configAccepted": controller.lastConfigurationIssue == nil,
                              "noEmbeddingThemeOverlay": controller.theme == TerminalTheme(),
                              "mapleMonoInstalled": NSFontManager.shared.availableFontFamilies.contains("Maple Mono")]
                writeJSON(["complete": true, "passed": checks.values.allSatisfy { $0 }, "checks": checks,
                           "serverPID": serverPID, "shellPID": shellPID, "appPID": ProcessInfo.processInfo.processIdentifier,
                           "appearance": LabAppearance.current.name, "queryEvidence": directory.path,
                           "config": controller.renderedConfig,
                           "limitations": ["Text and query checks require separate visual inspection of native captures.",
                                           "Cursor hidden during paired captures to avoid blink differences."]], name: "appearance-verification")
                try Data().write(to: directory.appendingPathComponent("captured"))
            } catch {
                writeJSON(["complete": true, "passed": false, "error": error.localizedDescription], name: "appearance-verification")
            }
        }
    }

    private func expectedAppearanceReplies() -> [UInt8] {
        let appearance = LabAppearance.current
        let values = [("10", appearance.colors["foreground"]!), ("11", appearance.colors["background"]!),
                      ("12", appearance.colors["cursor-color"]!), ("4;1", appearance.palette["1"]!)]
        return Array(values.map { operation, hex in
            let rgb = UInt32(hex.dropFirst(), radix: 16)!
            let components = [rgb >> 16 & 255, rgb >> 8 & 255, rgb & 255]
                .map { String(format: "%04x", $0 * 257) }.joined(separator: "/")
            return "\u{1b}]\(operation);rgb:\(components)\u{1b}\\"
        }.joined().utf8)
    }
}
