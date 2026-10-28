import AppKit
import Darwin

extension TerminalLabApp {
    @objc func verifyFidelityAction() {
        guard verification == nil else { return }
        verification = Task { @MainActor [weak self] in
            guard let self else { return }
            var results: [[String: Any]] = []
            for selectedBackend in ["ghostty", "tmux"] {
                backend = selectedBackend
                connect()
                let attached = await waitFor { self.receivedSnapshot && self.shellPID > 0 }
                let initialPID = shellPID
                let clean = await fidelityCleanShell()
                let vim = await runVimFidelity()
                let cleanAfterVim = await fidelityCleanShell()
                let less = await runLessFidelity()
                let cleanAfterLess = await fidelityCleanShell()
                let scrollback = await runScrollbackFidelity()
                let cleanBeforeProtocols = await fidelityCleanShell()
                let protocols = await runProtocolChecks()
                let checks = ["attached": attached, "initialShellReady": clean,
                              "shellReadyAfterVim": cleanAfterVim, "shellReadyAfterLess": cleanAfterLess,
                              "shellReadyBeforeProtocols": cleanBeforeProtocols,
                              "shellPIDContinuous": initialPID > 0 && shellPID == initialPID]
                results.append(["backend": backend, "checks": checks,
                                "vim": vim, "less": less, "scrollback": scrollback, "protocols": protocols,
                                "passed": checks.values.allSatisfy { $0 } && [vim, less, scrollback, protocols].allSatisfy { $0["passed"] as? Bool == true },
                                "appPID": ProcessInfo.processInfo.processIdentifier,
                                "serverPID": serverPID, "initialShellPID": initialPID, "finalShellPID": shellPID,
                                "generation": generation, "destroyedGenerations": destroyedGenerations])
                writeJSON(["complete": false, "results": results], name: "fidelity")
            }
            writeJSON(["complete": true, "results": results,
                       "passed": results.allSatisfy { $0["passed"] as? Bool == true },
                       "limitations": ["PNG capture needs visual inspection; text checks do not prove pixel fidelity.",
                                       "Native scrollback is measured independently of tmux copy mode.",
                                       "This run recreates renderer surfaces inside one app process, not the whole app."]], name: "fidelity")
            status.stringValue += " | fidelity complete; see evidence/fidelity.json"
            verification = nil
        }
    }

    func fidelityCleanShell() async -> Bool {
        sendInput(Data([3, 27]))
        await pause(0.2)
        sendInput(Data(":q!\r".utf8))
        await pause(0.2)
        sendInput(Data([3]))
        await pause(0.2)
        let token = UUID().uuidString.prefix(8)
        command("stty sane; printf '\\033[?1049l\\033[?1l\\033[?2004l%s%s\\n' SHELL_READY_ \(token)")
        return await waitFor { self.viewport.contains("SHELL_READY_\(token)") }
    }

    func fidelityFile(_ name: String) -> URL {
        stateURL.appendingPathComponent("fixtures", isDirectory: true).appendingPathComponent("fidelity-\(backend)-\(name)")
    }

