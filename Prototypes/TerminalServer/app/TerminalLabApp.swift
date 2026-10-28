import AppKit
import GhosttyTerminal

@main
@MainActor
final class TerminalLabApp: NSObject, NSApplicationDelegate, TerminalSurfaceLifecycleDelegate, TerminalSurfaceGridResizeDelegate {
    static func main() {
        let app = NSApplication.shared
        let delegate = TerminalLabApp()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }

    let controller = TerminalController(configSource: .generated(LabAppearance.current.ghosttyConfig),
                                        theme: TerminalTheme())
    var window: NSWindow!
    let terminalContainer = NSView()
    let status = NSTextField(labelWithString: "Disconnected")
    var nativeView: AppTerminalView?
    var session: InMemoryTerminalSession?
    var connection: LabConnection?
    var requestedGrid: (columns: Int, rows: Int)?
    var acknowledgedGrid: (columns: Int, rows: Int)?
    var backend = "ghostty"
    var generation = 0
    var shellPID = 0
    var serverPID = 0
    var sequence = 0
    var queryFilter = LabQueryFilter()
    var columns = 100
    var rows = 30
    var narrowedTerminal = false
    var lastError: String?
    var receivedSnapshot = false
    var destroyedGenerations = 0
    var verification: Task<Void, Never>?
    var evidenceURL: URL { stateURL.appendingPathComponent("evidence", isDirectory: true) }
    var stateURL: URL {
        URL(fileURLWithPath: argument("--state-dir") ?? NSTemporaryDirectory() + "ibudo-terminal-lab")
    }
    var socketPath: String { argument("--socket") ?? stateURL.appendingPathComponent("server.sock").path }

