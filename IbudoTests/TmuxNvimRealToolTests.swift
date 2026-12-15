import Foundation
import IbudoCore
import XCTest

/// Runs the tmux and Neovim client code against the real tools. Each test skips when the tool is
/// not installed, so a stock Mac only runs the `/bin/sh` check.
final class TmuxNvimRealToolTests: XCTestCase {
  func testRunnerDrainsStdoutAndStderrLargerThanPipeBuffers() async {
    // Both streams exceed the pipe buffer; a runner that reads only after exit blocks the child.
    let result = await TmuxProcessCommandRunner().run(
      TmuxCommandRequest(
        executableURL: URL(fileURLWithPath: "/bin/sh"),
        argv: [
          "-c",
          "head -c 300000 /dev/zero | tr '\\0' o; head -c 300000 /dev/zero | tr '\\0' e >&2",
        ],
        timeout: 10
      )
    )
    guard case .success(let output) = result else {
      return XCTFail("expected success, got \(result)")
    }
    XCTAssertEqual(output.utf8.count, 300_000)
  }

  func testContextRefreshUsesTwoTmuxProcessesAgainstRealTmux() async throws {
    guard let tmux = TmuxContextProvider.defaultExecutableURL() else {
      throw XCTSkip("tmux is not installed")
    }
    let socketName = "ibudo-test-\(UUID().uuidString.prefix(8))"
    defer { _ = Self.tmux(tmux, ["-L", socketName, "kill-server"]) }
    XCTAssertNotNil(
      Self.tmux(tmux, ["-L", socketName, "-f", "/dev/null", "new-session", "-d", "-s", "main", "sleep 60"]))
    XCTAssertNotNil(Self.tmux(tmux, ["-L", socketName, "new-window", "-t", "main", "sleep 60"]))
    let facts = try XCTUnwrap(
      Self.tmux(
        tmux,
        ["-L", socketName, "display-message", "-p", "-t", "main:0", "#{socket_path}|#{pid}|#{pane_id}"]
      )
    ).trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "|").map(String.init)
    XCTAssertEqual(facts.count, 3)

    let runner = CountingTmuxRunner()
    let provider = TmuxContextProvider(runner: runner, executableResolver: { _ in tmux })
    let now = Date()
    let snapshot = await provider.refresh(
      TmuxContextRefreshRequest(
        workspaceTabID: WorkspaceTabID("tab"),
        paneID: PaneContentID("pane"),
        paneKind: .terminal,
        hint: TmuxTerminalIdentityHint(
          workspaceTabID: WorkspaceTabID("tab"),
          paneContentID: PaneContentID("pane"),
          socketPath: facts[0],
          tmuxPaneID: facts[2],
          serverPID: Int(facts[1]),
          observedAt: now
        ),
        preferredClientTarget: nil,
        previousProvider: TmuxTerminalContextProviderSnapshot(),
        now: now
      )
    )