    func fidelityWrite(_ text: String, to url: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    func fidelityRead(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }

    func fidelityProcessAlive(_ pid: String) -> Bool {
        guard let value = Int32(pid), value > 0 else { return false }
        return kill(value, 0) == 0
    }

    func fidelityApp(_ executable: String, arguments: [String], name: String) {
        let pidFile = fidelityFile(name + ".pid")
        try? FileManager.default.removeItem(at: pidFile)
        let args = ([executable] + arguments).map { $0.debugDescription }.joined(separator: ", ")
        runPythonFixture(name: "fidelity-\(backend)-\(name)", source: """
        import os
        with open(\(pidFile.path.debugDescription), 'w') as f:
            f.write(str(os.getpid()))
        os.environ['LESSHISTFILE'] = '/dev/null'
        os.environ['LESS'] = ''
        os.execv(\(executable.debugDescription), [\(args)])
        """)
    }

    func fidelityReconnect(_ name: String) async -> [String: Bool] {
        let previous = generation
        let destroyed = destroyedGenerations
        detach()
        await pause(0.3)
        let released = nativeView == nil && session == nil
        connect()
        let attached = await waitFor { self.receivedSnapshot }
        await pause(0.4)
        saveEvidence(name: "fidelity-\(backend)-\(name)-reconnected")
        return ["oldViewReleased": released, "snapshotReceived": attached,
                "surfaceRecreated": generation > previous && destroyedGenerations > destroyed]
    }

    func runVimFidelity() async -> [String: Any] {
        let output = fidelityFile("vim.txt")
        try? FileManager.default.removeItem(at: output)
        fidelityApp("/usr/bin/vim", arguments: ["-Nu", "NONE", "-n", "-i", "NONE", "--cmd", "set noswapfile nobackup nowritebackup", output.path], name: "vim")
        await pause(0.8)
        sendInput(Data("ialpha\nbeta\ngamma\u{1b}".utf8))
        let entered = await waitFor { self.viewport.contains("alpha") && self.viewport.contains("gamma") }
        sendInput(Data("gg0l".utf8))
        await pause(0.3)
        let before = viewport
        saveEvidence(name: "fidelity-\(backend)-vim-unsaved")
        let appPID = fidelityRead(fidelityFile("vim.pid"))
        var checks = await fidelityReconnect("vim")
        checks["sameChildProcessAlive"] = fidelityProcessAlive(appPID)
        checks["unsavedBufferRendered"] = entered
        checks["unsavedFileAbsent"] = !FileManager.default.fileExists(atPath: output.path)
        checks["unsavedBufferRestored"] = viewport.contains("alpha") && viewport.contains("gamma")
        let rawViewportEqual = viewport == before
        checks["visibleCellTextRestored"] = paddedCellText(viewport) == paddedCellText(before)
        // x proves the cursor remains at column two; appending after resize proves further input works.
        sendInput(Data("x".utf8))
        let oldColumns = columns
        resizeAction()
        checks["resized"] = await waitFor { self.columns != oldColumns }
        sendInput(Data("A_RECONNECTED\u{1b}:wq\r".utf8))
        let expected = "apha_RECONNECTED\nbeta\ngamma\n"
        checks["savedExactBufferAndCursorEdit"] = await waitFor { self.fidelityRead(output) == expected }
        saveEvidence(name: "fidelity-\(backend)-vim-saved")
        return ["passed": checks.values.allSatisfy { $0 }, "checks": checks,
                "viewportRestoredExactly": rawViewportEqual,
                "childPID": appPID, "savedFile": output.path, "expected": expected, "actual": fidelityRead(output)]
    }

    // Text extraction omits empty cells but retains explicitly printed spaces.
    // Pad only; never discard content or change internal row placement.
    func paddedCellText(_ text: String) -> [String] {
        var lines = text.components(separatedBy: "\n")
        if lines.count < rows { lines += Array(repeating: "", count: rows - lines.count) }
        return lines.map { $0 + String(repeating: " ", count: max(0, columns - $0.count)) }
    }

    func runLessFidelity() async -> [String: Any] {
        let input = fidelityFile("less.txt")
        let fixture = (1...240).map { String(format: "LESS_ROW_%04d payload", $0) }.joined(separator: "\n") + "\n"
        let written = fidelityWrite(fixture, to: input)
        fidelityApp("/usr/bin/less", arguments: ["-N", "-M", input.path], name: "less")
        let entered = await waitFor { self.viewport.contains("LESS_ROW_0001") }
        sendInput(Data("120g".utf8))
        let navigated = await waitFor { self.viewport.contains("LESS_ROW_0120") && !self.viewport.contains("LESS_ROW_0001") }
        let before = viewport
        saveEvidence(name: "fidelity-\(backend)-less-navigated")
        let appPID = fidelityRead(fidelityFile("less.pid"))
        var checks = await fidelityReconnect("less")
        checks["sameChildProcessAlive"] = fidelityProcessAlive(appPID)
        checks["fixtureWritten"] = written
        checks["entered"] = entered
        checks["navigated"] = navigated
        checks["positionRestored"] = viewport.contains("LESS_ROW_0120") && !viewport.contains("LESS_ROW_0001")
        checks["viewportRestoredExactly"] = viewport == before
        sendInput(Data("160g".utf8))
        checks["navigationAfterReconnect"] = await waitFor { self.viewport.contains("LESS_ROW_0160") && !self.viewport.contains("LESS_ROW_0120") }
        saveEvidence(name: "fidelity-\(backend)-less-renavigated")
        sendInput(Data("q".utf8))
        await pause(0.3)
        let token = UUID().uuidString.prefix(8)
        command("printf '%s%s\\n' LESS_EXIT_ \(token)")
        checks["exitRestoresShell"] = await waitFor { self.viewport.contains("LESS_EXIT_\(token)") }
        saveEvidence(name: "fidelity-\(backend)-less-exited")
        return ["passed": checks.values.allSatisfy { $0 }, "checks": checks, "childPID": appPID]
    }

    func fidelityRows(_ text: String) -> [Int] {
        let pattern = try! NSRegularExpression(pattern: "HISTORY_ROW_([0-9]{4})_END")
        let source = text as NSString
        return pattern.matches(in: text, range: NSRange(location: 0, length: source.length)).compactMap {
            Int(source.substring(with: $0.range(at: 1)))
        }
    }

    func fidelityHardLineRows(_ text: String) -> [Int] {
        text.components(separatedBy: .newlines).compactMap { line in
            let value = line.trimmingCharacters(in: .whitespaces)
            guard value.hasPrefix("HISTORY_ROW_"), value.hasSuffix("_END") else { return nil }
            return Int(value.dropFirst("HISTORY_ROW_".count).dropLast("_END".count))
        }
    }

    func fidelityHistoryCapture(_ name: String, count: Int) async -> [String: Any] {
        let topAccepted = nativeView?.performBindingAction("scroll_to_top") == true
        await pause(0.3)
        var seen: [Int] = []
        var hardLineRows: [Int] = []
        var logicalRows: [[Int]] = []
        var ordered = true
        var pageActions = true
        var prior = ""
        for page in 0..<(count / max(1, rows - 2) + 5) {
            let text = viewport
            let values = fidelityRows(text)
            for value in fidelityHardLineRows(text) where !hardLineRows.contains(value) { hardLineRows.append(value) }
            logicalRows += text.components(separatedBy: "\n").map(fidelityRows).filter { !$0.isEmpty }
            ordered = ordered && zip(values, values.dropFirst()).allSatisfy { $0 < $1 }
            for value in values where !seen.contains(value) { seen.append(value) }
            saveEvidence(name: "fidelity-\(backend)-history-\(name)-page-\(page)")
            if text == prior { break }
            prior = text
            pageActions = (nativeView?.performBindingAction("scroll_page_down") == true) && pageActions
            await pause(0.2)
        }
        let bottom = viewport
        let upAccepted = nativeView?.performBindingAction("scroll_page_up") == true
        await pause(0.3)
        let upMoved = viewport != bottom && !fidelityRows(viewport).isEmpty
        saveEvidence(name: "fidelity-\(backend)-history-\(name)-page-up")
        _ = nativeView?.performBindingAction("scroll_to_bottom")
        await pause(0.2)
        let checks = ["topActionAccepted": topAccepted, "pageDownActionsAccepted": pageActions,
                      "pageUpActionAccepted": upAccepted, "pageUpMovesViewport": upMoved,
                      "rowsInOrder": ordered && seen == seen.sorted(), "allRowsAccessible": seen == Array(1...count)]
        return ["passed": checks.values.allSatisfy { $0 }, "checks": checks, "observedRows": seen,
                "hardLineRows": hardLineRows, "logicalRows": logicalRows,
                "logicalLineBreaksPreserved": hardLineRows == Array(1...count)]
    }

    func runScrollbackFidelity() async -> [String: Any] {
        let count = max(120, rows * 4 + 15)
        let completedFile = fidelityFile("history-complete.txt")
        let completionToken = UUID().uuidString
        _ = fidelityWrite("", to: completedFile)
        let burst = CommandLine.arguments.contains("--burst-history")
        runPythonFixture(name: "fidelity-history", source: """
        import os
        payload = b'\\x1b[3J\\x1b[2J\\x1b[H' + ''.join('HISTORY_ROW_%04d_END\\n' % n for n in range(1, \(count + 1))).encode()
        chunks = payload.splitlines(keepends=True) if \(burst ? "True" : "False") else [payload]
        for chunk in chunks:
            while chunk:
                chunk = chunk[os.write(1, chunk):]
        with open(\(completedFile.path.debugDescription), 'w') as f:
            f.write(\(completionToken.debugDescription))
        """)
        let fixtureCompleted = await waitFor { self.fidelityRead(completedFile) == completionToken }
        let produced = await waitFor {
            _ = self.nativeView?.performBindingAction("scroll_to_bottom")
            return self.viewport.contains(String(format: "HISTORY_ROW_%04d_END", count))
        }
        saveEvidence(name: "fidelity-\(backend)-history-produced")
        let before = await fidelityHistoryCapture("before", count: count)
        var checks = await fidelityReconnect("history")
        checks["fixtureCompleted"] = fixtureCompleted
        checks["nativeTailReceived"] = produced
        checks["comparisonHasValidBaseline"] = fixtureCompleted && produced
        let after = await fidelityHistoryCapture("after", count: count)
        checks["sameAccessibleRows"] = fixtureCompleted && produced && (before["observedRows"] as? [Int]) == (after["observedRows"] as? [Int])
        checks["sameLogicalRowStructure"] = (before["logicalRows"] as? [[Int]]) == (after["logicalRows"] as? [[Int]])
        let oldColumns = columns
        resizeAction()
        checks["resizedForWrap"] = await waitFor { self.columns != oldColumns }
        let wrapped = "WRAP_START_" + String(repeating: "abcdefghij", count: max(20, columns / 4)) + "_WRAP_END"
        runPythonFixture(name: "fidelity-wrap", source: "import os\nos.write(1, b'\\x1b[2J\\x1b[H')\nprint(\(wrapped.debugDescription), flush=True)\n")
        checks["wrappedOutputRendered"] = await waitFor { self.viewport.contains("_WRAP_END") }
        let beforeWrap = viewport
        saveEvidence(name: "fidelity-\(backend)-wrap-before")
        let wrapReconnect = await fidelityReconnect("wrap")
        checks["wrappedSurfaceRecreated"] = wrapReconnect.values.allSatisfy { $0 }
        checks["wrappedViewportRestoredExactly"] = viewport == beforeWrap
        return ["passed": checks.values.allSatisfy { $0 } && before["passed"] as? Bool == true && after["passed"] as? Bool == true,
                "checks": checks, "beforeReconnect": before, "afterReconnect": after, "expectedRows": count,
                "writer": burst ? "per-line" : "single-buffer"]
    }
}