    func argument(_ name: String) -> String? {
        guard let index = CommandLine.arguments.firstIndex(of: name), index + 1 < CommandLine.arguments.count else {
            return nil
        }
        return CommandLine.arguments[index + 1]
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        try? FileManager.default.createDirectory(at: evidenceURL, withIntermediateDirectories: true)
        window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 1040, height: 650),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Ibudo Terminal Lab • isolated PTY reconnect"
        window.isReleasedWhenClosed = false
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 1040, height: 650))
        root.autoresizingMask = [.width, .height]
        window.contentView = root
        LabAppearance.current.addBackground(to: root, window: window)
        let controls = NSStackView(frame: NSRect(x: 12, y: 606, width: 1016, height: 32))
        controls.autoresizingMask = [.width, .minYMargin]
        controls.orientation = .horizontal
        controls.distribution = .fillProportionally
        let actions: [(String, Selector)] = [
            ("Ghostty", #selector(selectGhostty)), ("tmux", #selector(selectTmux)),
            ("Detach", #selector(detachAction)), ("Reconnect", #selector(reconnectAction)),
            ("Counter", #selector(counterAction)), ("Fixture", #selector(fixtureAction)),
            ("Resize", #selector(resizeAction)), ("Save evidence", #selector(saveAction)),
            ("Verify both", #selector(verifyAction)), ("Fidelity", #selector(verifyFidelityAction)),
            ("Appearance", #selector(verifyAppearanceAction))
        ]
        for (title, action) in actions {
            controls.addArrangedSubview(NSButton(title: title, target: self, action: action))
        }
        root.addSubview(controls)
        status.frame = NSRect(x: 12, y: 578, width: 1016, height: 22)
        status.autoresizingMask = [.width, .minYMargin]
        root.addSubview(status)
        terminalContainer.frame = NSRect(x: 12, y: 12, width: 1016, height: 558)
        terminalContainer.autoresizingMask = [.width, .height]
        root.addSubview(terminalContainer)
        status.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        connect()
        if CommandLine.arguments.contains("--verify-appearance") {
            verifyAppearanceAction()
        } else if CommandLine.arguments.contains("--verify-fidelity") {
            verifyFidelityAction()
        } else if CommandLine.arguments.contains("--verify") {
            verifyAction()
        }
    }

    func connect() {
        detach()
        generation += 1
        receivedSnapshot = false
        queryFilter = LabQueryFilter()
        lastError = nil
        let expectedGeneration = generation
        let memory = InMemoryTerminalSession(write: { [weak self] data in
            Task { @MainActor [weak self] in
                guard let self, generation == expectedGeneration else { return }
                sendInput(data)
            }
        }, resize: { [weak self] viewport in
            Task { @MainActor [weak self] in
                guard let self, generation == expectedGeneration else { return }
                guard nativeView != nil else { return }
                columns = Int(viewport.columns)
                rows = Int(viewport.rows)
                recordBootstrap("resize", details: ["cols": columns, "rows": rows])
                acknowledgedGrid = (columns, rows)
                if let connection {
                    connection.send(["op": "resize", "cols": columns, "rows": rows])
                } else {
                    attachWhenGridReady()
                }
                updateStatus()
            }
        })
        session = memory
        let view = AppTerminalView(frame: terminalContainer.bounds)
        view.autoresizingMask = [.width, .height]
        view.controller = controller
        view.configuration = TerminalSurfaceOptions(backend: .inMemory(memory))
        view.delegate = self
        nativeView = view
        terminalContainer.addSubview(view)
        window.makeFirstResponder(view)
        updateStatus()
    }

    func terminalDidAttachSurface(_ surface: TerminalSurface) {
        // The coordinator requests the view's grid after this callback.
        // Wait for its native resize acknowledgment before replaying a snapshot.
    }

    func terminalDidResize(_ size: TerminalGridMetrics) {
        requestedGrid = (Int(size.columns), Int(size.rows))
        recordBootstrap("requested-grid", details: ["cols": size.columns, "rows": size.rows])
        attachWhenGridReady()
    }

    func attachWhenGridReady() {
        guard connection == nil, let requestedGrid, let acknowledgedGrid,
              requestedGrid.columns > 0, requestedGrid.rows > 0,
              requestedGrid.columns == acknowledgedGrid.columns,
              requestedGrid.rows == acknowledgedGrid.rows else { return }
        do {
            let client = try LabConnection(path: socketPath)
            connection = client
            let expectedGeneration = generation
            client.start { [weak self] line in
                Task { @MainActor [weak self] in
                    guard let self, generation == expectedGeneration else { return }
                    receive(line)
                }
            }
            recordBootstrap("attach", details: ["cols": columns, "rows": rows])
            client.send(["op": "attach", "backend": backend, "terminalID": backend, "cols": columns, "rows": rows])
            client.send(["op": "status"])
        } catch {
            lastError = error.localizedDescription
            updateStatus()
        }
    }

    func terminalDidDetachSurface() { destroyedGenerations += 1 }

    func detach() {
        requestedGrid = nil
        acknowledgedGrid = nil
        connection?.send(["op": "detach"])
        connection?.stop()
        connection = nil
        window?.makeFirstResponder(nil)
        nativeView?.controller = nil
        nativeView?.removeFromSuperview()
        nativeView = nil
        session = nil
        updateStatus()
    }

    func receive(_ line: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
        shellPID = object["pid"] as? Int ?? shellPID
        serverPID = object["serverPID"] as? Int ?? object["server_pid"] as? Int ?? serverPID
        sequence = object["sequence"] as? Int ?? sequence
        if object["type"] as? String == "error" { lastError = object["message"] as? String }
        if let encoded = object["data"] as? String, let data = Data(base64Encoded: encoded) {
            let nativeData = backend == "ghostty" ? queryFilter.receive(data) : data
            let isSnapshot = object["type"] as? String == "snapshot"
            if isSnapshot {
                let prefix = "bootstrap-\(backend)-\(generation)-\(sequence)"
                try? data.write(to: evidenceURL.appendingPathComponent(prefix + "-raw.bin"))
                try? nativeData.write(to: evidenceURL.appendingPathComponent(prefix + "-filtered.bin"))
                recordBootstrap("snapshot", details: [
                    "cols": object["cols"] ?? 0, "rows": object["rows"] ?? 0,
                    "nativeCols": columns, "nativeRows": rows,
                    "rawBytes": data.count, "filteredBytes": nativeData.count,
                    "file": prefix
                ])
            }
            // Ghostty's app mailbox holds 64 messages. A palette snapshot can
            // fill it while synchronous receive blocks this same main thread.
            // Drain outside the session lock between bounded parser batches.
            controller.tick()
            var offset = nativeData.startIndex
            while offset < nativeData.endIndex {
                let end = min(offset + 32, nativeData.endIndex)
                session?.receive(Data(nativeData[offset..<end]))
                controller.tick()
                offset = end
            }
            if object["type"] as? String == "snapshot" { receivedSnapshot = true }
        }
        updateStatus()
    }

    func recordBootstrap(_ event: String, details: [String: Any]) {
        var record = details
        record["event"] = event
        record["generation"] = generation
        record["backend"] = backend
        record["sequence"] = sequence
        record["time"] = Date().timeIntervalSince1970
        guard var data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]) else { return }
        data.append(10)
        let url = evidenceURL.appendingPathComponent("native-bootstrap.jsonl")
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        guard let file = try? FileHandle(forWritingTo: url) else { return }
        defer { try? file.close() }
        do {
            try file.seekToEnd()
            try file.write(contentsOf: data)
        } catch { }
    }

    func sendInput(_ data: Data) { connection?.send(["op": "input", "data": data.base64EncodedString()]) }
    func command(_ value: String) { sendInput(Data((value + "\n").utf8)) }
    func updateStatus() {
        status.stringValue = "\(backend) | server \(serverPID) | shell \(shellPID) | native generation \(generation) | sequence \(sequence) | \(columns)×\(rows) | \(lastError ?? (connection == nil ? "detached" : "connected"))"
    }
    @objc func selectGhostty() { backend = "ghostty"; connect() }
    @objc func selectTmux() { backend = "tmux"; connect() }
    @objc func detachAction() { detach() }
    @objc func reconnectAction() { connect() }
    @objc func counterAction() { command("i=0; while [ $i -lt 30 ]; do printf 'COUNTER %s\\n' $i; i=$((i+1)); sleep 1; done") }
    @objc func fixtureAction() { command("printf '\\033[2J\\033[HBASELINE_MARKER\\n\\033[31mRED\\033[0m unicode: λ 界\\n'") }
    @objc func resizeAction() {
        narrowedTerminal.toggle()
        let availableWidth = (window.contentView?.bounds.width ?? 1040) - 24
        terminalContainer.setFrameSize(NSSize(width: max(400, availableWidth - (narrowedTerminal ? 180 : 0)),
                                             height: terminalContainer.frame.height))
        nativeView?.fitToSize()
    }
    @objc func saveAction() { saveEvidence(name: "manual-\(backend)-\(generation)") }
    func applicationWillTerminate(_ notification: Notification) { detach() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
