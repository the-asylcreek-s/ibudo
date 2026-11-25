import Foundation
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@Suite("SSHOwnedConnectionBlockedMuxSwiftPMTests")
struct SSHOwnedConnectionBlockedMuxSwiftPMTests {
  @Test func silentMuxChecksRetryAndTerminateWithTheirWrapper() async throws {
    // Keep the private socket path short enough for OpenSSH.
    let fixture = URL(filePath: "/var/tmp").appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: fixture) }
    let fakeSSH = fixture.appending(path: "ssh")
    try Data(
      "#!/bin/sh\nif [ \"$1\" = -M ]; then exec /bin/sleep 30; fi\nexec /usr/bin/ssh \"$@\"\n".utf8
    )
    .write(to: fakeSSH)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fakeSSH.path)
    let connection = try SSHOwnedConnection(
      base: SSHInvocation(executable: fakeSSH.path, arguments: ["host"]), parentDirectory: fixture)
    defer { connection.close() }
    let invocation = connection.invocation(
      session: SSHInvocation(executable: "/usr/bin/false", arguments: []))
    let process = Process()
    let output = Pipe()
    let input = Pipe()
    process.executableURL = URL(filePath: "/usr/bin/python3")
    process.arguments = ["-c", Self.fixtureScript, connection.socketPath]
    process.standardInput = input
    process.standardOutput = output
    process.standardError = output
    try process.run()
    input.fileHandleForWriting.write(try JSONEncoder().encode(invocation))
    try input.fileHandleForWriting.close()
    let deadline = ContinuousClock.now.advanced(by: .seconds(15))
    while process.isRunning && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    if process.isRunning { process.terminate() }
    let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    #expect(process.terminationStatus == 0, Comment(rawValue: text))
    #expect(text.contains("PASS bounded retries and prompt cleanup"), Comment(rawValue: text))
  }

  private static let fixtureScript = #"""
    import json, os, pty, signal, socket, sys, threading, time
    invocation = json.load(sys.stdin)
    server = socket.socket(socket.AF_UNIX)
    server.bind(sys.argv[1])
    server.listen(8)
    peers = []
    def accept():
        while True:
            try:
                peer, _ = server.accept()
                peers.append(peer)
            except OSError:
                return
    threading.Thread(target=accept, daemon=True).start()
    child, terminal = pty.fork()
    if child == 0:
        os.execv(invocation['executable'], [invocation['executable']] + invocation['arguments'])
    reaped = False
    try:
        deadline = time.monotonic() + 8
        while len(peers) < 2 and time.monotonic() < deadline:
            time.sleep(.02)
        retries = len(peers)
        os.kill(child, signal.SIGTERM)
        deadline = time.monotonic() + 3
        while time.monotonic() < deadline:
            pid, status = os.waitpid(child, os.WNOHANG)
            if pid:
                reaped = True
                break
            time.sleep(.02)
        assert reaped, 'SIGTERM did not cancel blocked control check within three seconds'
        assert os.waitstatus_to_exitcode(status) == 130, status
        assert retries >= 2, f'control check did not retry within eight seconds: {retries}'
        for peer in peers:
            peer.settimeout(.5)
            while peer.recv(4096):
                pass
        assert not os.path.exists(sys.argv[1]), 'owned socket survived cleanup'
        print('PASS bounded retries and prompt cleanup')
    finally:
        if not reaped:
            try: os.killpg(child, signal.SIGKILL)
            except ProcessLookupError: pass
            os.waitpid(child, 0)
        os.close(terminal)
        server.close()
        for peer in peers: peer.close()
    """#
}
