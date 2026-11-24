import Foundation
import IbudoServices
import Testing

@Suite("GitHubHTTPTLSSwiftPMTests")
struct GitHubHTTPTLSSwiftPMTests {
  @Test func untrustedTLSFailsBeforeAuthorizationReachesServer() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let script = directory.appendingPathComponent("tls-fixture.py")
    try Self.fixture.write(to: script, atomically: true, encoding: .utf8)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    process.arguments = [script.path, directory.path]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    defer { Self.stopFixture(process) }
    let ready = directory.appendingPathComponent("port")
    for _ in 0..<100 {
      if FileManager.default.fileExists(atPath: ready.path) { break }
      try await Task.sleep(for: .milliseconds(50))
    }
    let port = try #require(Int(String(contentsOf: ready, encoding: .utf8)))
    let executor = GitHubLocalHTTPExecutor(
      environmentResolver: GitHubTestEnvironment(values: ["GH_ENTERPRISE_TOKEN": "synthetic-tls-token"]),
      sessionConfiguration: {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [
          "HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": port,
        ]
        return configuration
      })
    let result = await GitHubEnvironmentScope.withRoot("/fixture") {
      await executor.execute(
        .init(host: "github.fixture.test", path: "user", semantics: .mutation, timeout: 5))
    }
    #expect(!result.succeeded)
    #expect(result.failure == .transport)
    let observation = directory.appendingPathComponent("result")
    for _ in 0..<100 {
      if FileManager.default.fileExists(atPath: observation.path) { break }
      try await Task.sleep(for: .milliseconds(50))
    }
    let evidence = try String(contentsOf: observation, encoding: .utf8)
    #expect(evidence == "connect=true;tls_rejected=true;application_bytes=0")
  }

  private static func stopFixture(_ process: Process) {
    guard process.isRunning else { return }
    process.terminate()
    // Foundation's run-loop wait can hang after the async test resumes on another thread.
    for _ in 0..<10 {
      guard process.isRunning else { return }
      Thread.sleep(forTimeInterval: 0.01)
    }
    if process.isRunning {
      kill(process.processIdentifier, SIGKILL)
    }
  }

  private static let fixture = #"""
    import pathlib, socket, ssl, subprocess, sys
    root = pathlib.Path(sys.argv[1])
    def publish(name, text):
        temporary = root / (name + '.tmp')
        temporary.write_text(text)
        temporary.replace(root / name)

    subprocess.run([
        '/usr/bin/openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes',
        '-keyout', str(root / 'key.pem'), '-out', str(root / 'cert.pem'),
        '-days', '1', '-subj', '/CN=github.fixture.test'
    ], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(str(root / 'cert.pem'), str(root / 'key.pem'))
    listener = socket.socket()
    listener.bind(('127.0.0.1', 0))
    listener.listen(1)
    listener.settimeout(10)
    publish('port', str(listener.getsockname()[1]))
    connection, _ = listener.accept()
    connection.settimeout(5)
    headers = b''
    while b'\r\n\r\n' not in headers and len(headers) < 16384:
        part = connection.recv(1)
        if not part:
            break
        headers += part
    connected = headers.startswith(b'CONNECT github.fixture.test:443 ')
    connection.sendall(b'HTTP/1.1 200 Connection Established\r\n\r\n')
    rejected = False
    application_bytes = 0
    try:
        with context.wrap_socket(connection, server_side=True) as secure:
            application_bytes = len(secure.recv(16384))
    except ssl.SSLError:
        rejected = True
    finally:
        connection.close()
        listener.close()
    publish('result',
        'connect=' + str(connected).lower() + ';tls_rejected=' + str(rejected).lower()
        + ';application_bytes=' + str(application_bytes))
    """#
}
