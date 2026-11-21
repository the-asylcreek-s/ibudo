import Foundation
import Testing

/// Loopback-only proxy. Records booleans/counts, never request headers or credential values.
final class GitHubProxyTestServer {
  let directory: URL
  let process = Process()
  let port: Int

  init(mode: String = "http", forwarding: Bool = false, authentication: Bool = false) async throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent("ibudo-proxy-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let script = directory.appendingPathComponent("proxy.py")
    try Self.script.write(to: script, atomically: true, encoding: .utf8)
    process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    process.arguments = [script.path, directory.path, mode, forwarding ? "1" : "0", authentication ? "1" : "0"]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    let directory = directory
    process.terminationHandler = { _ in try? FileManager.default.removeItem(at: directory) }
    try process.run()
    let ready = directory.appendingPathComponent("port")
    for _ in 0..<150 {
      if FileManager.default.fileExists(atPath: ready.path) { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    port = try #require(Int(String(contentsOf: ready, encoding: .utf8)))
  }

  deinit {
    // waitUntilExit can hang during concurrent async fixture teardown on macOS.
    // Foundation retains the process until termination; its handler removes the files.
    if process.isRunning { process.terminate() }
  }

  var observations: [String: Int] {
    guard let data = try? Data(contentsOf: directory.appendingPathComponent("events.json")) else { return [:] }
    return (try? JSONDecoder().decode([String: Int].self, from: data)) ?? [:]
  }

  /// The proxy records on its own threads, so the client can fail before the proxy notes why.
  func eventualObservation(_ key: String) async -> Int {
    for _ in 0..<250 where observations[key, default: 0] == 0 {
      try? await Task.sleep(for: .milliseconds(20))
    }
    return observations[key, default: 0]
  }

  static let script = #"""
    import base64, json, pathlib, select, socket, ssl, struct, subprocess, sys, threading
    root, mode, forwarding, auth = pathlib.Path(sys.argv[1]), sys.argv[2], sys.argv[3]=='1', sys.argv[4]=='1'
    lock = threading.Lock()
    events = {}
    def record(key):
        with lock:
            events[key] = events.get(key, 0) + 1
            (root/'events.new').write_text(json.dumps(events))
            (root/'events.new').replace(root/'events.json')
    context = None
    if mode == 'tls':
        (root/'openssl.cnf').write_text('[req]\ndistinguished_name=dn\nx509_extensions=extensions\n'
            '[dn]\n[extensions]\nsubjectAltName=DNS:localhost,IP:127.0.0.1\n'
            'basicConstraints=critical,CA:TRUE\nkeyUsage=critical,digitalSignature,keyEncipherment,keyCertSign\n'
            'extendedKeyUsage=serverAuth\n')
        subprocess.run(['/usr/bin/openssl','req','-x509','-newkey','rsa:2048','-nodes','-days','1',
            '-keyout',str(root/'key.pem'),'-out',str(root/'cert.pem'),'-subj','/CN=localhost',
            '-config',str(root/'openssl.cnf')],
            check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        subprocess.run(['/usr/bin/openssl','x509','-in',str(root/'cert.pem'),'-outform','DER',
            '-out',str(root/'cert.der')], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(str(root/'cert.pem'), str(root/'key.pem'))
    def readn(connection, n):
        data = b''
        while len(data) < n:
            chunk = connection.recv(n-len(data))
            if not chunk: raise EOFError()
            data += chunk
        return data
    def serve(connection):
        record('connections')
        try:
            connection.settimeout(8)
            if context:
                try: connection = context.wrap_socket(connection, server_side=True)
                except ssl.SSLError:
                    record('tls_rejected')
                    return
                record('tls_established')
            if mode == 'socks':
                version, count = readn(connection, 2)
                methods = readn(connection, count)
                method = 2 if auth else 0
                if version != 5 or method not in methods:
                    connection.sendall(b'\x05\xff')
                    return
                connection.sendall(bytes([5, method]))
                if auth:
                    version, length = readn(connection, 2)
                    username = readn(connection, length)
                    password = readn(connection, readn(connection, 1)[0])
                    accepted = username == b'proxy-user' and password == b'proxy:password'
                    connection.sendall(bytes([1, 0 if accepted else 1]))
                    if not accepted: return
                    record('authenticated')
                version, command, reserved, kind = readn(connection, 4)
                if kind != 3: record('unexpected_address'); return
                host = readn(connection, readn(connection, 1)[0]).decode('ascii')
                port = struct.unpack('!H', readn(connection, 2))[0]
                if (host,port) != ('api.github.com',443): record('unexpected_destination'); return
                record('requests')
                if not forwarding:
                    connection.sendall(b'\x05\x02\x00\x01\x00\x00\x00\x00\x00\x00')
                    return
            else:
                data = b''
                while b'\r\n\r\n' not in data and len(data) < 16384:
                    data += readn(connection, 1)
                lines = data.decode('iso-8859-1').split('\r\n')
                headers = dict((k.lower(),v.strip()) for k,v in (line.split(':',1) for line in lines[1:] if ':' in line))
                if 'authorization' in headers: record('origin_credential_leaked')
                if not lines[0].startswith('CONNECT api.github.com:443 '): record('unexpected_destination'); return
                record('requests')
                if auth:
                    expected = 'Basic '+base64.b64encode(b'proxy-user:proxy:password').decode()
                    if headers.get('proxy-authorization') != expected:
                        connection.sendall(b'HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Basic realm="fixture"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n')
                        record('challenges')
                        return
                    record('authenticated')
                elif 'proxy-authorization' in headers: record('unexpected_proxy_credential')
                if not forwarding:
                    connection.sendall(b'HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n')
                    return
            with socket.create_connection(('api.github.com',443), timeout=8) as upstream:
                if mode == 'socks': connection.sendall(b'\x05\x00\x00\x01\x00\x00\x00\x00\x00\x00')
                else: connection.sendall(b'HTTP/1.1 200 Connection Established\r\n\r\n')
                record('tunnels')
                while True:
                    readable, _, _ = select.select([connection,upstream],[],[],8)
                    if not readable: break
                    for source in readable:
                        chunk = source.recv(65536)
                        if not chunk: return
                        (upstream if source is connection else connection).sendall(chunk)
        except (OSError, EOFError, ValueError): record('closed')
        finally: connection.close()
    listener = socket.socket()
    listener.bind(('127.0.0.1',0))
    listener.listen(16)
    # Swift polls for the file, so it must never be seen empty or partly written.
    (root/'port.new').write_text(str(listener.getsockname()[1]))
    (root/'port.new').replace(root/'port')
    while True:
        connection, _ = listener.accept()
        threading.Thread(target=serve,args=(connection,),daemon=True).start()
    """#
}
