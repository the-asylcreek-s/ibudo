import AppKit

extension TerminalLabApp {
    @objc func verifyAction() {
        guard verification == nil else { return }
        verification = Task { @MainActor [weak self] in
            guard let self else { return }
            var results: [[String: Any]] = []
            let nonce = UUID().uuidString.prefix(8)
            for selectedBackend in ["ghostty", "tmux"] {
                backend = selectedBackend
                connect()
                let attached = await waitFor { self.receivedSnapshot && self.shellPID > 0 }
                let originalPID = shellPID
                let firstGeneration = generation
                command("printf '\\033[?1049l\\033[2J\\033[H%s%s\\n' NATIVE_BASELINE_ 731")
                let baseline = await waitFor { self.viewport.contains("NATIVE_BASELINE_731") }
                saveEvidence(name: "\(backend)-baseline")
                detach()
                await pause(0.3)
                let released = session == nil && nativeView == nil
                connect()
                let reattached = await waitFor { self.receivedSnapshot }
                let baselineRestored = await waitFor { self.viewport.contains("NATIVE_BASELINE_731") }
                let baselinePID = shellPID
                saveEvidence(name: "\(backend)-baseline-reconnected")
                startAlternateFixture()
                let alternateEntered = await waitFor { self.viewport.contains("ALTERNATE_ACTIVE_927") }
                saveEvidence(name: "\(backend)-alternate")
                detach()
                await pause(0.3)
                connect()
                _ = await waitFor { self.receivedSnapshot }
                let alternateRestored = await waitFor { self.viewport.contains("ALTERNATE_ACTIVE_927") }
                saveEvidence(name: "\(backend)-alternate-reconnected")
                sendInput(Data("q".utf8))
                let primaryRestored = await waitFor { self.viewport.contains("NATIVE_BASELINE_731") }
                saveEvidence(name: "\(backend)-alternate-exited")
                let previousColumns = columns
                resizeAction()
                let resized = await waitFor { self.columns != previousColumns }
                let expectedSize = "PTY_SIZE_\(columns)x\(rows)_END"
                runPythonFixture(name: "size", source: "import os\ns=os.get_terminal_size(0)\nprint('PTY_SIZE_%dx%d_END' % (s.columns, s.lines), flush=True)\n")
                let ptyResized = await waitFor { self.viewport.contains(expectedSize) }
                saveEvidence(name: "\(backend)-resized")
                command("printf '\\033[2J\\033[H'; i=0; while [ $i -lt 4 ]; do printf 'LIVE_TICK_%s\\n' $i; i=$((i+1)); sleep 1; done; printf '%s%s\\n' DETACHED_FINISHED_ \(nonce)")
                _ = await waitFor { self.viewport.contains("LIVE_TICK_0") }
                detach()
                await pause(4.5)
                connect()
                _ = await waitFor { self.receivedSnapshot }
                let continuedDetached = await waitFor { self.viewport.contains("DETACHED_FINISHED_\(nonce)") }
                await pause(0.3)
                // Exercise the actual native surface's input path, not just the socket helper.
                nativeCommand("printf '%s%s\\n' NATIVE_INPUT_ OK_519")
                let nativeInput = await waitFor { self.viewport.contains("NATIVE_INPUT_OK_519") }
                command("while :; do printf 'BUSY_OUTPUT\\n'; sleep 0.05; done")
                _ = await waitFor { self.viewport.contains("BUSY_OUTPUT") }
                if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .control,
                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil,
                                               characters: "\u{03}", charactersIgnoringModifiers: "c",
                                               isARepeat: false, keyCode: 8) {
                    nativeView?.keyDown(with: event)
                }
                await pause(0.4)
                nativeCommand("printf '%s%s\\n' CTRL_C_ ACCEPTED_662")
                let interruptWorked = await waitFor { self.viewport.contains("CTRL_C_ACCEPTED_662") }
                if !interruptWorked {
                    // Keep later evidence independent of a failed native interrupt.
                    sendInput(Data([3]))
                    await pause(0.4)
                }
                runQueryFixture()
                let uniqueQueryReply = await waitFor { self.viewport.contains("DSR_REPLY_COUNT_1_END") }
                saveEvidence(name: "\(backend)-final")
                let pidContinuous = originalPID > 0 && shellPID == originalPID && baselinePID == originalPID
                let checks: [String: Bool] = [
                    "attached": attached, "baselineRendered": baseline,
                    "oldViewReleased": released, "snapshotReceivedAfterReconnect": reattached,
                    "newNativeSurface": generation > firstGeneration && destroyedGenerations > 0,
                    "shellPIDContinuous": pidContinuous, "baselineRestored": baselineRestored,
                    "alternateEntered": alternateEntered, "alternateRestored": alternateRestored,
                    "primaryRestoredOnAlternateExit": primaryRestored, "resized": resized, "ptyResized": ptyResized,
                    "processContinuedWhileDetached": continuedDetached, "nativeInput": nativeInput, "nativeControlCWhileOutput": interruptWorked, "uniqueDSRReply": uniqueQueryReply
                ]
                results.append(["backend": backend, "passed": checks.values.allSatisfy { $0 },
                                "checks": checks, "initialShellPID": originalPID, "finalShellPID": shellPID,
                                "serverPID": serverPID, "surfaceGeneration": generation,
                                "destroyedGenerations": destroyedGenerations, "sequence": sequence,
                                "error": lastError ?? ""])
                writeJSON(["complete": false, "results": results], name: "verification")
            }
            writeJSON([
                "complete": true, "passed": results.allSatisfy { $0["passed"] as? Bool == true },
                "results": results,
                "limitations": [
                    "Native writes are forwarded. Direct Ghostty rendering filters CSI n/c/t, DECRQM, XTVERSION, kitty keyboard query, OSC color queries, and DCS status/termcap requests. Other queries and C1 controls are unsupported; a typed embedding callback is needed for full query/user distinction.",
                    "Viewport text proves parser state, not pixel fidelity. AppKit PNG capture of a Metal view may be blank; inspect saved PNGs before claiming visual acceptance.",
                    "This is an isolated prototype. No production integration or manual acceptance is implied."
                ]
            ], name: "verification")
            status.stringValue += " | verification complete; see evidence/verification.json"
            verification = nil
        }
    }

    var viewport: String { session?.readViewportText() ?? "" }

    func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    func waitFor(_ predicate: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if predicate() {
                await pause(0.2)
                if predicate() { return true }
            }
            await pause(0.1)
        }
        return predicate()
    }

    func saveEvidence(name: String) {
        try? viewport.write(to: evidenceURL.appendingPathComponent(name + ".txt"), atomically: true, encoding: .utf8)
        writeJSON(["backend": backend, "serverPID": serverPID, "shellPID": shellPID,
                   "generation": generation, "sequence": sequence, "columns": columns, "rows": rows,
                   "snapshotReceived": receivedSnapshot, "filteredQueries": queryFilter.filteredQueries,
                   "windowFrame": NSStringFromRect(window.frame),
                   "nativeFrame": NSStringFromRect(nativeView?.frame ?? .zero),
                   "queryFilterOverflows": queryFilter.overflowCount, "error": lastError ?? ""], name: name)
        guard let view = nativeView,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        if let png = bitmap.representation(using: .png, properties: [:]) {
            try? png.write(to: evidenceURL.appendingPathComponent(name + ".png"))
        }
    }

    func writeJSON(_ object: [String: Any], name: String) {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) else {
            return
        }
        try? data.write(to: evidenceURL.appendingPathComponent(name + ".json"), options: .atomic)
    }
}