    XCTAssertEqual(snapshot.status, .available, "\(snapshot.toolContext)")
    XCTAssertEqual(snapshot.activePaneID, facts[2])
    XCTAssertEqual(snapshot.selectableWindows.count, 2)
    XCTAssertEqual(snapshot.selectablePanes.map(\.id), [facts[2]])
    // list-clients picks the display target; everything else runs as one chained invocation.
    XCTAssertEqual(runner.commandNames(), [["list-clients"], ["display-message", "list-windows", "list-panes"]])
  }

  func testNvimClientOpensFileInRealNvimOffMainThread() async throws {
    guard let nvim = Self.executable("nvim") else {
      throw XCTSkip("nvim is not installed")
    }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-nvim-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let script = directory.appendingPathComponent("host.lua")
    try Self.hostScript.write(to: script, atomically: true, encoding: .utf8)
    let target = directory.appendingPathComponent("target.txt")
    try "target\n".write(to: target, atomically: true, encoding: .utf8)
    let pluginRoot = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Ibudo/tool-integrations/ibudo.nvim")

    let process = Process()
    process.executableURL = nvim
    process.arguments = ["--headless", "-u", "NONE", "-i", "NONE", "-n", "-l", script.path]
    var environment = ProcessInfo.processInfo.environment
    environment["IBUDO_NVIM_PLUGIN_ROOT"] = pluginRoot.path
    environment["IBUDO_TEST_DIR"] = directory.path
    process.environment = environment
    let log = directory.appendingPathComponent("nvim.log")
    FileManager.default.createFile(atPath: log.path, contents: nil)
    let logHandle = try FileHandle(forWritingTo: log)
    defer { try? logHandle.close() }
    process.standardOutput = logHandle
    process.standardError = logHandle
    try process.run()
    defer { Self.stop(process, directory: directory) }

    let rpcFile = directory.appendingPathComponent("rpc.json")
    let registration = try await Self.waitForFile(rpcFile, timeout: 10) {
      try? String(contentsOf: log, encoding: .utf8)
    }
    let json = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(registration.utf8)) as? [String: String])
    let request = NvimRPCOpenFileRequest(
      rpcAddress: try XCTUnwrap(json["address"]),
      paneID: PaneContentID("pane-1"),
      instanceID: try XCTUnwrap(json["instance"]),
      path: target.path,
      mode: .currentWindow
    )

    let (result, onMainThread) = await Task.detached { Self.openFile(request) }.value
    XCTAssertFalse(onMainThread)
    guard case .success = result else {
      return XCTFail("expected success, got \(result)")
    }
    let buffer = try await Self.waitForFile(directory.appendingPathComponent("buffer.txt"), timeout: 5) {
      try? String(contentsOf: log, encoding: .utf8)
    }
    XCTAssertEqual(
      URL(fileURLWithPath: buffer.trimmingCharacters(in: .whitespacesAndNewlines))
        .resolvingSymlinksInPath().path,
      target.resolvingSymlinksInPath().path
    )

    let wrongInstance = NvimRPCOpenFileRequest(
      rpcAddress: request.rpcAddress, paneID: request.paneID, instanceID: "other",
      path: request.path, mode: request.mode)
    guard case .failure(.rejected) = NvimUnixRPCClient().openFile(wrongInstance) else {
      return XCTFail("a mismatched instance must be rejected")
    }
  }

  // MARK: - Helpers

  private static func openFile(
    _ request: NvimRPCOpenFileRequest
  ) -> (Result<Void, NvimRPCOpenFileFailure>, Bool) {
    (NvimUnixRPCClient().openFile(request), Thread.isMainThread)
  }

  private static func stop(_ process: Process, directory: URL) {
    FileManager.default.createFile(atPath: directory.appendingPathComponent("stop").path, contents: nil)
    let deadline = Date().addingTimeInterval(5)
    while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.005) }
    if process.isRunning { process.terminate() }
  }

  private static func tmux(_ executable: URL, _ arguments: [String]) -> String? {
    let process = Process()
    process.executableURL = executable
    process.arguments = arguments
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return nil }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return process.terminationStatus == 0 ? String(data: data, encoding: .utf8) : nil
  }

  private static func executable(_ name: String) -> URL? {
    let paths = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
      + ["/opt/homebrew/bin", "/usr/local/bin"]
    return paths.map { URL(fileURLWithPath: $0).appendingPathComponent(name) }
      .first { FileManager.default.isExecutableFile(atPath: $0.path) }
  }

  private static func waitForFile(
    _ url: URL, timeout: TimeInterval, diagnostics: () -> String?
  ) async throws -> String {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty { return text }
      try await Task.sleep(for: .milliseconds(5))
    }
    struct Timeout: Error, CustomStringConvertible { let description: String }
    throw Timeout(
      description: "timed out waiting for \(url.lastPathComponent): \(diagnostics() ?? "")")
  }

  /// Boots the real ibudo.nvim plugin against a fake control socket and publishes its RPC address.
  private static let hostScript = """
    local uv = vim.uv or vim.loop
    local plugin_root = vim.env.IBUDO_NVIM_PLUGIN_ROOT
    local dir = vim.env.IBUDO_TEST_DIR
    package.path = plugin_root .. "/lua/?.lua;" .. plugin_root .. "/lua/?/init.lua;" .. package.path
    local control = dir .. "/c.sock"
    local server = uv.new_pipe(false)
    assert(server:bind(control))
    local register
    server:listen(32, function()
      local client = uv.new_pipe(false)
      server:accept(client)
      local chunks = {}
      client:read_start(function(_, data)
        if data then chunks[#chunks + 1] = data return end
        local request = vim.json.decode(table.concat(chunks))
        if request.intent.kind == "tool_context.nvim.register" then register = request end
        client:write(vim.json.encode({ ok = true, data = { context_generation = 1 } }))
        client:shutdown(function() if not client:is_closing() then client:close() end end)
      end)
    end)
    vim.env.IBUDO_SOCKET_PATH = control
    vim.env.IBUDO_APP_BOOT_ID = "boot-1"
    vim.env.IBUDO_WORKSPACE_ID = "workspace-1"
    vim.env.IBUDO_WORKSPACE_TAB_ID = "tab-1"
    vim.env.IBUDO_PANE_ID = "pane-1"
    require("ibudo").setup()
    vim.wait(5000, function() return register ~= nil end, 5)
    assert(register, "ibudo.nvim did not register")
    vim.api.nvim_create_autocmd("BufEnter", { callback = function()
      vim.fn.writefile({ vim.api.nvim_buf_get_name(0) }, dir .. "/buffer.txt")
    end })
    local published = vim.json.encode({
      address = register.intent.payload.rpc_address, instance = register.source.instance_id })
    vim.fn.writefile({ published }, dir .. "/rpc.tmp")
    uv.fs_rename(dir .. "/rpc.tmp", dir .. "/rpc.json")
    vim.wait(60000, function() return uv.fs_stat(dir .. "/stop") ~= nil end, 5)
    require("ibudo").unload()
    """
}

private final class CountingTmuxRunner: TmuxCommandRunning, @unchecked Sendable {
  private let inner = TmuxProcessCommandRunner()
  private let lock = NSLock()
  private var requests: [TmuxCommandRequest] = []

  func run(_ request: TmuxCommandRequest) async -> TmuxCommandResult {
    record(request)
    // Test hosts have no UTF-8 locale, so tmux would print the 0x1F field delimiter as "_".
    return await inner.run(
      TmuxCommandRequest(
        executableURL: request.executableURL, argv: ["-u"] + request.argv, timeout: request.timeout))
  }

  private func record(_ request: TmuxCommandRequest) {
    lock.lock()
    requests.append(request)
    lock.unlock()
  }

  @MainActor func observe(
    executableURL: URL, session: TmuxObservationSession,
    onEvents: @escaping @MainActor @Sendable ([TmuxControlEvent]) -> Void
  ) throws -> (any TmuxEventObserving)? {
    try inner.observe(executableURL: executableURL, session: session, onEvents: onEvents)
  }

  /// The tmux command names of each process, in `;`-chained order and without batch markers.
  func commandNames() -> [[String]] {
    lock.lock()
    defer { lock.unlock() }
    return requests.map { request in
      var argv = request.argv[...]
      while argv.first == "-S" || argv.first == "-L" { argv = argv.dropFirst(2) }
      return argv.split(separator: ";")
        .filter { Array($0) != ["display-message", "-p", TmuxBatchOutput.marker] }
        .compactMap(\.first)
    }
  }
}
