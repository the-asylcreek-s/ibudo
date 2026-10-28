import AppKit

extension TerminalLabApp {
    func runProtocolChecks() async -> [String: Any] {
        var results: [String: Any] = [:]
        let directory = evidenceURL.appendingPathComponent("protocols", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            guard let resource = Bundle.main.resourceURL?.appendingPathComponent("fixtures/protocols.py") else {
                throw CocoaError(.fileNoSuchFile)
            }
            let source = try String(contentsOf: resource, encoding: .utf8)
            for phase in ["attached", "detached"] {
                let stem = "\(backend)-\(phase)-\(UUID().uuidString.prefix(8))"
                startProtocol(source: source, directory: directory, stem: stem, mode: "queries")
                let ready = await waitProtocolFile(directory, stem, "ready.json")
                if phase == "detached" { detach(); await pause(0.3) }
                protocolGate(directory, stem, "go")
                let finished = await waitProtocolFile(directory, stem, "result.json")
                if phase == "detached" {
                    connect()
                    _ = await waitFor { self.receivedSnapshot }
                }
                var value = protocolResult(directory, stem)
                value["ready"] = ready
                value["finished"] = finished
                value["evidenceStem"] = stem
                results[phase] = value
                await pause(0.3)
            }
            let stem = "\(backend)-input-\(UUID().uuidString.prefix(8))"
            startProtocol(source: source, directory: directory, stem: stem, mode: "input")
            _ = await waitProtocolFile(directory, stem, "ready.json")
            protocolGate(directory, stem, "go")
            _ = await waitProtocolFile(directory, stem, "input-ready.json")
            _ = await waitFor { self.viewport.contains("INPUT_CAPTURE_READY") }
            let originalPID = shellPID
            for phase in ["before", "after"] {
                if phase == "after" {
                    detach(); await pause(0.2); connect()
                    _ = await waitFor { self.receivedSnapshot }
                }
                protocolGate(directory, stem, phase + "-go")
                _ = await waitProtocolFile(directory, stem, phase + "-listening.json")
                sendProtocolUpKey()
                nativeView?.sendText("PASTE_TOKEN")
                _ = await waitProtocolFile(directory, stem, phase + "-done.json")
            }
            _ = await waitProtocolFile(directory, stem, "cursor-ready.json")
            _ = await waitFor { self.viewport.contains("REPLAY_ANCHOR") }
            saveEvidence(name: "fidelity-\(backend)-cursor-before")
            detach(); await pause(0.2); connect()
            _ = await waitFor { self.receivedSnapshot }
            protocolGate(directory, stem, "cursor-go")
            _ = await waitProtocolFile(directory, stem, "result.json")
            let cursorPreserved = await waitFor { self.viewport.contains("REPLAY_ANCHOR_TAIL") }
            saveEvidence(name: "fidelity-\(backend)-cursor-after")
            protocolGate(directory, stem, "cursor-captured")
            await pause(0.3)
            var input = protocolResult(directory, stem)
            input["cursorPreserved"] = cursorPreserved
            input["shellPIDContinuous"] = shellPID == originalPID
            input["evidenceStem"] = stem
            results["inputAfterReplay"] = input
            results["passed"] = ["attached", "detached", "inputAfterReplay"].allSatisfy {
                (results[$0] as? [String: Any])?["passed"] as? Bool == true
            } && cursorPreserved
        } catch {
            results["error"] = error.localizedDescription
            results["passed"] = false
        }
        return results
    }

    private func startProtocol(source: String, directory: URL, stem: String, mode: String) {
        let config = ["directory": directory.path, "stem": stem, "mode": mode]
        guard let data = try? JSONSerialization.data(withJSONObject: config) else { return }
        let prelude = "import json, base64\nCONFIG=json.loads(base64.b64decode('\(data.base64EncodedString())'))\n"
        runPythonFixture(name: "protocol-\(backend)", source: prelude + source)
    }

    private func protocolGate(_ directory: URL, _ stem: String, _ suffix: String) {
        try? Data().write(to: directory.appendingPathComponent(stem + "-" + suffix), options: .atomic)
    }

    private func waitProtocolFile(_ directory: URL, _ stem: String, _ suffix: String) async -> Bool {
        let file = directory.appendingPathComponent(stem + "-" + suffix)
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if FileManager.default.fileExists(atPath: file.path) { return true }
            await pause(0.05)
        }
        return false
    }

    private func protocolResult(_ directory: URL, _ stem: String) -> [String: Any] {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(stem + "-result.json")),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ["passed": false, "error": "Missing child result"]
        }
        return object
    }

    private func sendProtocolUpKey() {
        let characters = String(UnicodeScalar(NSUpArrowFunctionKey)!)
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                          timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil,
                                          characters: characters, charactersIgnoringModifiers: characters,
                                          isARepeat: false, keyCode: 126) else { return }
        nativeView?.keyDown(with: event)
    }
}