extension TerminalLabApp {
    func runQueryFixture() {
        let script = """
        import os, re, select, termios, tty, time
        fd = 0
        old = termios.tcgetattr(fd)
        data = b''
        try:
            tty.setraw(fd)
            termios.tcflush(fd, termios.TCIFLUSH)
            os.write(1, b'\\x1b[6n')
            deadline = time.monotonic() + 1.0
            while time.monotonic() < deadline:
                ready, _, _ = select.select([fd], [], [], max(0, deadline-time.monotonic()))
                if ready:
                    data += os.read(fd, 4096)
        finally:
            termios.tcsetattr(fd, termios.TCSANOW, old)
        count = len(re.findall(rb'\\x1b\\[[0-9]+;[0-9]+R', data))
        print('DSR_REPLY_COUNT_' + str(count) + '_END', flush=True)
        """
        runPythonFixture(name: "query", source: script)
    }
}


extension TerminalLabApp {
    func nativeCommand(_ text: String) {
        nativeView?.sendText(text)
        if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                       timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil,
                                       characters: "\r", charactersIgnoringModifiers: "\r",
                                       isARepeat: false, keyCode: 36) {
            nativeView?.keyDown(with: event)
        }
    }
}


extension TerminalLabApp {
    func startAlternateFixture() {
        let script = """
        import os, select, termios, tty
        old = termios.tcgetattr(0)
        try:
            tty.setraw(0)
            os.write(1, b'\\x1b[?1049h\\x1b[2J\\x1b[HALTERNATE_ACTIVE_927\\r\\n')
            if select.select([0], [], [], 20)[0]:
                os.read(0, 1)
        finally:
            os.write(1, b'\\x1b[?1049l')
            termios.tcsetattr(0, termios.TCSANOW, old)
        """
        runPythonFixture(name: "alternate", source: script)
    }
}


extension TerminalLabApp {
    func runPythonFixture(name: String, source: String) {
        let directory = stateURL.appendingPathComponent("fixtures", isDirectory: true)
        let file = directory.appendingPathComponent(name + ".py")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try source.write(to: file, atomically: true, encoding: .utf8)
            let quotedPath = "'" + file.path.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
            command("/usr/bin/python3 " + quotedPath)
        } catch {
            lastError = "Fixture write failed: " + error.localizedDescription
            updateStatus()
        }
    }
}
